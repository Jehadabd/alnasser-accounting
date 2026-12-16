// 💳 الباقة في وقت التشغيل: أي ذكاء يستعمل المحل، هل بقي له رصيد، تسجيل الكلفة، وتنبيهات 80% و100%.
//
// • بلا باقة (محلات ما قبل الباقات): كما كان تماماً — مفاتيح المحل وحده اليومي، بلا عدّادات.
// • باقة منتهية: الموظف يتوقف (لا يُمسح شيء)، مثل انتهاء الترخيص.
// • باقة بمفاتيح المحل (own15): تُعدّ رسائل فيسبوك/إنستغرام وواتساب فقط؛ الصور والبصمات على مفتاحه.
// • باقة مدفوعة: ذكاء DeepInfra بمفتاح صاحب البرنامج، وكل بند له عدّاد، والكلفة الحقيقية تُسجَّل.
// • الوصول للحد يوقف ذلك البند فقط (فيسبوك لليوم، واتساب للشهر)، والبقية تعمل.

import { makeLlm } from './agent/llm.js';
import {
  DEFAULT_MODELS, KINDS, PLANS, cleanPlan, cycleEnd, effectiveLimits, isRemovedPlan, llmCostUsd, periodKey, planActive,
  planVersion, removedPlan,
} from './plans.js';
import { REVENUE_UNDO_MS, aiSpendKey, noteRevenue } from './ledger.js';
import { UsageMeter } from './usage_meter.js';

/** باقة المحل المحفوظة بعد التحقق، أو null (محل قديم بلا باقة). */
export function planOf(shop) {
  return cleanPlan(shop?.plan);
}

/** هل يعمل الموظف لهذا المحل الآن من ناحية الباقة؟ */
export function planStopped(shop, now = Date.now()) {
  if (isRemovedPlan(shop?.plan)) return 'أُلغيت باقة الموظف الذكي';
  const plan = planOf(shop);
  if (!plan) return null; // بلا باقة: لا شيء يوقفه هنا
  return planActive(plan, now) ? null : 'انتهى اشتراك الموظف الذكي';
}

/** هل يُعدّ هذا البند على هذه الباقة؟ (بمفاتيح المحل: الصور والبصمات والفواتير على حسابه هو) */
export function metered(plan, kind) {
  const p = PLANS[plan?.id];
  if (!p || !KINDS[kind]) return false;
  if (p.ownKeys) return kind === 'fbig' || kind === 'wa';
  return true;
}

/** يأخذ مفتاح DeepInfra من الأسرار (يضعه صاحب البرنامج: wrangler secret put DEEPINFRA_API_KEY). */
export function platformKey(env) {
  const k = String(env?.DEEPINFRA_API_KEY ?? '').trim();
  return k.length >= 10 ? k : null;
}

/**
 * إعداد الذكاء للمحل: {ai, paid, plan}. paid = مفتاح صاحب البرنامج (تُسجَّل كلفته).
 * use: text | vision | hard
 */
export function aiConfigFor(shop, secrets, env, use = 'text') {
  const plan = planOf(shop);
  const p = PLANS[plan?.id];
  const key = platformKey(env);
  if (p && !p.ownKeys && key) {
    const model = (use === 'vision' ? env?.AI_VISION_MODEL || DEFAULT_MODELS.vision : use === 'hard' ? env?.AI_HARD_MODEL || DEFAULT_MODELS.hard : env?.AI_TEXT_MODEL || DEFAULT_MODELS.text);
    const fallback = env?.AI_TEXT_MODEL || DEFAULT_MODELS.text;
    const models = [{ provider: 'deepinfra', model }];
    if (fallback !== model) models.push({ provider: 'deepinfra', model: fallback });
    return { ai: { models, keys: [{ provider: 'deepinfra', key }] }, paid: true, plan };
  }
  // باقة مدفوعة ومفتاح البرنامج لم يُضبط بعد: نكمل بمفاتيح المحل إن وُجدت، بلا تسجيل كلفة
  return { ai: secrets?.ai ?? {}, paid: false, plan };
}

/**
 * نموذج المحل: يسجّل الكلفة الحقيقية إن كان على حساب صاحب البرنامج،
 * ويقيس التوكنز لكل المحلات في llm.meter (يُكتب بـ llm.meter.flush()).
 */
export function shopLlm({ store, env, shop, secrets, fetchFn = fetch, until, use = 'text', item = 'chat' }) {
  const cfg = aiConfigFor(shop, secrets, env, use);
  const meter = shop?.id ? new UsageMeter({ store, shopId: shop.id, item }) : null;
  const onUsage = async ({ provider, model, usage }) => {
    meter?.add(`${provider}/${model}`, usage);
    if (cfg.paid && shop?.id) {
      await store.addSpend(shop.id, aiSpendKey(item), {
        units: usage?.prompt_tokens ?? 0,
        units2: usage?.completion_tokens ?? 0,
        usd: llmCostUsd(model, usage),
      });
    }
  };
  const llm = makeLlm(cfg.ai, fetchFn, { until, onUsage });
  // عدّاد لا يكتب شيئاً إن لم يكن هناك محل (تجارب بلا هوية)
  const noop = { add() {}, startReply() {}, endReply() {}, async flush() {} };
  return Object.assign(llm, { paid: cfg.paid, plan: cfg.plan, meter: meter ?? noop });
}

