-- 🚦 حد طلبات التوصيل لكل محل (نافذة دقيقة واحدة، عدّاد ذري) — يحمي حساب المحل عند الوسيط
--    (حدّهم 30 طلباً كل 30 ثانية) ويحمي خادمنا من برنامج عالق في حلقة.
CREATE TABLE IF NOT EXISTS delivery_rate (
  shop_id TEXT PRIMARY KEY,
  window_start INTEGER NOT NULL,
  n INTEGER NOT NULL
);
