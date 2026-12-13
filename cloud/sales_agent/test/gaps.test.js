// 🛡️ سدّ الثغرات (2026-12-13): مالك الخادم يُسجَّل من أول فتح، العدّادات بعد التحقق فقط،
// التأكيد لا يعيد فتح طلب مغلق، زبون واحد لا يحجز المخزن، رمز التحقق بمقارنة ثابتة الزمن،
// معلومات الشركة (النشاط والهاتف) تصل للموظف، والروابط المختصرة تُفك حتى صفحتها الحقيقية.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { makeHandler } from '../src/index.js';
import { MAX_OPEN_ORDERS, runTool } from '../src/agent/tools.js';
import { systemPrompt } from '../src/agent/agent.js';
import { cleanSettings } from '../src/api.js';
import { verifyChallenge } from '../src/channels/meta.js';
import { resolveLink } from '../src/links.js';
import { ENC_KEY, fakeFetch, freshStore, licenseKit } from './helpers.js';

async function server(env = {}) {
  const { store, db } = freshStore();
  const kit = await licenseKit();
  const E = { DB: db, ENC_KEY, LICENSE_PUBLIC_KEY_HEX: kit.pubHex, GRAPH_VERSION: 'v21.0', ...env };
  const app = makeHandler({ fetchFn: fakeFetch([]) });
  const waits = [];
  const ctx = { waitUntil: (p) => waits.push(p) };
  const call = async (path, { lic, ...init } = {}) => {
    const headers = { ...(init.headers ?? {}), ...(lic ? { authorization: `License ${lic}` } : {}) };
    if (init.body && typeof init.body !== 'string') {
      init.body = JSON.stringify(init.body);
      headers['content-type'] = 'application/json';
    }
    const r = await app.fetch(new Request(`https://w.dev${path}`, { ...init, headers }), E, ctx);
    await Promise.all(waits.splice(0));
    return r;
  };
  return {
    store, db, call,
    owner: await kit.sign({ lic: 'OWNER1', own: 1, app: 'alnasser' }),
    owner2: await kit.sign({ lic: 'OWNER2', own: 1, app: 'alnasser' }),
    shop: await kit.sign({ lic: 'SHOP1', unl: ['ai'], app: 'alnasser' }),
  };
}

const usage = (db) => Object.fromEntries(db.raw.prepare('SELECT k, n FROM usage_daily').all().map((r) => [r.k, r.n]));

test('أول مالك يفتح قائمة المحلات يصير صاحب الخادم، فلا يقرأها أو يحذف منها مالك ثانٍ', async () => {
  const t = await server();
  assert.equal((await t.call('/api/v1/owner/shops', { lic: t.owner })).status, 200);
  for (const path of ['/api/v1/owner/shops', '/api/v1/owner/errors', '/api/v1/owner/server']) {
    assert.equal((await t.call(path, { lic: t.owner2 })).status, 403, path);
  }
  const purge = await t.call('/api/v1/owner/shops/purge', { lic: t.owner2, method: 'POST', body: { shopId: 'SHOP1', confirm: 'SHOP1' } });
  assert.equal(purge.status, 403);
  assert.equal((await t.call('/api/v1/owner/errors', { lic: t.owner })).status, 200, 'صاحبه ما زال يدخل');
});

test('OWNER_LIC يغلب التسجيل: المالك المسموح يدخل ولو فتح غيره أولاً', async () => {
  const t = await server({ OWNER_LIC: 'OWNER2' });
  assert.equal((await t.call('/api/v1/owner/shops', { lic: t.owner })).status, 403);
  assert.equal((await t.call('/api/v1/owner/shops', { lic: t.owner2 })).status, 200);
});

test('طلبات بلا توقيع أو بلا ترخيص لا تكتب في عدّاد الاستهلاك', async () => {
  const t = await server();
  const body = JSON.stringify({ object: 'page', entry: [] });
  for (let i = 0; i < 5; i++) {
    await t.call('/webhooks/meta', { method: 'POST', body, headers: { 'x-hub-signature-256': 'sha256=' + '0'.repeat(64) } });
    await t.call('/api/v1/status');
    await t.call('/oauth/meta/begin?s=nothing');
  }
  assert.deepEqual(usage(t.db), {});
  assert.equal((await t.call('/api/v1/status', { lic: t.shop })).status, 200);
  assert.equal(usage(t.db).api, 1);
});

test('تأكيد الاستلام المتأخر لا يعيد فتح طلب فُوتر أو رُفض', async () => {
  const { store, db } = freshStore();
  await store.ensureShop('S1');
  const mk = () => store.createOrder({ shopId: 'S1', convId: 'c', platform: 'facebook', customerName: 'x', phone: '07701234567', items: [{ id: 1, qty: 1 }] });
  const a = await mk();
  const b = await mk();
  await store.closeOrders('S1', [a], 'invoiced');
  await store.closeOrders('S1', [b], 'rejected');
  await store.ackOrders('S1', [a, b]);
  const st = (id) => db.raw.prepare('SELECT status FROM orders WHERE id = ?').get(id).status;
  assert.equal(st(a), 'invoiced');
  assert.equal(st(b), 'rejected');
  const c = await mk();
  await store.ackOrders('S1', [c]);
  assert.equal(st(c), 'pulled');
});

