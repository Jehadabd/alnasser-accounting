// 🗓️ المهام اليومية (Cron 06:00 بتوقيت بغداد = 03:00 UTC):
//   • التقرير الأسبوعي لمشتركي VIP كل جمعة على تيليغرام.
//   • تنبيه صاحب البرنامج بمصروف الأمس وطلبات واتساب المعلّقة.
//   • تنظيف العدّادات والتنبيهات القديمة.

import { KINDS, PLANS, baghdadDay, cleanPlan, effectiveLimits, periodKey, planActive } from './plans.js';
import { makeNotifier, notifyOwner } from './channels/telegram.js';
import { decryptJson } from './secrets.js';
import { noteRevenue } from './ledger.js';

const PLATFORM_AR = { facebook: 'فيسبوك', instagram: 'إنستغرام', whatsapp: 'واتساب' };

/** نص التقرير الأسبوعي لمحل. */
export async function weeklyReport(store, shop, plan, now = Date.now()) {
  const since = new Date(now - 7 * 86400e3).toISOString();
  const db = store.db;
  const convs = await db
    .prepare("SELECT platform, COUNT(*) n FROM conversations WHERE shop_id = ? AND last_in_at >= ? AND platform != 'test' GROUP BY platform")
    .bind(shop.id, since)
    .all()
    .then((r) => r.results ?? []);
  const orders = await db.prepare('SELECT COUNT(*) n FROM orders WHERE shop_id = ? AND created_at >= ?').bind(shop.id, since).first();
  const human = await db.prepare("SELECT COUNT(*) n FROM conversations WHERE shop_id = ? AND state = 'human' AND last_in_at >= ?").bind(shop.id, since).first();
  const { limits } = effectiveLimits(plan);
  const periods = [...new Set(Object.keys(KINDS).map((k) => periodKey(k, plan, now)))];
  const m = await store.meterRead(shop.id, periods);
  const lines = [`📊 تقرير الأسبوع — ${shop.name || 'محلك'}`, ''];
  lines.push(`🧾 طلبات جديدة: ${Number(orders?.n ?? 0)}`);
  const total = convs.reduce((a, c) => a + Number(c.n), 0);
  lines.push(`💬 زبائن راسلوك: ${total}${convs.length ? ` (${convs.map((c) => `${PLATFORM_AR[c.platform] ?? c.platform} ${c.n}`).join('، ')})` : ''}`);
  if (Number(human?.n)) lines.push(`🙋 محادثات حُوّلت لك: ${human.n}`);
  lines.push('', 'رصيد الباقة هذا الشهر:');
  for (const [k, meta] of Object.entries(KINDS)) {
    if (meta.daily || !limits[k]) continue;
    const used = m[periodKey(k, plan, now)]?.[k] ?? 0;
    lines.push(`• ${meta.label}: ${used} من ${limits[k]}`);
  }
  return lines.join('\n');
}

/** يُستدعى من scheduled() في index.js. */
export async function daily(env, store, { fetchFn = fetch, now = Date.now() } = {}) {
  const friday = new Date(now + 3 * 3600e3).getUTCDay() === 5;
  const shops = await store.allShops();
  let reports = 0;
  if (friday) {
    for (const sh of shops) {
      const plan = cleanPlan(sh.plan);
      if (!plan || !planActive(plan, now) || !PLANS[plan.id].weeklyReport) continue;
      try {
        const secrets = sh._secretsEnc ? await decryptJson(sh._secretsEnc, store.encKey) : {};
        const notify = makeNotifier(secrets, fetchFn, env);
        if (await notify(await weeklyReport(store, sh, plan, now))) reports++;
      } catch {}
    }
  }
  // 💰 سجل الإيراد: دورة شهرية جديدة لكل باقة سارية (مرة لكل دورة)
  for (const sh of shops) await noteRevenue(store, sh.id, cleanPlan(sh.plan), now).catch(() => {});
  // تنبيه صاحب البرنامج: مصروف الأمس + طلبات واتساب المعلّقة + اشتراكات تنتهي خلال 3 أيام
  const y = new Date(now - 86400e3).toISOString().slice(0, 10);
  const spend = await store.spendBetween(y, y);
  const usd = spend.reduce((a, r) => a + (Number(r.usd) || 0), 0);
  const pending = (await store.listWaRequests({ status: 'new' })).length;
  const ending = shops.filter((sh) => {
    const p = cleanPlan(sh.plan);
    return p?.until && p.until > now && p.until - now < 3 * 86400e3;
  });
  const rate = Number(env.IQD_PER_USD ?? 1300) || 1300;
  const lines = [`🧮 الأمس: مصروف ${Math.round(usd * rate).toLocaleString('en')} د.ع (${usd.toFixed(3)}$)`];
  if (pending) lines.push(`🟢 طلبات ربط واتساب تنتظرك: ${pending}`);
  if (ending.length) lines.push(`⏳ اشتراكات تنتهي خلال 3 أيام: ${ending.map((s) => s.name || s.id).join('، ')}`);
  if (reports) lines.push(`📊 أُرسل ${reports} تقرير أسبوعي`);
  await notifyOwner(store, env, lines.join('\n'), fetchFn);
  // تنظيف
  await store.pruneMeter(baghdadDay(now - 70 * 86400e3)).catch(() => {});
  await store.pruneAlerts(70 * 86400e3, now).catch(() => {});
  return { reports, usd };
}
