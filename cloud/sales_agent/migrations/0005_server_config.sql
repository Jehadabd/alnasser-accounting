-- 👑 إعداد الخادم من شاشة «الخادم» في حساب المالك (بدل أوامر wrangler)، وعدّاد استهلاك يومي.
-- إضافي فقط: جدولان جديدان، ولا يُغيّر أي بيانات موجودة.

-- مفتاح ← قيمة مشفّرة AES-GCM بـ ENC_KEY. اليوم: 'meta' = {appId, appSecret, configId, verifyToken, ownerShop}
CREATE TABLE IF NOT EXISTS server_config (
  k TEXT PRIMARY KEY,
  v_enc TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

-- عدّ الطلبات يومياً (بتوقيت UTC مثل حدود Cloudflare) ليعرف المالك كم استهلك من الحد المجاني.
CREATE TABLE IF NOT EXISTS usage_daily (
  day TEXT NOT NULL,                         -- YYYY-MM-DD (UTC)
  k TEXT NOT NULL,                           -- webhook | api | oauth
  n INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (day, k)
);
