import { test } from 'node:test';
import assert from 'node:assert/strict';
import { NOTES, cleanNames, enrichNotes, listNotes, parseEnrich, pendingNotes, setOwnerNote } from '../src/product_notes.js';
import { productView } from '../src/agent/tools.js';
import { candidateLine } from '../src/agent/smart_search.js';
import { docText } from '../src/semantic.js';
import { makeHandler } from '../src/index.js';
import { ENC_KEY, fakeFetch, freshStore, licenseKit } from './helpers.js';

const PRODUCTS = [
  { id: 1, name: 'مكواة بخار فيليبس', retail: 30000, qty: 5, category: 'كهربائيات' },
  { id: 2, name: 'دش اسيا', retail: 12000, qty: 3 },
  { id: 3, name: 'مادة 5-307437', retail: 1, qty: 1 },
];

/** نموذج مزيف لتوليد الوصف: يعيد [byId] للأرقام التي في الطلب، ويعدّ الطلبات. */
function fakeLlm(byId, { bad = false } = {}) {
  const calls = [];
  return {
    available: true,
    calls,
    async chat({ messages }) {
      const ids = [...String(messages[1].content).matchAll(/^(\d+):/gm)].map((m) => Number(m[1]));
      calls.push(ids);
      if (bad) return { message: { content: 'ما فهمت' } };
      const items = ids.filter((id) => byId[id]).map((id) => ({ id, ...byId[id] }));
      return { message: { content: JSON.stringify({ items }) } };
    },
  };
}

const GEN = {
  1: { d: 'مكواة ملابس بالبخار تكوي الهدوم بسرعة', a: ['اوتي', 'مكوى', 'مكواة بخار فيليبس', 'iron'] },
  2: { d: 'دش حمام للاستحمام', a: ['دشات', 'رشاش'] },
};

async function setup() {
  const { db, store } = freshStore();
  await store.ensureShop('S1');
  await store.syncCatalog('S1', { products: PRODUCTS, full: true });
  return { db, store };
}

test('قراءة رد النموذج: أرقام معروفة فقط، أسماء نظيفة بلا الاسم نفسه ولا روابط، والرد التالف null', () => {
  const allowed = new Map([[1, 'مكواة'], [2, 'دش']]);
  const r = parseEnrich('هذا هو:\n{"items":[{"id":1,"d":"  مكواة\\nملابس https://x.y ","a":["مكواة","اوتي","اوتي","www.x.com","ا","ب","ج","د","ه"]},{"id":99,"d":"x"}]}', allowed);
  assert.deepEqual([...r.keys()], [1], 'رقم خارج القائمة يُهمل');
  assert.equal(r.get(1).desc, 'مكواة ملابس');
  assert.deepEqual(r.get(1).names, ['اوتي', 'ا', 'ب', 'ج', 'د'], 'بلا الاسم نفسه ولا المكرر ولا الرابط، وحتى 5');
  assert.equal(parseEnrich('لا', allowed), null);
  assert.equal(parseEnrich('{"x":1}', allowed), null);
  assert.deepEqual(cleanNames('شاور، دشات\nشاور'), ['شاور', 'دشات']);
});

test('التوليد على دفعات مرة واحدة لكل اسم: المفهوم يُحفظ، وغير المفهوم فارغ ولا يُعاد', async () => {
  const { store } = await setup();
  const llm = fakeLlm(GEN);
  const r = await enrichNotes({ store, llm, shopId: 'S1' });
  assert.deepEqual(r, { done: 3, failed: 0 });
  assert.equal(llm.calls.length, 1, 'المواد الثلاث بطلب واحد');
  const { items, stats } = await listNotes(store, 'S1');
  assert.equal(items[0].desc, GEN[1].d);
  assert.deepEqual(items[0].names, ['اوتي', 'مكوى', 'iron']);
  assert.equal(items[0].state, 'ai');
  assert.equal(items[2].state, 'unclear', 'الاسم التجريبي لم يُفهم');
  assert.deepEqual(stats, { total: 3, generated: 2, edited: 0, unclear: 1, waiting: 0, uncategorized: 2 });

  assert.deepEqual(await enrichNotes({ store, llm, shopId: 'S1' }), { done: 0, failed: 0 });
  assert.equal(llm.calls.length, 1, 'لا طلب جديد بلا تغيير');

  // تغيير الاسم وحده يعيد التوليد، لتلك المادة فقط
  await store.syncCatalog('S1', { products: [{ id: 2, name: 'دش اسيا كروم', retail: 12000, qty: 3 }] });
  await enrichNotes({ store, llm, shopId: 'S1' });
  assert.deepEqual(llm.calls[1], [2]);
});

