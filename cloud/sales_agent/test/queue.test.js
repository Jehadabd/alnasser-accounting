// ⏳ طابور الانتظار: كل النماذج مشغولة أو بطيئة → تُحفظ الرسالة وتُعاد بعد 20 ثانية، دقيقة، دقيقتين، 5 دقائق، ثم لموظف.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleInbound, retryQueued, FALLBACK_TEXT, LIVE_BUDGET_MS, RETRY_AT } from '../src/pipeline.js';
import { makeLlm } from '../src/agent/llm.js';
import { InboxHub, validQueueItem } from '../src/hub.js';
import { ENC_KEY, fakeFetch, freshStore, toolCall } from './helpers.js';

const AI = { models: [{ provider: 'gemini', model: 'g' }, { provider: 'groq', model: 'q' }], keys: [{ provider: 'gemini', key: 'K1' }, { provider: 'groq', key: 'K2' }] };
const env = { GRAPH_VERSION: 'v21.0', META_APP_ID: '99' };
const ev = (over = {}) => ({ platform: 'facebook', channelId: 'P1', userId: 'U1', mid: 'm' + Math.random(), text: 'عندكم سماعة؟', urls: [], images: [], ...over });
const CONV = 'S1|facebook|U1';

async function setup() {
  const { db, store } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر' }, secrets: { ai: AI, telegramBotToken: 'TB', telegramChatId: '55' } });
  await store.syncCatalog('S1', { products: [{ id: 1, name: 'سماعة بلوتوث X9', retail: 15000, qty: 5 }], full: true });
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'PAGE_TOKEN' });
  return { db, store };
}

const busy = () => new Response('{"error":"rate"}', { status: 429 });
const ok = (content = 'اكو عيوني، السماعة X9 موجودة 🌹') => ({ choices: [{ message: { role: 'assistant', content } }] });
/** النماذج كلها: مشغولة (429) أو ترد. */
const models = (h) => [[/generativelanguage|api\.groq/, h]];
const meta = [['graph.facebook.com', () => ({ message_id: 'x' })], ['api.telegram.org', () => ({ ok: true })]];
const sentTexts = (f) => f.calls.filter((c) => c.url.includes('/me/messages') && c.body?.message?.text).map((c) => c.body.message.text);
const quotaSpy = (store) => {
  let n = 0;
  const orig = store.takeLlmQuota.bind(store);
  store.takeLlmQuota = (...a) => (n++, orig(...a));
  return () => n;
};

test('النموذج: الفشل العابر يُعاد والإعداد الخاطئ لا', async () => {
  const run = async (statuses) => {
    let i = 0;
    const llm = makeLlm(AI, async () => new Response('{}', { status: statuses[i++] }));
    return llm.chat({ messages: [{ role: 'user', content: 'x' }] }).catch((e) => e);
  };
  assert.equal((await run([429, 503])).retryable, true, 'حد الطلبات وعطل المزوّد');
  assert.equal((await run([401, 403])).retryable, false, 'مفاتيح مرفوضة: لا فائدة من الإعادة');
  assert.equal((await run([400, 400])).retryable, false, 'طلب خاطئ');
  assert.equal((await run([401, 429])).retryable, true, 'أحدها مشغول فقط: قد ينجح بعد قليل');
  let called = 0;
  const late = makeLlm(AI, async () => (called++, new Response('{}')), { until: Date.now() - 1 });
  const e = await late.chat({ messages: [] }).catch((x) => x);
  assert.equal(e.retryable, true);
  assert.match(e.message, /انتهى وقت الرسالة/);
  assert.equal(called, 0, 'لا محاولة بعد نفاد الوقت');
});

test('النموذج: المحاولة المعلقة تُقطع عند نهاية وقت الرسالة', async () => {
  const hang = (_u, init) => new Promise((_, rej) => init.signal.addEventListener('abort', () => rej(new Error('aborted'))));
  const t0 = Date.now();
  const e = await makeLlm(AI, hang, { until: Date.now() + 60 }).chat({ messages: [] }).catch((x) => x);
  assert.ok(Date.now() - t0 < 1000, 'لا ينتظر 25 ثانية');
  assert.equal(e.retryable, true);
});

