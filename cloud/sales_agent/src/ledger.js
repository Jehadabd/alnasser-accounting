// 💰 دفتر صاحب البرنامج: بنود المصروف (لكل بند مزوّده ووحداته) وسجل الإيراد لكل دورة اشتراك.
//
// المصروف يُسجَّل في جدول spend بمفتاح البند (provider في الجدول)، مثل deepinfra.chat أو gupshup.
// الإيراد في جدول revenue: صف لكل (محل، بداية دورة) بسعر الباقة — انظر migrations/0014_revenue.sql.

import { PLANS, cycleStart, planActive } from './plans.js';

/** المزوّدون (الجهات التي ندفع لها) — للتجميع في اللوحة. */
export const PROVIDER_LABELS = {
  deepinfra: 'DeepInfra (الذكاء الاصطناعي)',
  elevenlabs: 'ElevenLabs (الرد الصوتي)',
  gupshup: 'Gupshup (واتساب)',
  meta: 'ميتا (رسوم واتساب)',
};

/** بنود المصروف: لكل بند المزوّد ووصف الوحدتين (units / units2). */
export const SPEND_ITEMS = {
  'deepinfra.chat': { provider: 'deepinfra', label: 'ردود الرسائل', u1: 'توكن داخل', u2: 'توكن خارج' },
  'deepinfra.photo': { provider: 'deepinfra', label: 'فهم صور الزبائن', u1: 'توكن داخل', u2: 'توكن خارج' },
  'deepinfra.comment': { provider: 'deepinfra', label: 'ردود التعليقات', u1: 'توكن داخل', u2: 'توكن خارج' },
  'deepinfra.invoice': { provider: 'deepinfra', label: 'فواتير الموردين', u1: 'توكن داخل', u2: 'توكن خارج' },
  'deepinfra.other': { provider: 'deepinfra', label: 'وصف المواد وتجارب البرنامج', u1: 'توكن داخل', u2: 'توكن خارج' },
  whisper: { provider: 'deepinfra', label: 'سماع البصمات (Whisper)', u1: 'ثانية', u2: '' },
  elevenlabs: { provider: 'elevenlabs', label: 'الرد ببصمة صوتية', u1: 'حرف', u2: '' },
  gupshup: { provider: 'gupshup', label: 'رسائل واتساب', u1: 'وارد', u2: 'صادر' },
  meta_wa: { provider: 'meta', label: 'رسوم ميتا (بعد 1000 رسالة)', u1: '', u2: 'رسالة' },
};

/** مفتاح بند الذكاء الاصطناعي لاستعمال معيّن (chat | photo | comment | invoice | other). */
export function aiSpendKey(item) {
  const key = `deepinfra.${item || 'chat'}`;
  return SPEND_ITEMS[key] ? key : 'deepinfra.other';
}

/** وصف بند من مفتاحه. المفتاح القديم «deepinfra» (قبل فصل البنود) = ردود الرسائل. */
export function spendItem(key) {
  const k = key === 'deepinfra' ? 'deepinfra.chat' : key;
  const it = SPEND_ITEMS[k] ?? { provider: k, label: k, u1: 'وحدة', u2: '' };
  return { key: k, ...it, providerLabel: PROVIDER_LABELS[it.provider] ?? it.provider };
}

/**
 * يجمع صفوف المصروف ({provider: مفتاح البند, units, units2, usd}) حسب البند والمزوّد، بالدينار.
 * يعيد {items: [...], providers: [...], usd, iqd, tokensIn, tokensOut}.
 */
export function sumSpend(rows, rate) {
  const items = new Map();
  for (const r of rows ?? []) {
    const it = spendItem(r.provider);
    const x = items.get(it.key) ?? { ...it, units: 0, units2: 0, usd: 0 };
    x.units += Number(r.units) || 0;
    x.units2 += Number(r.units2) || 0;
    x.usd += Number(r.usd) || 0;
    items.set(it.key, x);
  }
  const providers = new Map();
  let usd = 0;
  let tokensIn = 0;
  let tokensOut = 0;
  for (const x of items.values()) {
    x.iqd = Math.round(x.usd * rate);
    usd += x.usd;
    if (x.u1 === 'توكن داخل') {
      tokensIn += x.units;
      tokensOut += x.units2;
    }
    const p = providers.get(x.provider) ?? { provider: x.provider, label: x.providerLabel, usd: 0 };
    p.usd += x.usd;
    providers.set(x.provider, p);
  }
  const order = Object.keys(SPEND_ITEMS);
  return {
    items: [...items.values()].sort((a, b) => order.indexOf(a.key) - order.indexOf(b.key)).map((x) => ({ ...x, usd: round4(x.usd) })),
    providers: [...providers.values()].map((p) => ({ ...p, usd: round4(p.usd), iqd: Math.round(p.usd * rate) })),
    usd: round4(usd),
    iqd: Math.round(usd * rate),
    tokensIn,
    tokensOut,
  };
}

