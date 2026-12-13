import { test } from 'node:test';
import assert from 'node:assert/strict';
import { makeHandler } from '../src/index.js';
import { connectChannel } from '../src/channels/connect.js';
import { ENC_KEY, fakeFetch, freshStore, licenseKit, llmScript } from './helpers.js';

const APP = { appId: '1234567890', appSecret: 'f'.repeat(32), verifyToken: 'VT', webhookUrl: 'https://w.dev/webhooks/meta/s/HOOK1234', own: true };
const SU = 'EAAG_system_user_token_xxxxxxxxxxxxx';
const now = Date.parse('2026-12-12T00:00:00Z');

const dbg = (over = {}) => ({
  data: {
    app_id: '1234567890', type: 'SYSTEM_USER', is_valid: true, expires_at: 0,
    scopes: ['whatsapp_business_messaging', 'whatsapp_business_management', 'pages_messaging', 'pages_manage_metadata', 'instagram_basic', 'instagram_manage_messages'],
    granular_scopes: [
      { scope: 'whatsapp_business_management', target_ids: ['W1'] },
      { scope: 'pages_messaging', target_ids: ['P1'] },
    ],
    ...over,
  },
});
const subs = (object, fields, url = APP.webhookUrl) => ({ data: [{ object, callback_url: url, active: true, fields: fields.map((name) => ({ name })) }] });

function graph({ debug = dbg(), numbers = [{ id: 'PN1', display_phone_number: '+964 770 000 0000', verified_name: 'محل', status: 'PENDING' }], appSubs = subs('whatsapp_business_account', ['messages']), extra = [] } = {}) {
  return fakeFetch([
    ...extra,
    ['/debug_token', () => debug],
    ['/W1/phone_numbers', () => ({ data: numbers })],
    ['/PN1/register', () => ({ success: true })],
    ['/W1/subscribed_apps', () => ({ success: true })],
    ['/1234567890/subscriptions', () => appSubs],
    [/\/P1\?/, () => ({ id: 'P1', name: 'صفحة المحل', access_token: 'PAGE_TOKEN_P1', instagram_business_account: { id: 'IG1', username: 'shop' } })],
    ['/P1/subscribed_apps', () => ({ success: true })],
  ]);
}

test('واتساب: توكن فقط + PIN → اكتشاف الرقم، تفعيله، الاشتراك، فحص الويب هوك', async () => {
  const f = graph();
  const r = await connectChannel({ platform: 'whatsapp', token: SU, pin: '123456' }, APP, { fetchFn: f, now });
  assert.equal(r.ok, true, JSON.stringify(r.steps));
  assert.equal(r.externalId, 'PN1');
  assert.deepEqual(r.steps.map((s) => s.key), ['token', 'expiry', 'scopes', 'discover', 'register', 'subscribe', 'webhook']);
  const reg = f.calls.find((c) => c.url.includes('/PN1/register'));
  assert.deepEqual(reg.body, { messaging_product: 'whatsapp', pin: '123456' });
  assert.equal(reg.headers.authorization, `Bearer ${SU}`);
  const d = f.calls.find((c) => c.url.includes('debug_token'));
  assert.equal(d.headers.authorization, `Bearer 1234567890|${APP.appSecret}`, 'debug_token بتوكن التطبيق');
});

test('واتساب: رقم غير مفعّل بلا PIN → يطلب PIN ولا يستدعي التفعيل', async () => {
  const f = graph();
  const r = await connectChannel({ platform: 'whatsapp', token: SU }, APP, { fetchFn: f, now });
  assert.equal(r.ok, false);
  assert.equal(r.steps.at(-1).key, 'register');
  assert.match(r.steps.at(-1).fix, /PIN/);
  assert.ok(!f.calls.some((c) => c.url.includes('/register')));
});