test('كل النماذج مشغولة: تُحفظ الرسالة في الطابور بلا «سيرد عليك موظف»', async () => {
  const { store } = await setup();
  const quota = quotaSpy(store);
  const f = fakeFetch([...models(busy), ...meta]);
  const queued = [];
  const deps = { store, env, fetchFn: f, debounceMs: 0, startedAt: Date.now(), enqueue: async (shop, item) => (queued.push([shop, item]), true) };
  const r = await handleInbound(ev(), deps);
  assert.equal(r.status, 'queued');
  assert.equal(queued.length, 1);
  const [shop, item] = queued[0];
  assert.equal(shop, 'S1');
  assert.ok(validQueueItem(item), 'شكل صالح للغرفة');
  assert.equal(item.attempt, 0);
  assert.equal(item.due - item.firstAt, RETRY_AT[0]);
  assert.equal(item.text, 'عندكم سماعة؟');
  assert.deepEqual(sentTexts(f), [], 'لا رد احتياطي للزبون');
  assert.equal(f.calls.some((c) => c.url.includes('api.telegram.org')), false, 'لا تنبيه للمحل بعد');
  assert.equal((await store.getConversation(CONV)).state, 'bot', 'لا تحويل لموظف');
  assert.equal(quota(), 1);
  assert.ok(f.calls.some((c) => c.body?.sender_action === 'typing_on'), '«يكتب...» ظاهر');
});

test('نفاد وقت الـ30 ثانية أثناء المحاولات يذهب للطابور أيضاً', async () => {
  const { store } = await setup();
  const hang = ({ init }) => new Promise((_, rej) => init.signal.addEventListener('abort', () => rej(new Error('aborted'))));
  const f = fakeFetch([...models(hang), ...meta]);
  const queued = [];
  const deps = { store, env, fetchFn: f, debounceMs: 0, startedAt: Date.now() - LIVE_BUDGET_MS + 80, enqueue: async (_s, item) => (queued.push(item), true) };
  const t0 = Date.now();
  const r = await handleInbound(ev(), deps);
  assert.equal(r.status, 'queued');
  assert.ok(Date.now() - t0 < 2000);
  assert.equal(queued.length, 1);
  assert.deepEqual(sentTexts(f), []);
});

test('تعذّر حفظ الرسالة في الطابور: لموظف كما كان، لا تضيع', async () => {
  const { store } = await setup();
  const f = fakeFetch([...models(busy), ...meta]);
  const deps = { store, env, fetchFn: f, debounceMs: 0, startedAt: Date.now(), enqueue: async () => { throw new Error('do down'); } };
  const r = await handleInbound(ev(), deps);
  assert.equal(r.status, 'fallback');
  assert.deepEqual(sentTexts(f), [FALLBACK_TEXT]);
  assert.equal((await store.getConversation(CONV)).state, 'human');
});

test('بلا طابور (تجربة المحادثة، أو بلا HUB): السلوك القديم', async () => {
  const { store } = await setup();
  const f = fakeFetch([...models(busy), ...meta]);
  const r = await handleInbound(ev(), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'fallback');
  assert.deepEqual(sentTexts(f), [FALLBACK_TEXT]);
});

test('مفتاح مرفوض (إعداد): لا انتظار، لموظف فوراً', async () => {
  const { store } = await setup();
  const f = fakeFetch([...models(() => new Response('{}', { status: 401 })), ...meta]);
  const queued = [];
  const r = await handleInbound(ev(), { store, env, fetchFn: f, debounceMs: 0, startedAt: Date.now(), enqueue: async (_s, i) => (queued.push(i), true) });
  assert.equal(r.status, 'fallback');
  assert.equal(queued.length, 0);
});

