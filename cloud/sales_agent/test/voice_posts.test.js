import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleInbound } from '../src/pipeline.js';
import { parseWebhook } from '../src/channels/meta.js';
import { systemPrompt } from '../src/agent/agent.js';
import { audioMime } from '../src/agent/voice.js';
import { pfbid, productsInCaption } from '../src/captions.js';
import { fakeFetch, freshStore, llmScript } from './helpers.js';

const AI = { models: [{ provider: 'gemini', model: 'gemini-2.5-flash-lite' }], keys: [{ provider: 'gemini', key: 'K1' }] };
const env = { GRAPH_VERSION: 'v21.0' };

async function setup(settings = {}) {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر', ...settings }, secrets: { ai: AI, telegramBotToken: 'TB', telegramChatId: '55' } });
  await store.syncCatalog('S1', {
    products: [
      { id: 1052, name: 'سماعة بلوتوث X9', retail: 15000, qty: 25 },
      { id: 7, name: 'كوب سيراميك', retail: 3000, qty: 40 },
      { id: 8, name: 'خلاط كهربائي 600 واط', retail: 35000, qty: 5 },
    ],
    links: [],
    full: true,
  });
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'PT' });
  await store.putChannel('S1', { platform: 'instagram', externalId: 'IG1', token: 'IT' });
  await store.putChannel('S1', { platform: 'whatsapp', externalId: 'W1', token: 'WT' });
  return store;
}
const fb = (message) => parseWebhook({ object: 'page', entry: [{ id: 'P1', messaging: [{ sender: { id: 'U1' }, recipient: { id: 'P1' }, message: { mid: 'm' + Math.random(), ...message } }] }] })[0];
const wa = (m) =>
  parseWebhook({ object: 'whatsapp_business_account', entry: [{ changes: [{ value: { metadata: { phone_number_id: 'W1' }, contacts: [{ wa_id: '964770', profile: { name: 'علي' } }], messages: [{ from: '964770', id: 'w' + Math.random(), ...m }] } }] }] })[0];
const audioFile = () => new Response(new Uint8Array([1, 2, 3, 4]), { status: 200, headers: { 'content-type': 'video/mp4' } });
const heard = (text) => ({ candidates: [{ content: { parts: [{ text }] } }] });
const lastUser = (llm) => String(llm.seen[0].messages.at(-1).content);

test('ماسنجر: بصمة صوتية تُسمع وتُحفظ نصاً ويرد عليها النموذج', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: 'اكو عيوني، «سماعة بلوتوث X9» بـ 15,000.' }]);
  const f = fakeFetch([
    [':generateContent', ({ body, init }) => {
      assert.equal(init.headers['x-goog-api-key'], 'K1');
      assert.equal(body.contents[0].parts[1].inline_data.mime_type, 'audio/m4a');
      return heard('عدكم سماعه بلوتوث اكس ناين؟');
    }],
    ['audioclip', audioFile],
    ['generativelanguage', llm],
    ['graph.facebook.com', () => ({ message_id: 'x' })],
  ]);
  const r = await handleInbound(fb({ attachments: [{ type: 'audio', payload: { url: 'https://cdn.fbsbx.com/v/audioclip-1.mp4' } }] }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');
  assert.match(lastUser(llm), /^\[بصمة صوتية\] عدكم سماعه بلوتوث/);
  assert.match(lastUser(llm), /بحث تلقائي/, 'البحث التلقائي يعمل على كلام البصمة');
  const msgs = await store.recentMessages('S1|facebook|U1', 5);
  assert.match(msgs[0].content, /^\[بصمة صوتية\] عدكم سماعه/);
});

