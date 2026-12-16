// 📏 قياس التوكنز: يُسجَّل لكل المحلات (حتى بمفاتيحها)، أرقاماً فقط، ويظهر في /admin/v1/tokens.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { UsageMeter, normalizeUsage } from '../src/usage_meter.js';
import { tokenReport, estimateUsd } from '../src/usage_report.js';
import { handleInbound } from '../src/pipeline.js';
import { makeHandler } from '../src/index.js';
import { ENC_KEY, fakeFetch, freshStore } from './helpers.js';

const ADMIN = 'y'.repeat(32);
const env = { GRAPH_VERSION: 'v21.0', ADMIN_TOKEN: ADMIN, ENC_KEY };
const AI = { models: [{ provider: 'groq', model: 'q' }], keys: [{ provider: 'groq', key: 'K' }] };
const DAY = new Date().toISOString().slice(0, 10);

test('normalizeUsage: يفهم أسماء الكاش عند كل مزوّد، و«لا ذكر للكاش» ليس صفراً', () => {
  assert.deepEqual(normalizeUsage({ prompt_tokens: 100, completion_tokens: 9, prompt_tokens_details: { cached_tokens: 60 } }), { prompt: 100, cached: 60, completion: 9, cacheKnown: true });
  assert.deepEqual(normalizeUsage({ prompt_tokens: 100, completion_tokens: 9, prompt_cache_hit_tokens: 80 }), { prompt: 100, cached: 80, completion: 9, cacheKnown: true });
  assert.deepEqual(normalizeUsage({ prompt_tokens: 100, completion_tokens: 9 }), { prompt: 100, cached: 0, completion: 9, cacheKnown: false });
  // قيم غريبة لا تكسر شيئاً، والكاش لا يزيد عن الإدخال
  assert.deepEqual(normalizeUsage({ prompt_tokens: 'x', completion_tokens: -5, cached_tokens: 50 }), { prompt: 0, cached: 0, completion: 0, cacheKnown: true });
  assert.deepEqual(normalizeUsage(undefined), { prompt: 0, cached: 0, completion: 0, cacheKnown: false });
});

test('UsageMeter: يجمع في الذاكرة ويكتب مرة واحدة، والرد الفاشل لا يُحسب رداً', async () => {
  const writes = [];
  const store = { addLlmUsage: async (...a) => writes.push(a) };
  const m = new UsageMeter({ store, shopId: 'S1', item: 'chat' });
  m.startReply();
  m.add('groq/q', { prompt_tokens: 1000, completion_tokens: 50, prompt_tokens_details: { cached_tokens: 800 } });
  m.add('groq/q', { prompt_tokens: 1200, completion_tokens: 30 });
  m.endReply();
  m.startReply();
  m.add('groq/q', { prompt_tokens: 500, completion_tokens: 10 }); // رد فشل: لا endReply
  await m.flush(Date.UTC(2027, 0, 5));
  assert.equal(writes.length, 1);
  const [shop, day, item, rows, reply] = writes[0];
  assert.deepEqual([shop, day, item], ['S1', '2027-01-05', 'chat']);
  assert.deepEqual(rows, [['groq/q', { calls: 3, prompt: 2700, cached: 800, completion: 90, cacheKnown: 1 }]]);
  assert.deepEqual(reply, { replies: 1, calls: 2, prompt: 2200, cached: 800, completion: 80, maxCalls: 2, maxPrompt: 2200 });
  // لا شيء جديد: لا كتابة
  await m.flush();
  assert.equal(writes.length, 1);
  // خطأ القاعدة لا يرمي: القياس لا يوقف الرد
  const bad = new UsageMeter({ store: { addLlmUsage: async () => { throw new Error('d1'); } }, shopId: 'S1', item: 'chat' });
  bad.add('m', { prompt_tokens: 1 });
  await bad.flush();
});

