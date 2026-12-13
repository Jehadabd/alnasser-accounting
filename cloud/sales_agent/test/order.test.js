import { test } from 'node:test';
import assert from 'node:assert/strict';
import { extractIraqiPhone, parseContact } from '../src/util.js';
import { catchContact, systemPrompt } from '../src/agent/agent.js';
import { fmt, priceItems, runTool } from '../src/agent/tools.js';
import { freshStore } from './helpers.js';

async function shop() {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.syncCatalog('S1', {
    products: [
      { id: 1, name: 'مادة البيع 1', retail: 1000, wholesale: 800, qty: 50, unit: 'piece' },
      { id: 2, name: 'سلك كهرباء', retail: 750, qty: 500, unit: 'meter' },
      { id: 3, name: 'بلا سعر', retail: 0, qty: 5 },
    ],
    full: true,
  });
  return store;
}

async function conv(store, msgs) {
  let c;
  for (const [role, text] of msgs) {
    if (role === 'user') c = await store.recordInbound({ shopId: 'S1', platform: 'messenger', channelId: 'P', userId: 'U1', text });
    else await store.addMessage(c.convId, 'assistant', text);
  }
  return store.getConversation(c.convId);
}

test('رقم الموبايل العراقي بكل أشكاله', () => {
  assert.equal(extractIraqiPhone('07701234567'), '07701234567');
  assert.equal(extractIraqiPhone('0770 123 4567'), '07701234567');
  assert.equal(extractIraqiPhone('+964 770 123 4567'), '07701234567');
  assert.equal(extractIraqiPhone('00964-7801112233'), '07801112233');
  assert.equal(extractIraqiPhone('٠٧٨١ ٢٣٤ ٥٦٧٨'), '07812345678');
  assert.equal(extractIraqiPhone('7701234567'), '07701234567');
  assert.equal(extractIraqiPhone('اريد 10 قطع بـ 1000'), null);
  assert.equal(extractIraqiPhone('0123456789'), null);
});

test('تفكيك البيانات المجردة', () => {
  assert.deepEqual(parseContact('علي 07701234567 الكرادة'), { phone: '07701234567', parts: ['علي', 'الكرادة'] });
  assert.deepEqual(parseContact('حيدر\n٠٧٨١ ٢٣٤ ٥٦٧٨\nالمنصور'), { phone: '07812345678', parts: ['حيدر', 'المنصور'] });
  assert.deepEqual(parseContact('اسمي محمد، رقمي 07501112233، منطقتي البياع'), { phone: '07501112233', parts: ['محمد', 'البياع'] });
});

test('التقاط الرقم فوراً وحفظه حتى لو نسيه النموذج', async () => {
  const store = await shop();
  const c = await conv(store, [['user', 'اريد 10'], ['assistant', 'تدلل، انطيني اسمك ورقمك ومنطقتك'], ['user', 'علي'], ['user', '07701234567 الكرادة']]);
  const history = await store.recentMessages(c.id, 8);
  const note = await catchContact({ store, conv: c, history });
  assert.match(note, /07701234567/);
  assert.match(note, /«علي»/);
  assert.match(note, /«الكرادة»/);
  assert.equal((await store.getConversation(c.id)).facts.phone, '07701234567');
  assert.equal(c.facts.phone, '07701234567', 'النموذج يرى الرقم محفوظاً بنفس الدور');
});

test('الاسم وحده رداً على طلب البيانات يُلتقط', async () => {
  const store = await shop();
  const c = await conv(store, [['user', 'اريد 2'], ['assistant', 'انطيني اسمك ورقمك ومنطقتك'], ['user', 'مصطفى']]);
  const note = await catchContact({ store, conv: c, history: await store.recentMessages(c.id, 8) });
  assert.match(note, /احفظه فوراً/);
  const c2 = await conv(store, [['user', 'شكد سعر الشاحن؟']]);
  assert.equal(await catchContact({ store, conv: c2, history: await store.recentMessages(c2.id, 8) }), null);
});

test('حساب المجموع في الخادم لا في النموذج', async () => {
  const store = await shop();
  const q = await priceItems(store, 'S1', [{ id: 1, qty: 10 }]);
  assert.equal(q.total, 10000);
  assert.equal(q.summary, 'طلبت 10 قطع من «مادة البيع 1»، القطعة بـ 1,000، المجموع 10,000 دينار بدون أجور التوصيل.');
  const m = await priceItems(store, 'S1', [{ id: 1, qty: 3 }, { id: 2, qty: 12.5 }, { id: 1, qty: 2 }]);
  assert.equal(m.items.length, 2, 'نفس المادة تُدمج');
  assert.equal(m.items[0].qty, 5);
  assert.equal(m.total, 5 * 1000 + 12.5 * 750);
  assert.match(m.summary, /12\.5 متر من «سلك كهرباء»، المتر بـ 750 = 9,375/);
  assert.match(m.summary, /المجموع الكلي 14,375 دينار بدون أجور التوصيل/);
  assert.equal((await priceItems(store, 'S1', [{ id: 1, qty: 1, price: 'wholesale' }])).total, 800);
  assert.match((await priceItems(store, 'S1', [{ id: 3, qty: 1 }])).error, /لا يوجد سعر/);
  assert.match((await priceItems(store, 'S1', [{ id: 99, qty: 1 }])).error, /غير موجود/);
  assert.match((await priceItems(store, 'S1', [{ id: 1, qty: -2 }])).error, /كمية/);
  assert.equal(fmt(1234567.5), '1,234,567.5');
});

test('create_order يعيد المجموع نفسه ويخزن أسعار البنود', async () => {
  const store = await shop();
  const c = await conv(store, [['user', 'هلا']]);
  await store.mergeFacts(c.id, { name: 'علي', phone: '07701234567', address: 'الكرادة' });
  const ctx = { store, shopId: 'S1', settings: {}, conv: c, platform: 'messenger' };
  const q = await runTool('quote_order', { items: [{ id: 1, qty: 10 }] }, ctx);
  assert.equal(q.result.total, 10000);
  const r = await runTool('create_order', { items: [{ id: 1, qty: 10 }] }, ctx);
  assert.equal(r.result.total, 10000);
  assert.equal(r.result.summary, q.result.summary);
  const [o] = await store.listOrders('S1', 0);
  assert.equal(o.items[0].unit_price, 1000);
  assert.equal(o.items[0].qty, 10);
});

test('ملخص الصندوق: آخر طلب وعدد التعليقات المنتظرة', async () => {
  const store = await shop();
  assert.deepEqual(await store.inbox('S1'), { last_order_id: 0, pending_comments: 0, comments_stamp: '0:0' });
  const c = await conv(store, [['user', 'هلا']]);
  const id = await store.createOrder({ shopId: 'S1', convId: c.id, platform: 'messenger', customerName: 'علي', phone: '077', items: [] });
  await store.insertComment({ commentId: 'c1', platform: 'facebook', shopId: 'S1', channelId: 'P', text: 'بيش؟', status: 'pending', createdAt: 5 });
  const box = await store.inbox('S1');
  assert.equal(box.last_order_id, id);
  assert.equal(box.pending_comments, 1);
  assert.equal(box.comments_stamp, '1:5');
});

test('التعليمات تطلب الملخص الحسابي والبيانات المجردة', () => {
  const p = systemPrompt({});
  assert.match(p, /quote_order/);
  assert.match(p, /بدون أجور التوصيل/);
  assert.match(p, /مجردة/);
});
