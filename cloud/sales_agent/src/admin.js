// 👑 واجهة أداة الأدمن (صاحب البرنامج). المصادقة بإحدى طريقتين:
//   Authorization: AdminTicket <تذكرة>  — يعطيها سيرفر التراخيص عند الدخول بكلمة سر الأدمن (admin_login):
//     موقَّعة بمفتاح التراخيص نفسه (Ed25519، المفتاح الخاص في جوجل فقط) وصالحة 12 ساعة — بلا رمز منفصل.
//   Authorization: Bearer <ADMIN_TOKEN> — احتياطي اختياري (wrangler secret put ADMIN_TOKEN).
//
//   GET    /admin/v1/overview?month=YYYY-MM&rate=1300   المشتركون لكل باقة، الإيراد، المصروف لكل بند ومزوّد، الربح، جدول المحلات
//   GET    /admin/v1/shops/<lic>?month=YYYY-MM          تفاصيل حساب: المتبقي من كل بند، التوكنات والمال لكل بند، يوماً بيوم، الربح
//   GET    /admin/v1/config                             ما ضُبط من أسرار الخادم (بلا قيمها)
//   PUT    /admin/v1/shops/<lic>/plan                   {id, start, until, at} — null/'' لإلغاء الباقة
//   POST   /admin/v1/shops/<lic>/payments               {amount, planId, from, until, note} — مبلغ مدفوع فعلاً
//   DELETE /admin/v1/shops/<lic>/payments/<id>          حذف دفعة سُجّلت خطأً أو رُدّت
//   GET    /admin/v1/whatsapp/requests                  طلبات ربط واتساب
//   POST   /admin/v1/whatsapp/connect                   {shopId, appId, token, phone?, label?}
//   POST   /admin/v1/whatsapp/reject                    {shopId, note?}
//   DELETE /admin/v1/whatsapp                           {shopId, appId}
//   POST   /admin/v1/telegram/link                      ربط تيليغرام صاحب البرنامج بضغطة
//   POST   /admin/v1/telegram/setup                     يسجّل ويب هوك البوت عند تيليغرام تلقائياً
//   GET    /admin/v1/guide                              مساعد الناصر: النماذج والحدود والمفاتيح (آخر 4 أحرف فقط)
//   POST   /admin/v1/guide/keys                         {provider, key, label} — مفتاح مجاني (يُحفظ مشفّراً)
//   DELETE /admin/v1/guide/keys/<id>   POST …/<id>/test  حذف مفتاح، أو تجربته
//   PUT    /admin/v1/guide/settings                     {enabled, models, perShopMinute, perShopDay, globalDay}
//   POST   /admin/v1/guide/try                          {q} — تجربة سؤال

import { HttpError, json, timingSafeEqual } from './util.js';
import { verifyLicense } from './auth.js';
import { KINDS, PLANS, baghdadDay, cleanPlan, effectiveLimits, isRemovedPlan, periodKey, planActive } from './plans.js';
import { randomId } from './store.js';
import { applyPlanChange, metered, usageView } from './billing.js';
import { paymentCycles, priceCycles, sumSpend } from './ledger.js';
import { gsSubscribe, validAppId } from './channels/gupshup.js';
import { OWNER_SHOP, linkUrl, makeNotifier } from './channels/telegram.js';
import { handleGuideAdmin } from './guide.js';
import { tokenReport } from './usage_report.js';


/** أطول عمر مقبول لتذكرة الأدمن (سيرفر التراخيص يعطي 12 ساعة). */
export const ADMIN_TICKET_MAX_MS = 24 * 3600e3;

