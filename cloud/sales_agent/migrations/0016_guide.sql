-- ✨ «مساعد الناصر» (src/guide.js)
-- عدّاد الأسئلة لكل محل: صف لكل يوم (بتوقيت بغداد) + عدّاد الدقيقة الحالية (min_key = رقم الدقيقة).
CREATE TABLE IF NOT EXISTS guide_usage (
  shop_id TEXT NOT NULL,
  day TEXT NOT NULL,
  n INTEGER NOT NULL DEFAULT 0,
  min_key INTEGER NOT NULL DEFAULT 0,
  min_n INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (shop_id, day)
);
CREATE INDEX IF NOT EXISTS idx_guide_usage_day ON guide_usage(day);

-- ذاكرة الأجوبة: المفتاح بصمة SHA-256 لـ(نسخة الخريطة + السؤال بعد التطبيع)، فلا يُحفظ نص السؤال.
CREATE TABLE IF NOT EXISTS guide_cache (
  k TEXT PRIMARY KEY,
  answer TEXT NOT NULL,
  topic TEXT,
  at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_guide_cache_at ON guide_cache(at);
