import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { makeHandler } from '../src/index.js';
import { handleInbound } from '../src/pipeline.js';
import { dialogUrl, parseSignedRequest } from '../src/channels/fblogin.js';
import { ENC_KEY, fakeFetch, freshStore, licenseKit } from './helpers.js';

const SECRET = 'e'.repeat(32);
const ALL_SCOPES = ['pages_show_list', 'pages_manage_metadata', 'pages_messaging', 'instagram_basic', 'instagram_manage_messages', 'business_management'];

function meta({ scopes = ALL_SCOPES, pages } = {}) {
  return fakeFetch([
    [/oauth\/access_token\?.*grant_type=fb_exchange_token/, () => ({ access_token: 'LONG_USER', token_type: 'bearer', expires_in: 5183944 })],
    [/oauth\/access_token\?.*code=CODE1/, () => ({ access_token: 'SHORT_USER', token_type: 'bearer', expires_in: 3600 })],
    ['oauth/access_token', () => new Response(JSON.stringify({ error: { message: 'bad code' } }), { status: 400 })],
    ['/debug_token', () => ({ data: { app_id: '777', is_valid: true, user_id: 'FBU1', scopes } })],
    ['/me/accounts', () => ({
      data: pages ?? [
        { id: 'P1', name: 'صفحة المحل', access_token: 'PAGE_TOKEN_P1', tasks: ['MODERATE', 'MESSAGING'], instagram_business_account: { id: 'IG1', username: 'shop' } },
        { id: 'P2', name: 'صفحة ثانية', access_token: 'PAGE_TOKEN_P2', tasks: ['ANALYZE'] },
      ],
    })],
    ['/P1/subscribed_apps', () => ({ success: true })],
  ]);
}

async function setup(opts = {}) {
  const { store, db } = freshStore();
  const kit = await licenseKit();
  const env = { DB: db, ENC_KEY, LICENSE_PUBLIC_KEY_HEX: kit.pubHex, GRAPH_VERSION: 'v21.0', META_APP_ID: '777', META_APP_SECRET: SECRET, ...opts.env };
  const f = opts.fetch ?? meta(opts);
  const app = makeHandler({ fetchFn: f });
  const ctx = { waitUntil() {} };
  const lic = await kit.sign({ lic: 'S1', own: 1, app: 'alnasser' });
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر' } });
  const call = (path, init = {}) => app.fetch(new Request(`https://w.dev${path}`, init), env, ctx);
  return { store, env, f, call, lic, kit };
}

const cookieOf = (res) => res.headers.get('set-cookie').split(';')[0];
const form = (o) => new URLSearchParams(o);

/** البرنامج يبدأ ← المتصفح يفتح begin ← فيسبوك يعيد بالكود. يعيد HTML صفحة الاختيار. */
async function toPicker(t) {
  const start = await t.call('/api/v1/fb-login/start', { method: 'POST', headers: { authorization: `License ${t.lic}` } });
  assert.equal(start.status, 200);
  const { url } = await start.json();
  const s = new URL(url).searchParams.get('s');
  const begin = await t.call(new URL(url).pathname + new URL(url).search);
  assert.equal(begin.status, 302);
  const cookie = cookieOf(begin);
  const cb = await t.call(`/oauth/meta/callback?code=CODE1&state=${s}`, { headers: { cookie } });
  const html = await cb.text();
  const csrf = html.match(/name="csrf" value="([^"]+)"/)?.[1];
  return { s, cookie, cb, html, csrf, begin };
}

test('dialogUrl: config_id بدل scope عند وجوده', () => {
  const a = new URL(dialogUrl({ appId: '777', redirectUri: 'https://w.dev/oauth/meta/callback', state: 'S', graph: 'v21.0' }));
  assert.equal(a.origin + a.pathname, 'https://www.facebook.com/v21.0/dialog/oauth');
  assert.match(a.searchParams.get('scope'), /instagram_manage_messages/);
  assert.equal(a.searchParams.get('response_type'), 'code');
  const b = new URL(dialogUrl({ appId: '777', redirectUri: 'x', state: 'S', configId: '123' }));
  assert.equal(b.searchParams.get('config_id'), '123');
  assert.equal(b.searchParams.get('scope'), null);
});

