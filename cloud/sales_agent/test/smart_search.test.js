// البحث الذكي: نموذج يختار من المرشحين حين لا يطابق كلام الزبون اسم مادة بكل كلماته، والبحث بالمعنى للمحل الكبير.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { smartSearch, parseJudge, JUDGE_PROMPT, SMALL_SHOP } from '../src/agent/smart_search.js';
import { groundTurn } from '../src/agent/agent.js';
import { runTool } from '../src/agent/tools.js';
import { syncVectors, semanticSearch, packVec, unpackVec, docText, MODEL } from '../src/semantic.js';
import { freshStore } from './helpers.js';

const ITEMS = [
  { id: 1, name: 'مكيف سبلت 1.5 طن', retail: 450000, qty: 3 },
  { id: 2, name: 'مكوى بخار', retail: 25000, qty: 5 },
  { id: 3, name: 'رسيفر ستلايت', retail: 30000, qty: 0 },
  { id: 4, name: 'مروحة سقفية', retail: 40000, qty: 7 },
  { id: 5, name: 'سلك كهرباء 2 ملم', retail: 1000, qty: 500 },
];

let n = 0;
async function shop(items = ITEMS) {
  const { store } = freshStore();
  const id = `S${++n}`;
  await store.ensureShop(id);
  await store.syncCatalog(id, { products: items, full: true });
  return { store, id };
}

/** نموذج حكم مزيف: يسجل الطلبات ويرد بـ [answer] (نص أو دالة على رسالة الزبون والقائمة). */
function judge(answer) {
  const calls = [];
  return {
    calls,
    available: true,
    async chat({ messages }) {
      calls.push(messages);
      assert.equal(messages[0].content, JUDGE_PROMPT);
      const a = typeof answer === 'function' ? answer(messages[1].content) : answer;
      if (a instanceof Error) throw a;
      return { model: 'm', message: { role: 'assistant', content: a } };
    },
  };
}

test('parseJudge: أرقام المرشحين فقط بلا تكرار، وغير JSON ← null', () => {
  const ok = new Set([1, 2, 3]);
  assert.deepEqual(parseJudge('{"match":[2,9,2],"close":["3",1]}', ok), { match: [2], close: [3, 1] });
  assert.deepEqual(parseJudge('النتيجة: {"match": [], "close": []}', ok), { match: [], close: [] });
  assert.equal(parseJudge('لا أعرف', ok), null);
  assert.equal(parseJudge('{"x": 1}', ok), null);
});

test('تطابق دقيق بكل الكلمات: لا يُستدعى النموذج أبداً', async () => {
  const { store, id } = await shop();
  const llm = judge('{"match":[4],"close":[]}');
  const r = await smartSearch({ store, llm, shopId: id, text: 'مكوى بخار' });
  assert.equal(llm.calls.length, 0);
  assert.equal(r.smart, false);
  assert.equal(r.rows[0].name, 'مكوى بخار');
});

test('«اريد شي اكوي بي الهدوم»: الكلمات لا تجد شيئاً، والنموذج يرى كل مواد المحل الصغير ويختار المكوى', async () => {
  const { store, id } = await shop();
  const llm = judge((u) => {
    assert.match(u, /اكوي بي الهدوم/);
    for (const it of ITEMS) assert.ok(u.includes(`${it.id}: ${it.name}`), it.name);
    return '{"match":[2],"close":[]}';
  });
  const r = await smartSearch({ store, llm, shopId: id, text: 'اريد شي اكوي بي الهدوم' });
  assert.equal(r.smart, true);
  assert.deepEqual(r.rows.map((p) => p.name), ['مكوى بخار']);
  assert.equal(r.rows[0].retail, 25000, 'المادة كاملة بسعرها');
});