const round4 = (n) => Math.round(n * 1e4) / 1e4;

/**
 * يسجّل إيراد دورة الاشتراك الحالية للمحل (مرة لكل دورة؛ تغيير الباقة أثناء الدورة يحدّث سعرها).
 * يُستدعى عند تغيير الباقة، ويومياً (الدورة الجديدة كل شهر)، وعند فتح اللوحة.
 */
export async function noteRevenue(store, shopId, plan, now = Date.now()) {
  if (!plan || !planActive(plan, now)) return false;
  const p = PLANS[plan.id];
  if (!p?.price) return false;
  if (Number(plan.start) > now) return false; // اشتراك يبدأ لاحقاً
  const cycle = new Date(cycleStart(plan, now)).toISOString().slice(0, 10);
  await store.noteRevenue(shopId, { cycle, month: cycle.slice(0, 7), planId: plan.id, price: p.price, now });
  return true;
}

const DAY_MS = 86400e3;
const MONTH_MS = 30.44 * DAY_MS;

/** عدد الدورات الشهرية التي تغطيها دفعة (90 يوماً = 3، 365 = 12، فرق ترقية لأيام = 1). */
export function paymentCycles(p) {
  return Math.max(1, Math.round((Number(p.until_ms) - Number(p.from_ms)) / MONTH_MS));
}

/** بداية دورة 'YYYY-MM-DD' ونهايتها (بعد شهر تقويمي) بالميلي ثانية. */
function cycleSpan(cycle) {
  const [y, m, d] = String(cycle).split('-').map(Number);
  const start = Date.UTC(y, m - 1, d);
  const last = new Date(Date.UTC(y, m + 1, 0)).getUTCDate();
  return [start, Date.UTC(y, m, Math.min(d, last))];
}

/**
 * هل تخص الدفعة هذه الدورة؟ إذا غطّت من الدورة نصف مدة الدفعة أو 15 يوماً (الأقل):
 * دفعة شهر تخص دورتها لا جارتها (تتداخلان أياماً قليلة)، وفرق ترقية لأيام يخص الدورة التي دُفع فيها.
 */
export function paymentCovers(p, cycle) {
  const [s, e] = cycleSpan(cycle);
  const overlap = Math.min(e, Number(p.until_ms)) - Math.max(s, Number(p.from_ms));
  const need = Math.min(15 * DAY_MS, (Number(p.until_ms) - Number(p.from_ms)) / 2);
  return overlap > 0 && overlap >= need;
}

/**
 * إيراد كل دورة: المبلغ المدفوع فعلاً إن سُجّلت دفعة تغطيها (حصتها من الدفعة)، وإلا سعر الباقة الرسمي.
 * صفوف revenue + الدفعات ← نفس الصفوف مع price (الفعلي) و listPrice و actual.
 */
export function priceCycles(rows, payments) {
  return (rows ?? []).map((r) => {
    const mine = (payments ?? []).filter((p) => p.shop_id === r.shop_id && paymentCovers(p, r.cycle));
    if (!mine.length) return { ...r, listPrice: Number(r.price) || 0, actual: false };
    const paid = mine.reduce((a, p) => a + Number(p.amount) / paymentCycles(p), 0);
    return { ...r, price: Math.round(paid), listPrice: Number(r.price) || 0, actual: true };
  });
}

/** إلغاء خلال يومين من تسجيل الدورة = تصحيح خطأ في اختيار الباقة: لا يُحسب إيراداً. */
export const REVENUE_UNDO_MS = 2 * 86400e3;