test('tokenReport: نسب الكاش والاستدعاءات لكل رد، والكلفة التقديرية بسعر الكاش', () => {
  const r = tokenReport({
    models: [
      { shop_id: 'A', item: 'chat', model: 'deepinfra/x', calls: 4, prompt: 20000, cached: 15000, completion: 400, cache_known: 4 },
      { shop_id: 'A', item: 'other', model: 'deepinfra/x', calls: 1, prompt: 1000, cached: 0, completion: 100, cache_known: 1 },
      { shop_id: 'B', item: 'chat', model: 'groq/q', calls: 2, prompt: 8000, cached: 0, completion: 200, cache_known: 0 },
    ],
    replies: [
      { shop_id: 'A', replies: 2, calls: 4, prompt: 20000, cached: 15000, completion: 400, max_calls: 3, max_prompt: 14000 },
      { shop_id: 'B', replies: 1, calls: 2, prompt: 8000, cached: 0, completion: 200, max_calls: 2, max_prompt: 8000 },
    ],
  }, new Map([['A', 'محل أ']]));
  assert.equal(r.total.calls, 7);
  assert.equal(r.total.prompt, 29000);
  assert.equal(r.reply.replies, 3);
  assert.equal(r.reply.callsPerReply, 2);
  assert.equal(r.reply.promptPerReply, 9333);
  assert.equal(r.reply.maxCalls, 3);
  const a = r.shops.find((s) => s.id === 'A');
  assert.equal(a.name, 'محل أ');
  assert.equal(a.cacheRate, 71.4);
  assert.equal(a.reply.cacheRate, 75);
  // B لم يذكر مزوّده الكاش: «لا نعرف» لا 0%
  const b = r.shops.find((s) => s.id === 'B');
  assert.equal(b.cacheRate, null);
  assert.equal(b.cacheReported, 0);
  assert.equal(r.items[0].label, 'ردود الزبائن');
  // الكلفة التقديرية تحسب الكاش بسعره الأرخص
  assert.ok(estimateUsd({ prompt: 10000, cached: 9000, completion: 0 }) < estimateUsd({ prompt: 10000, cached: 0, completion: 0 }) / 5);
  // فارغ: لا يكسر
  assert.equal(tokenReport({}).reply.callsPerReply, 0);
});

test('رسالة حقيقية من محل بمفاتيحه: التوكنز تُسجَّل (بلا نص)، وتظهر في /admin/v1/tokens للأدمن فقط', async () => {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر', debounceMs: 0 }, secrets: { ai: AI, tgChat: '1' } });
  await store.syncCatalog('S1', { products: [{ id: 1, name: 'سماعة بلوتوث X9', retail: 15000, qty: 5 }], full: true });
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'PT' });
  const f = fakeFetch([
    ['api.groq.com', () => ({
      choices: [{ message: { role: 'assistant', content: 'اكو عيوني، السماعة بـ 15000 دينار' } }],
      usage: { prompt_tokens: 4000, completion_tokens: 40, prompt_tokens_details: { cached_tokens: 3000 } },
    })],
    ['graph.facebook.com', () => ({ message_id: 'x' })],
    ['api.telegram.org', () => ({ ok: true })],
  ]);
  const r = await handleInbound({ platform: 'facebook', channelId: 'P1', userId: 'U1', mid: 'm1', text: 'عدكم سماعات بلوتوث؟', urls: [], images: [] }, { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');

  const rows = (await store.db.prepare('SELECT * FROM llm_usage').all()).results;
  assert.ok(rows.length >= 1);
  assert.ok(rows.every((x) => x.shop_id === 'S1' && x.model === 'groq/q' && x.day === DAY));
  const calls = rows.reduce((a, x) => a + x.calls, 0);
  assert.equal(rows.reduce((a, x) => a + x.prompt, 0), 4000 * calls);
  assert.equal(rows.reduce((a, x) => a + x.cached, 0), 3000 * calls);
  const rep = (await store.db.prepare('SELECT * FROM reply_usage').all()).results;
  assert.equal(rep.length, 1);
  assert.equal(rep[0].replies, 1);
  assert.ok(rep[0].calls >= 1);
  // أرقام فقط: لا نص من المحادثة في الجدولين
  assert.doesNotMatch(JSON.stringify([rows, rep]), /سماع|عيوني/);
  // محل بمفاتيحه: لا يُسجَّل مصروف مالي
  assert.equal((await store.db.prepare('SELECT COUNT(*) n FROM spend').first()).n, 0);

  const app = makeHandler();
  const get = (auth) => app.fetch(new Request(`https://w.example/admin/v1/tokens?month=${DAY.slice(0, 7)}`, { headers: auth ? { authorization: `Bearer ${auth}` } : {} }), { ...env, DB: store.db }, { waitUntil() {} });
  assert.equal((await get(null)).status, 401);
  assert.equal((await get('z'.repeat(32))).status, 401);
  const out = await (await get(ADMIN)).json();
  assert.equal(out.reply.replies, 1);
  assert.equal(out.shops[0].id, 'S1');
  assert.equal(out.shops[0].name, 'محل الناصر');
  assert.equal(out.total.cacheRate, 75);
  // معرّف محل طويل جداً يُرفض
  const bad = await app.fetch(new Request(`https://w.example/admin/v1/tokens?shop=${'x'.repeat(90)}`, { headers: { authorization: `Bearer ${ADMIN}` } }), { ...env, DB: store.db }, { waitUntil() {} });
  assert.equal(bad.status, 400);
});
