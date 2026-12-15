// 💳 الباقات: الحدود، DeepInfra، البصمات، الرد الصوتي، واتساب عبر Gupshup، تيليغرام، ولوحة الأدمن.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { handleInbound } from '../src/pipeline.js';
import { makeHandler } from '../src/index.js';
import { PLANS, UNIT_COST_IQD, cycleStart, effectiveLimits, llmCostUsd, cleanPlan } from '../src/plans.js';
import { notePlanFromLicense, usageView } from '../src/billing.js';
import { noteRevenue, paymentCovers, paymentCycles, priceCycles } from '../src/ledger.js';
import { ENC_KEY, fakeFetch, freshStore, licenseKit } from './helpers.js';

const ADMIN = 'x'.repeat(32);
const say = (content) => ({ choices: [{ message: { role: 'assistant', content } }], usage: { prompt_tokens: 13000, completion_tokens: 400, prompt_tokens_details: { cached_tokens: 9000 } } });
const isJudge = (b) => String(b?.messages?.[0]?.content ?? '').startsWith('أنت محرك بحث في مواد محل');
const meta = [['graph.facebook.com', () => ({ message_id: 'x' })], ['api.telegram.org', () => ({ ok: true })]];
const fbEv = (text, user = 'U1') => ({ platform: 'facebook', channelId: 'P1', userId: user, mid: 'm' + Math.random(), text, urls: [], images: [] });
const baseEnv = { GRAPH_VERSION: 'v21.0', DEEPINFRA_API_KEY: 'DI_KEY_1234567890', TELEGRAM_BOT_TOKEN: 'TBOT', TELEGRAM_BOT_NAME: 'alnasser_bot', ADMIN_TOKEN: ADMIN, ENC_KEY };

async function setup(plan, { secrets = {} } = {}) {
  const { db, store } = freshStore();
  await store.ensureShop('S1');
  await store.updateShop('S1', { settings: { shopName: 'محل الناصر', debounceMs: 0 }, secrets: { tgChat: '777', ...secrets } });
  await store.syncCatalog('S1', { products: [{ id: 1, name: 'سماعة بلوتوث X9', retail: 15000, qty: 5 }], full: true });
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P1', token: 'PT' });
  if (plan) await store.setPlan('S1', { id: plan, start: Date.now() - 86400e3, until: Date.now() + 29 * 86400e3, at: 1 });
  return { db, store };
}

test('حسابات الباقة: التنازل عن بند يتحول ردود واتساب بالكلفة نفسها، وبداية الدورة من تاريخ الاشتراك', () => {
  const { limits, waBonus } = effectiveLimits({ id: 'pro35', alloc: { invoice: 50 } });
  assert.equal(limits.invoice, 50);
  assert.equal(waBonus, Math.floor((50 * UNIT_COST_IQD.invoice) / UNIT_COST_IQD.wa));
  assert.equal(limits.wa, PLANS.pro35.limits.wa + waBonus);
  // لا يُطلب أكثر من حد الباقة
  assert.equal(cleanPlan({ id: 'pro35', alloc: { invoice: 999 } }).alloc.invoice, 100);
  // 31 يناير → دورة فبراير تبدأ 28 فبراير
  const start = Date.UTC(2027, 0, 31);
  assert.equal(new Date(cycleStart({ start }, Date.UTC(2027, 2, 1))).toISOString().slice(0, 10), '2027-02-28');
  // كلفة DeepInfra بالتخزين المؤقت
  const usd = llmCostUsd('deepseek-ai/DeepSeek-V4.1-Flash', { prompt_tokens: 13000, completion_tokens: 400, prompt_tokens_details: { cached_tokens: 9000 } });
  assert.ok(Math.abs(usd - (4000 * 0.14 + 9000 * 0.0042 + 400 * 0.42) / 1e6) < 1e-12);
});

test('كل باقة تربح 50% على الأقل حتى لو استُهلكت كاملة (تقدير الكلفة)', () => {
  for (const p of Object.values(PLANS)) {
    if (p.ownKeys) continue;
    const days = 30;
    const cost = Object.entries(p.limits).reduce((a, [k, n]) => a + n * UNIT_COST_IQD[k] * (k === 'fbig' ? days : 1), 0);
    assert.ok((p.price - cost) / p.price >= 0.5, `${p.id}: الكلفة ${Math.round(cost)} من ${p.price}`);
  }
});