test(`زبون واحد لا يفتح أكثر من ${MAX_OPEN_ORDERS} طلبات تحجز المخزن`, async () => {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.syncCatalog('S1', { products: [{ id: 1, name: 'كوب', retail: 1000, qty: 1000 }], full: true });
  const convId = 'S1|facebook|u1';
  await store.recordInbound({ shopId: 'S1', platform: 'facebook', channelId: 'p', userId: 'u1', userName: 'زبون', text: 'هلا' });
  const ctx = { store, shopId: 'S1', settings: {}, platform: 'facebook', conv: { id: convId } };
  await runTool('save_customer_info', { name: 'علي', phone: '07701234567' }, ctx);
  for (let i = 0; i < MAX_OPEN_ORDERS; i++) {
    assert.ok((await runTool('create_order', { items: [{ id: 1, qty: 100 }] }, ctx)).orderId, `الطلب ${i + 1}`);
  }
  const extra = await runTool('create_order', { items: [{ id: 1, qty: 100 }] }, ctx);
  assert.equal(extra.orderId, undefined);
  assert.match(extra.result.error, /تنتظر تأكيد المحل/);
  // بعد فوترة أحدها يُسمح بطلب جديد
  const first = (await store.listOrders('S1'))[0].id;
  await store.closeOrders('S1', [first], 'invoiced');
  assert.ok((await runTool('create_order', { items: [{ id: 1, qty: 1 }] }, ctx)).orderId);
});

test('رمز تحقق ميتا: الصحيح فقط، ولا يُقبل رمز ناقص أو فارغ', async () => {
  const q = (tok) => new URL(`https://w.dev/webhooks/meta?hub.mode=subscribe&hub.challenge=42&hub.verify_token=${tok}`);
  assert.equal((verifyChallenge(q('abcdef'), 'abcdef')).status, 200);
  assert.equal((verifyChallenge(q('abcde'), 'abcdef')).status, 403);
  assert.equal((verifyChallenge(q(''), '')).status, 403);
});

test('النشاط وهاتف المحل (من معلومات الشركة) يُحفظان ويصلان للموظف', () => {
  const s = cleanSettings({ shopName: 'الناصر', about: 'لتجارة المواد الكهربائية', phones: 'كهربائيات: 07701234567', junk: 'x' });
  assert.deepEqual(Object.keys(s).sort(), ['about', 'phones', 'shopName']);
  const p = systemPrompt(s);
  assert.match(p, /نشاط المحل: لتجارة المواد الكهربائية/);
  assert.match(p, /هاتف المحل: كهربائيات: 07701234567/);
});

test('رابط مشاركة فيسبوك المختصر يُفك حتى المنشور (معرّف رقمي أو pfbid)، وإن رفض HEAD يُجرَّب GET', async () => {
  const hops = fakeFetch([
    [/share\/r\/AAA/, () => new Response(null, { status: 302, headers: { location: 'https://www.facebook.com/reel/1234567890' } })],
    [/share\/p\/BBB/, ({ init }) => (init.method === 'HEAD'
      ? new Response(null, { status: 405 })
      : new Response(null, { status: 301, headers: { location: 'https://www.facebook.com/alnasser/posts/pfbid0abcdefghijklmnop' } }))],
    [/share\/p\/CCC/, () => new Response('<html><head><meta property="og:url" content="https://www.facebook.com/alnasser/posts/pfbid0zzzzzzzzzzzzzz"></head></html>', { status: 200, headers: { 'content-type': 'text/html' } })],
    [/share\/p\/DDD/, () => new Response('login', { status: 200, headers: { 'content-type': 'text/html' } })],
  ]);
  assert.deepEqual(await resolveLink('https://www.facebook.com/share/r/AAA/', hops), { key: 'facebook:1234567890', url: 'https://www.facebook.com/reel/1234567890' });
  assert.deepEqual(await resolveLink('https://www.facebook.com/share/p/BBB/', hops), { key: 'facebookpfbid:pfbid0abcdefghijklmnop', url: 'https://www.facebook.com/alnasser/posts/pfbid0abcdefghijklmnop' });
  assert.equal((await resolveLink('https://www.facebook.com/share/p/CCC/', hops)).key, 'facebookpfbid:pfbid0zzzzzzzzzzzzzz');
  // لم يُفك: يبقى مفتاح المشاركة نفسه (يطابق رابطاً حفظه صاحب المحل بنفسه)
  assert.equal((await resolveLink('https://www.facebook.com/share/p/DDD/', hops)).key, 'facebookshare:DDD');
  // لا يتبع تحويلاً إلى موقع غريب
  const evil = fakeFetch([[/share\/r\/EEE/, () => new Response(null, { status: 302, headers: { location: 'https://evil.example/x' } })]]);
  assert.equal((await resolveLink('https://www.facebook.com/share/r/EEE/', evil)).key, 'facebookshare:EEE');
});
