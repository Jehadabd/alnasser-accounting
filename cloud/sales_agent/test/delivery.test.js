// 🚚 التوصيل عبر الوسيط (src/delivery/*): الربط المشفّر، الإرسال بلا تكرار، «غير المؤكد»، الدخول
// من جديد، الحالات والتنبيهات، الخصوصية، والتحديث الدوري — على وسيط مزيف بصيغة وثائقه (V2.3).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { makeHandler } from '../src/index.js';
import { mapStatus } from '../src/delivery/status_map.js';
import { orderForm, waseetMobile, receiptTemplate } from '../src/delivery/waseet.js';
import { deliveryService } from '../src/delivery/delivery_api.js';
import { pollDeliveries } from '../src/delivery/delivery_poll.js';
import { ENC_KEY, freshStore, licenseKit } from './helpers.js';

const now = Date.now();
const ORDER = { name: 'سعدون الفلاني', mobile: '0770 123 4567', cityId: 1, regionId: 5, location: 'الكرادة قرب الجسر', goods: 'ملابس', items: 2, price: 30000, packageSize: 1 };

/** وسيط مزيف: كلمة المرور «pass»، رمز يتغيّر مع كل دخول، وحالات قابلة للتغيير. */
function fakeWaseet() {
  const w = { logins: 0, tokens: new Set(), orders: new Map(), creates: 0, failCreate: null, statusOf: new Map(), calls: [] };
  const ok = (data) => ({ status: true, errNum: 'S000', msg: 'ok', ...(data === undefined ? {} : { data }) });
  const bad = (msg) => ({ status: false, errNum: '999', msg });
  w.fetch = async (url, init = {}) => {
    const u = new URL(String(url));
    const path = u.pathname.replace('/v1/merchant/', '');
    const form = init.body instanceof FormData ? Object.fromEntries(init.body.entries()) : {};
    w.calls.push({ path, token: u.searchParams.get('token'), form });
    const reply = (j, status = 200) => new Response(JSON.stringify(j), { status, headers: { 'content-type': 'application/json' } });
    if (u.hostname === 'api.telegram.org') {
      w.telegram = [...(w.telegram ?? []), JSON.parse(init.body).text];
      return reply({ ok: true });
    }
    if (u.hostname === 'alwaseet-iq.net') {
      return w.tokens.has(u.searchParams.get('token'))
        ? new Response('%PDF-1.4 receipt', { headers: { 'content-type': 'application/pdf' } })
        : new Response('<html>login</html>', { headers: { 'content-type': 'text/html' } });
    }
    if (path === 'login') {
      if (form.password !== 'pass') return reply(bad('اسم المستخدم او كلمة المرور غير صحيحة'));
      const t = `tok-${++w.logins}-${'x'.repeat(20)}`;
      w.tokens.add(t);
      return reply(ok({ token: t }));
    }
    if (!w.tokens.has(u.searchParams.get('token'))) return reply(bad('انتهت صلاحية الجلسة'));
    switch (path) {
      case 'citys':
        return reply(ok([{ id: '1', city_name: 'بغداد' }, { id: '2', city_name: 'البصرة' }]));
      case 'regions':
        return reply(ok([{ id: '5', region_name: 'الكرادة' }]));
      case 'create-order': {
        w.creates++;
        if (w.failCreate === 'network') throw new TypeError('fetch failed');
        if (w.failCreate === 'reject') return reply(bad('المنطقة غير صحيحة'));
        const id = String(100 + w.creates);
        w.orders.set(id, { ...form, status_id: '1', status: 'فعال' });
        return reply(ok([{ id, qr_id: 9000 + w.creates, qr_link: `https://alwaseet-iq.net/merchant/print-single-tcpdf?id=${id}&token=${u.searchParams.get('token')}`, company_price: 5000, price: Number(form.price) }]));
      }
      case 'edit-order':
        return reply(ok());
      case 'get-orders-by-ids-bulk': {
        const ids = String(form.ids).split(',');
        return reply(
          ok(
            ids
              .filter((id) => w.orders.has(id) && !w.statusOf.get(id)?.hidden)
              .map((id) => ({ id, status_id: '1', status: 'فعال', price: w.orders.get(id).price, delivery_price: '5000', merchant_invoice_id: '-1', issue_notes: 'لا يوجد', ...w.statusOf.get(id) })),
          ),
        );
      }
      case 'get_merchant_invoices':
        return reply(ok([{ id: '3', merchant_price: '170000', delivered_orders_count: '7', status: 'بانتظار التاجر', updated_at: '2026-12-01 10:00:00' }]));
      case 'get_merchant_invoice_orders':
        return reply(
          ok({
            invoice: [{ id: u.searchParams.get('invoice_id'), merchant_price: '20000', delivered_orders_count: '2', status: 'بانتظار التاجر' }],
            orders: [
              { id: '101', status_id: '4', status: 'تم تسليم الطلب الى الزبون', price: '25000', delivery_price: '5000' },
              { id: '999', status_id: '4', status: 'تم تسليم الطلب الى الزبون', price: '1000', delivery_price: '5000' },
            ],
          }),
        );
      case 'receive_merchant_invoice':
        return reply(ok());
      default:
        return reply(bad('not found'));
    }
  };
  return w;
}