/** تذكرة أدمن صالحة؟ موقَّعة من سيرفر التراخيص، نوعها agent_admin، ولم تنتهِ. */
export async function validAdminTicket(ticket, env, now = Date.now()) {
  const p = await verifyLicense(ticket, env.LICENSE_PUBLIC_KEY_HEX);
  if (!p || p.typ !== 'agent_admin') return false;
  const iat = Number(p.iat);
  const exp = Number(p.exp);
  return Number.isFinite(iat) && Number.isFinite(exp) && iat <= now + 5 * 60e3 && exp > now && exp - iat <= ADMIN_TICKET_MAX_MS;
}

async function assertAdmin(request, env) {
  const h = request.headers.get('authorization') || '';
  const t = /^AdminTicket\s+(.+)$/i.exec(h);
  if (t) {
    if (await validAdminTicket(t[1].trim(), env)) return;
    throw new HttpError(401, 'انتهت جلسة الأدمن: اخرج من أداة الأدمن وادخل من جديد', 'bad_admin');
  }
  const want = String(env.ADMIN_TOKEN ?? '');
  if (want.length < 24) throw new HttpError(401, 'سجّل الدخول في أداة الأدمن بكلمة سر الأدمن', 'bad_admin');
  const m = /^Bearer\s+(.+)$/i.exec(h);
  if (!m || !timingSafeEqual(m[1].trim(), want)) throw new HttpError(401, 'رمز الأدمن غير صحيح', 'bad_admin');
}

async function readJson(request) {
  try {
    return await request.json();
  } catch {
    throw new HttpError(400, 'JSON غير صالح');
  }
}

const originOf = (env, url) => String(env.PUBLIC_ORIGIN || url.origin).replace(/\/+$/, '');

