// 🔁 النموذج البديل والإعادة من الطابور يريان المحادثة نفسها: رسائل الزبون، ردود الوكيل، وآخر سؤال معلّق («تريدها؟»).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleInbound, retryQueued } from '../src/pipeline.js';
import { fakeFetch, freshStore } from './helpers.js';

const AI = { models: [{ provider: 'gemini', model: 'g' }, { provider: 'groq', model: 'q' }], keys: [{ provider: 'gemini', key: 'K1' }, { provider: 'groq', key: 'K2' }] };
const env = { GRAPH_VERSION: 'v21.0', META_APP_ID: '99' };
const CONV = 'S1|facebook|U1';
const ev = (text) => ({ platform: 'facebook', channelId: 'P1', userId: 'U1', mid: 'm' + Math.random(), text, urls: [], images: [] });
const meta = [['graph.facebook.com', () => ({ message_id: 'x' })], ['api.telegram.org', () => ({ ok: true })]];
const isJudge = (b) => String(b?.messages?.[0]?.content ?? '').startsWith('أنت محرك بحث في مواد محل');
const say = (content) => ({ choices: [{ message: { role: 'assistant', content } }] });
const FIRST_REPLY = 'اكو عيوني، «سماعة بلوتوث X9» بـ 15,000 دينار وموجودة. تريدها؟';

async function setup() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر' }, secrets: { ai: AI } });
  await store.syncCatalog('S1', { products: [{ id: 1, name: 'سماعة بلوتوث X9', retail: 15000, qty: 5 }], full: true });
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'PAGE_TOKEN' });
  // الدور الأول يرد عليه النموذج الأول بسؤال معلّق
  const f = fakeFetch([[/generativelanguage|api\.groq/, ({ body }) => (isJudge(body) ? say('?') : say(FIRST_REPLY))], ...meta]);
  const r = await handleInbound(ev('عدكم سماعات؟'), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');
  return store;
}

/** طلبات الرد نفسه (بأدوات) لكل نموذج، بالترتيب. */
const replyCalls = (f) => f.calls.filter((c) => /generativelanguage|api\.groq/.test(c.url) && c.body?.tools?.length && !isJudge(c.body));
const turns = (body) => body.messages.filter((m) => m.role !== 'system').map((m) => [m.role, String(typeof m.content === 'string' ? m.content : m.content?.[0]?.text).split('\n')[0]]);
const EXPECTED = [['user', 'عدكم سماعات؟'], ['assistant', FIRST_REPLY], ['user', 'شنو لونها؟']];

test('النموذج الأول مشغول: البديل يستلم الرسائل نفسها حرفياً مع السؤال المعلّق', async () => {
  const store = await setup();
  const f = fakeFetch([
    [/generativelanguage/, () => new Response('{"error":"rate"}', { status: 429 })],
    [/api\.groq/, ({ body }) => (isJudge(body) ? say('?') : say('لونها أسود عيوني 🌹'))],
    ...meta,
  ]);
  const r = await handleInbound(ev('شنو لونها؟'), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');
  const calls = replyCalls(f);
  const g = calls.find((c) => c.url.includes('generativelanguage'));
  const q = calls.find((c) => c.url.includes('api.groq'));
  assert.ok(g && q, 'جرّب الأول ثم البديل');
  assert.deepEqual(q.body.messages, g.body.messages, 'السياق نفسه حرفياً، بما فيه التعليمات وملاحظات البحث');
  assert.deepEqual(turns(q.body), EXPECTED);
});

test('الإعادة من الطابور: النموذج يستلم المحادثة كلها من قاعدة البيانات لا الرسالة الأخيرة وحدها', async () => {
  const store = await setup();
  let item;
  const busy = fakeFetch([[/generativelanguage|api\.groq/, () => new Response('{"error":"rate"}', { status: 429 })], ...meta]);
  const r1 = await handleInbound(ev('شنو لونها؟'), { store, env, fetchFn: busy, debounceMs: 0, startedAt: Date.now(), enqueue: async (_s, x) => ((item = x), true) });
  assert.equal(r1.status, 'queued');
  const f = fakeFetch([[/generativelanguage|api\.groq/, ({ body }) => (isJudge(body) ? say('?') : say('لونها أسود عيوني 🌹'))], ...meta]);
  const r2 = await retryQueued(item, { store, env, fetchFn: f });
  assert.equal(r2.status, 'replied');
  const [first] = replyCalls(f);
  assert.deepEqual(turns(first.body), EXPECTED);
  assert.deepEqual((await store.recentMessages(CONV, 10)).map((m) => m.content), ['عدكم سماعات؟', FIRST_REPLY, 'شنو لونها؟', 'لونها أسود عيوني 🌹']);
});
