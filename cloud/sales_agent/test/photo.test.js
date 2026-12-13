import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleInbound } from '../src/pipeline.js';
import { parseShot, shotReply } from '../src/agent/screenshot.js';
import { fakeFetch, freshStore, llmScript } from './helpers.js';

const AI = { models: [{ provider: 'gemini', model: 'g' }], keys: [{ provider: 'gemini', key: 'K1' }] };
const PRODUCTS = [
  { id: 1052, name: 'سماعة بلوتوث X9', retail: 15000, qty: 25 },
  { id: 1053, name: 'سماعة سلكية Z', retail: 5000, qty: 5 },
  { id: 7, name: 'شاحن سامسونج 25 واط', retail: 12000, qty: 2 },
];
const REEL = 'https://www.instagram.com/reel/Cx1Ab/';

async function setup() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر' }, secrets: { ai: AI, telegramBotToken: 'TB', telegramChatId: '55' } });
  await store.syncCatalog('S1', { products: PRODUCTS, links: [{ key: 'instagram:Cx1Ab', pid: 1052, url: REEL }], full: true });
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'T' });
  return store;
}
const ev = (over = {}) => ({ platform: 'facebook', channelId: 'P1', userId: 'U1', mid: 'm' + Math.random(), text: '', urls: [], images: [{ url: 'https://cdn.fb/img.jpg' }], ...over });
const env = { GRAPH_VERSION: 'v21.0' };
const img = () => new Response(new Uint8Array([0xff, 0xd8, 0xff, 1]), { headers: { 'content-type': 'image/jpeg' } });

function routes(llm) {
  return fakeFetch([['cdn.fb', img], ['generativelanguage', llm], ['api.telegram.org', () => ({ ok: true })], ['graph.facebook.com', () => ({ message_id: 'x' })]]);
}

test('صورة عادية: لا رد، تحويل لإنسان، تنبيه المحل', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: '{"screenshot": false, "query": ""}' }]);
  const f = routes(llm);
  const r = await handleInbound(ev(), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'photo_human');
  assert.equal(f.calls.some((c) => c.url.includes('/me/messages')), false, 'لا شيء يُرسل للزبون');
  assert.equal((await store.getConversation('S1|facebook|U1')).state, 'human');
  assert.ok(f.calls.some((c) => c.url.includes('api.telegram.org')));
  assert.equal(llm.seen[0].messages[0].content[1].type, 'image_url', 'الصورة تصل للنموذج مرة واحدة');
  // الرسالة التالية من الزبون تنتظر الإنسان أيضاً
  const r2 = await handleInbound(ev({ images: [], text: 'هاي شكد؟' }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r2.status, 'human_mode');
});

test('لقطة من منشور: رابط المنشور + «هل هذه هي المادة؟»، ثم موافقته تكمل المحادثة', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: '{"screenshot": true, "query": "سماعة بلوتوث"}' }]);
  const f = routes(llm);
  const r = await handleInbound(ev(), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'photo_match');
  const sent = f.calls.find((c) => c.url.includes('/me/messages')).body.message.text;
  assert.match(sent, /سماعة بلوتوث X9/);
  assert.match(sent, /15,000/);
  assert.ok(sent.includes(REEL), 'رابط الريلز من قاعدة المحل');
  assert.match(sent, /هل هذه هي المادة؟/);
  const msgs = await store.recentMessages('S1|facebook|U1', 10);
  assert.deepEqual(msgs.map((m) => m.role), ['user', 'assistant'], 'محفوظة فيعرف النموذج المادة عند موافقته');
  assert.equal((await store.getConversation('S1|facebook|U1')).state, 'bot');
});

test('لقطة لمادة غير موجودة: تحويل لإنسان مع ما بحث عنه', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: '{"screenshot": true, "query": "مكنسة كهربائية"}' }]);
  const f = routes(llm);
  const r = await handleInbound(ev(), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'photo_human');
  const tg = f.calls.find((c) => c.url.includes('api.telegram.org'));
  assert.match(JSON.stringify(tg.body), /مكنسة كهربائية/);
});

test('صورة مع رابط ريلز مشارك: يمشي المسار العادي لا مسار الصور', async () => {
  const store = await setup();
  const llm = llmScript([{ role: 'assistant', content: 'هاي «سماعة بلوتوث X9» بـ 15,000. هل هذه هي المادة؟' }]);
  const f = routes(llm);
  const r = await handleInbound(ev({ urls: [REEL] }), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');
  const last = llm.seen[0].messages.at(-1).content;
  assert.match(String(last), /يطابق مادة المحل/);
  assert.match(String(last), /هل هذه هي المادة/);
});

test('تحليل رد النموذج وصياغة الرسالة', () => {
  assert.deepEqual(parseShot('```json\n{"screenshot": true, "query": "شاحن"}\n```'), { screenshot: true, query: 'شاحن' });
  assert.equal(parseShot('لا أعرف'), null);
  const many = shotReply([{ name: 'أ', retail: 1000, url: 'https://x/1' }, { name: 'ب', retail: 0 }]);
  assert.match(many, /1\) «أ» بـ 1,000 دينار\nhttps:\/\/x\/1\n2\) «ب»\n/);
});