test('الدفعات: BATCH مادة في الطلب، وحتى BATCHES_PER_RUN طلب في الجولة', async () => {
  const { store } = freshStore();
  await store.ensureShop('S1');
  const many = Array.from({ length: NOTES.BATCH * 3 + 1 }, (_, i) => ({ id: i + 1, name: `سلعة ${i + 1}`, retail: 1, qty: 1 }));
  await store.syncCatalog('S1', { products: many, full: true });
  const llm = fakeLlm({});
  await enrichNotes({ store, llm, shopId: 'S1' });
  assert.deepEqual(llm.calls.map((c) => c.length), [NOTES.BATCH, NOTES.BATCH]);
  assert.equal((await pendingNotes(store, 'S1', 999)).length, NOTES.BATCH + 1, 'الباقي للجولة القادمة');
});

test('فشل الطلب: يُعاد بعد RETRY_MS فقط، والحد اليومي يوقف التوليد قبل أي طلب', async () => {
  const { store } = await setup();
  const bad = fakeLlm(GEN, { bad: true });
  const now = Date.now();
  assert.deepEqual(await enrichNotes({ store, llm: bad, shopId: 'S1', now }), { done: 0, failed: 3 });
  assert.equal((await listNotes(store, 'S1')).stats.waiting, 3);
  assert.equal((await pendingNotes(store, 'S1', 9, now + 60e3)).length, 0, 'لا إعادة فورية');
  assert.equal((await pendingNotes(store, 'S1', 9, now + NOTES.RETRY_MS + 1)).length, 3);

  const llm = fakeLlm(GEN);
  await enrichNotes({ store, llm, shopId: 'S1', now: now + NOTES.RETRY_MS + 1, quota: async () => false });
  assert.equal(llm.calls.length, 0, 'الحد اليومي');
});

test('قفل المحل: جولتان متزامنتان لا تولّدان النص نفسه مرتين', async () => {
  const { store } = await setup();
  let release;
  const gate = new Promise((r) => (release = r));
  const slow = { available: true, calls: 0, async chat() { this.calls++; await gate; return { message: { content: '{"items":[]}' } }; } };
  const first = enrichNotes({ store, llm: slow, shopId: 'S1' });
  await new Promise((r) => setTimeout(r, 5));
  assert.deepEqual(await enrichNotes({ store, llm: slow, shopId: 'S1' }), { done: 0, failed: 0, busy: true });
  release();
  await first;
  assert.equal(slow.calls, 1);
  assert.equal((await enrichNotes({ store, llm: fakeLlm(GEN), shopId: 'S1' })).busy, undefined, 'القفل يُفك بعد الجولة');
});

test('الأسماء المولّدة تدخل البحث، والوصف يصل للنموذج وللحكم وللبحث بالمعنى', async () => {
  const { store } = await setup();
  assert.deepEqual(await store.searchProducts('S1', 'اوتي'), [], 'قبل التوليد لا يعرف «اوتي»');
  await enrichNotes({ store, llm: fakeLlm(GEN), shopId: 'S1' });
  const [p] = await store.searchProducts('S1', 'اوتي');
  assert.equal(p.pid, 1);
  const v = productView(p);
  assert.equal(v.about, GEN[1].d);
  assert.match(v.also_called, /اوتي/);
  assert.match(candidateLine(p), /يسمونها: اوتي/);
  assert.match(candidateLine(p), /تكوي الهدوم/);
  assert.match(docText(p), /اوتي.*تكوي الهدوم/);
  assert.equal(docText({ name: 'دش', category: 'حمام' }), 'دش - حمام', 'بلا وصف: نص المتجه كما كان (لا إعادة حساب)');
  assert.equal((await store.getProduct('S1', 2)).about, GEN[2].d);
});