export async function handleAdmin(request, url, deps) {
  const { store, env } = deps;
  const fetchFn = deps.fetchFn ?? fetch;
  await assertAdmin(request, env);
  const path = url.pathname.replace(/^\/admin\/v1/, '');
  const route = `${request.method} ${path}`;

  // ✨ مساعد الناصر: المفاتيح المجانية (مشفّرة)، النماذج، الحدود، والتجربة
  const guide = await handleGuideAdmin(request, path, deps);
  if (guide) return guide;

  const detail = path.match(/^\/shops\/([^/]{1,80})$/);
  if (detail && request.method === 'GET') return json(await shopDetail(store, env, url, decodeURIComponent(detail[1])));

  const planPut = path.match(/^\/shops\/([^/]{1,80})\/plan$/);
  if (planPut && request.method === 'PUT') {
    const shopId = decodeURIComponent(planPut[1]);
    const b = await readJson(request);
    // at = وقت التعديل في سيرفر التراخيص (plan_at): الطريقان (هنا والترخيص) نسخة واحدة
    const r = await applyPlanChange(store, shopId, { id: b?.id || null, start: b?.start, until: b?.until, at: b?.at }, { force: true });
    if (r.error) throw new HttpError(400, 'باقة غير معروفة');
    return json({ ok: true, plan: cleanPlan(r.plan) });
  }

  const payPost = path.match(/^\/shops\/([^/]{1,80})\/payments$/);
  if (payPost && request.method === 'POST') {
    const shopId = decodeURIComponent(payPost[1]);
    if (!(await store.getShop(shopId))) throw new HttpError(404, 'لا يوجد محل بهذا الترخيص');
    const p = await store.addPayment(shopId, paymentInput(await readJson(request)));
    return json({ ok: true, payment: paymentView(p) });
  }
  const payDel = path.match(/^\/shops\/([^/]{1,80})\/payments\/(\d{1,12})$/);
  if (payDel && request.method === 'DELETE') {
    if (!(await store.deletePayment(decodeURIComponent(payDel[1]), Number(payDel[2])))) throw new HttpError(404, 'لا توجد هذه الدفعة');
    return json({ ok: true });
  }

  switch (route) {
    case 'GET /config':
      return json({
        deepinfra: !!env.DEEPINFRA_API_KEY,
        elevenlabs: !!env.ELEVENLABS_API_KEY,
        telegram: !!env.TELEGRAM_BOT_TOKEN && !!env.TELEGRAM_BOT_NAME,
        telegramWebhook: !!env.TELEGRAM_WEBHOOK_SECRET,
        ownerTelegram: !!(await store.getServerConfig('owner_tg'))?.chat,
        gupshupWebhook: `${originOf(env, url)}/webhooks/gupshup/<hook>`,
        rate: Number(env.IQD_PER_USD ?? 1300),
        plans: PLANS,
      });

    case 'GET /overview':
      return json(await overview(store, env, url));

    case 'GET /tokens':
      return json(await tokens(store, url));

    case 'GET /whatsapp/requests':
      return json({ requests: await store.listWaRequests({ status: url.searchParams.get('status') || undefined }) });

    case 'POST /whatsapp/connect': {
      const b = await readJson(request);
      const shopId = String(b?.shopId ?? '').trim();
      const appId = String(b?.appId ?? '').trim();
      const token = String(b?.token ?? '').trim();
      if (!shopId || !validAppId(appId) || token.length < 10) throw new HttpError(400, 'المحل ومعرّف تطبيق Gupshup والرمز مطلوبة');
      const hookId = randomId(24);
      const hook = `${originOf(env, url)}/webhooks/gupshup/${hookId}`;
      const sub = await gsSubscribe({ externalId: appId, token }, hook, { fetchFn });
      if (!sub.ok) throw new HttpError(400, `لم يقبل Gupshup رابط الرسائل: ${sub.error}`, 'gupshup');
      const label = String(b?.label ?? b?.phone ?? 'واتساب').slice(0, 80);
      await store.ensureShop(shopId);
      await store.putChannel(shopId, { platform: 'whatsapp', externalId: appId, token, label, provider: 'gupshup', hookId, linkedBy: 'admin' });
      await store.closeWaRequests(shopId, 'done', `${label}`);
      const shop = await store.getShop(shopId);
      deps.waitUntil?.(makeNotifier(await store.shopSecrets(shop), fetchFn, env)(`✅ تم ربط واتساب (${label}). الموظف الذكي يرد الآن على زبائن واتساب.`));
      return json({ ok: true, hook });
    }

    case 'POST /whatsapp/reject': {
      const b = await readJson(request);
      await store.closeWaRequests(String(b?.shopId ?? ''), 'rejected', String(b?.note ?? '').slice(0, 200) || null);
      return json({ ok: true });
    }

    case 'DELETE /whatsapp': {
      const b = await readJson(request);
      await store.deleteChannel(String(b?.shopId ?? ''), 'whatsapp', String(b?.appId ?? ''));
      return json({ ok: true });
    }

    case 'POST /telegram/link': {
      if (!env.TELEGRAM_BOT_TOKEN || !env.TELEGRAM_BOT_NAME) throw new HttpError(503, 'ضع TELEGRAM_BOT_TOKEN وTELEGRAM_BOT_NAME أولاً', 'tg_off');
      return json({ url: linkUrl(env, await store.createTgLink(OWNER_SHOP)) });
    }

    case 'POST /telegram/setup': {
      if (!env.TELEGRAM_BOT_TOKEN || !env.TELEGRAM_WEBHOOK_SECRET) throw new HttpError(503, 'ضع TELEGRAM_BOT_TOKEN وTELEGRAM_WEBHOOK_SECRET أولاً', 'tg_off');
      const r = await fetchFn(`https://api.telegram.org/bot${env.TELEGRAM_BOT_TOKEN}/setWebhook`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ url: `${originOf(env, url)}/webhooks/telegram`, secret_token: env.TELEGRAM_WEBHOOK_SECRET, allowed_updates: ['message'] }),
      });
      const j = await r.json().catch(() => ({}));
      return json({ ok: !!j?.ok, description: j?.description ?? null });
    }

    default:
      throw new HttpError(404, 'مسار غير معروف');
  }
}

