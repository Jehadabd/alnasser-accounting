// حجز كمية الطلبات المفتوحة حتى الفاتورة أو الرفض، واقتراح المواد المرتبطة المتوفرة.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { priceItems, runTool } from '../src/agent/tools.js';
import { systemPrompt } from '../src/agent/agent.js';
import { makeHandler } from '../src/index.js';
import { ENC_KEY, fakeFetch, freshStore, licenseKit } from './helpers.js';

async function shop() {
  const { store, db } = freshStore();
  await store.ensureShop('S1');
  await store.syncCatalog('S1', {
    products: [
      { id: 1, name: 'كوب ماء', retail: 1000, qty: 10, related: [2, 3, 4, 1] },
      { id: 2, name: 'صينية', retail: 5000, qty: 3 },
      { id: 3, name: 'غطاء كوب', retail: 500, qty: 0 },
      { id: 4, name: 'ملعقة', retail: 250, qty: 20 },
    ],
    full: true,
  });
  return { store, db };
}

const order = (store, items) => store.createOrder({ shopId: 'S1', convId: 1, platform: 'facebook', customerName: 'x', phone: '07701234567', items });

test('حجز الكمية: 10 قطع، زبون طلب 5 وآخر 5، الثالث يُقال له غير متوفرة حتى تُفوتر أو تُرفض', async () => {
  const { store } = await shop();
  await order(store, [{ id: 1, name: 'كوب ماء', qty: 5 }]);
  assert.equal((await priceItems(store, 'S1', [{ id: 1, qty: 5 }])).total, 5000);
  const second = await order(store, [{ id: 1, name: 'كوب ماء', qty: 5 }]);
  const third = await priceItems(store, 'S1', [{ id: 1, qty: 1 }]);
  assert.match(third.error, /غير متوفرة حالياً/);
  assert.doesNotMatch(third.error, /\b(5|10)\b/, 'لا يُذكر الموجود ولا المحجوز');
  const s = await runTool('search_products', { query: 'كوب' }, { store, shopId: 'S1', settings: {} });
  assert.equal(s.result.find((p) => p.id === 1).stock, 'غير متوفر');

  // الطلب الثاني رُفض: تعود كميته
  await store.closeOrders('S1', [second], 'rejected');
  assert.equal((await priceItems(store, 'S1', [{ id: 1, qty: 5 }])).total, 5000);
  // أُرجع للطلبات المفتوحة: يعود محجوزاً
  await store.closeOrders('S1', [second], 'open');
  assert.match((await priceItems(store, 'S1', [{ id: 1, qty: 1 }])).error, /غير متوفرة حالياً/);
});

test('الطلب المفوتر لا يُطرح مرتين، والقديم لا يحجز للأبد، والمسار يغلق طلبات المحل فقط', async () => {
  const { store, db } = await shop();
  const a = await order(store, [{ id: 1, qty: 4 }]);
  await store.ackOrders('S1', [a]);
  assert.equal((await store.reservedQty('S1', [1])).get(1), 4, 'المسحوب ولم يُفوتر ما زال محجوزاً');
  await store.closeOrders('S1', [a], 'invoiced');
  assert.equal((await store.reservedQty('S1', [1])).get(1), undefined);
  assert.equal(db.raw.prepare('SELECT status FROM orders WHERE id = ?').get(a).status, 'invoiced');
  await store.closeOrders('S1', [a], 'rejected');
  assert.equal(db.raw.prepare('SELECT status FROM orders WHERE id = ?').get(a).status, 'invoiced', 'المغلق لا يتغير');

  const old = await order(store, [{ id: 1, qty: 9 }]);
  db.raw.prepare('UPDATE orders SET created_at = ? WHERE id = ?').run(new Date(Date.now() - 4 * 86400e3).toISOString(), old);
  assert.equal((await store.reservedQty('S1', [1])).get(1), undefined, 'أقدم من 3 أيام');

  const kit = await licenseKit();
  const E = { DB: db, ENC_KEY, LICENSE_PUBLIC_KEY_HEX: kit.pubHex, GRAPH_VERSION: 'v21.0' };
  const app = makeHandler({ fetchFn: fakeFetch([]) });
  const other = await kit.sign({ lic: 'S2', unl: ['ai'], app: 'alnasser' });
  const b = await order(store, [{ id: 1, qty: 2 }]);
  const r = await app.fetch(new Request('https://w.dev/api/v1/orders/close', {
    method: 'POST', headers: { authorization: `License ${other}`, 'content-type': 'application/json' },
    body: JSON.stringify({ ids: [b], status: 'rejected' }),
  }), E, { waitUntil: () => {} });
  assert.equal(r.status, 200);
  assert.equal(db.raw.prepare('SELECT status FROM orders WHERE id = ?').get(b).status, 'new', 'محل آخر لا يغلق طلبات غيره');
});

test('المواد المرتبطة: تظهر فقط عند التفعيل، متوفرة، باسمها وسعر المفرد، وثنتان على الأكثر', async () => {
  const { store } = await shop();
  const off = await runTool('get_product', { id: 1 }, { store, shopId: 'S1', settings: {} });
  assert.equal(off.result.suggest_with, undefined);
  const on = await runTool('get_product', { id: 1 }, { store, shopId: 'S1', settings: { suggestRelated: true } });
  assert.deepEqual(on.result.suggest_with, [{ id: 2, name: 'صينية', retail: 5000 }, { id: 4, name: 'ملعقة', retail: 250 }]);
  assert.equal(JSON.stringify(on.result).includes('qty'), false, 'لا كمية');

  // المحجوزة بالكامل لا تُقترح
  await order(store, [{ id: 2, qty: 3 }]);
  const after = await runTool('get_product', { id: 1 }, { store, shopId: 'S1', settings: { suggestRelated: true } });
  assert.deepEqual(after.result.suggest_with.map((p) => p.id), [4]);

  assert.match(systemPrompt({ suggestRelated: true }), /suggest_with/);
  assert.doesNotMatch(systemPrompt({}), /suggest_with/);
  const { cleanSettings } = await import('../src/api.js');
  assert.deepEqual(cleanSettings({ suggestRelated: true }), { suggestRelated: true });
});
