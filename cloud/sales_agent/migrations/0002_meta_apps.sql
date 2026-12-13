-- 🔗 تطبيق ميتا الخاص بكل محل (الربط اليدوي بلا Embedded Signup).
-- كل محل ينشئ تطبيقه في developers.facebook.com، ويعطينا App ID و App Secret.
-- الويب هوك الخاص به: /webhooks/meta/s/<hook_id> ، ويُتحقق من توقيعه بسرّ تطبيقه هو.
CREATE TABLE IF NOT EXISTS meta_apps (
  shop_id TEXT PRIMARY KEY,
  hook_id TEXT NOT NULL UNIQUE,              -- جزء عشوائي من رابط الويب هوك
  app_id TEXT NOT NULL,
  secrets_enc TEXT NOT NULL,                 -- {appSecret, verifyToken} مشفّرة AES-GCM بـ ENC_KEY
  name TEXT,                                 -- اسم التطبيق كما تعيده ميتا
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_meta_apps_app ON meta_apps(app_id);