test('المسار الكامل: زر ← فيسبوك ← اختيار الصفحة ← ماسنجر وإنستغرام مربوطان', async () => {
  const t = await setup();
  const { s, cookie, cb, html, csrf, begin } = await toPicker(t);

  const to = new URL(begin.headers.get('location'));
  assert.equal(to.searchParams.get('state'), s);
  assert.equal(to.searchParams.get('redirect_uri'), 'https://w.dev/oauth/meta/callback');
  assert.match(begin.headers.get('set-cookie'), /HttpOnly; SameSite=Lax/);

  assert.equal(cb.status, 200);
  assert.match(html, /محل الناصر/, 'يعرض اسم المحل الذي ستُربط به الصفحة');
  assert.match(html, /صفحة المحل/);
  assert.match(html, /@shop/);
  assert.doesNotMatch(html, /PAGE_TOKEN|LONG_USER/, 'لا توكن في الصفحة');
  const ex = t.f.calls.find((c) => c.url.includes('code=CODE1'));
  assert.match(ex.url, /redirect_uri=https%3A%2F%2Fw.dev%2Foauth%2Fmeta%2Fcallback/);
  assert.ok(!ex.headers.authorization, 'تبديل الكود بلا توكن في الرأس');

  const res = await t.call('/oauth/meta/link', { method: 'POST', headers: { cookie }, body: form({ s, csrf, page: 'P1', facebook: '1', instagram: '1' }) });
  const out = await res.text();
  assert.equal(res.status, 200, out);
  assert.match(out, /تم الربط/);

  const sub = t.f.calls.find((c) => c.url.includes('/P1/subscribed_apps'));
  assert.equal(sub.method, 'POST');
  assert.equal(sub.headers.authorization, 'Bearer PAGE_TOKEN_P1');
  assert.match(sub.url, /subscribed_fields=messages%2Cmessage_echoes/);

  const fb = await t.store.channelFor('facebook', 'P1');
  const ig = await t.store.channelFor('instagram', 'IG1');
  assert.equal(fb.shopId, 'S1');
  assert.equal(fb.token, 'PAGE_TOKEN_P1');
  assert.equal(fb.appId, '777');
  assert.equal(ig.token, 'PAGE_TOKEN_P1', 'إنستغرام يرسل بتوكن الصفحة المربوطة');
  const raw = t.env.DB.raw.prepare('SELECT linked_by, token_enc FROM channels WHERE external_id = ?').get('IG1');
  assert.equal(raw.linked_by, 'FBU1');
  assert.doesNotMatch(raw.token_enc, /PAGE_TOKEN/, 'التوكن مشفّر');
  const sess = t.env.DB.raw.prepare('SELECT stage, data_enc FROM fb_logins WHERE id = ?').get(s);
  assert.deepEqual({ ...sess }, { stage: 'done', data_enc: null }, 'تُمسح توكنات كل الصفحات بعد الانتهاء');

  const again = await t.call('/oauth/meta/link', { method: 'POST', headers: { cookie }, body: form({ s, csrf, page: 'P1', facebook: '1' }) });
  assert.equal(again.status, 400, 'الجلسة لا تُستعمل مرتين');
});

test('الحماية: رابط البداية مرة واحدة، والعودة بلا كوكي أو بـ CSRF خاطئ مرفوضة', async () => {
  const t = await setup();
  const start = await (await t.call('/api/v1/fb-login/start', { method: 'POST', headers: { authorization: `License ${t.lic}` } })).json();
  const path = new URL(start.url).pathname + new URL(start.url).search;
  const s = new URL(start.url).searchParams.get('s');
  const first = await t.call(path);
  assert.equal(first.status, 302);
  assert.equal((await t.call(path)).status, 400, 'رابط البداية لا يُفتح مرتين');

  const noCookie = await t.call(`/oauth/meta/callback?code=CODE1&state=${s}`);
  assert.equal(noCookie.status, 400, 'متصفح آخر غير الذي بدأ');
  assert.ok(!t.f.calls.some((c) => c.url.includes('oauth/access_token')), 'لا تبديل للكود قبل التحقق');

  const t2 = await setup();
  const p = await toPicker(t2);
  const bad = await t2.call('/oauth/meta/link', { method: 'POST', headers: { cookie: p.cookie }, body: form({ s: p.s, csrf: 'x'.repeat(32), page: 'P1', facebook: '1' }) });
  assert.equal(bad.status, 400);
  const otherCookie = await t2.call('/oauth/meta/link', { method: 'POST', headers: { cookie: '__Host-alnasser_fbl=' + 'z'.repeat(32) }, body: form({ s: p.s, csrf: p.csrf, page: 'P1', facebook: '1' }) });
  assert.equal(otherCookie.status, 400);
  assert.equal(await t2.store.channelFor('facebook', 'P1'), null);

  assert.equal((await t.call('/api/v1/fb-login/start', { method: 'POST' })).status, 401, 'البداية تحتاج ترخيص البرنامج');
});

test('ألغى الدخول في فيسبوك، أو لم يمنح صلاحية الرسائل → رسالة واضحة ولا ربط', async () => {
  const t = await setup();
  const start = await (await t.call('/api/v1/fb-login/start', { method: 'POST', headers: { authorization: `License ${t.lic}` } })).json();
  const s = new URL(start.url).searchParams.get('s');
  const cookie = cookieOf(await t.call(new URL(start.url).pathname + new URL(start.url).search));
  const r = await t.call(`/oauth/meta/callback?error=access_denied&state=${s}`, { headers: { cookie } });
  assert.match(await r.text(), /أُلغي الربط/);

  const t2 = await setup({ scopes: ['pages_show_list', 'pages_manage_metadata', 'instagram_basic'] });
  const p = await toPicker(t2);
  const res = await t2.call('/oauth/meta/link', { method: 'POST', headers: { cookie: p.cookie }, body: form({ s: p.s, csrf: p.csrf, page: 'P1', facebook: '1' }) });
  assert.equal(res.status, 400);
  assert.match(await res.text(), /الرد على رسائل الصفحة.*pages_messaging/s);
  assert.ok(!t2.f.calls.some((c) => c.url.includes('subscribed_apps')));
  assert.equal(await t2.store.channelFor('facebook', 'P1'), null);
});