test('واتساب: البصمة تُحمَّل بمعرّفها وتُسمع (كانت تُهمَل بصمت)', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: 'تدلل' }]);
  const f = fakeFetch([
    [':generateContent', ({ body }) => {
      assert.equal(body.contents[0].parts[1].inline_data.mime_type, 'audio/ogg');
      return heard('اريد كوب سيراميك');
    }],
    ['/MEDIA1', () => ({ url: 'https://lookaside.fbsbx.com/whatsapp_business/attachments/?mid=1' })],
    ['lookaside.fbsbx.com', () => new Response(new Uint8Array([9, 9]), { headers: { 'content-type': 'audio/ogg; codecs=opus' } })],
    ['generativelanguage', llm],
    ['graph.facebook.com', () => ({ messages: [{ id: 'x' }] })],
  ]);
  const r = await handleInbound(wa({ type: 'audio', audio: { id: 'MEDIA1', voice: true } }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');
  assert.match(lastUser(llm), /\[بصمة صوتية\] اريد كوب سيراميك/);
  const media = f.calls.find((c) => c.url.includes('lookaside'));
  assert.equal(media.headers.authorization, 'Bearer WT');
});

test('بصمة لم تُسمع: لا رد آلي، تحويل لإنسان بتنبيه صحيح «بصمة صوتية»', async () => {
  const store = await setup();
  const llm = llmScript([]);
  const f = fakeFetch([
    [':generateContent', () => new Response('{"error":{}}', { status: 500 })],
    ['audioclip', audioFile],
    ['generativelanguage', llm],
    ['api.telegram.org', () => ({ ok: true })],
    ['graph.facebook.com', () => ({ message_id: 'x' })],
  ]);
  const r = await handleInbound(fb({ attachments: [{ type: 'audio', payload: { url: 'https://cdn.fbsbx.com/v/audioclip-2.mp4' } }] }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'voice_human');
  assert.equal(llm.seen.length, 0);
  assert.equal(f.calls.some((c) => c.url.includes('/me/messages')), false);
  const tg = f.calls.find((c) => c.url.includes('api.telegram.org'));
  assert.match(JSON.stringify(tg.body), /بصمة صوتية/);
  assert.equal((await store.getConversation('S1|facebook|U1')).state, 'human');
});

test('المحل متوقف أو بيد إنسان: لا تُستهلك البصمة', async () => {
  const store = await setup({ paused: true });
  const f = fakeFetch([[':generateContent', () => heard('x')], ['audioclip', audioFile]]);
  const r = await handleInbound(fb({ attachments: [{ type: 'audio', payload: { url: 'https://cdn.fbsbx.com/v/audioclip-3.mp4' } }] }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'paused');
  assert.equal(f.calls.length, 0);
});

test('واتساب: فيديو أو ملف لا يُهمَل بصمت، يُحوَّل لإنسان', async () => {
  for (const [m, label] of [[{ type: 'video', video: { id: 'V1' } }, /مقطع فيديو/], [{ type: 'document', document: { id: 'D1' } }, /ملف/]]) {
    const store = await setup();
    const f = fakeFetch([['api.telegram.org', () => ({ ok: true })]]);
    const r = await handleInbound(wa(m), { store, env, fetchFn: f, debounceMs: 0 });
    assert.equal(r.status, 'media_human');
    assert.match(JSON.stringify(f.calls[0].body), label);
  }
});

test('رابط منشور من الصفحة غير مربوط: يُقرأ نصه ويُعرض على النموذج مع المادة المذكورة فيه', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: 'هاي «خلاط كهربائي 600 واط» بـ 35,000. هيه؟' }]);
  const f = fakeFetch([
    ['P1_987654321012', () => ({ message: 'وصل الخلاط الكهربائي 600 واط 🔥 قوي ويطحن كلشي. السعر 35 الف والتوصيل لكل المحافظات' })],
    ['/987654321012', () => new Response('{"error":{}}', { status: 400 })],
    ['generativelanguage', llm],
    ['graph.facebook.com', () => ({ message_id: 'x' })],
  ]);
  const r = await handleInbound(fb({ text: 'https://www.facebook.com/alnasser/posts/987654321012' }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');
  const last = lastUser(llm);
  assert.match(last, /نص المنشور/);
  assert.match(last, /مواد المحل المذكورة فيه/);
  assert.match(last, /خلاط كهربائي 600 واط/);
  assert.doesNotMatch(last, /بحث تلقائي/, 'لا بحث بكلمات الرابط نفسه');
  // المرة الثانية من المحفوظ بلا طلبات لفيسبوك
  const llm2 = llmScript([{ role: 'assistant', content: 'تمام' }]);
  const f2 = fakeFetch([['generativelanguage', llm2], ['/me/messages', () => ({ message_id: 'y' })]]);
  await handleInbound(fb({ text: 'https://www.facebook.com/alnasser/posts/987654321012' }), { store, env, fetchFn: f2, debounceMs: 0 });
  assert.equal(f2.calls.filter((c) => c.url.includes('987654321012')).length, 0);
  assert.match(lastUser(llm2), /خلاط كهربائي 600 واط/);
});