/** بداية ونهاية شهر YYYY-MM (أيام UTC). */
const MAX_PAYMENT_IQD = 100_000_000;
const MAX_PAYMENT_MS = 3 * 366 * 86400e3;

/** يفحص دفعة من أداة الأدمن: مبلغ صحيح موجب، ومدة صحيحة لا تتجاوز 3 سنوات. */
function paymentInput(b) {
  const amount = Number(b?.amount);
  const from = Number(b?.from);
  const until = Number(b?.until);
  const planId = String(b?.planId ?? '');
  if (!Number.isInteger(amount) || amount <= 0 || amount > MAX_PAYMENT_IQD) throw new HttpError(400, 'المبلغ غير صالح');
  if (!Number.isFinite(from) || !Number.isFinite(until) || from <= 0 || until <= from || until - from > MAX_PAYMENT_MS) {
    throw new HttpError(400, 'مدة الدفعة غير صالحة');
  }
  if (planId && !PLANS[planId]) throw new HttpError(400, 'باقة غير معروفة');
  return { amount, planId, from, until, note: String(b?.note ?? '').slice(0, 200) };
}

function paymentView(p) {
  return {
    id: Number(p.id),
    amount: Number(p.amount),
    planId: p.plan_id || null,
    plan: PLANS[p.plan_id]?.label ?? null,
    from: Number(p.from_ms),
    until: Number(p.until_ms),
    cycles: paymentCycles(p),
    note: p.note || '',
    paidAt: Number(p.paid_at),
  };
}

/** دفعات قد تغطي دورات بدأت في الشهر (الدورة تمتد شهراً بعد بدايتها). */
function paymentsForMonth(store, from, to, shopId = null) {
  const start = Date.parse(`${from}T00:00:00Z`);
  const end = Date.parse(`${to}T00:00:00Z`) + 32 * 86400e3;
  return store.paymentsBetween(start, end, shopId);
}

function monthRange(month) {
  const m = /^(\d{4})-(\d{2})$/.exec(month ?? '') ?? [null, ...new Date().toISOString().slice(0, 7).split('-')];
  const y = Number(m[1]);
  const mo = Number(m[2]);
  const last = new Date(Date.UTC(y, mo, 0)).getUTCDate();
  return { month: `${m[1]}-${m[2]}`, from: `${m[1]}-${m[2]}-01`, to: `${m[1]}-${m[2]}-${String(last).padStart(2, '0')}` };
}

/**
 * لوحة صاحب البرنامج: مشتركون، إيراد، مصروف كل بند، ربح، ولكل محل استهلاكه والمتبقي وكلفته وربحه.
 * الإيراد لكل دورة = المبلغ المدفوع فعلاً إن سُجّلت دفعة تغطيها، وإلا سعر الباقة (revenueEstimated).
 * قراءة فقط: الإيراد يُسجَّل عند تغيير الباقة (applyPlanChange) وفي الجولة اليومية لكل دورة جديدة
 * (reports.daily) — لا عند فتح اللوحة.
 */
