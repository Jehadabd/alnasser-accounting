// 🧠 التعلّم: مرادفات من الطلبات، أسئلة تنتظر جواب صاحب المحل، أمثلة من ردوده، وأخطاء لشاشة المالك فقط.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleInbound } from '../src/pipeline.js';
import { parseWebhook } from '../src/channels/meta.js';
import { runTool } from '../src/agent/tools.js';
import { makeHandler } from '../src/index.js';
import { LEARN, addReplyExample, examplesFor, learnFromOrder, noteMiss, overlap, stripNumbers } from '../src/learning.js';
import { errorReport, logError } from '../src/agent_errors.js';
import { ENC_KEY, fakeFetch, freshStore, licenseKit, llmScript, toolCall } from './helpers.js';

const AI = { models: [{ provider: 'gemini', model: 'gemini-2.5-flash-lite' }], keys: [{ provider: 'gemini', key: 'K1' }] };
const env = { GRAPH_VERSION: 'v21.0' };

async function setup(shopId = 'S1', store = freshStore().store) {
  await store.ensureShop(shopId);
  await store.updateShop(shopId, { settings: { shopName: 'محل الناصر' }, secrets: { ai: AI, telegramBotToken: 'TB', telegramChatId: '55' } });
  await store.syncCatalog(shopId, {
    products: [
      { id: 1052, name: 'سماعة بلوتوث X9', retail: 15000, qty: 25 },
      { id: 7, name: 'كوب سيراميك', retail: 3000, qty: 40 },
      { id: 8, name: 'شاحن سيارة سريع', retail: 10000, qty: 5 },
    ],
    links: [],
    full: true,
  });
  await store.putChannel(shopId, { platform: 'facebook', externalId: `P${shopId}`, token: 'PT' });
  return store;
}

async function convOf(store, shopId = 'S1', platform = 'facebook', user = 'U1') {
  const { convId } = await store.recordInbound({ shopId, platform, channelId: 'P1', userId: user, userName: 'علي', text: 'هلا' });
  return store.getConversation(convId);
}

const ctxOf = (store, conv, extra = {}) => ({ store, shopId: conv.shop_id, settings: {}, conv, platform: conv.platform, notify: async () => {}, ...extra });

async function order(store, conv, items) {
  const ctx = ctxOf(store, conv);
  await runTool('save_customer_info', { name: 'علي', phone: '07701234567', address: 'الكرادة' }, ctx);
  return runTool('create_order', { items }, ctx);
}

test('مرادف من طلب: كلمة لم يجدها البحث ثم طلب بمادة واحدة ← البحث يجدها بعدها لكل الزبائن', async () => {
  const store = await setup();
  const conv = await convOf(store);
  const miss = await runTool('search_products', { query: 'ابو الراس الطائر' }, ctxOf(store, conv));
  assert.equal(miss.result.found, 0);
  const o = await order(store, conv, [{ id: 1052, qty: 1 }]);
  assert.ok(o.orderId);
  const rows = await store.searchProducts('S1', 'عندكم ابو الراس الطائر؟', 6);
  assert.equal(rows[0].pid, 1052, 'مادة المرادف أولاً');
  const other = await convOf(store, 'S1', 'facebook', 'U2');
  const hit = await runTool('search_products', { query: 'ابو الراس الطائر' }, ctxOf(store, other));
  assert.equal(hit.result[0].id, 1052);
  const a = await store.db.prepare('SELECT status, source, hits FROM learned_aliases').first();
  assert.deepEqual({ ...a, hits: a.hits > 0 }, { status: 'active', source: 'order', hits: true });
  const left = await store.db.prepare('SELECT COUNT(*) n FROM search_misses').first();
  assert.equal(left.n, 0, 'كلمات البحث تُحذف بعد التعلّم منها');
});

