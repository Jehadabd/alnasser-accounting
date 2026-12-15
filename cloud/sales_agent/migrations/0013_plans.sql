-- 💳 باقات الاشتراك وعدّادات الاستهلاك والمصروفات (إضافي فقط: لا يغيّر بيانات موجودة).

-- باقة المحل: {id, start, until, alloc, at} — id من plans.js، start/until بالميلي ثانية، alloc = ما تنازل عنه لواتساب
ALTER TABLE shops ADD COLUMN plan_json TEXT;

-- عدّاد الاستعمال: period = 'D:YYYY-MM-DD' (يوم بغداد) أو 'M:YYYY-MM-DD' (بداية دورة الاشتراك)
CREATE TABLE IF NOT EXISTS meter (
  shop_id TEXT NOT NULL,
  period TEXT NOT NULL,
  kind TEXT NOT NULL,                        -- fbig | wa | image | voice_in | voice_out | invoice
  n INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (shop_id, period, kind)
);

-- المصروف الحقيقي يومياً لكل محل ومنصة (للوحة الأدمن)
CREATE TABLE IF NOT EXISTS spend (
  day TEXT NOT NULL,                         -- YYYY-MM-DD (UTC)
  shop_id TEXT NOT NULL,
  provider TEXT NOT NULL,                    -- deepinfra | whisper | elevenlabs | gupshup | meta_wa
  units INTEGER NOT NULL DEFAULT 0,          -- توكن داخل / ثوانٍ / حروف / رسائل
  units2 INTEGER NOT NULL DEFAULT 0,         -- توكن خارج (للنماذج)
  usd REAL NOT NULL DEFAULT 0,
  PRIMARY KEY (day, shop_id, provider)
);
CREATE INDEX IF NOT EXISTS idx_spend_shop ON spend(shop_id, day);

-- تنبيه أُرسل مرة واحدة (80% / 100% / رصيد منخفض) حتى لا يتكرر
CREATE TABLE IF NOT EXISTS alerts_sent (
  shop_id TEXT NOT NULL,
  key TEXT NOT NULL,
  at INTEGER NOT NULL,
  PRIMARY KEY (shop_id, key)
);

-- واتساب عبر مزوّد (Gupshup): المزوّد ورابط ويب هوك سري لكل قناة
ALTER TABLE channels ADD COLUMN provider TEXT;   -- NULL = ميتا مباشرة | gupshup
ALTER TABLE channels ADD COLUMN hook_id TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS idx_channels_hook ON channels(hook_id);

-- طلب ربط واتساب من البرنامج، ينفّذه صاحب البرنامج من أداة الأدمن
CREATE TABLE IF NOT EXISTS wa_requests (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  shop_id TEXT NOT NULL,
  phone TEXT NOT NULL,
  name TEXT,
  status TEXT NOT NULL DEFAULT 'new',        -- new | done | rejected
  note TEXT,
  created_at INTEGER NOT NULL,
  done_at INTEGER
);
CREATE INDEX IF NOT EXISTS idx_wa_requests ON wa_requests(status, id);

-- رموز ربط تيليغرام بضغطة (t.me/<bot>?start=<code>)
CREATE TABLE IF NOT EXISTS tg_links (
  code TEXT PRIMARY KEY,
  shop_id TEXT NOT NULL,                     -- '*owner*' = صاحب البرنامج
  expires INTEGER NOT NULL
);

-- بصمة رد صوتية مؤقتة يجلبها ماسنجر/واتساب من رابطنا (تُحذف بعد ساعة)
CREATE TABLE IF NOT EXISTS media_tmp (
  id TEXT PRIMARY KEY,
  type TEXT NOT NULL,
  b64 TEXT NOT NULL,
  expires INTEGER NOT NULL
);

-- تذكرة فاتورة مورد: الفاتورة الواحدة = عدة طلبات للنموذج تُحسب فاتورة واحدة
CREATE TABLE IF NOT EXISTS ai_tickets (
  id TEXT PRIMARY KEY,
  shop_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  calls INTEGER NOT NULL DEFAULT 0,
  expires INTEGER NOT NULL
);