test('بعد تحويل الزبون لموظف ثم فشل: لا إعادة (لا يتكرر ما فعله)', async () => {
  const { store } = await setup();
  let done = false;
  // أول جولة محادثة (بالأدوات) تحوّل الزبون، وكل ما بعدها مشغول
  const h = ({ body }) => (body?.tools?.length && !done ? ((done = true), { choices: [{ message: toolCall('handoff_to_human', { reason: 'يريد موظف' }) }] }) : busy());
  const f = fakeFetch([...models(h), ...meta]);
  const queued = [];
  const r = await handleInbound(ev({ text: 'اريد احجي ويه موظف' }), { store, env, fetchFn: f, debounceMs: 0, startedAt: Date.now(), enqueue: async (_s, x) => (queued.push(x), true) });
  assert.equal(done, true, 'وصل التحويل فعلاً');
  assert.equal(queued.length, 0);
  assert.equal(r.status, 'fallback');
});

async function queuedItem(store) {
  let item;
  const f = fakeFetch([...models(busy), ...meta]);
  await handleInbound(ev(), { store, env, fetchFn: f, debounceMs: 0, startedAt: Date.now(), enqueue: async (_s, x) => ((item = x), true) });
  return item;
}

test('الإعادة تنجح: يصل الرد، و«يكتب...» قبله، ولا تُحسب من الحد اليومي مرة ثانية', async () => {
  const { store } = await setup();
  const item = await queuedItem(store);
  const quota = quotaSpy(store);
  const f = fakeFetch([...models(() => ok()), ...meta]);
  const r = await retryQueued(item, { store, env, fetchFn: f });
  assert.equal(r.status, 'replied');
  assert.equal(r.next, undefined);
  assert.deepEqual(sentTexts(f), ['اكو عيوني، السماعة X9 موجودة 🌹']);
  const order = f.calls.map((c) => (c.body?.sender_action === 'typing_on' ? 'typing' : c.body?.message?.text ? 'text' : null)).filter(Boolean);
  assert.deepEqual(order, ['typing', 'text']);
  assert.equal(quota(), 0);
  assert.deepEqual((await store.recentMessages(CONV, 10)).map((m) => m.role), ['user', 'assistant']);
});

test('الإعادة تفشل: المحاولة التالية بموعدها، والأخيرة لموظف', async () => {
  const { store } = await setup();
  let item = await queuedItem(store);
  for (let a = 1; a < RETRY_AT.length; a++) {
    const f = fakeFetch([...models(busy), ...meta]);
    const r = await retryQueued(item, { store, env, fetchFn: f });
    assert.equal(r.status, 'queued');
    assert.equal(r.next.attempt, a);
    assert.equal(r.next.due - r.next.firstAt, RETRY_AT[a]);
    assert.deepEqual(sentTexts(f), []);
    item = r.next;
  }
  const f = fakeFetch([...models(busy), ...meta]);
  const r = await retryQueued(item, { store, env, fetchFn: f });
  assert.equal(r.status, 'fallback');
  assert.equal(r.next, undefined);
  assert.deepEqual(sentTexts(f), [FALLBACK_TEXT]);
  assert.ok(f.calls.some((c) => c.url.includes('api.telegram.org')), 'تنبيه المحل');
  assert.equal((await store.getConversation(CONV)).state, 'human');
});

test('الزبون كتب بعدها أو رد صاحب المحل: لا إعادة للرسالة القديمة', async () => {
  const { store } = await setup();
  const item = await queuedItem(store);
  await store.recordInbound({ shopId: 'S1', platform: 'facebook', channelId: 'P1', userId: 'U1', text: 'رسالة جديدة' });
  const f = fakeFetch([...models(() => ok()), ...meta]);
  assert.equal((await retryQueued(item, { store, env, fetchFn: f })).status, 'superseded');
  assert.equal(f.calls.length, 0);

  const s2 = await setup();
  const item2 = await queuedItem(s2.store);
  await s2.store.setState(CONV, 'human', new Date(Date.now() + 3600e3).toISOString());
  assert.equal((await retryQueued(item2, { store: s2.store, env, fetchFn: f })).status, 'human_mode');
});

