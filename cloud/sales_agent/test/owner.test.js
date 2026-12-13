// 👑 شاشة «الخادم» لحساب المالك: التحقق على الخادم، رمز التحقق التلقائي، حفظ تطبيق ميتا مشفّراً، وعدّاد الاستهلاك.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';
import { makeHandler } from '../src/index.js';
import { ENC_KEY, fakeFetch, freshStore, licenseKit } from './helpers.js';

const SECRET = 'f'.repeat(32);

function metaFake() {
  return fakeFetch([
    [/graph\.facebook\.com\/v21\.0\/1234567890123(\?|$)/, ({ init }) => (init.headers?.authorization === `Bearer 1234567890123|${SECRET}`
      ? { id: '1234567890123', name: 'alnsser' }
      : new Response(JSON.stringify({ error: { message: 'Invalid OAuth access token' } }), { status: 400 }))],
  ]);
}

async function setup(env = {}) {
  const { store, db } = freshStore();
  const kit = await licenseKit();
  const E = { DB: db, ENC_KEY, LICENSE_PUBLIC_KEY_HEX: kit.pubHex, GRAPH_VERSION: 'v21.0', DAILY_LLM_CAP: '1500', ...env };
  const f = metaFake();
  const app = makeHandler({ fetchFn: f });
  const waits = [];
  const ctx = { waitUntil: (p) => waits.push(p) };
  const owner = await kit.sign({ lic: 'OWNER1', own: 1, app: 'alnasser' });
  const owner2 = await kit.sign({ lic: 'OWNER2', own: 1, app: 'alnasser' });
  const shop = await kit.sign({ lic: 'SHOP1', unl: ['ai'], app: 'alnasser' });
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
  return { store, call, owner, owner2, shop, env: E, f };
}

test('شاشة الخادم: محل عادي يُرفض على الخادم (403) حتى لو أرسل الطلب يدوياً', async () => {
  const t = await setup();
  const r = await t.call('/api/v1/owner/server', { lic: t.shop });
  assert.equal(r.status, 403);
  assert.equal((await r.json()).error, 'not_owner');
});

test('شاشة الخادم: المالك يرى ما يلصقه في ميتا، ورمز تحقق يُنشأ مرة واحدة ويعمل مع ميتا', async () => {
  const t = await setup();
  const a = await (await t.call('/api/v1/owner/server', { lic: t.owner })).json();
  assert.equal(a.paste.callbackUrl, 'https://w.dev/webhooks/meta');
  assert.equal(a.paste.oauthRedirectUri, 'https://w.dev/oauth/meta/callback');
  assert.match(a.paste.verifyToken, /^[A-Za-z0-9_-]{30,}$/);
  assert.equal(a.meta.ready, false);
  assert.equal(a.limits.workers.requestsPerDay, 100000);
  assert.deepEqual(a.paste.fields.page, ['messages', 'message_echoes', 'feed']);
  const b = await (await t.call('/api/v1/owner/server', { lic: t.owner })).json();
  assert.equal(b.paste.verifyToken, a.paste.verifyToken, 'الرمز ثابت بين الزيارات');

  const ok = await t.call(`/webhooks/meta?hub.mode=subscribe&hub.verify_token=${a.paste.verifyToken}&hub.challenge=4242`);
  assert.equal(ok.status, 200);
  assert.equal(await ok.text(), '4242');
  const bad = await t.call('/webhooks/meta?hub.mode=subscribe&hub.verify_token=wrong&hub.challenge=1');
  assert.equal(bad.status, 403);
});

test('حفظ تطبيق ميتا: يُفحص عند ميتا، يُحفظ مشفّراً، لا يُعاد السرّ أبداً، ويفعّل زر الربط', async () => {
  const t = await setup();
  const st0 = await (await t.call('/api/v1/status', { lic: t.shop })).json();
  assert.equal(st0.fbLogin, false);

  const bad = await t.call('/api/v1/owner/meta-app', { lic: t.owner, method: 'PUT', body: { appId: '1234567890123', appSecret: 'a'.repeat(32) } });
  assert.equal(bad.status, 400, 'سرّ خاطئ تردّه ميتا');

  const r = await t.call('/api/v1/owner/meta-app', { lic: t.owner, method: 'PUT', body: { appId: '1234567890123', appSecret: SECRET, configId: '123456789' } });
  const txt = await r.text();
  assert.equal(r.status, 200, txt);
  assert.ok(!txt.includes(SECRET), 'السرّ لا يظهر في الرد');
  const j = JSON.parse(txt);
  assert.equal(j.meta.ready, true);
  assert.equal(j.meta.source, 'owner');
  assert.equal(j.meta.configId, '123456789');

  const raw = t.store.db.raw.prepare('SELECT v_enc FROM server_config').get().v_enc;
  assert.ok(!raw.includes(SECRET) && raw.startsWith('v1.'), 'مشفّر في القاعدة');

  const view = await (await t.call('/api/v1/owner/server', { lic: t.owner })).text();
  assert.ok(!view.includes(SECRET));

  // المحل العادي يرى الزر الآن، والنافذة تستعمل Configuration ID المحفوظ
  const st = await (await t.call('/api/v1/status', { lic: t.shop })).json();
  assert.equal(st.fbLogin, true);
  const start = await (await t.call('/api/v1/fb-login/start', { lic: t.shop, method: 'POST' })).json();
  const begin = await t.call(new URL(start.url).pathname + new URL(start.url).search);
  assert.equal(begin.status, 302);
  const to = new URL(begin.headers.get('location'));
  assert.equal(to.searchParams.get('client_id'), '1234567890123');
  assert.equal(to.searchParams.get('config_id'), '123456789');

  // تحديث بلا سرّ = يبقى السرّ المحفوظ
  const upd = await t.call('/api/v1/owner/meta-app', { lic: t.owner, method: 'PUT', body: { appId: '1234567890123', appSecret: '', configId: '' } });
  assert.equal(upd.status, 200);
  assert.equal((await upd.json()).meta.configId, null);
});

