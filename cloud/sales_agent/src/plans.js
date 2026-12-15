// 💳 باقات الموظف الذكي — المصدر الوحيد للحدود والأسعار والكلفة التقديرية.
//
// القاعدة (قرار صاحب البرنامج 2026-12-15): كل باقة تربح 50% على الأقل حتى لو استُهلكت كاملة.
// فيسبوك وإنستغرام مجانيان من ميتا (الحد اليومي منّا)، والكلفة الحقيقية: الذكاء (DeepInfra)،
// واتساب (Gupshup + رسوم ميتا بعد 1000 رسالة خدمة لكل رقم شهرياً)، والرد الصوتي (ElevenLabs).
//
// تعديل باقة = تعديل هذا الملف فقط (وأسماؤها/أسعارها في سيرفر التراخيص وأداة الأدمن للعرض).

/** أنواع العدّ. fbig يومي، والبقية شهرية من بداية دورة الاشتراك. */
export const KINDS = Object.freeze({
  fbig: { label: 'رسائل فيسبوك وإنستغرام', daily: true },
  wa: { label: 'ردود واتساب', daily: false },
  image: { label: 'فهم صور الزبائن', daily: false },
  voice_in: { label: 'سماع البصمات', daily: false },
  voice_out: { label: 'الرد ببصمة صوتية', daily: false },
  invoice: { label: 'فواتير الموردين بالذكاء', daily: false },
});

/**
 * ownKeys: مفاتيح الذكاء من المحل نفسه (كما قبل الباقات). 0 = غير متاح في الباقة.
 * pages: عدد صفحات فيسبوك (ومثلها حسابات إنستغرام)، waNumbers: أرقام واتساب.
 */
export const PLANS = Object.freeze({
  own15: {
    id: 'own15', label: 'البداية (بمفاتيحك)', price: 15000, ownKeys: true,
    limits: { fbig: 60, wa: 0, image: 0, voice_in: 0, voice_out: 0, invoice: 0 },
    pages: 1, waNumbers: 0, weeklyReport: false,
  },
  basic15: {
    id: 'basic15', label: 'البداية', price: 15000, ownKeys: false,
    limits: { fbig: 30, wa: 300, image: 50, voice_in: 100, voice_out: 0, invoice: 30 },
    pages: 1, waNumbers: 1, weeklyReport: false,
  },
  pro35: {
    id: 'pro35', label: 'الأعمال', price: 35000, ownKeys: false,
    limits: { fbig: 100, wa: 1500, image: 100, voice_in: 100, voice_out: 0, invoice: 100 },
    pages: 1, waNumbers: 1, weeklyReport: false,
  },
  vip50: {
    id: 'vip50', label: 'VIP', price: 50000, ownKeys: false,
    limits: { fbig: 200, wa: 2000, image: 200, voice_in: 200, voice_out: 100, invoice: 150 },
    pages: 2, waNumbers: 2, weeklyReport: true,
  },
});

/**
 * كلفة الوحدة بالدينار (تقدير محافظ بسعر DeepInfra الأصلي و1$ = 1300). تُستعمل فقط لتحويل ما يتنازل عنه
 * المحل إلى ردود واتساب بنفس الكلفة، فيبقى الربح كما هو. المصروف الحقيقي يُسجَّل من فواتير المنصات (spend).
 */
export const UNIT_COST_IQD = Object.freeze({ fbig: 1.4, wa: 4.65, image: 0.9, voice_in: 0.2, voice_out: 57, invoice: 3.6 });

/** ما يجوز للمحل التنازل عنه لصالح ردود واتساب. */
export const TRANSFERABLE = Object.freeze(['image', 'voice_in', 'voice_out', 'invoice']);

/** أسعار DeepInfra لكل مليون توكن (USD)، قُرئت من deepinfra.com/pricing في 2026-12-15. */
export const DEEPINFRA_PRICES = Object.freeze({
  'deepseek-ai/DeepSeek-V4.1-Flash': { in: 0.14, cached: 0.0042, out: 0.42 },
  'deepseek-ai/DeepSeek-V4.1-Flash-1214': { in: 0.098, cached: 0.0029, out: 0.294 },
  'deepseek-ai/DeepSeek-V4-Flash': { in: 0.09, cached: 0.018, out: 0.18 },
  'deepseek-ai/DeepSeek-V4-Pro': { in: 1.3, cached: 0.1, out: 2.6 },
  'Qwen/Qwen3-VL-235B-A22B-Instruct': { in: 0.2, cached: 0.11, out: 0.88 },
  'Qwen/Qwen3-VL-30B-A3B-Instruct': { in: 0.15, cached: 0.15, out: 0.6 },
  default: { in: 0.2, cached: 0.006, out: 0.6 },
});

/** Whisper large-v3 على DeepInfra: USD للدقيقة. */
export const WHISPER_USD_PER_MIN = 0.00045;

export const DEFAULT_MODELS = Object.freeze({
  text: 'deepseek-ai/DeepSeek-V4.1-Flash',
  vision: 'deepseek-ai/DeepSeek-V4.1-Flash',
  hard: 'deepseek-ai/DeepSeek-V4-Pro',
  whisper: 'openai/whisper-large-v3',
});

export const DAY_MS = 24 * 3600e3;
const BAGHDAD_MS = 3 * 3600e3;

/** يوم بغداد YYYY-MM-DD (الحد اليومي يتجدد منتصف الليل بتوقيت بغداد). */
export function baghdadDay(now = Date.now()) {
  return new Date(now + BAGHDAD_MS).toISOString().slice(0, 10);
}