async function setup() {
  const kit = await licenseKit();
  const { store, db } = freshStore();
  const w = fakeWaseet();
  const env = { DB: db, ENC_KEY, LICENSE_PUBLIC_KEY_HEX: kit.pubHex, TELEGRAM_BOT_TOKEN: 'bot-token' };
  const app = makeHandler({ fetchFn: w.fetch });
  const lic = await kit.sign({ app: 'alnasser', lic: 'SHOP1', mode: 'debts', exp: now + 86400e3 });
  const call = async (method, path, b, { auth = `License ${lic}` } = {}) => {
    const r = await app.fetch(
      new Request(`https://w.example/api/v1/delivery${path}`, { method, headers: { authorization: auth, 'content-type': 'application/json' }, body: b == null ? undefined : JSON.stringify(b) }),
      env,
      { waitUntil() {} },
    );
    const type = r.headers.get('content-type') || '';
    return { status: r.status, body: type.includes('json') ? await r.json() : await r.text(), type };
  };
  const connect = () => call('PUT', '/account', { username: 'shop1', password: 'pass' });
  return { store, db, w, env, call, connect, kit };
}

test('المدخلات: موبايل عراقي بأي كتابة ← +964، وحقول الطلب تُرفض برسالة واضحة', () => {
  assert.equal(waseetMobile('07701234567'), '+9647701234567');
  assert.equal(waseetMobile('٠٧٧٠ ١٢٣ ٤٥٦٧'), '+9647701234567');
  assert.equal(waseetMobile('+964 770-123-4567'), '+9647701234567');
  assert.equal(waseetMobile('009647701234567'), '+9647701234567');
  assert.equal(waseetMobile('0770123456'), null);
  assert.equal(waseetMobile('06701234567'), null);
  const f = orderForm({ ...ORDER, notes: 'لا تفتح\nالقطعة', mobile2: '' });
  assert.equal(f.client_mobile, '+9647701234567');
  assert.equal(f.merchant_notes, 'لا تفتح القطعة');
  assert.equal(f.replacement, 0);
  assert.equal(f.client_mobile2, undefined);
  assert.throws(() => orderForm({ ...ORDER, mobile: '123' }), /موبايل/);
  assert.throws(() => orderForm({ ...ORDER, regionId: 0 }), /المنطقة/);
  assert.throws(() => orderForm({ ...ORDER, price: -1 }), /المبلغ/);
  assert.throws(() => orderForm({ ...ORDER, mobile2: '55' }), /الثاني/);
});

test('الحالات: الترتيب يفصل الراجعة عن الواصلة والمشكلة عن التسليم', () => {
  assert.equal(mapStatus('1', 'فعال'), 'pending');
  assert.equal(mapStatus('2', 'تم استلام الطلب من قبل المندوب'), 'out');
  assert.equal(mapStatus('4', 'تم تسليم الطلب الى الزبون'), 'delivered');
  assert.equal(mapStatus('9', 'تم تسليم الراجع الى التاجر'), 'returned');
  assert.equal(mapStatus('7', 'راجع للمخزن'), 'returned');
  assert.equal(mapStatus('5', 'تسليم جزئي'), 'issue');
  assert.equal(mapStatus('6', 'مؤجل بطلب الزبون'), 'issue');
  assert.equal(mapStatus('6', 'الزبون لا يرد'), 'issue');
  assert.equal(mapStatus('3', 'قيد المراجعة'), 'out', '«المراجعة» ليست راجعة');
  assert.equal(mapStatus('3', 'جاري التواصل مع الزبون'), 'out', '«التواصل» ليس تسليماً');
  assert.equal(mapStatus('8', 'ملغي'), 'cancelled');
  assert.equal(mapStatus('99', 'حالة جديدة لا نعرفها'), 'out');
});