export async function overview(store, env, url) {
  const { month, from, to } = monthRange(url.searchParams.get('month'));
  const rate = rateOf(env, url);
  const now = Date.now();
  const shops = await store.allShops();
  const spendRows = await store.spendBetween(from, to);
  const revenueRows = priceCycles(await store.revenueIn(month), await paymentsForMonth(store, from, to));
  const meters = await store.meterAll(baghdadDay(now - 40 * 86400e3));
  const channels = await store.db.prepare('SELECT shop_id, platform FROM channels').all().then((r) => r.results ?? []);

  const spendByShop = groupBy(spendRows, (r) => r.shop_id);
  const revenueByShop = groupBy(revenueRows, (r) => r.shop_id);
  const plans = Object.fromEntries(Object.keys(PLANS).map((id) => [id, { id, label: PLANS[id].label, price: PLANS[id].price, count: 0, revenue: 0, costIqd: 0 }]));
  const rows = [];
  for (const sh of shops) {
    const plan = cleanPlan(sh.plan);
    const active = !!plan && planActive(plan, now);
    const spend = sumSpend(spendByShop.get(sh.id), rate);
    const revenue = (revenueByShop.get(sh.id) ?? []).reduce((a, r) => a + (Number(r.price) || 0), 0);
    for (const r of revenueByShop.get(sh.id) ?? []) if (plans[r.plan_id]) plans[r.plan_id].revenue += Number(r.price) || 0;
    if (active) plans[plan.id].count++;
    const costPlan = plan?.id ?? (revenueByShop.get(sh.id) ?? [])[0]?.plan_id;
    if (plans[costPlan]) plans[costPlan].costIqd += spend.iqd;
    // بلا باقة ولا إيراد ولا مصروف هذا الشهر: لا يُعرض (محلات تجربة قديمة)
    if (!plan && !revenue && !spend.usd && !isRemovedPlan(sh.plan)) continue;
    const ch = channels.filter((c) => c.shop_id === sh.id);
    rows.push({
      id: sh.id,
      name: sh.name,
      plan: plan ? { id: plan.id, label: PLANS[plan.id].label, start: plan.start || null, until: plan.until || null, active } : null,
      cancelled: isRemovedPlan(sh.plan),
      channels: { facebook: ch.filter((c) => c.platform === 'facebook').length, instagram: ch.filter((c) => c.platform === 'instagram').length, whatsapp: ch.filter((c) => c.platform === 'whatsapp').length },
      usage: plan ? usageNow(plan, meters.get(sh.id) ?? {}, now) : {},
      tokensIn: spend.tokensIn,
      tokensOut: spend.tokensOut,
      spendUsd: spend.usd,
      costIqd: spend.iqd,
      revenue,
      // دورات بلا دفعة مسجّلة: إيرادها سعر الباقة الرسمي (تقدير) لا مبلغاً مقبوضاً
      estimated: (revenueByShop.get(sh.id) ?? []).some((r) => !r.actual),
      profit: revenue - spend.iqd,
      margin: revenue ? Math.round(((revenue - spend.iqd) / revenue) * 100) : null,
      seenAt: sh.seenAt,
    });
  }
  const all = sumSpend(spendRows, rate);
  const fixedIqd = Number(env.FIXED_MONTHLY_IQD ?? 0) || 0; // اشتراكات ثابتة (ElevenLabs شهري مثلاً) تُضاف يدوياً
  const revenue = revenueRows.reduce((a, r) => a + (Number(r.price) || 0), 0);
  const cost = all.iqd + fixedIqd;
  return {
    month,
    rate,
    subscribers: Object.values(plans).reduce((a, p) => a + p.count, 0),
    plans: Object.values(plans).map((p) => ({ ...p, costIqd: Math.round(p.costIqd), profit: Math.round(p.revenue - p.costIqd) })),
    items: all.items,
    providers: all.providers,
    tokensIn: all.tokensIn,
    tokensOut: all.tokensOut,
    spendUsd: all.usd,
    fixedIqd,
    revenue,
    revenueEstimated: revenueRows.filter((r) => !r.actual).reduce((a, r) => a + (Number(r.price) || 0), 0),
    cost,
    profit: revenue - cost,
    margin: revenue ? Math.round(((revenue - cost) / revenue) * 100) : null,
    waRequests: (await store.listWaRequests({ status: 'new' })).length,
    shops: rows.sort((a, b) => (b.revenue - a.revenue) || (b.costIqd - a.costIqd)),
  };
}

/**
 * 📏 قياس التوكنز لشهر (لكل المحلات، حتى بمفاتيحها الخاصة): الإدخال، الكاش، الإخراج،
 * الاستدعاءات في كل رد، ولكل بند ونموذج ومحل. ?shop= لمحل واحد.
 */