/** تنظيف باقة واردة (من الترخيص أو أداة الأدمن). null إن لم تكن صالحة. */
export function cleanPlan(raw) {
  if (!raw || typeof raw !== 'object') return null;
  const id = String(raw.id ?? '');
  if (!PLANS[id]) return null;
  const num = (v) => (Number.isFinite(Number(v)) && Number(v) > 0 ? Math.floor(Number(v)) : 0);
  return { id, start: num(raw.start ?? raw.s), until: num(raw.until ?? raw.u), at: num(raw.at) || Date.now(), alloc: cleanAlloc(id, raw.alloc) };
}

/**
 * رقم نسخة الباقة (وقت آخر تعديل عليها بالميلي ثانية). كل تغيير — تجديد، ترقية، تخفيض، إلغاء —
 * نسخة أحدث؛ والأقدم لا يُطبَّق أبداً (ترخيص قديم في جهاز المحل لا يعيد باقة سابقة).
 */
export function planVersion(raw) {
  const at = Number(raw?.at);
  return Number.isFinite(at) && at > 0 ? Math.floor(at) : 0;
}

/** الباقة الملغاة تُحفظ «علامة إلغاء» بتاريخها: الموظف يتوقف، والإعدادات تبقى. */
export function removedPlan(at) {
  return { removed: true, at };
}

export function isRemovedPlan(raw) {
  return !!raw && typeof raw === 'object' && raw.removed === true;
}

/** ما تنازل عنه المحل: {kind: العدد الذي يريده فعلاً} بين 0 وحد الباقة. */
export function cleanAlloc(planId, alloc) {
  const p = PLANS[planId];
  const out = {};
  if (!p || !alloc || typeof alloc !== 'object') return out;
  for (const k of TRANSFERABLE) {
    if (!(k in alloc)) continue;
    const v = Math.floor(Number(alloc[k]));
    if (Number.isFinite(v)) out[k] = Math.max(0, Math.min(v, p.limits[k]));
  }
  return out;
}

/** الحدود الفعلية بعد التنازل: ما يُترك من البنود يتحول ردود واتساب بنفس الكلفة. */
export function effectiveLimits(plan) {
  const p = PLANS[plan?.id];
  if (!p) return null;
  const lim = { ...p.limits };
  let freed = 0;
  for (const [k, want] of Object.entries(plan.alloc ?? {})) {
    if (!TRANSFERABLE.includes(k) || !(lim[k] > want)) continue;
    freed += (lim[k] - want) * UNIT_COST_IQD[k];
    lim[k] = want;
  }
  // ردود واتساب الإضافية تُمنح فقط لمن في باقته واتساب
  const bonus = p.limits.wa > 0 ? Math.floor(freed / UNIT_COST_IQD.wa) : 0;
  lim.wa += bonus;
  return { limits: lim, waBonus: bonus };
}

/** بداية الدورة الشهرية الحالية (ms) من تاريخ الاشتراك. بلا تاريخ: بداية الشهر (UTC). */
export function cycleStart(plan, now = Date.now()) {
  const s = Number(plan?.start) || 0;
  if (!s || s > now) {
    const d = new Date(now);
    return Date.UTC(d.getUTCFullYear(), d.getUTCMonth(), 1);
  }
  const a = new Date(s);
  const n = new Date(now);
  let months = (n.getUTCFullYear() - a.getUTCFullYear()) * 12 + (n.getUTCMonth() - a.getUTCMonth());
  const at = (m) => {
    const y = a.getUTCFullYear() + Math.floor((a.getUTCMonth() + m) / 12);
    const mo = (a.getUTCMonth() + m) % 12;
    const last = new Date(Date.UTC(y, mo + 1, 0)).getUTCDate(); // 31 يناير ← 28 فبراير
    return Date.UTC(y, mo, Math.min(a.getUTCDate(), last), a.getUTCHours(), a.getUTCMinutes());
  };
  while (months > 0 && at(months) > now) months--;
  return at(Math.max(0, months));
}

/** نهاية الدورة الحالية (بداية التالية). */
export function cycleEnd(plan, now = Date.now()) {
  const start = cycleStart(plan, now);
  const d = new Date(start);
  const y = d.getUTCFullYear() + Math.floor((d.getUTCMonth() + 1) / 12);
  const mo = (d.getUTCMonth() + 1) % 12;
  const day = new Date(Number(plan?.start) || start).getUTCDate();
  const last = new Date(Date.UTC(y, mo + 1, 0)).getUTCDate();
  return Date.UTC(y, mo, Math.min(day, last), d.getUTCHours(), d.getUTCMinutes());
}

/** مفتاح فترة العدّ لنوع معيّن. */
export function periodKey(kind, plan, now = Date.now()) {
  if (KINDS[kind]?.daily) return `D:${baghdadDay(now)}`;
  return `M:${new Date(cycleStart(plan, now)).toISOString().slice(0, 10)}`;
}

/** هل الباقة سارية الآن؟ until = 0 بلا انتهاء. */
export function planActive(plan, now = Date.now()) {
  if (!plan || !PLANS[plan.id]) return false;
  return !plan.until || now <= plan.until;
}

/** كلفة استدعاء نموذج DeepInfra بالدولار من usage. */
export function llmCostUsd(model, usage) {
  if (!usage) return 0;
  if (Number.isFinite(Number(usage.estimated_cost)) && Number(usage.estimated_cost) > 0) return Number(usage.estimated_cost);
  const p = DEEPINFRA_PRICES[model] ?? DEEPINFRA_PRICES.default;
  const prompt = Number(usage.prompt_tokens) || 0;
  const cached = Math.min(prompt, Number(usage.prompt_tokens_details?.cached_tokens ?? usage.cached_tokens) || 0);
  const out = Number(usage.completion_tokens) || 0;
  return ((prompt - cached) * p.in + cached * p.cached + out * p.out) / 1e6;
}