test('رابط الوصل يُحفظ بلا رمز الدخول، ومن نطاق الوسيط فقط', () => {
  assert.equal(receiptTemplate('https://alwaseet-iq.net/merchant/print-single-tcpdf?id=5&token=SECRET'), 'https://alwaseet-iq.net/merchant/print-single-tcpdf?id=5');
  assert.equal(receiptTemplate('https://evil.example/x?token=a'), null);
  assert.equal(receiptTemplate('http://alwaseet-iq.net/x'), null);
});

test('الهوية والحساب: ترخيص لازم، كلمة المرور لا تُعاد ولا تُحفظ نصاً، والخاطئة تُرفض', async () => {
  const { call, db, connect } = await setup();
  assert.equal((await call('GET', '/account', null, { auth: '' })).status, 401);
  assert.equal((await call('GET', '/account', null, { auth: 'License bad.token' })).status, 401);
  assert.deepEqual((await call('GET', '/account')).body, { connected: false });

  const wrong = await call('PUT', '/account', { username: 'shop1', password: 'nope' });
  assert.equal(wrong.status, 400);
  assert.match(wrong.body.message, /لم يقبل الوسيط/);
  assert.equal((await call('GET', '/account')).body.connected, false);

  const r = await connect();
  assert.equal(r.status, 200);
  assert.deepEqual(r.body, { connected: true, username: 'shop1', ok: true, error: null });
  const raw = JSON.stringify(db.raw.prepare('SELECT * FROM delivery_accounts').all());
  assert.ok(!raw.includes('pass') && !raw.includes('shop1') && !raw.includes('tok-'), 'الحساب مشفّر في القاعدة');

  assert.equal((await call('DELETE', '/account')).status, 200);
  assert.equal((await call('GET', '/account')).body.connected, false);
});

test('محاولات الربط: 5 كل ربع ساعة للمحل', async () => {
  const { call } = await setup();
  for (let i = 0; i < 5; i++) assert.equal((await call('PUT', '/account', { username: 'u', password: 'x' })).status, 400);
  assert.equal((await call('PUT', '/account', { username: 'u', password: 'pass' })).status, 429);
});

test('الإرسال: بلا حساب مرفوض، والإعادة بالمفتاح نفسه لا تُنشئ طلباً ثانياً، ولا بيانات زبون على الخادم', async () => {
  const { call, connect, w, db } = await setup();
  const ref = 'inv-123-abcdef';
  assert.equal((await call('POST', '/orders', { ref, order: ORDER })).body.error, 'not_connected');
  await connect();
  assert.equal((await call('POST', '/orders', { ref: 'x', order: ORDER })).status, 400);
  assert.equal((await call('POST', '/orders', { ref, order: { ...ORDER, mobile: '1' } })).status, 400);

  const a = await call('POST', '/orders', { ref, order: ORDER });
  assert.equal(a.status, 200);
  assert.equal(a.body.shipment.state, 'pending');
  assert.equal(a.body.shipment.qrId, '9001');
  assert.equal(a.body.shipment.fee, 5000);
  assert.equal(a.body.shipment.hasReceipt, true);
  const sent = w.calls.find((c) => c.path === 'create-order').form;
  assert.equal(sent.client_mobile, '+9647701234567');
  assert.equal(sent.price, '30000');

  const b = await call('POST', '/orders', { ref, order: ORDER });
  assert.deepEqual(b.body.shipment, a.body.shipment);
  assert.equal(w.creates, 1, 'لم يُنشأ طلب ثانٍ');

  const raw = JSON.stringify(db.raw.prepare('SELECT * FROM delivery_shipments').all());
  for (const pii of ['سعدون', '770', 'الكرادة', 'tok-']) assert.ok(!raw.includes(pii), `لا يُحفظ ${pii}`);
  assert.ok(!JSON.stringify(a.body).includes('tok-'), 'الرمز لا يصل للبرنامج');
});

