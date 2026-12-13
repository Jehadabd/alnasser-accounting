// ⚡ السرعة: رد فوري من معلومات المحل، «يكتب...» قبل الرد، وتلخيص الذاكرة بعد الإرسال لا قبله.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleInbound } from '../src/pipeline.js';
import { quickAnswer } from '../src/agent/quick.js';
import { COMPACT_AT } from '../src/agent/agent.js';
import { sendTyping } from '../src/channels/meta.js';
import { ENC_KEY, fakeFetch, freshStore, llmScript } from './helpers.js';

const AI = { models: [{ provider: 'gemini', model: 'g' }], keys: [{ provider: 'gemini', key: 'K1' }] };
const INFO = { address: 'بغداد، شارع الصناعة', hours: '9 الصبح إلى 10 بالليل', delivery: 'لكل المحافظات بـ5 آلاف', payment: 'كاش عند الاستلام' };
const env = { GRAPH_VERSION: 'v21.0', META_APP_ID: '99', ENC_KEY };
const ev = (over = {}) => ({ platform: 'facebook', channelId: 'P1', userId: 'U1', mid: 'm' + Math.random(), text: 'هلا', urls: [], images: [], ...over });

async function setup(settings = INFO) {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر', ...settings }, secrets: { ai: AI } });
  await store.syncCatalog('S1', { products: [{ id: 1, name: 'دش اسيا', retail: 25000, qty: 3 }], full: true });
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'PAGE_TOKEN_123' });
  return store;
}
const sends = (f) => f.calls.filter((c) => c.url.includes('/me/messages'));

test('quickAnswer: سؤال كامل عن معلومة مكتوبة فقط', () => {
  assert.equal(quickAnswer('وين مكانكم؟', INFO), 'هلا بيك 🌹 عنواننا: بغداد، شارع الصناعة');
  assert.equal(quickAnswer('السلام عليكم شوكت تفتحون', INFO), 'هلا بيك 🌹 دوامنا: 9 الصبح إلى 10 بالليل');
  assert.equal(quickAnswer('عدكم توصيل؟ وشلون الدفع', INFO), 'هلا بيك 🌹\nالتوصيل: لكل المحافظات بـ5 آلاف\nطريقة الدفع: كاش عند الاستلام');
  assert.equal(quickAnswer('العنوان', INFO), 'هلا بيك 🌹 عنواننا: بغداد، شارع الصناعة', 'تطبيع ال التعريف');
  // يذهب للنموذج
  assert.equal(quickAnswer('يوصل للبصرة؟', INFO), null, 'كلمة زائدة تغيّر السؤال');
  assert.equal(quickAnswer('عدكم دش اسيا؟', INFO), null, 'سؤال عن مادة');
  assert.equal(quickAnswer('رقمكم؟', INFO), null, 'الرقم غير مكتوب: النموذج يحوّل لإنسان');
  assert.equal(quickAnswer('وين محلكم 07801234567', INFO), null, 'أرقام في الرسالة');
  assert.equal(quickAnswer('هلا', INFO), null);
  assert.equal(quickAnswer('عنوان '.repeat(20), INFO), null, 'رسالة طويلة');
});

test('سؤال العنوان: رد فوري بلا نموذج ولا حد يومي، و«يكتب...» يسبق الرد', async () => {
  const store = await setup();
  const llm = llmScript([]);
  const f = fakeFetch([['generativelanguage', llm], ['graph.facebook.com', () => ({})]]);
  const r = await handleInbound(ev({ text: 'وين موقعكم؟' }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'quick');
  assert.equal(llm.seen.length, 0, 'لا استدعاء للنموذج');
  const [typing, reply] = sends(f);
  assert.deepEqual(typing.body, { recipient: { id: 'U1' }, sender_action: 'typing_on' });
  assert.equal(reply.body.message.text, 'هلا بيك 🌹 عنواننا: بغداد، شارع الصناعة');
  const msgs = await store.recentMessages('S1|facebook|U1', 10);
  assert.deepEqual(msgs.map((m) => m.role), ['user', 'assistant']);
});

test('«توصيل» جواباً على سؤال المحل: يكمل النموذج ولا يرد فوراً', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: 'تمام، أحتاج اسمك ورقمك' }, { role: 'assistant', content: 'تمام، أحتاج اسمك ورقمك' }]);
  const f = fakeFetch([['generativelanguage', llm], ['graph.facebook.com', () => ({})]]);
  await handleInbound(ev({ text: 'اريد دش اسيا' }), { store, env, fetchFn: f, debounceMs: 0 });
  await store.addMessage('S1|facebook|U1', 'assistant', 'تريده توصيل لو استلام من المحل؟');
  const r = await handleInbound(ev({ text: 'توصيل' }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.notEqual(r.status, 'quick');
  assert.ok(llm.seen.length >= 2);
});