test('رابط منشور حديث (pfbid) وإنستغرام غير مربوط: يُعرف من قائمة منشورات الصفحة', async () => {
  const PF = 'pfbid02AbCdEfGhIjKlMnOpQrStUv';
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: 'تمام' }, { role: 'assistant', content: 'تمام' }]);
  const f = fakeFetch([
    ['P1/posts', () => ({ data: [{ permalink_url: `https://www.facebook.com/alnasser/posts/${PF}`, message: 'كوب سيراميك أنيق بـ 3 آلاف' }] })],
    ['IG1/media', () => ({ data: [{ permalink: 'https://www.instagram.com/p/Cz9Kx1/', caption: 'سماعة بلوتوث X9 صوت نقي' }] })],
    ['generativelanguage', llm],
    ['graph.facebook.com', () => ({ message_id: 'x' })],
  ]);
  await handleInbound(fb({ text: `شوف هذا https://www.facebook.com/alnasser/posts/${PF}/?mibextid=abc` }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.match(lastUser(llm), /كوب سيراميك/);
  const ig = parseWebhook({ object: 'instagram', entry: [{ id: 'IG1', messaging: [{ sender: { id: 'U2' }, recipient: { id: 'IG1' }, message: { mid: 'i1', text: 'https://www.instagram.com/p/Cz9Kx1/?igsh=xx' } }] }] })[0];
  await handleInbound(ig, { store, env, fetchFn: f, debounceMs: 0 });
  assert.match(String(llm.seen[1].messages.at(-1).content), /سماعة بلوتوث X9/);
});

test('منشور لا نجد نصه: يبقى السلوك القديم (اسأله عن اسم المادة)', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: 'شنو اسم المادة؟' }]);
  const f = fakeFetch([['generativelanguage', llm], ['/me/messages', () => ({ message_id: 'x' })], ['graph.facebook.com', () => new Response('{"error":{}}', { status: 400 })]]);
  await handleInbound(fb({ text: 'https://www.facebook.com/other/videos/55555555/' }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.match(lastUser(llm), /غير مسجّل لدى المحل: اسأله عن اسم المادة/);
});

test('أدوات صغيرة: نوع الصوت، pfbid، ومواد نص المنشور', async () => {
  assert.equal(audioMime('audio/ogg; codecs=opus'), 'audio/ogg');
  assert.equal(audioMime('', 'https://x/audioclip.mp4'), 'audio/m4a');
  assert.equal(audioMime('audio/mpeg'), 'audio/mp3');
  assert.equal(pfbid('https://www.facebook.com/a/posts/pfbid0abcDEF1234567/?x=1'), 'pfbid0abcDEF1234567');
  assert.equal(pfbid('https://www.facebook.com/a/posts/123'), null);
  const store = await setup();
  const rows = await productsInCaption(store, 'S1', 'عرض اليوم!! كوب سيراميك، أنيق ويتحمل الحرارة');
  assert.deepEqual(rows.map((p) => p.pid), [7]);
  assert.deepEqual(await productsInCaption(store, 'S1', 'صباح الخير يا جماعة'), []);
});

test('التعليمات: قاعدة البصمة، ومعلومات المحل فقط بلا تخمين', () => {
  const empty = systemPrompt({ shopName: 'س' });
  assert.match(empty, /بصمة صوتية/);
  assert.match(empty, /لم يكتب صاحب المحل شيئاً بعد/);
  const full = systemPrompt({ shopName: 'س', delivery: 'بغداد 5,000', payment: 'كاش عند الاستلام' });
  assert.match(full, /طريقة الدفع: كاش عند الاستلام/);
  assert.match(full, /لا تخمّن/);
});