test('باقة مدفوعة: الرد من DeepInfra بمفتاح الخادم، والكلفة تُسجَّل، والحد اليومي يوقف فيسبوك فقط مع تنبيه مرة واحدة', async () => {
  const { store } = await setup('basic15');
  const tg = [];
  const f = fakeFetch([
    ['api.deepinfra.com', ({ body, init }) => {
      assert.equal(init.headers.authorization, 'Bearer DI_KEY_1234567890');
      assert.equal(body.model, 'deepseek-ai/DeepSeek-V4.1-Flash');
      return isJudge(body) ? say('?') : say('اكو عيوني 🌹');
    }],
    ['api.telegram.org', ({ body }) => (tg.push(body.text), { ok: true })],
    ['graph.facebook.com', () => ({ message_id: 'x' })],
  ]);
  for (let i = 0; i < 30; i++) {
    const r = await handleInbound(fbEv('عدكم سماعات؟', `U${i}`), { store, env: baseEnv, fetchFn: f, debounceMs: 0 });
    assert.equal(r.status, 'replied', `رسالة ${i + 1}`);
  }
  const r = await handleInbound(fbEv('عدكم سماعات؟', 'U99'), { store, env: baseEnv, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'limit');
  await handleInbound(fbEv('هلو', 'U98'), { store, env: baseEnv, fetchFn: f, debounceMs: 0 });
  assert.equal(tg.filter((t) => /وصلت للحد/.test(t)).length, 1, 'تنبيه 100% مرة واحدة');
  assert.equal(tg.filter((t) => /⚠️ استعملت 24 من 30/.test(t)).length, 1, 'تنبيه 80%');
  const spend = await store.spendBetween('2000-01-01', '2999-12-31');
  assert.equal(spend[0].provider, 'deepinfra.chat', 'كلفة ردود الرسائل في بندها');
  assert.ok(spend[0].usd > 0 && spend[0].units >= 30 * 13000);
  const view = await usageView(store, await store.getShop('S1'));
  assert.equal(view.items.find((x) => x.kind === 'fbig').used, 30);
});

test('باقة بمفاتيح المحل: ذكاء المحل نفسه، وحده 60 رسالة يومياً', async () => {
  const { store } = await setup('own15', { secrets: { ai: { models: [{ provider: 'groq', model: 'q' }], keys: [{ provider: 'groq', key: 'GK' }] } } });
  const f = fakeFetch([['api.groq.com', ({ body }) => (isJudge(body) ? say('?') : say('هلا'))], ['api.deepinfra.com', () => assert.fail('لا يُستعمل مفتاح الخادم')], ...meta]);
  const r = await handleInbound(fbEv('هلو'), { store, env: baseEnv, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'replied');
  const view = await usageView(store, await store.getShop('S1'));
  assert.equal(view.items.find((x) => x.kind === 'fbig').limit, 60);
  assert.equal(view.items.find((x) => x.kind === 'image').metered, false);
  assert.equal((await store.spendBetween('2000-01-01', '2999-12-31')).length, 0, 'لا كلفة على صاحب البرنامج');
});

test('باقة منتهية: الموظف يتوقف ولا يُمسح شيء', async () => {
  const { store } = await setup(null);
  await store.setPlan('S1', { id: 'pro35', start: Date.now() - 40 * 86400e3, until: Date.now() - 1000, at: 1 });
  const f = fakeFetch([['api.deepinfra.com', () => assert.fail('لا استدعاء')], ...meta]);
  const r = await handleInbound(fbEv('هلو'), { store, env: baseEnv, fetchFn: f, debounceMs: 0 });
  assert.equal(r.status, 'plan_expired');
  assert.equal((await store.getShop('S1')).settings.shopName, 'محل الناصر');
});

test('VIP: بصمة الزبون تُسمع بـ Whisper ويُرد عليها ببصمة ElevenLabs، والملف يُخدم مؤقتاً', async () => {
  const { store } = await setup('vip50');
  const env = { ...baseEnv, ELEVENLABS_API_KEY: 'EL', PUBLIC_ORIGIN: 'https://w.example' };
  let audioLink = null;
  const f = fakeFetch([
    ['audio/transcriptions', ({ init }) => {
      assert.equal(init.headers.authorization, 'Bearer DI_KEY_1234567890');
      assert.ok(init.body instanceof FormData);
      return { text: 'عدكم سماعة بلوتوث؟', duration: 4.2 };
    }],
    ['audioclip', () => new Response(new Uint8Array([1, 2, 3]), { headers: { 'content-type': 'video/mp4' } })],
    ['api.deepinfra.com', ({ body }) => (isJudge(body) ? say('?') : say('اكو عيوني، بـ 15,000 دينار 🌹'))],
    ['api.elevenlabs.io', ({ body }) => {
      assert.equal(body.text, 'اكو عيوني، بـ 15,000 دينار');
      return new Response(new Uint8Array([9, 9, 9]), { headers: { 'content-type': 'audio/mpeg' } });
    }],
    ['graph.facebook.com', ({ body }) => {
      if (body?.message?.attachment) audioLink = body.message.attachment.payload.url;
      return { message_id: 'x' };
    }],
    ['api.telegram.org', () => ({ ok: true })],
  ]);
  const ev = { platform: 'facebook', channelId: 'P1', userId: 'U1', mid: 'v1', text: '', urls: [], images: [], audios: [{ url: 'https://cdn.fbsbx.com/audioclip-1.mp4' }] };
  const r = await handleInbound(ev, { store, env, fetchFn: f, debounceMs: 0, origin: 'https://w.example' });
  assert.equal(r.status, 'replied');
  assert.match(audioLink, /^https:\/\/w\.example\/media\/[\w-]+\.mp3$/);
  assert.equal(f.calls.filter((c) => c.body?.message?.text).length, 0, 'بلا رابط: البصمة وحدها');
  const providers = (await store.spendBetween('2000-01-01', '2999-12-31')).map((x) => x.provider).sort();
  assert.deepEqual(providers, ['deepinfra.chat', 'elevenlabs', 'whisper']);
  // الملف يُخدم من الخادم
  const app = makeHandler({ fetchFn: f });
  const res = await app.fetch(new Request(audioLink), { ...env, DB: store.db }, { waitUntil() {} });
  assert.equal(res.status, 200);
  assert.deepEqual([...new Uint8Array(await res.arrayBuffer())], [9, 9, 9]);
  const view = await usageView(store, await store.getShop('S1'));
  assert.equal(view.items.find((x) => x.kind === 'voice_in').used, 1);
  assert.equal(view.items.find((x) => x.kind === 'voice_out').used, 1);
});

test('الباقة الموقَّعة في الترخيص تُحفظ إن كانت أحدث، وتوزيع المحل يبقى مع الباقة نفسها', async () => {
  const { store } = await setup(null);
  assert.equal(await notePlanFromLicense(store, 'S1', { pl: { id: 'pro35', s: 1000, u: 0 }, iat: 50 }), true);
  await store.setPlan('S1', { ...(await store.getPlan('S1')), alloc: { invoice: 40 } });
  assert.equal(await notePlanFromLicense(store, 'S1', { pl: { id: 'pro35', s: 1000, u: 0 }, iat: 50 }), false, 'ليس أحدث');
  assert.equal(await notePlanFromLicense(store, 'S1', { pl: { id: 'pro35', s: 1000, u: 9e12 }, iat: 60 }), true);
  assert.deepEqual((await store.getPlan('S1')).alloc, { invoice: 40 });
  assert.equal(await notePlanFromLicense(store, 'S1', { pl: { id: 'nope' }, iat: 70 }), false);
});

test('واتساب عبر Gupshup: الأدمن يربط، الرسالة تصل للرابط السري، والرد يخرج عبر Gupshup ويُعدّ ويُكلَّف', async () => {
  const { store } = await setup('pro35');
  const sent = [];
  const f = fakeFetch([
    ['/subscription', ({ init }) => {
      assert.equal(init.headers.authorization, 'GS_APP_TOKEN');
      assert.match(String(init.body), /version=3/);
      return { status: 'success' };
    }],
    ['/v3/message', ({ body }) => (sent.push(body), { messages: [{ id: 'g1' }] })],
    ['/v1/event', () => ({ status: 'success' })],
    ['api.deepinfra.com', ({ body }) => (isJudge(body) ? say('?') : say('هلا بيك 🌹'))],
    ...meta,
  ]);
  const env = { ...baseEnv, DB: store.db, PUBLIC_ORIGIN: 'https://w.example' };
  const app = makeHandler({ fetchFn: f });
  const waits = [];
  const ctx = { waitUntil: (p) => waits.push(p) };
  // الطلب من البرنامج ثم الربط من الأدمن
  await store.addWaRequest('S1', { phone: '9647700000000', name: 'محل الناصر' });
  const conn = await app.fetch(new Request('https://w.example/admin/v1/whatsapp/connect', {
    method: 'POST', headers: { authorization: `Bearer ${ADMIN}` }, body: JSON.stringify({ shopId: 'S1', appId: 'app-1234-5678', token: 'GS_APP_TOKEN', phone: '9647700000000' }),
  }), env, ctx);
  assert.equal(conn.status, 200);
  const { hook } = await conn.json();
  assert.match(hook, /^https:\/\/w\.example\/webhooks\/gupshup\/[\w-]+$/);
  assert.equal((await store.listWaRequests({ status: 'new' })).length, 0);
  // رسالة واردة بصيغة v3
  const inbound = {
    object: 'whatsapp_business_account', gs_app_id: 'app-1234-5678',
    entry: [{ id: 'w', changes: [{ field: 'messages', value: { messaging_product: 'whatsapp', metadata: { phone_number_id: 'PNX' }, contacts: [{ wa_id: '9647711', profile: { name: 'علي' } }], messages: [{ from: '9647711', id: 'wamid.1', type: 'text', text: { body: 'هلو' } }] } }] }],
  };
  const res = await app.fetch(new Request(hook, { method: 'POST', body: JSON.stringify(inbound) }), env, ctx);
  assert.equal(res.status, 200);
  await Promise.all(waits);
  assert.equal(sent.at(-1).to, '9647711');
  assert.equal(sent.at(-1).text.body, 'هلا بيك 🌹');
  const view = await usageView(store, await store.getShop('S1'));
  assert.equal(view.items.find((x) => x.kind === 'wa').used, 1);
  const gs = (await store.spendBetween('2000-01-01', '2999-12-31')).find((x) => x.provider === 'gupshup');
  assert.equal(gs.units, 1);
  assert.equal(gs.units2, 1);
  // رابط مزيف لا يُقبل
  const bad = await app.fetch(new Request('https://w.example/webhooks/gupshup/AAAAAAAAAAAAAAAAAAAA', { method: 'POST', body: '{}' }), env, ctx);
  assert.equal(bad.status, 404);
});

test('واتساب غير متاح في باقة البداية بمفاتيح المحل: طلب الربط يُرفض', async () => {
  const kit = await licenseKit();
  const { store } = await setup('own15');
  const app = makeHandler({ fetchFn: fakeFetch([]) });
  const lic = await kit.sign({ v: 4, lic: 'S1', exp: Date.now() + 86400e3, unl: ['ai'] });
  const res = await app.fetch(new Request('https://w.example/api/v1/whatsapp/request', {
    method: 'POST', headers: { authorization: `License ${lic}` }, body: JSON.stringify({ phone: '9647700000000' }),
  }), { ...baseEnv, DB: store.db, LICENSE_PUBLIC_KEY_HEX: kit.pubHex }, { waitUntil() {} });
  assert.equal(res.status, 403);
  assert.equal((await res.json()).error, 'plan_no_wa');
});

test('تيليغرام بضغطة: رابط من البرنامج، «ابدأ» في البوت يربط المحل، والتنبيهات تصل', async () => {
  const kit = await licenseKit();
  const { store } = await setup(null, { secrets: {} });
  const tg = [];
  const f = fakeFetch([['api.telegram.org', ({ body }) => (tg.push(body), { ok: true })]]);
  const app = makeHandler({ fetchFn: f });
  const env = { ...baseEnv, DB: store.db, LICENSE_PUBLIC_KEY_HEX: kit.pubHex, TELEGRAM_WEBHOOK_SECRET: 'whsec' };
  const lic = await kit.sign({ v: 4, lic: 'S1', exp: Date.now() + 86400e3, unl: ['ai'] });
  const r = await app.fetch(new Request('https://w.example/api/v1/telegram/link', { method: 'POST', headers: { authorization: `License ${lic}` } }), env, { waitUntil() {} });
  const j = await r.json();
  assert.equal(r.status, 200, JSON.stringify(j));
  const { url } = j;
  const code = url.match(/start=([\w-]+)$/)[1];
  assert.match(url, /^https:\/\/t\.me\/alnasser_bot\?start=/);
  const update = { message: { chat: { id: 4242, type: 'private' }, from: { first_name: 'جهاد' }, text: `/start ${code}` } };
  const forged = await app.fetch(new Request('https://w.example/webhooks/telegram', { method: 'POST', body: JSON.stringify(update) }), env, { waitUntil() {} });
  assert.equal(forged.status, 403, 'بلا الرمز السري لا يُقبل');
  await app.fetch(new Request('https://w.example/webhooks/telegram', { method: 'POST', headers: { 'x-telegram-bot-api-secret-token': 'whsec' }, body: JSON.stringify(update) }), env, { waitUntil() {} });
  assert.equal((await store.shopSecrets(await store.getShop('S1'))).tgChat, '4242');
  assert.match(tg.at(-1).text, /تم ربط تنبيهات «محل الناصر»/);
  // الرمز لمرة واحدة
  await app.fetch(new Request('https://w.example/webhooks/telegram', { method: 'POST', headers: { 'x-telegram-bot-api-secret-token': 'whsec' }, body: JSON.stringify(update) }), env, { waitUntil() {} });
  assert.match(tg.at(-1).text, /انتهت صلاحية/);
});

test('لوحة الأدمن: المشتركون لكل باقة والإيراد والمصروف والربح، وتغيير الباقة', async () => {
  const { store } = await setup('vip50');
  await store.ensureShop('S2');
  await store.setPlan('S2', { id: 'pro35', start: Date.now(), until: 0, at: 1 });
  // الجولة اليومية تسجّل دورة كل باقة سارية (اللوحة نفسها قراءة فقط)
  for (const id of ['S1', 'S2']) await noteRevenue(store, id, await store.getPlan(id));
  await store.addSpend('S1', 'deepinfra', { units: 100, units2: 10, usd: 2 });
  await store.addSpend('S1', 'elevenlabs', { units: 1000, usd: 1 });
  const app = makeHandler({ fetchFn: fakeFetch([]) });
  const env = { ...baseEnv, DB: store.db, IQD_PER_USD: '1300' };
  const denied = await app.fetch(new Request('https://w.example/admin/v1/overview', { headers: { authorization: 'Bearer wrong' } }), env, { waitUntil() {} });
  assert.equal(denied.status, 401);
  const r = await app.fetch(new Request('https://w.example/admin/v1/overview', { headers: { authorization: `Bearer ${ADMIN}` } }), env, { waitUntil() {} });
  const o = await r.json();
  assert.equal(o.subscribers, 2);
  assert.equal(o.revenue, 85000);
  assert.equal(o.providers.find((p) => p.provider === 'deepinfra').iqd, 2600, 'المفتاح القديم deepinfra يُحسب ردود رسائل');
  assert.equal(o.items.find((x) => x.key === 'deepinfra.chat').units, 100);
  assert.equal(o.cost, 3900);
  assert.equal(o.profit, 81100);
  assert.equal(o.plans.find((p) => p.id === 'vip50').count, 1);
  const s1 = o.shops.find((s) => s.id === 'S1');
  assert.equal(s1.profit, 50000 - 3900);
  // تغيير الباقة من الأدمن
  const put = await app.fetch(new Request('https://w.example/admin/v1/shops/S2/plan', { method: 'PUT', headers: { authorization: `Bearer ${ADMIN}` }, body: JSON.stringify({ id: 'basic15', start: Date.now(), until: Date.now() + 30 * 86400e3 }) }), env, { waitUntil() {} });
  assert.equal((await put.json()).plan.id, 'basic15');
});

// ───────── تغيير الباقة: تجديد، ترقية، تخفيض، إلغاء ─────────

const day = 86400e3;
const adminPut = (store, shopId, body) =>
  makeHandler().fetch(
    new Request(`https://w.example/admin/v1/shops/${shopId}/plan`, { method: 'PUT', headers: { authorization: `Bearer ${ADMIN}` }, body: JSON.stringify(body) }),
    { ...baseEnv, DB: store.db },
    { waitUntil() {} },
  );
const diFetch = (tg = []) => fakeFetch([
  ['api.deepinfra.com', ({ body }) => (isJudge(body) ? say('?') : say('هلا عيوني'))],
  ['api.telegram.org', ({ body }) => (tg.push(body.text), { ok: true })],
  ['graph.facebook.com', () => ({ message_id: 'x' })],
]);

test('تجديد باقة منتهية: الموظف يعود للعمل فوراً، والترخيص القديم في جهاز المحل لا يعيدها منتهية', async () => {
  const { store } = await setup(null);
  await notePlanFromLicense(store, 'S1', { pl: { id: 'pro35', s: Date.now() - 40 * day, u: Date.now() - 1000, at: 1000 } });
  const ev = { store, env: baseEnv, fetchFn: diFetch(), debounceMs: 0 };
  assert.equal((await handleInbound(fbEv('هلو', 'A'), ev)).status, 'plan_expired');
  // المالك جدّد من أداة الأدمن (plan_at = 2000)
  assert.equal((await adminPut(store, 'S1', { id: 'pro35', start: Date.now(), until: Date.now() + 30 * day, at: 2000 })).status, 200);
  assert.equal((await handleInbound(fbEv('هلو', 'B'), ev)).status, 'replied');
  // المحل يرسل ترخيصه القديم (الباقة المنتهية): لا يُطبَّق
  assert.equal(await notePlanFromLicense(store, 'S1', { pl: { id: 'pro35', s: 1, u: Date.now() - 1000, at: 1000 } }), false);
  // ونفس نسخة التجديد في الترخيص الجديد: لا تغيير مكرر
  assert.equal(await notePlanFromLicense(store, 'S1', { pl: { id: 'pro35', s: Date.now(), u: Date.now() + 30 * day, at: 2000 } }), false);
  assert.equal((await handleInbound(fbEv('هلو', 'C'), ev)).status, 'replied');
});

test('ترقية أثناء الشهر: الحدود الجديدة فوراً، الاستهلاك يبقى، وتنبيهات 80% و100% تعود للحد الجديد', async () => {
  const { store } = await setup('basic15'); // فيسبوك 30 يومياً
  const tg = [];
  const ev = { store, env: baseEnv, fetchFn: diFetch(tg), debounceMs: 0 };
  for (let i = 0; i < 30; i++) await handleInbound(fbEv('هلو', `U${i}`), ev);
  assert.equal((await handleInbound(fbEv('هلو', 'X1'), ev)).status, 'limit');
  const plan = await store.getPlan('S1');
  await adminPut(store, 'S1', { id: 'pro35', start: plan.start, until: plan.until, at: 5000 }); // 100 يومياً
  assert.equal((await handleInbound(fbEv('هلو', 'X2'), ev)).status, 'replied', 'الحد الجديد فوراً');
  const view = await usageView(store, await store.getShop('S1'));
  assert.equal(view.plan.id, 'pro35');
  assert.equal(view.items.find((x) => x.kind === 'fbig').used, 31, 'الاستهلاك لم يُمسح');
  assert.equal(view.items.find((x) => x.kind === 'fbig').limit, 100);
  for (let i = 0; i < 49; i++) await handleInbound(fbEv('هلو', `V${i}`), ev);
  assert.equal(tg.filter((t) => /استعملت 80 من 100/.test(t)).length, 1, 'تنبيه 80% للحد الجديد');
});

test('تخفيض الباقة: القناة الزائدة عن الحد الجديد تتوقف، والأقدم تعمل، ولا يُفك ربط شيء', async () => {
  const { store } = await setup('vip50'); // صفحتان
  await new Promise((r) => setTimeout(r, 5));
  await store.putChannel('S1', { platform: 'facebook', externalId: 'P2', token: 'PT2' });
  const ev = { store, env: baseEnv, fetchFn: diFetch(), debounceMs: 0 };
  assert.equal((await handleInbound({ ...fbEv('هلو', 'A'), channelId: 'P2' }, ev)).status, 'replied');
  const plan = await store.getPlan('S1');
  await adminPut(store, 'S1', { id: 'pro35', start: plan.start, until: plan.until, at: 5000 }); // صفحة واحدة
  assert.equal((await handleInbound(fbEv('هلو', 'B'), ev)).status, 'replied', 'الصفحة الأقدم تعمل');
  assert.equal((await handleInbound({ ...fbEv('هلو', 'C'), channelId: 'P2' }, ev)).status, 'plan_channel_limit');
  assert.equal((await store.listChannels('S1')).length, 2, 'الربط باقٍ — يعود عند الترقية');
  await adminPut(store, 'S1', { id: 'vip50', start: plan.start, until: plan.until, at: 6000 });
  assert.equal((await handleInbound({ ...fbEv('هلو', 'D'), channelId: 'P2' }, ev)).status, 'replied');
});

test('إلغاء الباقة: الموظف يتوقف (من الأدمن أو من الترخيص)، والترخيص القديم لا يعيدها، والتفعيل يعيدها', async () => {
  const { store } = await setup('pro35');
  const ev = { store, env: baseEnv, fetchFn: diFetch(), debounceMs: 0 };
  await adminPut(store, 'S1', { id: null, at: 5000 });
  assert.equal((await handleInbound(fbEv('هلو', 'A'), ev)).status, 'plan_expired');
  assert.equal((await usageView(store, await store.getShop('S1'))).stopped, 'أُلغيت باقة الموظف الذكي');
  // ترخيص قديم في جهاز المحل ما زال يحمل pro35
  assert.equal(await notePlanFromLicense(store, 'S1', { pl: { id: 'pro35', s: 1, u: Date.now() + day, at: 4000 }, iat: 9e12 }), false);
  assert.equal((await handleInbound(fbEv('هلو', 'B'), ev)).status, 'plan_expired');
  // الإعدادات باقية
  assert.equal((await store.getShop('S1')).settings.shopName, 'محل الناصر');
  // إلغاء عبر الترخيص فقط (لم يصل أمر الأدمن): {id: '', at}
  const { store: s2 } = await setup('pro35');
  assert.equal(await notePlanFromLicense(s2, 'S1', { pl: { id: '', at: 9000 } }), true);
  assert.equal((await handleInbound(fbEv('هلو', 'C'), { ...ev, store: s2 })).status, 'plan_expired');
  // تفعيل باقة جديدة
  await adminPut(store, 'S1', { id: 'basic15', start: Date.now(), until: Date.now() + 30 * day, at: 7000 });
  assert.equal((await handleInbound(fbEv('هلو', 'D'), ev)).status, 'replied');
  assert.equal((await usageView(store, await store.getShop('S1'))).plan.id, 'basic15');
});

test('أداة الأدمن تُطبَّق دائماً حتى لو كان تاريخها أقدم مما عند الخادم (أمر صريح من المالك)', async () => {
  const { store } = await setup(null);
  const before = Date.now() + 999999;
  await store.setPlan('S1', { id: 'pro35', start: 1, until: Date.now() + day, at: before });
  const r = await (await adminPut(store, 'S1', { id: 'vip50', start: 1, until: Date.now() + day, at: 10 })).json();
  assert.equal(r.plan.id, 'vip50');
  assert.ok(r.plan.at > before, 'نسخة أحدث مما كان، فلا يعيد الترخيص القديم الباقة السابقة');
});

test('تفاصيل الحساب: المتبقي من كل بند، التوكنات والمال لكل بند ويوماً بيوم، والإيراد والربح', async () => {
  const { store } = await setup('pro35');
  const app = makeHandler({ fetchFn: fakeFetch([]) });
  const env = { ...baseEnv, DB: store.db, IQD_PER_USD: '1300' };
  const f = diFetch();
  for (let i = 0; i < 3; i++) await handleInbound(fbEv('هلو', `U${i}`), { store, env: baseEnv, fetchFn: f, debounceMs: 0 });
  await noteRevenue(store, 'S1', await store.getPlan('S1'));
  await store.addSpend('S1', 'deepinfra.invoice', { units: 20000, units2: 3000, usd: 0.5 });
  const get = (path) => app.fetch(new Request(`https://w.example/admin/v1${path}`, { headers: { authorization: `Bearer ${ADMIN}` } }), env, { waitUntil() {} }).then((r) => r.json());
  const o = await get('/overview');
  const row = o.shops.find((s) => s.id === 'S1');
  assert.equal(row.usage.fbig.used, 3);
  assert.equal(row.usage.fbig.remaining, 97);
  assert.equal(row.usage.invoice.remaining, 100);
  assert.ok(row.tokensIn >= 3 * 13000 + 20000);
  const d = await get('/shops/S1');
  assert.equal(d.revenue, 35000);
  const chat = d.items.find((x) => x.key === 'deepinfra.chat');
  const inv = d.items.find((x) => x.key === 'deepinfra.invoice');
  assert.equal(chat.label, 'ردود الرسائل');
  assert.ok(chat.units >= 3 * 13000 && chat.usd > 0);
  assert.equal(inv.units2, 3000);
  assert.equal(inv.iqd, 650);
  assert.ok(Math.abs(d.cost - d.items.reduce((a, x) => a + x.iqd, 0)) <= d.items.length, 'الكلفة = مجموع البنود (فرق التقريب فقط)');
  assert.equal(d.profit, 35000 - d.cost);
  assert.equal(d.daily.length, 1);
  assert.equal(d.usage.items.find((x) => x.kind === 'fbig').remaining, 97);
  assert.equal(d.channels[0].platform, 'facebook');
  assert.equal((await app.fetch(new Request('https://w.example/admin/v1/shops/NOPE', { headers: { authorization: `Bearer ${ADMIN}` } }), env, { waitUntil() {} })).status, 404);
});

test('الإيراد: يُسجَّل مرة لكل دورة اشتراك، يبقى لمحل انتهى اشتراكه، والترقية تحدّث سعر الدورة، والإلغاء السريع يمحوه', async () => {
  const { store } = await setup(null);
  const month = new Date().toISOString().slice(0, 7);
  await adminPut(store, 'S1', { id: 'basic15', start: Date.now(), until: Date.now() + 30 * day, at: 1000 });
  assert.deepEqual((await store.revenueIn(month)).map((r) => r.price), [15000]);
  // فتح اللوحة مرات، والجولة اليومية مرات: لا يتكرر الإيراد
  await overviewOf(store);
  await noteRevenue(store, 'S1', await store.getPlan('S1'));
  await noteRevenue(store, 'S1', await store.getPlan('S1'));
  assert.equal((await store.revenueIn(month)).length, 1);
  // ترقية في الدورة نفسها: سعر الدورة صار سعر الباقة الجديدة
  const p = await store.getPlan('S1');
  await adminPut(store, 'S1', { id: 'vip50', start: p.start, until: p.until, at: 2000 });
  assert.deepEqual((await store.revenueIn(month)).map((r) => [r.plan_id, r.price]), [['vip50', 50000]]);
  // إلغاء خلال يومين (اختيار خطأ): لا إيراد
  await adminPut(store, 'S1', { id: null, at: 3000 });
  assert.equal((await store.revenueIn(month)).length, 0);
  // اشتراك انتهى: إيراد دورته يبقى في شهره
  const { store: s2 } = await setup(null);
  await s2.noteRevenue('S1', { cycle: `${month}-01`, month, planId: 'pro35', price: 35000, now: Date.now() - 20 * day });
  await s2.setPlan('S1', { id: 'pro35', start: Date.now() - 40 * day, until: Date.now() - day, at: 5 });
  const o = await overviewOf(s2);
  assert.equal(o.revenue, 35000);
  assert.equal(o.subscribers, 0, 'ليس مشتركاً الآن');
  assert.equal(o.shops.find((s) => s.id === 'S1').profit, 35000);
});

function overviewOf(store) {
  return makeHandler({ fetchFn: fakeFetch([]) })
    .fetch(new Request('https://w.example/admin/v1/overview', { headers: { authorization: `Bearer ${ADMIN}` } }), { ...baseEnv, DB: store.db }, { waitUntil() {} })
    .then((r) => r.json());
}

test('اللوحة قراءة فقط: فتحها لا يكتب شيئاً في قاعدة البيانات', async () => {
  const { store } = await setup('pro35');
  const writes = [];
  const prepare = store.db.prepare.bind(store.db);
  store.db.prepare = (sql) => {
    if (/^\s*(INSERT|UPDATE|DELETE)/i.test(sql)) writes.push(sql.trim().split(/\s+/).slice(0, 3).join(' '));
    return prepare(sql);
  };
  // التحقق أن المراقبة تلتقط الكتابة فعلاً
  await noteRevenue(store, 'S1', await store.getPlan('S1'));
  assert.equal(writes.length, 1, 'المراقبة تعمل');
  writes.length = 0;
  await overviewOf(store);
  const app = makeHandler({ fetchFn: fakeFetch([]) });
  await app.fetch(new Request('https://w.example/admin/v1/shops/S1', { headers: { authorization: `Bearer ${ADMIN}` } }), { ...baseEnv, DB: store.db }, { waitUntil() {} });
  assert.deepEqual(writes, []);
});

// ───────── المبلغ المدفوع فعلاً ─────────

const adminCall = (store, method, path, body) =>
  makeHandler().fetch(
    new Request(`https://w.example/admin/v1${path}`, { method, headers: { authorization: `Bearer ${ADMIN}` }, body: body ? JSON.stringify(body) : undefined }),
    { ...baseEnv, DB: store.db },
    { waitUntil() {} },
  );

test('الدفعة تخص دوراتها فقط: شهر لدورته، 90 يوماً لثلاث دورات، فرق ترقية لأيام لدورته الجارية', () => {
  const at = (s) => Date.parse(`${s}T00:00:00Z`);
  const month = { from_ms: at('2026-12-05'), until_ms: at('2027-01-04') + 20 * 3600e3 };
  assert.equal(paymentCycles(month), 1);
  assert.ok(paymentCovers(month, '2026-12-05'));
  assert.ok(!paymentCovers(month, '2027-01-05'), 'لا تخص الدورة التالية رغم تداخل يوم');
  assert.ok(!paymentCovers(month, '2026-11-05'));
  const q = { from_ms: at('2026-12-05'), until_ms: at('2026-12-05') + 90 * day };
  assert.equal(paymentCycles(q), 3);
  assert.deepEqual(['2026-12-05', '2027-01-05', '2027-02-05', '2027-03-05'].map((c) => paymentCovers(q, c)), [true, true, true, false]);
  assert.equal(paymentCycles({ from_ms: 0, until_ms: 365 * day }), 12);
  const diff = { from_ms: at('2026-12-25'), until_ms: at('2027-01-04') };
  assert.equal(paymentCycles(diff), 1);
  assert.ok(paymentCovers(diff, '2026-12-05') && !paymentCovers(diff, '2027-01-05'));
  // دفعتان على دورة واحدة (اشتراك + فرق ترقية) تُجمعان، ودورة بلا دفعة بسعرها الرسمي
  const rows = [{ shop_id: 'S1', cycle: '2026-12-05', plan_id: 'vip50', price: 50000 }, { shop_id: 'S2', cycle: '2026-12-05', plan_id: 'pro35', price: 35000 }];
  const priced = priceCycles(rows, [{ shop_id: 'S1', amount: 12000, ...month }, { shop_id: 'S1', amount: 5000, ...diff }]);
  assert.deepEqual(priced.map((r) => [r.price, r.listPrice, r.actual]), [[17000, 50000, true], [35000, 35000, false]]);
});

test('المبلغ المدفوع فعلاً: يحل محل سعر الباقة في الإيراد والربح، والحذف يعيد السعر الرسمي، والمدخلات تُفحص', async () => {
  const { store } = await setup(null);
  const start = Date.now();
  const until = start + 30 * day;
  await adminPut(store, 'S1', { id: 'pro35', start, until, at: 1000 });
  await store.addSpend('S1', 'deepinfra.chat', { units: 1000, units2: 100, usd: 1 }); // 1300 د.ع
  let o = await overviewOf(store);
  let row = o.shops.find((s) => s.id === 'S1');
  assert.equal(row.revenue, 35000);
  assert.equal(row.estimated, true, 'بلا دفعة: الإيراد تقدير بسعر الباقة');
  assert.equal(o.revenueEstimated, 35000);
  // خصم: دفع 30000 فقط
  const r = await adminCall(store, 'POST', '/shops/S1/payments', { amount: 30000, planId: 'pro35', from: start, until, note: 'خصم' });
  assert.equal(r.status, 200);
  const pay = (await r.json()).payment;
  assert.equal(pay.amount, 30000);
  assert.equal(pay.cycles, 1);
  o = await overviewOf(store);
  row = o.shops.find((s) => s.id === 'S1');
  assert.equal(row.revenue, 30000);
  assert.equal(row.estimated, false);
  assert.equal(row.profit, 30000 - 1300);
  assert.equal(o.revenue, 30000);
  assert.equal(o.revenueEstimated, 0);
  const d = await (await adminCall(store, 'GET', '/shops/S1')).json();
  assert.equal(d.revenue, 30000);
  assert.deepEqual(d.cycles.map((c) => [c.price, c.listPrice, c.actual]), [[30000, 35000, true]]);
  assert.deepEqual(d.payments.map((p) => [p.id, p.amount, p.plan, p.note]), [[pay.id, 30000, PLANS.pro35.label, 'خصم']]);
  assert.equal(d.plan.id, 'pro35');
  // حذف الدفعة (سُجّلت خطأً): يعود سعر الباقة
  assert.equal((await adminCall(store, 'DELETE', `/shops/S1/payments/${pay.id}`)).status, 200);
  assert.equal((await adminCall(store, 'DELETE', `/shops/S1/payments/${pay.id}`)).status, 404);
  assert.equal((await overviewOf(store)).shops.find((s) => s.id === 'S1').revenue, 35000);
  // مدخلات خاطئة تُرفض ولا تُسجَّل
  for (const bad of [
    { amount: 0, from: start, until },
    { amount: -5, from: start, until },
    { amount: 1.5, from: start, until },
    { amount: 1000, from: until, until: start },
    { amount: 1000, from: start, until: start + 4 * 366 * day },
    { amount: 1000, planId: 'gold', from: start, until },
  ]) assert.equal((await adminCall(store, 'POST', '/shops/S1/payments', bad)).status, 400, JSON.stringify(bad));
  assert.equal((await adminCall(store, 'POST', '/shops/NOPE/payments', { amount: 1000, from: start, until })).status, 404);
  assert.equal((await store.listPayments('S1')).length, 0);
});

test('دفعة 90 يوماً مقدماً: تُوزَّع على ثلاث دورات، فلا يتضخم ربح الشهر الأول', async () => {
  const { store } = await setup(null);
  const start = Date.now();
  await adminPut(store, 'S1', { id: 'basic15', start, until: start + 90 * day, at: 1000 });
  await adminCall(store, 'POST', '/shops/S1/payments', { amount: 42000, planId: 'basic15', from: start, until: start + 90 * day });
  assert.equal((await overviewOf(store)).shops.find((s) => s.id === 'S1').revenue, 14000);
});

// ───────── دخول الأدمن بتذكرة من سيرفر التراخيص (بلا ADMIN_TOKEN) ─────────

test('تذكرة الأدمن: تفتح لوحة الأدمن بلا ADMIN_TOKEN، وترفض المنتهية والمزوّرة وترخيص المحل، ولا تصلح هوية محل', async () => {
  const kit = await licenseKit();
  const other = await licenseKit();
  const { store } = await setup('pro35');
  const env = { ...baseEnv, ADMIN_TOKEN: undefined, LICENSE_PUBLIC_KEY_HEX: kit.pubHex, DB: store.db };
  const app = makeHandler({ fetchFn: fakeFetch([]) });
  const call = (auth, path = '/admin/v1/overview') =>
    app.fetch(new Request(`https://w.example${path}`, { headers: { authorization: auth } }), env, { waitUntil() {} });
  const now = Date.now();
  const good = await kit.sign({ typ: 'agent_admin', iat: now, exp: now + 12 * 3600e3 });
  assert.equal((await call(`AdminTicket ${good}`)).status, 200);
  const cases = {
    منتهية: await kit.sign({ typ: 'agent_admin', iat: now - 13 * 3600e3, exp: now - 3600e3 }),
    'طويلة العمر': await kit.sign({ typ: 'agent_admin', iat: now, exp: now + 30 * 86400e3 }),
    'من المستقبل': await kit.sign({ typ: 'agent_admin', iat: now + 3600e3, exp: now + 5 * 3600e3 }),
    'بمفتاح آخر': await other.sign({ typ: 'agent_admin', iat: now, exp: now + 3600e3 }),
    'ترخيص محل': await kit.sign({ lic: 'S1', own: 1, exp: now + 86400e3 }),
    'مقصوصة': good.slice(0, -4),
  };
  for (const [name, t] of Object.entries(cases)) {
    const r = await call(`AdminTicket ${t}`);
    assert.equal(r.status, 401, name);
    assert.equal((await r.json()).message, 'انتهت جلسة الأدمن: اخرج من أداة الأدمن وادخل من جديد');
  }
  // بلا تذكرة ولا ADMIN_TOKEN على الخادم: رسالة تقول ماذا تفعل
  const r = await call('Bearer anything-anything-anything-123');
  assert.equal(r.status, 401);
  assert.equal((await r.json()).message, 'سجّل الدخول في أداة الأدمن بكلمة سر الأدمن');
  // تذكرة الأدمن لا تُقبل هويةَ محل في واجهة البرنامج
  const shop = await app.fetch(new Request('https://w.example/api/v1/usage', { headers: { authorization: `License ${good}` } }), env, { waitUntil() {} });
  assert.equal(shop.status, 403);
  // ADMIN_TOKEN القديم ما زال يعمل إن وُضع
  const legacy = await app.fetch(new Request('https://w.example/admin/v1/overview', { headers: { authorization: `Bearer ${ADMIN}` } }), { ...env, ADMIN_TOKEN: ADMIN }, { waitUntil() {} });
  assert.equal(legacy.status, 200);
});