test('صورة بلا رابط: لا «يكتب...» (قد تذهب لإنسان)', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: '{"screenshot": false, "query": ""}' }]);
  const img = () => new Response(new Uint8Array([0xff, 0xd8, 0xff, 1]), { headers: { 'content-type': 'image/jpeg' } });
  const f = fakeFetch([['cdn.fb', img], ['generativelanguage', llm], ['graph.facebook.com', () => ({})]]);
  await handleInbound(ev({ text: '', images: ['https://cdn.fb/x.jpg'] }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(sends(f).length, 0);
});

test('تلخيص الذاكرة يحدث بعد إرسال الرد، فلا يؤخره', async () => {
  const store = await setup({});
  const conv = 'S1|facebook|U1';
  await store.recordInbound({ shopId: 'S1', platform: 'facebook', channelId: 'P1', userId: 'U1', text: 'بداية' });
  for (let i = 0; i < COMPACT_AT; i++) await store.addMessage(conv, i % 2 ? 'user' : 'assistant', `رسالة ${i}`);
  const order = [];
  const llm = llmScript([{ role: 'assistant', content: 'أهلاً' }, { role: 'assistant', content: 'ملخص: يسأل عن الأسعار' }]);
  const f = fakeFetch([
    ['generativelanguage', (req) => { order.push('llm'); return llm(req); }],
    ['graph.facebook.com', ({ body }) => { if (!body?.sender_action) order.push('send'); return {}; }],
  ]);
  const r = await handleInbound(ev({ text: 'شكد سعر الدش؟' }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');
  assert.equal(order.filter((x) => x === 'send').length, 1);
  assert.equal(order.at(-1), 'llm', 'آخر استدعاء للنموذج (التلخيص) بعد الإرسال');
  assert.ok(order.indexOf('send') > 0 && order.indexOf('send') < order.length - 1, 'الرد يُرسل ثم يُلخَّص');
  assert.match((await store.getConversation(conv)).summary ?? '', /ملخص/);
});

test('sendTyping: ماسنجر/إنستغرام بـ sender_action، واتساب بمؤشر مع إشعار القراءة، ولا يرمي خطأ', async () => {
  const f = fakeFetch([['graph.facebook.com', () => ({})]]);
  await sendTyping({ platform: 'instagram', channelId: 'IG', token: 'T' }, 'U9', { graph: 'v21.0', fetchFn: f });
  assert.deepEqual(f.calls[0].body, { recipient: { id: 'U9' }, sender_action: 'typing_on' });
  await sendTyping({ platform: 'whatsapp', channelId: 'PN1', token: 'T' }, '9647', { graph: 'v21.0', fetchFn: f, mid: 'wamid.1' });
  assert.match(f.calls[1].url, /PN1\/messages/);
  assert.deepEqual(f.calls[1].body, { messaging_product: 'whatsapp', status: 'read', message_id: 'wamid.1', typing_indicator: { type: 'text' } });
  const broken = async () => { throw new Error('net'); };
  await sendTyping({ platform: 'facebook', channelId: 'P', token: 'T' }, 'U', { graph: 'v21.0', fetchFn: broken });
});

test('deadlineMs: مهلة كلية لكل المحاولات، فلا ينتظر الحَكَم البطيء مزوّداً بعد آخر', async () => {
  const { makeLlm } = await import('../src/agent/llm.js');
  let calls = 0;
  const slow = (url, init) => new Promise((resolve, reject) => {
    calls++;
    init.signal.addEventListener('abort', () => reject(new Error('aborted')));
  });
  const llm = makeLlm({ models: [{ provider: 'gemini', model: 'a' }, { provider: 'groq', model: 'b' }], keys: [{ provider: 'gemini', key: 'K' }, { provider: 'groq', key: 'K' }] }, slow);
  const t0 = Date.now();
  await assert.rejects(llm.chat({ messages: [{ role: 'user', content: 'x' }], deadlineMs: 60 }));
  assert.ok(Date.now() - t0 < 1000, 'انتهى خلال المهلة الكلية');
  assert.equal(calls, 1, 'لم يبدأ محاولة ثانية بعد انتهاء المهلة');
});
