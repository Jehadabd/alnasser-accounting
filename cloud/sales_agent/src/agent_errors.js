// 🧯 أخطاء الموظف الذكي: تُسجَّل هنا وتظهر في شاشة المالك فقط (قسم «الأخطاء»)،
// لا تذهب إلى تيليغرام ولا إلى برنامج المحل. التفاصيل تقنية فقط، بلا كلام الزبائن ولا أسمائهم.

import { clip } from './util.js';

/** الأنواع المعروفة ووصفها بالعربي (تعرضه الشاشة كما هو). أي نوع آخر يُحفظ «other». */
export const ERROR_KINDS = Object.freeze({
  llm_off: 'الموظف متوقف: لا نموذج بمفتاح أو تجاوز الحد اليومي',
  llm_failed: 'فشل الاتصال بالنموذج أو رده غير صالح',
  llm_queued: 'كل النماذج مشغولة أو بطيئة: حُفظت الرسالة في طابور الانتظار ليُعاد الرد بعد قليل',
  voice_failed: 'تعذّر سماع بصمة صوتية',
  photo_failed: 'تعذّر تحليل صورة',
  send_failed: 'تعذّر إرسال الرد للزبون (ميتا رفضت)',
  reply_retry: 'رد مكرر أو «ماكو» خاطئ أو أقسام مخترعة فأُعيد توليده',
  reply_blocked: 'أصرّ الموظف على تكرار رد سابق أو اختراع أقسام فأُرسل بدله رد آمن',
  gave_up: 'تجاوز عدد جولات الأدوات بلا رد',
  notes_failed: 'تعذّر توليد وصف دفعة مواد (تُعاد تلقائياً لاحقاً)',
  tool_fault: 'خطأ في أداة (مادة بلا سعر أو رقم غير موجود)',
  other: 'خطأ آخر',
});

const PER_SHOP_PER_HOUR = 120; // سقف حتى لا يملأ عطلٌ واحد القاعدة
export const ERRORS_TTL_MS = 30 * 24 * 3600e3;

/** يسجّل خطأً. لا يرمي أبداً: السجل لا يجوز أن يكسر الرد على الزبون. */
export async function logError(store, { shopId, platform = null, kind, detail = '' }, now = Date.now()) {
  if (!store?.db || !shopId) return false;
  const k = Object.hasOwn(ERROR_KINDS, kind) ? kind : 'other';
  try {
    await store.db
      .prepare(
        `INSERT INTO agent_errors (shop_id, platform, kind, detail, created_at)
         SELECT ?, ?, ?, ?, ? WHERE (SELECT COUNT(*) FROM agent_errors WHERE shop_id = ? AND created_at > ?) < ?`,
      )
      .bind(shopId, platform, k, clip(String(detail ?? ''), 300) || null, now, shopId, now - 3600e3, PER_SHOP_PER_HOUR)
      .run();
    return true;
  } catch {
    return false;
  }
}

/**
 * تقرير شاشة المالك: العدد حسب النوع وحسب المحل، وآخر الأخطاء.
 * @param {{days?: number, shopId?: string, limit?: number}} q
 */
export async function errorReport(store, { days = 7, shopId = '', limit = 100 } = {}, now = Date.now()) {
  const d = Math.min(30, Math.max(1, Math.floor(Number(days) || 7)));
  const since = now - d * 24 * 3600e3;
  const lim = Math.min(300, Math.max(1, Math.floor(Number(limit) || 100)));
  const where = shopId ? 'created_at >= ? AND shop_id = ?' : 'created_at >= ?';
  const args = shopId ? [since, shopId] : [since];
  const all = (sql, ...extra) => store.db.prepare(sql).bind(...args, ...extra).all().then((r) => r.results ?? []);
  const byKind = await all(`SELECT kind, COUNT(*) n, MAX(created_at) last FROM agent_errors WHERE ${where} GROUP BY kind ORDER BY n DESC`);
  const byShop = await all(`SELECT shop_id, COUNT(*) n, MAX(created_at) last FROM agent_errors WHERE ${where} GROUP BY shop_id ORDER BY n DESC LIMIT 50`);
  const recent = await all(`SELECT id, shop_id, platform, kind, detail, created_at FROM agent_errors WHERE ${where} ORDER BY created_at DESC, id DESC LIMIT ?`, lim);
  const names = await shopNames(store, [...new Set([...byShop.map((r) => r.shop_id), ...recent.map((r) => r.shop_id)])]);
  const label = (k) => ERROR_KINDS[k] ?? ERROR_KINDS.other;
  return {
    days: d,
    since,
    total: byKind.reduce((a, r) => a + Number(r.n), 0),
    byKind: byKind.map((r) => ({ kind: r.kind, label: label(r.kind), count: Number(r.n), lastAt: r.last })),
    byShop: byShop.map((r) => ({ shopId: r.shop_id, name: names.get(r.shop_id) ?? '', count: Number(r.n), lastAt: r.last })),
    recent: recent.map((r) => ({
      id: r.id, shopId: r.shop_id, shopName: names.get(r.shop_id) ?? '', platform: r.platform, kind: r.kind, label: label(r.kind), detail: r.detail ?? '', at: r.created_at,
    })),
  };
}

async function shopNames(store, ids) {
  const m = new Map();
  if (!ids.length) return m;
  const { results } = await store.db
    .prepare(`SELECT id, settings_json FROM shops WHERE id IN (${ids.map(() => '?').join(',')})`)
    .bind(...ids)
    .all();
  for (const r of results ?? []) {
    try {
      m.set(r.id, String(JSON.parse(r.settings_json || '{}').shopName ?? ''));
    } catch {
      m.set(r.id, '');
    }
  }
  return m;
}

/** يمسح السجل (كله أو لمحل واحد). */
export async function clearErrors(store, shopId = '') {
  if (shopId) await store.db.prepare('DELETE FROM agent_errors WHERE shop_id = ?').bind(shopId).run();
  else await store.db.prepare('DELETE FROM agent_errors').run();
}

export async function pruneErrors(store, now = Date.now()) {
  await store.db.prepare('DELETE FROM agent_errors WHERE created_at < ?').bind(now - ERRORS_TTL_MS).run();
}