test('ما لا يوجد عندنا: النموذج يعيد قائمتين فارغتين ← لا نتيجة، بدل مواد تشترك بحرف', async () => {
  const { store, id } = await shop();
  const before = await store.searchProducts(id, 'سلكات شحن', 6);
  assert.ok(before.length, 'البحث بالكلمات وحده يجد «سلك كهرباء» لكلمة «سلكات»');
  const r = await smartSearch({ store, llm: judge('{"match":[],"close":[]}'), shopId: id, text: 'سلكات شحن' });
  assert.deepEqual(r.rows, []);
});

test('عطل النموذج أو رد غير صالح ← نتيجة البحث بالكلمات كما كانت', async () => {
  const { store, id } = await shop();
  const plain = (await store.searchProducts(id, 'سلكات شحن', 6)).map((p) => p.pid);
  for (const a of [new Error('429'), 'ما فهمت', '{"match":"x"}']) {
    const r = await smartSearch({ store, llm: judge(a), shopId: id, text: 'سلكات شحن' });
    assert.equal(r.smart, false);
    assert.deepEqual(r.rows.map((p) => p.pid), plain);
  }
});

test('نفس السؤال خلال دقائق: اختيار النموذج محفوظ، والكمية تُقرأ من جديد', async () => {
  const { store, id } = await shop();
  const llm = judge('{"match":[4],"close":[]}');
  await smartSearch({ store, llm, shopId: id, text: 'شي يبرد شوية' });
  await store.syncCatalog(id, { products: [{ ...ITEMS[3], qty: 1 }] });
  const r = await smartSearch({ store, llm, shopId: id, text: 'شي يبرد شوية' });
  assert.equal(llm.calls.length, 1);
  assert.equal(Number(r.rows[0].qty), 1);
});

test('بديل قريب فقط: يظهر معلَّماً similar_not_exact، ولا يجعل «ماكو» خطأ', async () => {
  const { store, id } = await shop();
  const llm = judge('{"match":[],"close":[4]}');
  const { convId } = await store.recordInbound({ shopId: id, platform: 'facebook', channelId: 'P1', userId: 'U1', userName: 'x', text: 'عدكم مبردة هواء' });
  const g = await groundTurn({ store, llm, shopId: id, settings: {}, history: await store.recentMessages(convId, 8) });
  assert.match(g.note, /similar_not_exact/);
  assert.match(g.note, /مروحة سقفية/);
  assert.equal(g.anyOk, false);
  assert.deepEqual(g.options, []);
});

test('أداة search_products تستعمل البحث الذكي', async () => {
  const { store, id } = await shop();
  const llm = judge('{"match":[3],"close":[]}');
  const out = await runTool('search_products', { query: 'جهاز للقنوات' }, { store, llm, shopId: id, settings: {}, conv: { id: 'c', shop_id: id } });
  assert.equal(out.result[0].name, 'رسيفر ستلايت');
  assert.equal(out.result[0].similar_not_exact, undefined);
});

test('بلا نموذج (أو llm غير متاح): البحث بالكلمات كما كان', async () => {
  const { store, id } = await shop();
  const r = await smartSearch({ store, llm: { available: false }, shopId: id, text: 'سلكات شحن' });
  assert.equal(r.smart, false);
  assert.ok(r.rows.length);
});

// ───────── البحث بالمعنى ─────────

/** Workers AI مزيف: متجه من «مفاهيم» بسيطة حتى نعرف النتيجة المتوقعة. */
function fakeAi() {
  const CONCEPTS = [/مكيف|يبرد|تبريد|برد/, /مكوى|اكوي|كوي/, /رسيفر|قنوات|ستلايت/, /مروح|هوا/, /سلك|واير/];
  const calls = [];
  return {
    calls,
    async run(model, { text }) {
      calls.push({ model, n: text.length });
      return { data: text.map((t) => [...CONCEPTS.map((re) => (re.test(t) ? 1 : 0)), 0.05, 0.05 * ((t.length % 7) + 1)]) };
    },
  };
}

