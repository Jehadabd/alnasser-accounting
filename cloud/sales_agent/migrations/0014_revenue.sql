-- 💰 سجل الإيراد: صف لكل دورة اشتراك شهرية لكل محل (يُسجَّل عند بدء الدورة أو تغيير الباقة).
-- إيراد الشهر = مجموع أسعار الدورات التي بدأت فيه — لا يضيع إيراد محل انتهى اشتراكه في منتصف الشهر،
-- ولا يُحسب الاشتراك مرتين إن امتدت دورته على شهرين.
CREATE TABLE IF NOT EXISTS revenue (
  shop_id TEXT NOT NULL,
  cycle TEXT NOT NULL,                       -- YYYY-MM-DD بداية الدورة
  month TEXT NOT NULL,                       -- YYYY-MM للدورة
  plan_id TEXT NOT NULL,
  price INTEGER NOT NULL,                    -- دينار عراقي
  created_at INTEGER NOT NULL,               -- ميلي ثانية: أول تسجيل لهذه الدورة
  PRIMARY KEY (shop_id, cycle)
);
CREATE INDEX IF NOT EXISTS idx_revenue_month ON revenue(month);