/**
 * يأخذ وحدة من رصيد البند. {ok, used, limit, metered, period}.
 * ok=false: الحد مكتمل (يُرسل تنبيه 100% مرة واحدة في الفترة). عند 80% يُرسل تنبيه مرة واحدة.
 * notify: تنبيه صاحب المحل (تيليغرام).
 */
export async function takeQuota({ store, shop, kind, notify, now = Date.now() }) {
  const plan = planOf(shop);
  if (!plan || !metered(plan, kind)) return { ok: true, metered: false };
  const { limits } = effectiveLimits(plan);
  const limit = limits[kind] ?? 0;
  const period = periodKey(kind, plan, now);
  const used = await store.meterTake(shop.id, period, kind, limit);
  const label = KINDS[kind].label;
  const renew = KINDS[kind].daily ? 'منتصف الليل' : `بداية الدورة القادمة (${new Date(cycleEnd(plan, now)).toISOString().slice(0, 10)})`;
  if (used == null) {
    if (await store.alertOnce(shop.id, `full:${kind}:${period}:${limit}`, now)) {
      await notify?.(
        limit > 0
          ? `⛔ وصلت للحد: ${label} (${limit}). الرد الآلي على هذا البند متوقف حتى ${renew}، وبقية المنصات تعمل. رد على زبائنك بنفسك.`
          : `ℹ️ ${label} غير متاح في باقتك الحالية. زبون ينتظر ردك.`,
      ).catch?.(() => {});
    }
    return { ok: false, used: limit, limit, metered: true, period };
  }
  if (used >= Math.ceil(limit * 0.8) && (await store.alertOnce(shop.id, `80:${kind}:${period}:${limit}`, now))) {
    await notify?.(`⚠️ استعملت ${used} من ${limit} — ${label}. يتجدد عند ${renew}.`)?.catch?.(() => {});
  }
  return { ok: true, used, limit, metered: true, period };
}

/** إرجاع وحدة أُخذت لعملية فشلت قبل أي كلفة. */
export async function giveBack({ store, shop, kind, period }) {
  if (period) await store.meterGiveBack(shop.id, period, kind).catch(() => {});
}

/** ملخص الباقة والاستهلاك للبرنامج ولأداة الأدمن. */
export async function usageView(store, shop, now = Date.now()) {
  if (isRemovedPlan(shop?.plan)) return { plan: null, stopped: planStopped(shop, now) };
  const plan = planOf(shop);
  if (!plan) return { plan: null };
  const p = PLANS[plan.id];
  const { limits, waBonus } = effectiveLimits(plan);
  const periods = [...new Set(Object.keys(KINDS).map((k) => periodKey(k, plan, now)))];
  const read = await store.meterRead(shop.id, periods);
  const items = Object.entries(KINDS).map(([kind, meta]) => {
    const used = read[periodKey(kind, plan, now)]?.[kind] ?? 0;
    const on = metered(plan, kind);
    return {
      kind, label: meta.label, daily: meta.daily, metered: on,
      limit: on ? limits[kind] : null, base: p.limits[kind], used,
      remaining: on ? Math.max(0, limits[kind] - used) : null,
    };
  });
  return {
    plan: {
      id: plan.id, label: p.label, price: p.price, ownKeys: p.ownKeys, start: plan.start || null, until: plan.until || null,
      active: planActive(plan, now), cycleEnd: cycleEnd(plan, now), pages: p.pages, waNumbers: p.waNumbers, weeklyReport: p.weeklyReport,
    },
    alloc: plan.alloc ?? {},
    waBonus,
    items,
  };
}

/**
 * المكان الوحيد الذي تتغير فيه باقة المحل (من الترخيص أو من أداة الأدمن).
 * change: {id, start, until, at} — id فارغ/null = إلغاء الباقة.
 *   • يُطبَّق فقط إن كان أحدث مما عندنا (planVersion)، إلا force (أمر صريح من المالك في أداة الأدمن:
 *     يُطبَّق دائماً بنسخة أحدث مما عندنا، فلا يعيده ترخيص قديم).
 *   • الباقة نفسها (تجديد/تمديد): يبقى توزيع المحل. باقة أخرى (ترقية/تخفيض): توزيع جديد.
 *   • العدّادات لا تُمسح: تتبع دورة الباقة (تاريخ بدايتها) — تجديد بتاريخ بداية جديد = دورة جديدة.
 * يعيد {changed, plan, error?}.
 */