test('واتساب: رقم مفعّل لا يُعاد تفعيله، ورقمان → اختيار، ورقم غريب → رفض', async () => {
  const two = [
    { id: 'PN1', display_phone_number: '+964 770 000 0000', status: 'CONNECTED' },
    { id: 'PN2', display_phone_number: '+964 780 000 0000', status: 'CONNECTED' },
  ];
  const r1 = await connectChannel({ platform: 'whatsapp', token: SU }, APP, { fetchFn: graph({ numbers: two }), now });
  assert.equal(r1.needChoice, true);
  assert.deepEqual(r1.choices.map((c) => c.id), ['PN1', 'PN2']);
  const f = graph({ numbers: two });
  const r2 = await connectChannel({ platform: 'whatsapp', token: SU, externalId: '9647800000000' }, APP, { fetchFn: f, now });
  assert.equal(r2.ok, true);
  assert.equal(r2.externalId, 'PN2', 'يقبل الرقم نفسه بدل المعرّف');
  assert.ok(!f.calls.some((c) => c.url.includes('/register')));
  const r3 = await connectChannel({ platform: 'whatsapp', token: SU, externalId: 'PN_SOMEONE_ELSE' }, APP, { fetchFn: graph({ numbers: two }), now });
  assert.equal(r3.ok, false);
  assert.equal(r3.steps.at(-1).key, 'discover');
});

test('رفض: توكن تطبيق آخر، توكن منتهٍ، صلاحيات ناقصة، توكن مؤقت', async () => {
  const other = await connectChannel({ platform: 'whatsapp', token: SU }, APP, { fetchFn: graph({ debug: dbg({ app_id: '555' }) }), now });
  assert.match(other.steps.at(-1).title, /تطبيق آخر/);
  const dead = await connectChannel({ platform: 'whatsapp', token: SU }, APP, { fetchFn: graph({ debug: dbg({ is_valid: false }) }), now });
  assert.match(dead.steps.at(-1).title, /غير صالح/);
  const scopes = await connectChannel({ platform: 'whatsapp', token: SU }, APP, { fetchFn: graph({ debug: dbg({ scopes: ['whatsapp_business_management'] }) }), now });
  assert.match(scopes.steps.at(-1).title, /whatsapp_business_messaging/);
  const soon = await connectChannel({ platform: 'whatsapp', token: SU }, APP, { fetchFn: graph({ debug: dbg({ expires_at: now / 1000 + 3600 }) }), now });
  assert.equal(soon.steps.at(-1).key, 'expiry');
  const later = await connectChannel({ platform: 'whatsapp', token: SU, pin: '123456' }, APP, { fetchFn: graph({ debug: dbg({ expires_at: now / 1000 + 50 * 86400 }) }), now });
  assert.equal(later.ok, true);
  assert.match(later.warnings[0], /50 يوماً/);
});

test('ويب هوك واتساب: رابط آخر في لوحة التطبيق → فشل مع شرح، ولا اشتراك ظاهر → تحذير فقط', async () => {
  const wrong = await connectChannel({ platform: 'whatsapp', token: SU, pin: '123456' }, APP, { fetchFn: graph({ appSubs: subs('whatsapp_business_account', ['messages'], 'https://old.example/hook') }), now });
  assert.equal(wrong.ok, false);
  assert.equal(wrong.steps.at(-1).key, 'webhook');
  const none = await connectChannel({ platform: 'whatsapp', token: SU, pin: '123456' }, APP, { fetchFn: graph({ appSubs: { data: [] } }), now });
  assert.equal(none.ok, true);
  assert.match(none.warnings.join(' '), /لم أستطع التأكد/);
});

