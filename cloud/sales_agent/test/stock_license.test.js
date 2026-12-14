// الكمية تُفحص في الخادم بلا كشف الرقم، وطريقة «مدة التوفر»، وإيقاف الموظف عند انتهاء الاشتراك، وقائمة المشتركين وحذفهم.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { priceItems, productView, stockOf } from '../src/agent/tools.js';
import { handleInbound } from '../src/pipeline.js';
import { makeHandler } from '../src/index.js';
import { licenseView } from '../src/server_config.js';
import { ENC_KEY, fakeFetch, freshStore, licenseKit, llmScript } from './helpers.js';

const DAY = 86400e3;
const AI = { models: [{ provider: 'gemini', model: 'g' }], keys: [{ provider: 'gemini', key: 'K1' }] };

async function shop(settings = {}, now = Date.now()) {
  const { store, db } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل', ...settings }, secrets: { ai: AI } });
  await store.syncCatalog('S1', {
    products: [
      { id: 1, name: 'دريل', retail: 1000, qty: 4 },
      { id: 2, name: 'منشار', retail: 2000, qty: 0, addedAt: new Date(now - 40 * DAY).toISOString() },
      { id: 3, name: 'مفك', retail: 500, qty: 0, addedAt: now - 400 * DAY, availUntil: now + 10 * DAY },
      { id: 4, name: 'شريط', retail: 300, qty: 9, addedAt: now - 400 * DAY },
    ],
    full: true,
  });
  return { store, db };
}

test('الكمية: الطلب الأكبر من الموجود يُرفض برسالة بلا رقم، والرقم لا يخرج للنموذج', async () => {
  const { store } = await shop();
  assert.equal((await priceItems(store, 'S1', [{ id: 1, qty: 4 }])).total, 4000);
  const big = await priceItems(store, 'S1', [{ id: 1, qty: 3 }, { id: 1, qty: 2, price: 'wholesale' }]);
  assert.match(big.error, /هذه الكمية غير متوفرة حالياً/);
  assert.doesNotMatch(big.error, /\b4\b|أربع/, 'لا يُذكر الموجود');
  assert.match((await priceItems(store, 'S1', [{ id: 2, qty: 1 }])).error, /غير متوفرة حالياً/);
  const v = productView(await store.getProduct('S1', 1), {});
  assert.equal(v.qty, undefined);
  assert.equal(JSON.stringify(v).includes('"4"'), false);
});

test('مدة التوفر: المضاف خلال المدة أو المعلَّم «متاح حتى» متوفر، والكمية لا تُفحص', async () => {
  const now = Date.now();
  const { store } = await shop({}, now);
  const s = { stockMode: 'period', availMonths: 6 };
  const p = async (id) => store.getProduct('S1', id);
  assert.equal(stockOf(await p(2), s).ok, true, 'أضيف قبل 40 يوماً');
  assert.equal(stockOf(await p(3), s).ok, true, 'معلَّم متاح 10 أيام أخرى');
  assert.equal(stockOf(await p(4), s).ok, false, 'قديم وغير معلَّم رغم أن كميته 9');
  assert.equal(stockOf(await p(1), s).ok, false, 'بلا تاريخ إضافة');
  assert.equal((await priceItems(store, 'S1', [{ id: 2, qty: 500 }], s)).total, 1_000_000, 'لا سقف كمية في هذه الطريقة');
  assert.match((await priceItems(store, 'S1', [{ id: 4, qty: 1 }], s)).error, /غير متوفرة حالياً/);
  assert.equal(stockOf(await p(3), s, now + 11 * DAY).ok, false, 'انتهت مدة التعليم');
});

const msg = (text) => ({ platform: 'facebook', channelId: 'P1', userId: 'U1', userName: 'علي', mid: 'm' + Math.random(), text, urls: [], images: [] });

test('انتهاء الاشتراك: الموظف لا يرد ولا يستدعي النموذج ولا يخزن الرسالة', async () => {
  const { store, db } = await shop();
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'T' });
  await store.noteLicense('S1', Date.now() - DAY);
  const llm = llmScript([]);
  const f = fakeFetch([['generativelanguage', llm], ['graph.facebook.com', () => ({ message_id: 'x' })]]);
  const r = await handleInbound(msg('عندكم دريل؟'), { store, env: {}, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'license_expired');
  assert.equal(llm.seen.length, 0);
  assert.equal(db.raw.prepare('SELECT COUNT(*) n FROM messages').get().n, 0);

  await store.noteLicense('S1', Date.now() + 30 * DAY);
  const llm2 = llmScript([{ role: 'assistant', content: 'هلا، متوفر' }]);
  const f2 = fakeFetch([['generativelanguage', llm2], ['graph.facebook.com', () => ({ message_id: 'x' })]]);
  assert.equal((await handleInbound(msg('عندكم دريل؟'), { store, env: {}, fetchFn: f2, debounceMs: 0 })).status, 'replied', 'بعد التجديد يعود');
});

test('حالة الترخيص للمالك: الحذف بعد 30 يوماً من الانتهاء فقط', () => {
  const now = Date.now();
  assert.equal(licenseView(null, now).license, 'unknown');
  assert.equal(licenseView(0, now).license, 'forever');
  assert.equal(licenseView(now + DAY, now).license, 'active');
  const e = licenseView(now - 10 * DAY, now);
  assert.deepEqual([e.license, e.purgeable], ['expired', false]);
  assert.match(e.why, /20 يوم/);
  assert.equal(licenseView(now - 31 * DAY, now).purgeable, true);
});