test('packVec/unpackVec: ضغط int8 يحفظ الاتجاه', () => {
  const v = [...Array(768)].map((_, i) => Math.sin(i * 1.7) * (i % 5));
  const u = unpackVec(packVec(v));
  const nv = Math.hypot(...v);
  let cos = 0;
  for (let i = 0; i < v.length; i++) cos += (v[i] / nv) * u[i];
  assert.ok(cos > 0.999, String(cos));
  assert.equal(packVec(v).length, 1024, '768 بايت = 1024 حرف base64');
});

test('syncVectors: متجه لكل مادة مرة واحدة، ويُعاد حين يتغير الاسم، ويُحذف مع المادة', async () => {
  const { store, id } = await shop();
  const ai = fakeAi();
  assert.deepEqual(await syncVectors(store, ai, id), { done: 5, left: 0 });
  assert.equal(ai.calls[0].model, MODEL);
  assert.deepEqual(await syncVectors(store, ai, id), { done: 0, left: 0 }, 'لا شيء تغيّر');
  await store.syncCatalog(id, { products: [{ ...ITEMS[0], name: 'مكيف سبلت 2 طن' }], deleted: [5] });
  assert.deepEqual(await syncVectors(store, ai, id), { done: 1, left: 0 });
  const { results } = await store.db.prepare('SELECT pid FROM product_vecs WHERE shop_id = ? ORDER BY pid').bind(id).all();
  assert.deepEqual(results.map((r) => r.pid), [1, 2, 3, 4]);
  assert.equal(docText({ name: 'دش', category: 'ستلايت', aliases: 'صحن، صحن' }), 'دش - ستلايت - صحن');
});

test('semanticSearch: المادة البارزة بالمعنى فقط، وسؤال عام لا يرجّح شيئاً', async () => {
  const items = [...ITEMS, ...[...Array(20)].map((_, i) => ({ id: 100 + i, name: `مادة عامة ${i}`, retail: 1, qty: 1 }))];
  const { store, id } = await shop(items);
  const ai = fakeAi();
  await syncVectors(store, ai, id);
  const hit = await semanticSearch(store, ai, id, 'شي يبرد الغرفة');
  assert.equal(hit[0]?.pid, 1);
  assert.deepEqual(await semanticSearch(store, ai, id, 'هلو'), []);
  assert.equal((await semanticSearch(store, ai, id, 'هلو', 6, { loose: true })).length, 6);
  assert.deepEqual(await semanticSearch(store, null, id, 'يبرد'), [], 'بلا ربط AI');
});

test('محل كبير: النموذج يرى المرشحين بالمعنى، لا كل المواد', async () => {
  const items = [...ITEMS, ...[...Array(SMALL_SHOP + 10)].map((_, i) => ({ id: 1000 + i, name: `قطعة غيار ${i}`, retail: 1, qty: 1 }))];
  const { store, id } = await shop(items);
  store.ai = fakeAi();
  await syncVectors(store, store.ai, id, 1000);
  const llm = judge((u) => {
    assert.ok(u.includes('2: مكوى بخار'), 'المكوى من البحث بالمعنى');
    assert.ok(u.split('\n').length <= 62, 'حد المرشحين');
    return '{"match":[2],"close":[]}';
  });
  const r = await smartSearch({ store, llm, shopId: id, text: 'اريد شي اكوي بي' });
  assert.deepEqual(r.rows.map((p) => p.pid), [2]);
});

test('حد استدعاءات النموذج في الدور: بعد نفاده يعود البحث بالكلمات', async () => {
  const { store, id } = await shop();
  const llm = judge('{"match":[2],"close":[]}');
  const budget = { left: 1 };
  assert.equal((await smartSearch({ store, llm, budget, shopId: id, text: 'اكوي الهدوم' })).smart, true);
  assert.equal((await smartSearch({ store, llm, budget, shopId: id, text: 'شي يبرد شوية' })).smart, false);
  assert.equal(llm.calls.length, 1);
});