test('مرادف من طلب بعدة مواد: اقتراح ينتظر صاحب المحل، والرفض يمنع اقتراحه مرة ثانية', async () => {
  const store = await setup();
  const conv = await convOf(store);
  await noteMiss(store, { shopId: 'S1', convId: conv.id, query: 'طقم المطبخ' });
  await order(store, conv, [{ id: 7, qty: 2 }, { id: 8, qty: 1 }]);
  assert.equal((await store.searchProducts('S1', 'طقم المطبخ')).length, 0, 'المقترح لا يستعمله البحث قبل الموافقة');
  const row = await store.db.prepare('SELECT id, status, candidates, pid FROM learned_aliases').first();
  assert.deepEqual({ status: row.status, candidates: row.candidates, pid: row.pid }, { status: 'pending', candidates: '7,8', pid: null });

  const t = await http(store);
  const list = await (await t.call('/api/v1/learning')).json();
  assert.equal(list.counts.pendingAliases, 1);
  assert.deepEqual(list.aliases[0].candidates.map((c) => c.name), ['كوب سيراميك', 'شاحن سيارة سريع']);
  const bad = await t.call('/api/v1/learning/decide', { method: 'POST', body: { kind: 'alias', id: row.id, action: 'approve', pid: 999 } });
  assert.equal(bad.status, 400);
  assert.equal((await t.call('/api/v1/learning/decide', { method: 'POST', body: { kind: 'alias', id: row.id, action: 'reject' } })).status, 200);

  const conv2 = await convOf(store, 'S1', 'facebook', 'U2');
  await noteMiss(store, { shopId: 'S1', convId: conv2.id, query: 'طقم المطبخ' });
  await order(store, conv2, [{ id: 7, qty: 1 }]);
  const again = await store.db.prepare('SELECT status FROM learned_aliases WHERE alias_norm = ?').bind('طقم المطبخ').first();
  assert.equal(again.status, 'rejected', 'المرفوض لا يرجع فعّالاً بطلب جديد');
});

test('لا تعلّم من تجربة صاحب المحل، ولا من كلمة هي جزء من اسم المادة أصلاً', async () => {
  const store = await setup();
  const testConv = await convOf(store, 'S1', 'test', 'desktop');
  await runTool('search_products', { query: 'كلمة تجربة غريبة' }, ctxOf(store, testConv));
  assert.equal((await store.db.prepare('SELECT COUNT(*) n FROM search_misses').first()).n, 0);

  const conv = await convOf(store);
  await noteMiss(store, { shopId: 'S1', convId: conv.id, query: 'سيراميك' });
  const r = await learnFromOrder(store, { shopId: 'S1', convId: conv.id, pids: [7] });
  assert.deepEqual(r, { active: 0, pending: 0 });
});

test('كلمات بحث أقدم من 24 ساعة لا تُربط بالطلب', async () => {
  const store = await setup();
  const conv = await convOf(store);
  await noteMiss(store, { shopId: 'S1', convId: conv.id, query: 'ابو الراس', now: Date.now() - LEARN.MISS_WINDOW_MS - 1000 });
  const r = await learnFromOrder(store, { shopId: 'S1', convId: conv.id, pids: [1052] });
  assert.equal(r.active, 0);
});