export async function tokens(store, url) {
  const { month, from, to } = monthRange(url.searchParams.get('month'));
  const shopId = url.searchParams.get('shop') || null;
  if (shopId && shopId.length > 80) throw new HttpError(400, 'معرّف محل غير صالح');
  const data = await store.llmUsageBetween(from, to, shopId);
  const names = new Map((await store.allShops()).map((sh) => [sh.id, sh.name ?? '']));
  return { month, from, to, ...tokenReport(data, names) };
}

/** تفاصيل حساب واحد لشهر: الباقة والمتبقي من كل بند، المصروف لكل بند بالتوكنات والمال، يوماً بيوم، والربح. */
export async function shopDetail(store, env, url, shopId) {
  const { month, from, to } = monthRange(url.searchParams.get('month'));
  const rate = rateOf(env, url);
  const now = Date.now();
  const shop = await store.getShop(shopId);
  if (!shop) throw new HttpError(404, 'لا يوجد محل بهذا الترخيص');
  const rows = await store.spendDaily(shopId, from, to);
  const spend = sumSpend(rows, rate);
  const days = new Map();
  for (const r of rows) days.set(r.day, (days.get(r.day) ?? 0) + (Number(r.usd) || 0));
  const revenueRows = priceCycles(await store.revenueIn(month, shopId), await paymentsForMonth(store, from, to, shopId));
  const revenue = revenueRows.reduce((a, r) => a + (Number(r.price) || 0), 0);
  return {
    month,
    rate,
    shop: { id: shop.id, name: shop.settings?.shopName ?? '', seenAt: shop.seenAt ?? null },
    usage: await usageView(store, shop, now),
    channels: (await store.listChannels(shopId)).map((c) => ({ platform: c.platform, label: c.label, provider: c.provider ?? 'meta', since: c.created_at })),
    items: spend.items,
    providers: spend.providers,
    tokensIn: spend.tokensIn,
    tokensOut: spend.tokensOut,
    spendUsd: spend.usd,
    daily: [...days.entries()].map(([day, usd]) => ({ day, usd: Math.round(usd * 1e4) / 1e4, iqd: Math.round(usd * rate) })),
    revenue,
    revenueEstimated: revenueRows.filter((r) => !r.actual).reduce((a, r) => a + (Number(r.price) || 0), 0),
    cycles: revenueRows.map((r) => ({ cycle: r.cycle, plan: PLANS[r.plan_id]?.label ?? r.plan_id, price: r.price, listPrice: r.listPrice, actual: r.actual })),
    payments: (await store.listPayments(shopId)).map(paymentView),
    plan: (() => {
      const p = cleanPlan(shop.plan);
      return p ? { id: p.id, label: PLANS[p.id].label, price: PLANS[p.id].price, start: p.start || null, until: p.until || null } : null;
    })(),
    cost: spend.iqd,
    profit: revenue - spend.iqd,
    margin: revenue ? Math.round(((revenue - spend.iqd) / revenue) * 100) : null,
  };
}

/** الاستهلاك الآن من كل بند: المستعمل والحد والمتبقي. */
function usageNow(plan, m, now) {
  const { limits } = effectiveLimits(plan);
  const out = {};
  for (const k of Object.keys(KINDS)) {
    if (!metered(plan, k)) continue;
    const used = m[periodKey(k, plan, now)]?.[k] ?? 0;
    out[k] = { used, limit: limits[k], remaining: Math.max(0, limits[k] - used) };
  }
  return out;
}

function rateOf(env, url) {
  return Number(url.searchParams.get('rate') || env.IQD_PER_USD || 1300) || 1300;
}

function groupBy(rows, key) {
  const m = new Map();
  for (const r of rows ?? []) {
    const k = key(r);
    const a = m.get(k) ?? [];
    a.push(r);
    m.set(k, a);
  }
  return m;
}