test('صفحة بلا إنستغرام، وقناة مربوطة بمحل آخر', async () => {
  const t = await setup({
    pages: [{ id: 'P1', name: 'صفحة', access_token: 'PAGE_TOKEN_P1', tasks: ['MODERATE'] }],
  });
  await t.store.ensureShop('S2');
  await t.store.putChannel('S2', { platform: 'facebook', externalId: 'P1', token: 'OTHER' });
  const p = await toPicker(t);
  assert.match(p.html, /لا يوجد حساب إنستغرام/);
  const res = await t.call('/oauth/meta/link', { method: 'POST', headers: { cookie: p.cookie }, body: form({ s: p.s, csrf: p.csrf, page: 'P1', facebook: '1' }) });
  assert.equal(res.status, 400);
  assert.match(await res.text(), /مربوطة بمحل آخر/);
  assert.equal((await t.store.channelFor('facebook', 'P1')).shopId, 'S2', 'لا تُسرق قناة محل آخر');
});

test('رسالة echo من تطبيقنا على قناة الطريقة الثالثة لا تُحسب رداً بشرياً', async () => {
  const { store } = freshStore();
  await store.ensureShop('S1');
  await store.putChannel('S1', { platform: 'instagram', externalId: 'IG1', token: 'PT', appId: '777' });
  await store.recordInbound({ shopId: 'S1', platform: 'instagram', channelId: 'IG1', userId: 'U1', text: 'هلا' });
  const env = { GRAPH_VERSION: 'v21.0', META_APP_ID: '999' }; // تطبيق آخر في المتغيرات: القناة تعرف تطبيقها
  const mine = await handleInbound({ platform: 'instagram', channelId: 'IG1', userId: 'U1', mid: 'e1', text: 'ردنا', urls: [], images: [], echo: true, echoAppId: '777' }, { store, env });
  assert.equal(mine.status, 'own_echo');
  const human = await handleInbound({ platform: 'instagram', channelId: 'IG1', userId: 'U1', mid: 'e2', text: 'رد صاحب المحل', urls: [], images: [], echo: true }, { store, env });
  assert.equal(human.status, 'human_took_over');
});

function signedRequest(payload, secret = SECRET) {
  const p = Buffer.from(JSON.stringify(payload)).toString('base64url');
  const sig = createHmac('sha256', secret).update(p).digest('base64url');
  return `${sig}.${p}`;
}

test('حذف البيانات بطلب ميتا: توقيع صحيح يحذف قنوات ذلك المستخدم فقط، ويعيد رابط الحالة', async () => {
  const t = await setup();
  await t.store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'T', appId: '777', linkedBy: 'FBU1' });
  await t.store.putChannel('S1', { platform: 'facebook', externalId: 'P9', token: 'T', appId: '777', linkedBy: 'FBU2' });
  assert.equal(await parseSignedRequest(signedRequest({ algorithm: 'HMAC-SHA256', user_id: 'FBU1' }, 'wrong'), SECRET), null);

  const bad = await t.call('/oauth/meta/data-deletion', { method: 'POST', body: form({ signed_request: signedRequest({ algorithm: 'HMAC-SHA256', user_id: 'FBU1' }, 'wrong') }) });
  assert.equal(bad.status, 400);
  const res = await t.call('/oauth/meta/data-deletion', { method: 'POST', body: form({ signed_request: signedRequest({ algorithm: 'HMAC-SHA256', user_id: 'FBU1' }) }) });
  const j = await res.json();
  assert.ok(j.confirmation_code);
  assert.match(j.url, /^https:\/\/w\.dev\/oauth\/meta\/deletion-status\?code=/);
  assert.equal(await t.store.channelFor('facebook', 'P1'), null);
  assert.ok(await t.store.channelFor('facebook', 'P9'), 'قنوات المستخدمين الآخرين باقية');
  const st = await t.call(new URL(j.url).pathname + new URL(j.url).search);
  assert.match(await st.text(), /حُذفت 1 قناة/);
});

test('غير مفعّل على الخادم بلا META_APP_ID: البرنامج يحصل على رسالة واضحة', async () => {
  const t = await setup({ env: { META_APP_ID: '', META_APP_SECRET: '' } });
  const r = await t.call('/api/v1/fb-login/start', { method: 'POST', headers: { authorization: `License ${t.lic}` } });
  assert.equal(r.status, 503);
  const st = await (await t.call('/api/v1/status', { headers: { authorization: `License ${t.lic}` } })).json();
  assert.equal(st.fbLogin, false);
});