test('فيسبوك: توكن مستخدم نظام → توكن الصفحة يُحفظ، والويب هوك يُضبط بالـ API', async () => {
  let configured = false;
  const f = graph({
    extra: [[/\/1234567890\/subscriptions/, ({ init }) => {
      if (init.method === 'POST') { configured = true; return { success: true }; }
      return configured ? subs('page', ['messages', 'message_echoes']) : { data: [] };
    }]],
  });
  const r = await connectChannel({ platform: 'facebook', token: SU }, APP, { fetchFn: f, now });
  assert.equal(r.ok, true, JSON.stringify(r.steps));
  assert.equal(r.externalId, 'P1');
  assert.equal(r.token, 'PAGE_TOKEN_P1', 'نخزن توكن الصفحة لأن الإرسال عبر /me/messages');
  const sub = f.calls.find((c) => c.url.includes('/P1/subscribed_apps'));
  assert.equal(sub.headers.authorization, 'Bearer PAGE_TOKEN_P1');
  assert.match(sub.url, /subscribed_fields=messages%2Cmessage_echoes/);
  const post = f.calls.find((c) => c.url.includes('/1234567890/subscriptions') && c.method === 'POST');
  assert.match(post.url, /callback_url=https%3A%2F%2Fw\.dev%2Fwebhooks%2Fmeta%2Fs%2FHOOK1234/);
});

test('إنستغرام: يكتشف حساب إنستغرام المربوط بالصفحة', async () => {
  const r = await connectChannel({ platform: 'instagram', token: SU }, APP, { fetchFn: graph({ appSubs: subs('instagram', ['messages']) }), now });
  assert.equal(r.ok, true, JSON.stringify(r.steps));
  assert.equal(r.externalId, 'IG1');
  assert.equal(r.label, 'إنستغرام @shop');
});

