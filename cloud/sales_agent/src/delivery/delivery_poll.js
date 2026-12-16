// ⏱️ التحديث الدوري (كل 15 دقيقة من cron): الوسيط لا يرسل إشعارات، فنسأله عن الشحنات الجارية.
// محلات قليلة في كل دورة (الأقدم تحديثاً أولاً)، وفشل محل لا يوقف البقية. حد الوسيط 30 طلباً/30 ثانية
// للمستخدم، وكل محل هنا يحتاج طلباً لكل 25 شحنة — بعيد عن الحد.

import { PROVIDER } from './delivery_service.js';

const STALE_MS = 10 * 60e3; // لا يُسأل عن محل حُدِّث قبل أقل من 10 دقائق (البرنامج قد حدّثه)
const SHOPS_PER_RUN = 25;

export async function pollDeliveries(svc) {
  const now = svc.now();
  const shops = await svc.dstore.shopsToPoll(PROVIDER, now - STALE_MS, SHOPS_PER_RUN);
  let changed = 0;
  let failed = 0;
  for (const shopId of shops) {
    try {
      changed += await svc.refresh(shopId);
    } catch (e) {
      failed++;
      console.error('delivery-poll', shopId, e?.code ?? e?.message ?? e);
    }
  }
  return { shops: shops.length, changed, failed };
}