test('سؤال لم يعرفه الموظف ← قائمة تنتظر جواب صاحب المحل، وبعد جوابه يراه الموظف في كل محادثة', async () => {
  const store = await setup();
  const llm1 = llmScript([
    toolCall('handoff_to_human', { reason: 'التوصيل غير مكتوب في معلومات المحل', question: 'توصلون للبصرة؟' }),
    { role: 'assistant', content: 'راح أتأكد لك من المحل وأرد عليك هسه.' },
  ]);
  const tg = [];
  let f = fakeFetch([['generativelanguage', llm1], ['graph.facebook.com', () => ({ message_id: 'x' })], ['api.telegram.org', ({ body }) => (tg.push(body), { ok: true })]]);
  const r = await handleInbound(fb('توصلون للبصرة؟'), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'handoff');
  // زبون ثانٍ يسأل نفس السؤال: يزيد العدّاد بدل سطر مكرر
  await runTool('handoff_to_human', { reason: 'لا أعرف', question: 'توصلون للبصره ؟' }, ctxOf(store, await convOf(store, 'S1', 'facebook', 'U9')));

  const t = await http(store);
  const list = await (await t.call('/api/v1/learning')).json();
  assert.equal(list.faq.length, 1);
  assert.deepEqual({ q: list.faq[0].question, s: list.faq[0].status, n: list.faq[0].asked }, { q: 'توصلون للبصرة؟', s: 'open', n: 2 });
  const ans = await t.call('/api/v1/learning/decide', { method: 'POST', body: { kind: 'faq', id: list.faq[0].id, action: 'answer', answer: 'نعم، التوصيل لكل المحافظات خلال يومين' } });
  assert.equal(ans.status, 200);

  const llm2 = llmScript([{ role: 'assistant', content: 'اي عيوني نوصل.' }]);
  f = fakeFetch([['generativelanguage', llm2], ['graph.facebook.com', () => ({ message_id: 'x' })], ['api.telegram.org', () => ({ ok: true })]]);
  await store.setState('S1|facebook|U2', 'bot');
  await handleInbound(fb('شكد يطول التوصيل؟', 'U2'), { store, env, fetchFn: f, debounceMs: 0 });
  const sys = llm2.seen[0].messages[0].content;
  assert.match(sys, /أسئلة أجاب عنها صاحب المحل:\nس: توصلون للبصرة؟\nج: نعم، التوصيل لكل المحافظات خلال يومين/);
});

test('رد صاحب المحل بنفسه ← مثال مقترح بلا أسعار ولا أرقام، ولا يصل للموظف قبل موافقته', async () => {
  const store = await setup();
  const f = fakeFetch([['generativelanguage', llmScript([{ role: 'assistant', content: 'هلا' }])], ['graph.facebook.com', () => ({ message_id: 'x' })], ['api.telegram.org', () => ({ ok: true })]]);
  await handleInbound(fb('عدكم ضمان على السماعات؟'), { store, env, fetchFn: f, debounceMs: 0 });
  const echo = parseWebhook({ object: 'page', entry: [{ id: 'PS1', messaging: [{ sender: { id: 'PS1' }, recipient: { id: 'U1' }, message: { mid: 'e1', text: 'اي عيوني ضمان شهر، والسعر 15,000 دينار، اتصل 07701234567', is_echo: true, app_id: 999 } }] }] })[0];
  assert.equal((await handleInbound(echo, { store, env: { ...env, META_APP_ID: '1' }, fetchFn: f })).status, 'human_took_over');
  // رد ثانٍ متتالٍ من صاحب المحل لا يصير مثالاً ثانياً
  const echo2 = { ...echo, mid: 'e2', text: 'تدلل' };
  await handleInbound(echo2, { store, env: { ...env, META_APP_ID: '1' }, fetchFn: f });
  const rows = (await store.db.prepare('SELECT * FROM reply_examples').all()).results;
  assert.equal(rows.length, 1);
  assert.equal(rows[0].status, 'pending');
  assert.match(rows[0].question, /عدكم ضمان على السماعات/);
  assert.doesNotMatch(rows[0].answer, /15|0770/);
  assert.match(rows[0].answer, /ضمان شهر/);
  assert.deepEqual(await examplesFor(store, 'S1', 'اكو ضمان على السماعات؟'), [], 'غير معتمد = لا يصل للموظف');

  const t = await http(store);
  await t.call('/api/v1/learning/decide', { method: 'POST', body: { kind: 'example', id: rows[0].id, action: 'approve', answer: 'اي عيوني، الضمان شهر كامل 🌹' } });
  const ex = await examplesFor(store, 'S1', 'اكو ضمان على السماعات؟');
  assert.deepEqual(ex, [{ question: rows[0].question, answer: 'اي عيوني، الضمان شهر كامل 🌹' }]);
  assert.deepEqual(await examplesFor(store, 'S1', 'بيش الكوب؟'), [], 'سؤال مختلف لا يأخذ المثال');

  const llm = llmScript([{ role: 'assistant', content: 'اي الضمان شهر' }]);
  const f2 = fakeFetch([['generativelanguage', llm], ['graph.facebook.com', () => ({ message_id: 'x' })]]);
  await handleInbound(fb('اكو ضمان على السماعات؟', 'U3'), { store, env, fetchFn: f2, debounceMs: 0 });
  assert.match(String(llm.seen[0].messages.at(-1).content), /ردود كتبها صاحب المحل بنفسه.*الضمان شهر كامل/);
});