export async function applyPlanChange(store, shopId, change, { force = false, now = Date.now() } = {}) {
  const raw = await store.getPlan(shopId);
  const have = planVersion(raw);
  let at = planVersion(change) || (force ? now : 0);
  if (!at) return { changed: false, plan: raw };
  if (force) at = Math.max(at, have + 1);
  else if (have >= at) return { changed: false, plan: raw };
  if (!change?.id) {
    const next = removedPlan(at);
    await store.setPlan(shopId, next);
    await store.undoRevenueSince(shopId, now - REVENUE_UNDO_MS);
    return { changed: true, plan: next };
  }
  const plan = cleanPlan({ id: change.id, start: change.start ?? change.s, until: change.until ?? change.u, at });
  if (!plan) return { changed: false, plan: raw, error: 'unknown_plan' };
  const old = cleanPlan(raw);
  const next = { ...plan, alloc: old?.id === plan.id ? old.alloc : {} };
  await store.setPlan(shopId, next);
  await noteRevenue(store, shopId, next, now);
  return { changed: true, plan: next };
}

/** الباقة في الترخيص الموقَّع (pl) — تُطبَّق إن كانت أحدث مما عندنا. */
export async function notePlanFromLicense(store, shopId, payload) {
  const pl = payload?.pl;
  if (!pl || typeof pl !== 'object') return false;
  // ترخيص من سيرفر قديم بلا تاريخ تعديل: تاريخ إصدار الترخيص (لا يُعتمد للإلغاء)
  const at = planVersion(pl) || (pl.id ? planVersion({ at: payload.iat }) : 0);
  return (await applyPlanChange(store, shopId, { ...pl, at })).changed;
}

/**
 * بعد تخفيض الباقة قد تبقى قنوات أكثر مما تسمح: تعمل الأقدم ربطاً فقط بعدد الباقة.
 * null = القناة تعمل، أو السبب.
 */
export async function channelOverPlan(store, shop, platform, externalId) {
  const plan = planOf(shop);
  if (!plan) return null;
  const p = PLANS[plan.id];
  const max = platform === 'whatsapp' ? p.waNumbers : p.pages;
  const same = (await store.listChannels(shop.id))
    .filter((c) => c.platform === platform)
    .sort((a, b) => String(a.created_at).localeCompare(String(b.created_at)));
  const i = same.findIndex((c) => String(c.external_id) === String(externalId));
  if (i < 0) return null; // ليست قناة مربوطة عندنا: لا نحكم عليها هنا
  return i < max ? null : `القناة خارج حد باقتك (${p.label})`;
}

/** نوع العدّ لرسالة على منصة. null = لا يُعدّ (تجربة المحادثة من البرنامج). */
export function kindOf(platform) {
  return platform === 'whatsapp' ? 'wa' : platform === 'facebook' || platform === 'instagram' ? 'fbig' : null;
}

/** حد ميتا المجاني لرسائل الخدمة لكل رقم شهرياً (منذ 1 أكتوبر 2026). */
export const META_FREE_SERVICE = 1000;

/**
 * يسجّل كلفة رسائل واتساب عبر Gupshup (الوارد والصادر) ورسوم ميتا بعد الألف المجانية.
 * GUPSHUP_USD_PER_MSG (افتراضي 0.001) وMETA_WA_USD (افتراضي 0.0077) متغيرات قابلة للتعديل.
 */
export async function recordWa(store, env, channel, { inbound = 0, outbound = 0 } = {}, now = Date.now()) {
  if (channel?.provider !== 'gupshup' || !channel.shopId) return;
  const per = Number(env?.GUPSHUP_USD_PER_MSG ?? 0.001) || 0.001;
  const before = outbound ? await store.waOutThisMonth(channel.shopId, now).catch(() => 0) : 0;
  await store.addSpend(channel.shopId, 'gupshup', { units: inbound, units2: outbound, usd: (inbound + outbound) * per }, now);
  const paidMsgs = Math.max(0, before + outbound - Math.max(META_FREE_SERVICE, before));
  if (paidMsgs > 0) {
    await store.addSpend(channel.shopId, 'meta_wa', { units2: paidMsgs, usd: paidMsgs * (Number(env?.META_WA_USD ?? 0.0077) || 0.0077) }, now);
  }
}

/**
 * هل تتسع الباقة لقناة جديدة؟ null = نعم، أو رسالة السبب. القناة الموجودة نفسها (إعادة ربط) مسموحة دائماً.
 * فيسبوك: pages صفحة، إنستغرام: pages حساب، واتساب: waNumbers رقم.
 */
export async function channelRoom(store, shopId, platform, externalId) {
  const plan = planOf(await store.getShop(shopId));
  if (!plan) return null;
  const p = PLANS[plan.id];
  const max = platform === 'whatsapp' ? p.waNumbers : p.pages;
  const have = (await store.listChannels(shopId)).filter((c) => c.platform === platform);
  if (have.some((c) => String(c.external_id) === String(externalId))) return null;
  if (have.length < max) return null;
  if (!max) return `${platform === 'whatsapp' ? 'واتساب' : platform} غير متاح في باقتك (${p.label})`;
  return `باقتك (${p.label}) تسمح بـ ${max} ${platform === 'whatsapp' ? 'رقم واتساب' : platform === 'instagram' ? 'حساب إنستغرام' : 'صفحة فيسبوك'} فقط. افكك ربط القديمة أو رقِّ باقتك.`;
}