test('قائمة المشتركين وحذف بيانات المنتهي: المالك فقط، وبعد المهلة فقط', async () => {
  const { store, db } = freshStore();
  const kit = await licenseKit();
  const E = { DB: db, ENC_KEY, LICENSE_PUBLIC_KEY_HEX: kit.pubHex, GRAPH_VERSION: 'v21.0' };
  const app = makeHandler({ fetchFn: fakeFetch([]) });
  const ctx = { waitUntil: () => {} };
  const now = Date.now();
  const owner = await kit.sign({ lic: 'OWNER1', own: 1, app: 'alnasser' });
  const fresh = await kit.sign({ lic: 'SHOP1', unl: ['ai'], app: 'alnasser', exp: now + 60 * DAY });
  const call = (path, lic, body) => app.fetch(new Request(`https://w.dev/api/v1${path}`, {
    method: body ? 'POST' : 'GET',
    headers: { authorization: `License ${lic}`, ...(body ? { 'content-type': 'application/json' } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  }), E, ctx);

  // محل فعّال يفتح البرنامج: يُحفظ موعد انتهائه
  await call('/status', fresh);
  assert.equal((await store.getShop('SHOP1')).licenseUntil, now + 60 * DAY);
  assert.equal((await call('/owner/shops', fresh)).status, 403);

  // محل قديم انتهى قبل 45 يوماً وله بيانات
  await store.ensureShop('OLD');
  await store.noteLicense('OLD', now - 45 * DAY);
  await store.updateShop('OLD', { settings: { shopName: 'محل قديم' } });
  await store.syncCatalog('OLD', { products: [{ id: 1, name: 'مادة قديمة', retail: 1, qty: 1 }], full: true });
  const { convId } = await store.recordInbound({ shopId: 'OLD', platform: 'facebook', channelId: 'P9', userId: 'U', userName: 'x', text: 'مرحبا' });
  await store.addMessage(convId, 'assistant', 'هلا');

  const list = await (await call('/owner/shops', owner)).json();
  const old = list.shops.find((x) => x.id === 'OLD');
  assert.equal(old.name, 'محل قديم');
  assert.equal(old.license, 'expired');
  assert.equal(old.purgeable, true);
  assert.equal(old.counts.messages, 2);
  assert.ok(old.bytes > 0);
  assert.equal(list.shops.find((x) => x.id === 'SHOP1').purgeable, false);
  assert.equal(list.graceDays, 30);

  assert.equal((await call('/owner/shops/purge', owner, { shopId: 'SHOP1', confirm: 'SHOP1' })).status, 409, 'الفعّال لا يُحذف');
  assert.equal((await call('/owner/shops/purge', owner, { shopId: 'OLD' })).status, 400, 'يلزم التأكيد');
  assert.equal((await call('/owner/shops/purge', owner, { shopId: 'OWNER1', confirm: 'OWNER1' })).status, 400);
  const ok = await call('/owner/shops/purge', owner, { shopId: 'OLD', confirm: 'OLD' });
  assert.equal(ok.status, 200);
  for (const t of ['products', 'conversations', 'shops']) {
    const col = t === 'shops' ? 'id' : 'shop_id';
    assert.equal(db.raw.prepare(`SELECT COUNT(*) n FROM ${t} WHERE ${col} = 'OLD'`).get().n, 0, t);
  }
  assert.equal(db.raw.prepare('SELECT COUNT(*) n FROM messages').get().n, 0);
  assert.equal(db.raw.prepare("SELECT COUNT(*) n FROM shops WHERE id = 'SHOP1'").get().n, 1, 'غيره باقٍ');
});

test('إعداد طريقة التوفر يُنظَّف', async () => {
  const { cleanSettings } = await import('../src/api.js');
  assert.deepEqual(cleanSettings({ stockMode: 'period', availMonths: 6 }), { stockMode: 'period', availMonths: 6 });
  assert.deepEqual(cleanSettings({ stockMode: 'x' }), { stockMode: 'qty' });
});

test('«السماح ببيع المنتجات النافذة»: كل مادة متوفرة بلا سقف كمية ولا حجز، و«مدة التوفر» إن اختيرت تبقى الحاكمة', async () => {
  const now = Date.now();
  const { store } = await shop({}, now);
  const s = { sellOutOfStock: true };
  const p = async (id) => store.getProduct('S1', id);
  for (const id of [1, 2, 3, 4]) assert.equal(stockOf(await p(id), s).ok, true, `المادة ${id}`);
  assert.equal(stockOf(await p(2), s).label, 'متوفر');
  assert.equal((await priceItems(store, 'S1', [{ id: 2, qty: 50 }], s)).total, 100_000, 'كمية 0 تُطلب بلا سقف');
  assert.equal((await priceItems(store, 'S1', [{ id: 1, qty: 9 }], s)).total, 9000, 'أكثر من الموجود مسموح');
  assert.equal(stockOf(await p(4), { ...s, stockMode: 'period', availMonths: 6 }).ok, false, 'المدة التي اختارها صاحب المحل تحكم');
  const { cleanSettings } = await import('../src/api.js');
  assert.deepEqual(cleanSettings({ sellOutOfStock: true, x: 1 }), { sellOutOfStock: true });
  assert.deepEqual(cleanSettings({ sellOutOfStock: 'yes' }), { sellOutOfStock: false });
});