test('عزل المحلات: محل لا يرى ولا يغيّر ما تعلّمه محل آخر', async () => {
  const { store } = freshStore();
  await setup('S1', store);
  await setup('S2', store);
  const conv = await convOf(store, 'S2');
  await addReplyExample(store, { shopId: 'S2', convId: conv.id, question: 'سؤال المحل الثاني', answer: 'جواب المحل الثاني' });
  const id = (await store.db.prepare('SELECT id FROM reply_examples').first()).id;
  const t = await http(store); // ترخيص S1
  assert.equal((await (await t.call('/api/v1/learning')).json()).examples.length, 0);
  const r = await t.call('/api/v1/learning/decide', { method: 'POST', body: { kind: 'example', id, action: 'approve' } });
  assert.equal(r.status, 404);
  assert.equal((await store.db.prepare('SELECT status FROM reply_examples').first()).status, 'pending');
});

test('صاحب المحل يضيف مرادفاً وسؤالاً بجوابه بنفسه، وحذف المحل يحذفها', async () => {
  const store = await setup();
  const t = await http(store);
  assert.equal((await t.call('/api/v1/learning/add', { method: 'POST', body: { kind: 'alias', alias: 'ايربود', pid: 1052 } })).status, 200);
  assert.equal((await store.searchProducts('S1', 'ايربود'))[0].pid, 1052);
  assert.equal((await t.call('/api/v1/learning/add', { method: 'POST', body: { kind: 'alias', alias: 'x', pid: 1052 } })).status, 400);
  assert.equal((await t.call('/api/v1/learning/add', { method: 'POST', body: { kind: 'faq', question: 'تقبلون زين كاش؟', answer: 'نعم' } })).status, 200);
  await logError(store, { shopId: 'S1', kind: 'llm_failed', detail: 'x' });
  await store.purgeShop('S1');
  for (const tbl of ['learned_aliases', 'shop_faq', 'reply_examples', 'search_misses', 'agent_errors']) {
    assert.equal((await store.db.prepare(`SELECT COUNT(*) n FROM ${tbl}`).first()).n, 0, tbl);
  }
});