test('تعديل صاحب المحل يغلب المولّد ويبقى بعد إعادة التوليد والمزامنة الكاملة، وnull يرجع للمولّد', async () => {
  const { store } = await setup();
  const llm = fakeLlm(GEN);
  await enrichNotes({ store, llm, shopId: 'S1' });
  const n = await setOwnerNote(store, 'S1', { pid: 2, desc: 'دش يدوي مع خرطوم', names: 'شاور، دوش' });
  assert.deepEqual(n, { pid: 2, desc: 'دش يدوي مع خرطوم', names: ['شاور', 'دوش'] });
  assert.equal((await store.searchProducts('S1', 'دوش'))[0].pid, 2, 'الاسم الذي كتبه صاحب المحل يدخل البحث');
  assert.deepEqual(await store.searchProducts('S1', 'رشاش'), [], 'المولّد لم يعد فعّالاً في الأسماء');

  await store.syncCatalog('S1', { products: [{ id: 2, name: 'دش اسيا 2', retail: 1, qty: 1 }] });
  await enrichNotes({ store, llm, shopId: 'S1' });
  await store.syncCatalog('S1', { products: PRODUCTS, full: true });
  const item = (await listNotes(store, 'S1')).items.find((x) => x.pid === 2);
  assert.equal(item.state, 'owner');
  assert.equal(item.desc, 'دش يدوي مع خرطوم');

  await setOwnerNote(store, 'S1', { pid: 2, desc: null, names: null });
  assert.equal((await listNotes(store, 'S1')).items.find((x) => x.pid === 2).desc, GEN[2].d);
  await assert.rejects(setOwnerNote(store, 'S1', { pid: 99, desc: 'x' }), /غير موجودة/);
  await assert.rejects(setOwnerNote(store, 'S1', { pid: 2 }), /لا يوجد تعديل/);
});

test('حذف المادة يحذف وصفها، والعدّاد يبيّن كم مادة بلا قسم', async () => {
  const { db, store } = await setup();
  await enrichNotes({ store, llm: fakeLlm(GEN), shopId: 'S1' });
  await store.syncCatalog('S1', { deleted: [1] });
  assert.equal(db.raw.prepare("SELECT COUNT(*) n FROM product_notes WHERE shop_id = 'S1' AND pid = 1").get().n, 0);
  assert.deepEqual(await store.catalogCounts('S1'), { products: 2, links: 0, uncategorized: 2 });
});

test('واجهة البرنامج: القائمة، التعديل، و«ولّد الآن» ضمن الحد اليومي', async () => {
  const { db, store } = await setup();
  await store.updateShop('S1', { secrets: { ai: { models: [{ provider: 'gemini', model: 'g' }], keys: [{ provider: 'gemini', key: 'K' }] } } });
  const kit = await licenseKit();
  const E = { DB: db, ENC_KEY, LICENSE_PUBLIC_KEY_HEX: kit.pubHex, GRAPH_VERSION: 'v21.0', DAILY_LLM_CAP: 10 };
  const fetchFn = fakeFetch([['generativelanguage', ({ body }) => {
    const ids = [...String(body.messages[1].content).matchAll(/^(\d+):/gm)].map((m) => Number(m[1]));
    return { choices: [{ message: { role: 'assistant', content: JSON.stringify({ items: ids.filter((i) => GEN[i]).map((id) => ({ id, ...GEN[id] })) }) } }] };
  }]]);
  const app = makeHandler({ fetchFn });
  const lic = await kit.sign({ lic: 'S1', unl: ['ai'], app: 'alnasser' });
  const call = (path, { method = 'GET', body } = {}) => app.fetch(new Request(`https://w.dev${path}`, {
    method, headers: { authorization: `License ${lic}`, 'content-type': 'application/json' }, body: body && JSON.stringify(body),
  }), E, { waitUntil: () => {} });

  const gen = await (await call('/api/v1/product-notes/generate', { method: 'POST' })).json();
  assert.equal(gen.done, 3);
  assert.equal(gen.stats.generated, 2);
  const list = await (await call('/api/v1/product-notes')).json();
  assert.equal(list.items[0].names[0], 'اوتي');

  const put = await (await call('/api/v1/product-notes', { method: 'PUT', body: { pid: 1, names: ['مكوى ملابس'] } })).json();
  assert.equal(put.note.desc, GEN[1].d, 'الوصف لم يُرسل فبقي المولَّد');
  assert.deepEqual(put.note.names, ['مكوى ملابس']);
  assert.equal((await call('/api/v1/product-notes', { method: 'PUT', body: { pid: 77, desc: 'x' } })).status, 404);

  // الحصة: 80% من الحد اليومي (8 من 10)، والباقي لردود الزبائن
  db.raw.prepare("UPDATE shops SET llm_day = ?, llm_calls = 8 WHERE id = 'S1'").run(new Date().toISOString().slice(0, 10));
  await store.syncCatalog('S1', { products: [{ id: 3, name: 'مكوى صغير', retail: 1, qty: 1 }] });
  const none = await (await call('/api/v1/product-notes/generate', { method: 'POST' })).json();
  assert.equal(none.done, 0);
  const status = await (await call('/api/v1/status')).json();
  assert.equal(status.counts.uncategorized, 2);
});