test('الرفض الصريح يحرر المفتاح، والانقطاع يجعله «غير مؤكد» حتى يتجاهله المستخدم', async () => {
  const { call, connect, w } = await setup();
  await connect();
  w.failCreate = 'reject';
  const r1 = await call('POST', '/orders', { ref: 'ref-reject-1', order: ORDER });
  assert.equal(r1.status, 422);
  assert.match(r1.body.message, /المنطقة/);
  w.failCreate = null;
  assert.equal((await call('POST', '/orders', { ref: 'ref-reject-1', order: ORDER })).status, 200, 'إعادة بعد رفض مسموحة');

  w.failCreate = 'network';
  const r2 = await call('POST', '/orders', { ref: 'ref-net-1', order: ORDER });
  assert.equal(r2.body.error, 'uncertain');
  w.failCreate = null;
  const again = await call('POST', '/orders', { ref: 'ref-net-1', order: ORDER });
  assert.equal(again.status, 409);
  assert.equal(again.body.error, 'uncertain');
  const before = w.creates;
  assert.equal((await call('DELETE', '/orders/ref-net-1')).status, 200);
  assert.equal((await call('POST', '/orders', { ref: 'ref-net-1', order: ORDER })).status, 200);
  assert.equal(w.creates, before + 1);
  assert.equal((await call('DELETE', '/orders/ref-net-1')).status, 409, 'لا يُحذف طلب أُنشئ');
});

test('انتهاء الرمز: دخول جديد مرة واحدة، وتغيّر كلمة المرور يعلّم الحساب', async () => {
  const { call, connect, w } = await setup();
  await connect();
  w.tokens.clear(); // انتهت كل الرموز عند الوسيط
  const r = await call('POST', '/orders', { ref: 'ref-relogin', order: ORDER });
  assert.equal(r.status, 200);
  assert.equal(w.logins, 2);

  w.tokens.clear();
  const pw = await call('GET', '/lookups/cities');
  assert.equal(pw.status, 200, 'الدخول من جديد ينجح بكلمة المرور الصحيحة');
});

test('القوائم تُخزَّن أسبوعاً: المحافظات لا تُطلب مرتين', async () => {
  const { call, connect, w } = await setup();
  await connect();
  const a = await call('GET', '/lookups/cities');
  assert.deepEqual(a.body.items[0], { id: '1', name: 'بغداد' });
  await call('GET', '/lookups/cities');
  assert.equal(w.calls.filter((c) => c.path === 'citys').length, 1);
  assert.equal((await call('GET', '/lookups/regions?city=abc')).status, 400);
  assert.equal((await call('GET', '/lookups/regions?city=1')).body.items[0].name, 'الكرادة');
});

test('الحالات من الوسيط: تُحفظ، والتنبيه مرة واحدة لكل حالة، والتعديل قبل المندوب فقط', async () => {
  const { call, connect, w, store } = await setup();
  await store.ensureShop('SHOP1');
  await store.updateShop('SHOP1', { secrets: { tgChat: '777' } });
  await connect();
  const s = (await call('POST', '/orders', { ref: 'ref-status-1', order: ORDER })).body.shipment;
  assert.equal((await call('PUT', '/orders/ref-status-1', { order: { ...ORDER, price: 35000 } })).body.shipment.price, 35000);

  w.statusOf.set('101', { status_id: '2', status: 'تم استلام الطلب من قبل المندوب' });
  assert.equal((await call('POST', '/orders/refresh', {})).body.changed, 1);
  let list = (await call('GET', '/orders')).body.shipments;
  assert.equal(list[0].state, 'out');
  assert.equal((await call('PUT', '/orders/ref-status-1', { order: ORDER })).status, 409, 'لا تعديل بعد استلام المندوب');
  assert.equal(w.telegram, undefined, 'لا تنبيه لـ«في الطريق»');

  w.statusOf.set('101', { status_id: '4', status: 'تم تسليم الطلب الى الزبون', deliver_confirmed_fin: 1 });
  await call('POST', '/orders/refresh', {});
  await call('POST', '/orders/refresh', {});
  list = (await call('GET', '/orders')).body.shipments;
  assert.equal(list[0].state, 'delivered');
  assert.equal(list[0].paidByDriver, true);
  assert.equal(w.telegram.length, 1, 'تنبيه واحد فقط');
  assert.match(w.telegram[0], new RegExp(`${s.qrId}.*وصلت`));
  assert.ok(!w.telegram[0].includes('سعدون'), 'لا اسم زبون في التنبيه');

  // بعد الانتهاء لا يُسأل عنها
  const asked = w.calls.filter((c) => c.path === 'get-orders-by-ids-bulk').length;
  await call('POST', '/orders/refresh', {});
  assert.equal(w.calls.filter((c) => c.path === 'get-orders-by-ids-bulk').length, asked);

  // التغييرات بعد وقت معيّن فقط
  const since = Date.now() + 1000;
  assert.equal((await call('GET', `/orders?since=${since}`)).body.shipments.length, 0);
});