test('الأخطاء: تُسجَّل لشاشة المالك فقط، بلا التفاصيل التقنية في تيليغرام، وبلا كلام الزبون', async () => {
  const store = await setup();
  const tg = [];
  const f = fakeFetch([
    ['generativelanguage', () => new Response('{"error":{"message":"quota exceeded for model"}}', { status: 429 })],
    ['graph.facebook.com', () => ({ message_id: 'x' })],
    ['api.telegram.org', ({ body }) => (tg.push(body), { ok: true })],
  ]);
  const r = await handleInbound(fb('رقمي السري 1234 بيش السماعة؟'), { store, env, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'fallback');
  assert.equal(tg.length, 1);
  assert.doesNotMatch(tg[0].text, /quota|429/, 'المحل لا يرى الخطأ التقني');
  assert.match(tg[0].text, /زبون ينتظر/);

  const t = await http(store);
  assert.equal((await t.call('/api/v1/owner/errors')).status, 403, 'برنامج المحل لا يصل للأخطاء');
  const rep = await (await t.call('/api/v1/owner/errors', { owner: true })).json();
  assert.equal(rep.total, 1);
  assert.equal(rep.byKind[0].kind, 'llm_failed');
  assert.equal(rep.recent[0].shopName, 'محل الناصر');
  assert.doesNotMatch(JSON.stringify(rep), /1234|بيش/, 'لا كلام زبون في السجل');
  assert.equal((await t.call('/api/v1/owner/errors/clear', { owner: true, method: 'POST', body: {} })).status, 200);
  assert.equal((await errorReport(store)).total, 0);
});

test('الأخطاء: سقف لكل محل في الساعة، والنوع غير المعروف يُحفظ «other»', async () => {
  const { store } = freshStore();
  await store.ensureShop('S1');
  for (let i = 0; i < 125; i++) await logError(store, { shopId: 'S1', kind: i ? 'send_failed' : 'weird' });
  const rep = await errorReport(store, { limit: 300 });
  assert.equal(rep.total, 120);
  assert.ok(rep.byKind.some((k) => k.kind === 'other'));
});

test('أدوات مساعدة: حذف الأرقام والأسعار، وتشابه الأسئلة', () => {
  assert.equal(stripNumbers('السعر ٢٥ الف واتصل 0770 123 4567'), 'السعر [رقم] واتصل [رقم]');
  assert.equal(stripNumbers('خذ 2 قطعة بـ 15,000 دينار'), 'خذ 2 قطعة بـ [رقم]');
  assert.ok(overlap('عدكم ضمان على السماعات', 'اكو ضمان على السماعة؟') >= LEARN.EXAMPLE_MIN_SCORE);
  assert.ok(overlap('بيش الكوب', 'عدكم ضمان على السماعات') < LEARN.EXAMPLE_MIN_SCORE);
});

// ───── مساعدات ─────

function fb(text, user = 'U1') {
  return parseWebhook({ object: 'page', entry: [{ id: 'PS1', messaging: [{ sender: { id: user }, recipient: { id: 'PS1' }, message: { mid: 'm' + Math.random(), text } }] }] })[0];
}

async function http(store) {
  const kit = await licenseKit();
  const E = { DB: store.db, ENC_KEY, LICENSE_PUBLIC_KEY_HEX: kit.pubHex, GRAPH_VERSION: 'v21.0' };
  const app = makeHandler({ fetchFn: fakeFetch([]) });
  const shop = await kit.sign({ lic: 'S1', unl: ['ai'], app: 'alnasser' });
  const owner = await kit.sign({ lic: 'OWNER1', own: 1, app: 'alnasser' });
  const waits = [];
  return {
    async call(path, { owner: asOwner, ...init } = {}) {
      const headers = { authorization: `License ${asOwner ? owner : shop}` };
      if (init.body) {
        init.body = JSON.stringify(init.body);
        headers['content-type'] = 'application/json';
      }
      const r = await app.fetch(new Request(`https://w.dev${path}`, { ...init, headers }), E, { waitUntil: (p) => waits.push(p) });
      await Promise.all(waits.splice(0));
      return r;
    },
  };
}

test('النصوص الطويلة تُقص ضمن حدود الجداول (لا يُرفض الحفظ)', async () => {
  const store = await setup();
  const conv = await convOf(store);
  const long = 'سؤال '.repeat(200);
  assert.equal(await runTool('handoff_to_human', { reason: 'لا أعرف', question: long }, ctxOf(store, conv)).then(() => true), true);
  assert.equal((await store.db.prepare('SELECT COUNT(*) n FROM shop_faq').first()).n, 1);
  assert.equal(await addReplyExample(store, { shopId: 'S1', convId: conv.id, question: long, answer: 'جواب '.repeat(300) }), true);
  assert.equal(await noteMiss(store, { shopId: 'S1', convId: conv.id, query: 'كلمة '.repeat(40) }), true);
});