test('الزبون كتب أثناء الإعادة نفسها: لا يُرسل الرد القديم', async () => {
  const { store } = await setup();
  const item = await queuedItem(store);
  const f = fakeFetch([
    ...models(async () => {
      await store.recordInbound({ shopId: 'S1', platform: 'facebook', channelId: 'P1', userId: 'U1', text: 'وين صرتو' });
      return ok();
    }),
    ...meta,
  ]);
  assert.equal((await retryQueued(item, { store, env, fetchFn: f })).status, 'superseded');
  assert.deepEqual(sentTexts(f), []);
});

/** Durable Object مزيف: تخزين ومنبّه. */
function fakeState() {
  const data = new Map();
  let alarm = null;
  return {
    data,
    get alarm() {
      return alarm;
    },
    getWebSockets: () => [],
    storage: {
      get: async (k) => data.get(k),
      put: async (k, v) => void data.set(k, structuredClone(v)),
      delete: async (k) => data.delete(k),
      list: async ({ prefix = '', limit = Infinity } = {}) => new Map([...data].filter(([k]) => k.startsWith(prefix)).slice(0, limit)),
      getAlarm: async () => alarm,
      setAlarm: async (t) => void (alarm = t),
      deleteAlarm: async () => void (alarm = null),
    },
  };
}

test('الغرفة: تحفظ الرسالة وتضبط المنبّه، وترفض الشكل الخاطئ', async () => {
  const { db, store } = await setup();
  const item = await queuedItem(store);
  const state = fakeState();
  const hub = new InboxHub(state, { DB: db, ENC_KEY, GRAPH_VERSION: 'v21.0' });
  const post = (body) => hub.fetch(new Request('https://hub/queue', { method: 'POST', body: JSON.stringify(body) }));
  assert.equal((await post(item)).status, 200);
  assert.equal(state.alarm, item.due);
  assert.equal((await post({ ...item, convId: '' })).status, 400);
  assert.equal((await post({ ...item, attempt: -1 })).status, 400);
  assert.equal((await post({ ...item, text: 'x'.repeat(5000) })).status, 400);
  await post({ ...item, due: item.due + 5000 });
  assert.equal(state.data.size, 1, 'رسالة واحدة لكل محادثة، الأحدث تغلب');
});

test('الغرفة: المنبّه يعيد الرد ويفرغ الطابور، أو يحفظ المحاولة التالية', async () => {
  const { db, store } = await setup();
  const item = await queuedItem(store);
  const state = fakeState();
  const hub = new InboxHub(state, { DB: db, ENC_KEY, GRAPH_VERSION: 'v21.0' });
  await state.storage.put(`q:${item.convId}`, { ...item, due: Date.now() - 1 });

  hub.fetchFn = fakeFetch([...models(busy), ...meta]);
  await hub.alarm();
  const next = state.data.get(`q:${item.convId}`);
  assert.equal(next.attempt, 1);
  assert.equal(state.alarm, next.due);

  await state.storage.put(`q:${item.convId}`, { ...next, due: Date.now() - 1 });
  const f = fakeFetch([...models(() => ok()), ...meta]);
  hub.fetchFn = f;
  await hub.alarm();
  assert.deepEqual(sentTexts(f), ['اكو عيوني، السماعة X9 موجودة 🌹']);
  assert.equal(state.data.size, 0);
  assert.equal(state.alarm, null, 'الطابور فارغ: لا منبّه');
});

test('الغرفة: ما لم يحن موعده يبقى', async () => {
  const { db, store } = await setup();
  const item = await queuedItem(store);
  const state = fakeState();
  const hub = new InboxHub(state, { DB: db, ENC_KEY, GRAPH_VERSION: 'v21.0' });
  hub.fetchFn = fakeFetch([...models(() => ok()), ...meta]);
  const due = Date.now() + 60e3;
  await state.storage.put(`q:${item.convId}`, { ...item, due });
  await hub.alarm();
  assert.equal(state.data.size, 1);
  assert.equal(hub.fetchFn.calls.length, 0);
  assert.equal(state.alarm, due);
});
