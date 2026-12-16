-- 📏 قياس استهلاك النماذج لكل المحلات (حتى بمفاتيح المحل): أرقام فقط، بلا نص من المحادثات.

-- لكل يوم ومحل وبند (chat | comment | photo | other) ونموذج
CREATE TABLE IF NOT EXISTS llm_usage (
  day TEXT NOT NULL,                       -- YYYY-MM-DD (UTC)
  shop_id TEXT NOT NULL,
  item TEXT NOT NULL,
  model TEXT NOT NULL,                     -- provider/model
  calls INTEGER NOT NULL DEFAULT 0,
  prompt INTEGER NOT NULL DEFAULT 0,       -- توكنز الإدخال
  cached INTEGER NOT NULL DEFAULT 0,       -- منها من الكاش
  completion INTEGER NOT NULL DEFAULT 0,   -- توكنز الإخراج
  cache_known INTEGER NOT NULL DEFAULT 0,  -- استدعاءات ذكر فيها المزوّد الكاش (0 = لا نعرف)
  PRIMARY KEY (day, shop_id, item, model)
);
CREATE INDEX IF NOT EXISTS idx_llm_usage_shop ON llm_usage(shop_id, day);

-- الردود المكتملة على الزبائن: كم استدعاءً وتوكناً احتاج كل رد
CREATE TABLE IF NOT EXISTS reply_usage (
  day TEXT NOT NULL,
  shop_id TEXT NOT NULL,
  replies INTEGER NOT NULL DEFAULT 0,
  calls INTEGER NOT NULL DEFAULT 0,
  prompt INTEGER NOT NULL DEFAULT 0,
  cached INTEGER NOT NULL DEFAULT 0,
  completion INTEGER NOT NULL DEFAULT 0,
  max_calls INTEGER NOT NULL DEFAULT 0,    -- أكثر استدعاءات في رد واحد
  max_prompt INTEGER NOT NULL DEFAULT 0,   -- أكبر إدخال في رد واحد
  PRIMARY KEY (day, shop_id)
);