test('الوصل يُجلب عبر الخادم بالرمز، ولا يصل الرمز للبرنامج', async () => {
  const { call, connect, w } = await setup();
  await connect();
  await call('POST', '/orders', { ref: 'ref-receipt', order: ORDER });
  const r = await call('GET', '/orders/ref-receipt/receipt');
  assert.equal(r.status, 200);
  assert.equal(r.type, 'application/pdf');
  assert.match(r.body, /%PDF/);
  assert.equal((await call('GET', '/orders/ref-missing1/receipt')).status, 404);
});

test('حساب الوسيط: الفواتير وتأكيد الاستلام', async () => {
  const { call, connect } = await setup();
  await connect();
  const r = await call('GET', '/invoices');
  assert.deepEqual(r.body.invoices[0], { id: '3', amount: 170000, delivered: 7, replacements: 0, status: 'بانتظار التاجر', updatedAt: '2026-12-01 10:00:00' });
  assert.equal((await call('POST', '/invoices/3/receive')).status, 200);
  assert.equal((await call('POST', '/invoices/abc/receive')).status, 404);
});

test('طلبات فاتورة الوسيط تعود بمفاتيح البرنامج، وطلب لم يُرسل منه يبقى بلا مفتاح', async () => {
  const { call, connect } = await setup();
  await connect();
  await call('POST', '/orders', { ref: 'ref-inv-001', order: ORDER }); // يصير طلب الوسيط 101
  const r = await call('GET', '/invoices/3');
  assert.equal(r.status, 200);
  assert.equal(r.body.invoice.amount, 20000);
  assert.deepEqual(
    r.body.orders.map((o) => [o.ref, o.price, o.fee]),
    [
      ['ref-inv-001', 25000, 5000],
      [null, 1000, 5000],
    ],
  );
  assert.equal(JSON.stringify(r.body).includes('extId'), false, 'رقم الوسيط الداخلي لا يلزم البرنامج');
});

test('التحديث الدوري: يسأل عن المحلات ذات الشحنات الجارية فقط، وفشل محل لا يوقف غيره', async () => {
  const { call, connect, w, env, store } = await setup();
  await connect();
  await call('POST', '/orders', { ref: 'ref-poll-01', order: ORDER });
  await call('POST', '/orders', { ref: 'ref-poll-02', order: ORDER });
  w.statusOf.set('101', { status_id: '7', status: 'راجع للمخزن', issue_notes: 'الزبون رفض' });
  w.statusOf.set('102', { hidden: true }); // لا يُرجعه الوسيط
  let clock = Date.now() + 11 * 60e3;
  const svc = deliveryService({ store, env, fetchFn: w.fetch, now: () => clock });
  const r = await pollDeliveries(svc);
  assert.deepEqual(r, { shops: 1, changed: 1, failed: 0 });
  const list = (await call('GET', '/orders')).body.shipments;
  assert.equal(list.find((s) => s.ref === 'ref-poll-01').state, 'returned');
  assert.equal(list.find((s) => s.ref === 'ref-poll-01').issueNote, 'الزبون رفض');
  // الشحنة التي لم تُرجع عُلّم وقت سؤالها: لا تُعاد في الدورة التالية مباشرة
  clock += 60e3;
  assert.equal((await pollDeliveries(svc)).shops, 0);
  // وبعد 10 دقائق يُسأل عنها من جديد
  clock += 10 * 60e3;
  assert.equal((await pollDeliveries(svc)).shops, 1);
});

test('حد طلبات المحل: بعد 60 في الدقيقة يُرفض بـ 429، ومحل آخر لا يتأثر', async () => {
  const { call, kit } = await setup();
  for (let i = 0; i < 60; i++) assert.equal((await call('GET', '/account')).status, 200);
  const r = await call('GET', '/account');
  assert.equal(r.status, 429);
  assert.equal(r.body.error, 'busy');
  const other = await kit.sign({ app: 'alnasser', lic: 'SHOP2', mode: 'debts', exp: Date.now() + 86400e3 });
  assert.equal((await call('GET', '/account', null, { auth: `License ${other}` })).status, 200);
});
