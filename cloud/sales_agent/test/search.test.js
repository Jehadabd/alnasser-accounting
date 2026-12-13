import { test } from 'node:test';
import assert from 'node:assert/strict';
import { indexText, normalizeArabic, searchQueries, searchTerms } from '../src/util.js';
import { cleanAliases, FTS_V } from '../src/store.js';
import { systemPrompt } from '../src/agent/agent.js';
import { productView } from '../src/agent/tools.js';
import { freshStore } from './helpers.js';

const CATALOG = [
  { id: 1, name: 'مادة البيع 1', retail: 5000, qty: 10 },
  { id: 12, name: 'مادة البيع 12', retail: 6000, qty: 10 },
  { id: 7, name: 'شاحن سامسونج 25 واط', retail: 12000, qty: 5, aliases: 'شاحن سامسونك، Samsung charger' },
  { id: 20, name: 'سماعة بلوتوث X9', retail: 15000, qty: 3 },
  { id: 30, name: 'كيبل تايب سي', retail: 3000, qty: 9, aliases: ['وايه شحن', 'سلك type c'] },
];

async function shop() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.syncCatalog('S1', { products: CATALOG, full: true });
  return store;
}
const top = async (store, q) => (await store.searchProducts('S1', q))[0]?.pid;

test('تطبيع الحروف العراقية والفارسية', () => {
  assert.equal(normalizeArabic('گلاص چاي پيپسي ڤيتامين کیک'), 'كلاص جاي بيبسي فيتامين كيك');
  assert.equal(indexText('مادة البيع 1'), 'ماده البيع 1 بيع');
});

test('كلمات السؤال العراقية لا تدخل البحث، والأرقام بالكلمات تصير أرقاماً', () => {
  assert.deepEqual(searchQueries('بيش هذا؟'), []);
  const t = searchTerms('شكد سعر مادت البيع واحد');
  assert.equal(t.length, 3);
  assert.ok(t[0].some((f) => f.t === 'ماده'));
  assert.ok(t[2].some((f) => f.t === '1' && f.exact));
});

test('بحث يفهم الأخطاء واللهجة', async () => {
  const store = await shop();
  assert.equal(await top(store, 'بيش مادت البيع واحد'), 1);
  assert.equal(await top(store, 'هل يتوفر مادة البيع 1'), 1);
  assert.equal(await top(store, 'مادة البيع 12'), 12);
  assert.equal(await top(store, 'شكد الشاحن السامسونگ'), 7, 'گ = ك، و«ال» تُحذف');
  assert.equal(await top(store, 'عدكم سماعات؟'), 20, 'الجمع يطابق المفرد');
  assert.equal(await top(store, 'سامسونغ'), 7, 'خطأ إملائي في آخر الكلمة');
  assert.deepEqual(await store.searchProducts('S1', 'اكو؟'), []);
});

test('الأسماء الأخرى تُحفظ وتُبحث وتظهر للنموذج', async () => {
  const store = await shop();
  assert.equal(await top(store, 'اريد وايه شحن'), 30);
  assert.equal(await top(store, 'samsung charger'), 7);
  const p = await store.getProduct('S1', 30);
  assert.equal(p.aliases, 'وايه شحن، سلك type c');
  assert.equal(productView(p).also_called, 'وايه شحن، سلك type c');
  await store.syncCatalog('S1', { products: [{ id: 30, name: 'كيبل تايب سي', aliases: '' }] });
  assert.equal(await top(store, 'وايه'), undefined, 'حذف الاسم الآخر يحذفه من البحث');
});

test('تنظيف الأسماء الأخرى', () => {
  assert.equal(cleanAliases(' أ ,ب،ب\nج '), 'أ، ب، ج');
  assert.equal(cleanAliases([]), null);
  assert.equal(cleanAliases(Array.from({ length: 30 }, (_, i) => `اسم ${i}`)).split('، ').length, 15);
});

test('فهرس قديم يُعاد بناؤه تلقائياً عند أول بحث', async () => {
  const store = await shop();
  await store.db.prepare("UPDATE products_fts SET norm = 'ماده البيع 1' WHERE pid = 1").run();
  await store.db.prepare('UPDATE shops SET fts_v = 0').run();
  assert.equal(await top(store, 'بيع واحد'), 1);
  const s = await store.db.prepare('SELECT fts_v FROM shops WHERE id = ?').bind('S1').first();
  assert.equal(s.fts_v, FTS_V);
});

test('التعليمات تطلب اللهجة العراقية وتمنع الكلمات الغريبة', () => {
  const p = systemPrompt({ shopName: 'الناصر' });
  assert.match(p, /العراقية/);
  assert.match(p, /تبي، تبغى، عشان، هون/);
  assert.match(p, /لا تطلب من الزبون «الاسم الكامل الصحيح»/);
  assert.doesNotMatch(systemPrompt({ dialect: 'الشامية' }), /شكد/);
});