test('الويب هوك العام يتحقق بتوقيع السرّ المحفوظ من الشاشة، ويُعدّ الموقَّع فقط في الاستهلاك اليومي', async () => {
  const t = await setup();
  await t.call('/api/v1/owner/meta-app', { lic: t.owner, method: 'PUT', body: { appId: '1234567890123', appSecret: SECRET } });
  const body = JSON.stringify({ object: 'page', entry: [] });
  const sig = 'sha256=' + createHmac('sha256', SECRET).update(body).digest('hex');
  const ok = await t.call('/webhooks/meta', { method: 'POST', body, headers: { 'x-hub-signature-256': sig } });
  assert.equal(ok.status, 200);
  const forged = await t.call('/webhooks/meta', { method: 'POST', body, headers: { 'x-hub-signature-256': 'sha256=' + '0'.repeat(64) } });
  assert.equal(forged.status, 401);
  const v = await (await t.call('/api/v1/owner/server', { lic: t.owner })).json();
  const today = v.usage.days.find((d) => d.day === v.usage.today);
  // المزيّف لا يكتب في القاعدة (لا يستنزف حد الكتابة اليومي)
  assert.equal(today.webhook, 1);
  assert.ok(today.api >= 2);
  assert.equal(v.usage.requestsToday, today.total);
});

test('مالك ثانٍ لا يقرأ ولا يغيّر إعداد خادم سجّله مالك آخر', async () => {
  const t = await setup();
  await t.call('/api/v1/owner/server', { lic: t.owner });
  const r = await t.call('/api/v1/owner/server', { lic: t.owner2 });
  assert.equal(r.status, 403);
  const w = await t.call('/api/v1/owner/meta-app', { lic: t.owner2, method: 'PUT', body: { appId: '1234567890123', appSecret: SECRET } });
  assert.equal(w.status, 403);
});

test('OWNER_LIC يقصر الشاشة على ترخيص محدد', async () => {
  const t = await setup({ OWNER_LIC: 'OWNER2' });
  assert.equal((await t.call('/api/v1/owner/server', { lic: t.owner })).status, 403);
  assert.equal((await t.call('/api/v1/owner/server', { lic: t.owner2 })).status, 200);
});

test('أسرار Cloudflare تغلب: الشاشة تعرض مصدرها وترفض الكتابة فوقها', async () => {
  const t = await setup({ META_APP_ID: '777', META_APP_SECRET: 'e'.repeat(32), META_VERIFY_TOKEN: 'vt-env' });
  const v = await (await t.call('/api/v1/owner/server', { lic: t.owner })).json();
  assert.equal(v.meta.source, 'env');
  assert.equal(v.paste.verifyToken, 'vt-env');
  const w = await t.call('/api/v1/owner/meta-app', { lic: t.owner, method: 'PUT', body: { appId: '1234567890123', appSecret: SECRET } });
  assert.equal(w.status, 409);
});

test('رمز تحقق جديد: القديم يتوقف فوراً', async () => {
  const t = await setup();
  const old = (await (await t.call('/api/v1/owner/server', { lic: t.owner })).json()).paste.verifyToken;
  const n = (await (await t.call('/api/v1/owner/verify-token/rotate', { lic: t.owner, method: 'POST' })).json()).verifyToken;
  assert.notEqual(n, old);
  assert.equal((await t.call(`/webhooks/meta?hub.mode=subscribe&hub.verify_token=${old}&hub.challenge=1`)).status, 403);
  assert.equal((await t.call(`/webhooks/meta?hub.mode=subscribe&hub.verify_token=${n}&hub.challenge=1`)).status, 200);
});