test('رد مقطوع: تُحفظ المواد المكتملة، والغائبة تُعاد لاحقاً لا تُعلَّم «لم يفهمها»، والسبب في سجل الأخطاء', async () => {
  const { store, db } = await setup();
  const seen = [];
  const cut = {
    available: true,
    async chat(req) {
      seen.push(req.maxTokens);
      const full = JSON.stringify({ items: [{ id: 1, ...GEN[1] }, { id: 2, ...GEN[2] }] });
      return { message: { content: full.slice(0, full.indexOf('"id":2') + 12) }, finish: 'length', model: 'gemini/x' };
    },
  };
  const now = Date.now();
  assert.deepEqual(await enrichNotes({ store, llm: cut, shopId: 'S1', now }), { done: 1, failed: 2 });
  assert.ok(seen[0] >= NOTES.TOKENS_PER_ITEM * 3 + NOTES.TOKENS_SLACK, 'سقف فيه هامش للتفكير');
  const { items, stats } = await listNotes(store, 'S1');
  assert.equal(items[0].state, 'ai');
  assert.equal(items[0].desc, GEN[1].d);
  assert.deepEqual([items[1].state, items[2].state], ['waiting', 'waiting'], 'المقطوع ليس «لم يفهمه»');
  assert.equal(stats.unclear, 0);
  assert.deepEqual((await pendingNotes(store, 'S1', 9, now + NOTES.RETRY_MS + 1)).map((p) => p.pid), [2, 3]);
  const { results } = await db.prepare(`SELECT kind, detail FROM agent_errors`).all();
  assert.equal(results.length, 1);
  assert.equal(results[0].kind, 'notes_failed');
  assert.match(results[0].detail, /finish=length .*got=1\/3/);

  assert.equal(parseEnrich('{"items":[{"id":1,"d":"x","a":[]},{"id":2,"d":"دش', new Map([[1, 'a'], [2, 'b']])).complete, false);
  assert.equal(parseEnrich('{"items":[{"id":1,"d":"x","a":[]}]}', new Map([[1, 'a']])).complete, true);
  assert.equal(parseEnrich('{"items":[{"id":9', new Map([[1, 'a']])), null);
});

test('رسالة خطأ النموذج نفسه تُسجَّل (تقنية فقط) والمواد تُعاد', async () => {
  const { store, db } = await setup();
  const boom = { available: true, async chat() { throw new Error('gemini/x: HTTP 503'); } };
  assert.deepEqual(await enrichNotes({ store, llm: boom, shopId: 'S1' }), { done: 0, failed: 3 });
  const { results } = await db.prepare(`SELECT kind, detail FROM agent_errors`).all();
  assert.deepEqual(results.map((r) => [r.kind, r.detail]), [['notes_failed', 'gemini/x: HTTP 503']]);
});