test('API: تطبيق المحل، الربط، الويب هوك الخاص، وعزل المحلات', async () => {
  const { db } = freshStore();
  const k = await licenseKit();
  const SECRET = 'a1'.repeat(16);
  const llm = llmScript([{ role: 'assistant', content: 'هلا' }]);
  const f = fakeFetch([
    ['generativelanguage', llm],
    [/graph\.facebook\.com\/v21\.0\/1234567890\?fields=id%2Cname/, () => ({ id: '1234567890', name: 'تطبيق محل' })],
    ['/debug_token', () => dbg()],
    ['/W1/phone_numbers', () => ({ data: [{ id: 'PN1', display_phone_number: '+964 770', status: 'CONNECTED' }] })],
    ['/W1/subscribed_apps', () => ({ success: true })],
    ['/1234567890/subscriptions', () => ({ data: [] })],
    ['graph.facebook.com', () => ({ messages: [{ id: 'wamid' }] })],
  ]);
  const app = makeHandler({ fetchFn: f });
  const waits = [];
  const ctx = { waitUntil: (p) => waits.push(p) };
  const envX = { DB: db, ENC_KEY, LICENSE_PUBLIC_KEY_HEX: k.pubHex };
  const call = async (method, path, body, lic) => {
    const r = await app.fetch(new Request(`https://w.dev${path}`, {
      method, headers: { authorization: `License ${lic}`, 'content-type': 'application/json' }, body: body ? JSON.stringify(body) : undefined,
    }), envX, ctx);
    return { status: r.status, json: await r.json().catch(() => null) };
  };
  const A = await k.sign({ lic: 'A', unl: ['ai'] });
  const B = await k.sign({ lic: 'B', unl: ['ai'] });
  await call('PUT', '/api/v1/settings', { ai: { models: [{ provider: 'gemini', model: 'g' }], keys: [{ provider: 'gemini', key: 'K' }] } }, A);

  assert.equal((await call('POST', '/api/v1/channels/connect', { platform: 'whatsapp', token: SU }, A)).json.steps[0].key, 'app', 'بلا تطبيق → خطوة التطبيق أولاً');
  assert.equal((await call('PUT', '/api/v1/meta-app', { appId: '1234567890', appSecret: 'short' }, A)).status, 400);
  const ma = await call('PUT', '/api/v1/meta-app', { appId: '1234567890', appSecret: SECRET }, A);
  assert.equal(ma.status, 200);
  const { webhook, verifyToken } = ma.json.metaApp;
  assert.match(webhook, /^https:\/\/w\.dev\/webhooks\/meta\/s\/[A-Za-z0-9_-]{20,}$/);
  const again = (await call('PUT', '/api/v1/meta-app', { appId: '1234567890', appSecret: SECRET }, A)).json.metaApp;
  assert.deepEqual([again.webhook, again.verifyToken], [webhook, verifyToken], 'التحديث لا يغيّر الرابط');

  const con = await call('POST', '/api/v1/channels/connect', { platform: 'whatsapp', token: SU }, A);
  assert.equal(con.json.ok, true, JSON.stringify(con.json));
  assert.equal(JSON.stringify(con.json).includes(SU), false, 'التوكن لا يعود في الرد');
  assert.equal(con.json.steps.at(-1).title, 'تم الربط');
  const st = (await call('GET', '/api/v1/status', null, A)).json;
  assert.equal(st.channels[0].external_id, 'PN1');
  assert.equal(st.metaApp.appId, '1234567890');
  assert.equal(JSON.stringify(st).includes(SECRET), false, 'السرّ لا يظهر');

  // محل آخر لا يستطيع ادعاء الرقم نفسه حتى لو أعطى معرّفه
  await call('PUT', '/api/v1/meta-app', { appId: '1234567890', appSecret: SECRET }, B);
  const steal = await call('PUT', '/api/v1/channels', { platform: 'whatsapp', externalId: 'PN1', token: SU }, B);
  assert.equal(steal.status, 409);

  // الويب هوك الخاص
  const path = new URL(webhook).pathname;
  const ok = await app.fetch(new Request(`https://w.dev${path}?hub.mode=subscribe&hub.verify_token=${verifyToken}&hub.challenge=7`), envX, ctx);
  assert.equal(await ok.text(), '7');
  const no = await app.fetch(new Request(`https://w.dev${path}?hub.mode=subscribe&hub.verify_token=x&hub.challenge=7`), envX, ctx);
  assert.equal(no.status, 403);
  assert.equal((await app.fetch(new Request('https://w.dev/webhooks/meta/s/doesnotexist1'), envX, ctx)).status, 404);

  const wa = (pn, id) => JSON.stringify({ object: 'whatsapp_business_account', entry: [{ changes: [{ value: { metadata: { phone_number_id: pn }, messages: [{ from: '9647711', id, type: 'text', text: { body: 'هلا' } }] } }] }] });
  const sign = async (raw) => {
    const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(SECRET), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
    return 'sha256=' + Buffer.from(await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(raw))).toString('hex');
  };
  const raw = wa('PN1', 'w1');
  const r = await app.fetch(new Request(`https://w.dev${path}`, { method: 'POST', body: raw, headers: { 'x-hub-signature-256': await sign(raw) } }), envX, ctx);
  assert.equal(r.status, 200);
  const bad = await app.fetch(new Request(`https://w.dev${path}`, { method: 'POST', body: raw, headers: { 'x-hub-signature-256': 'sha256=00' } }), envX, ctx);
  assert.equal(bad.status, 401);
  assert.equal((await app.fetch(new Request('https://w.dev/webhooks/meta', { method: 'POST', body: raw, headers: { 'x-hub-signature-256': await sign(raw) } }), envX, ctx)).status, 401, 'المسار العام لا يقبل سرّ المحل');
  const done = await Promise.all(waits);
  if (process.env.DBG) console.error(JSON.stringify(done), f.calls.slice(-4).map((c) => c.url));
  assert.ok(f.calls.some((c) => c.url.includes('/PN1/messages') && c.body.to === '9647711'), 'رد الوكيل خرج من رقم المحل');
});

test('عزل: ويب هوك محل B لا يحرّك قناة محل A', async () => {
  const { store } = freshStore();
  await store.putChannel('A', { platform: 'whatsapp', externalId: 'PN1', token: 'TA' });
  const { handleInbound } = await import('../src/pipeline.js');
  const r = await handleInbound({ platform: 'whatsapp', channelId: 'PN1', userId: 'U', mid: 'm1', text: 'x', urls: [], images: [] },
    { store, env: {}, fetchFn: fakeFetch([]), hookShopId: 'B', hookAppId: '1', debounceMs: 0 });
  assert.equal(r.status, 'foreign_channel');
});
