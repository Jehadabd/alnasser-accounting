-- 🔑 الطريقة الثالثة: ربط ماسنجر وإنستغرام بزر «تسجيل الدخول بفيسبوك» عبر تطبيق ميتا واحد لصاحب الخادم.
-- لا يغيّر بيانات موجودة: عمودان جديدان في channels (فارغان للقنوات القديمة) وجدول جلسات مؤقت.

-- أي تطبيق ميتا صدر منه توكن القناة (لتمييز ردّنا عن رد صاحب المحل في رسائل echo)
ALTER TABLE channels ADD COLUMN app_id TEXT;
-- معرّف مستخدم فيسبوك (الخاص بالتطبيق) الذي ربط القناة: لطلب حذف البيانات من ميتا
ALTER TABLE channels ADD COLUMN linked_by TEXT;
CREATE INDEX IF NOT EXISTS idx_channels_linked_by ON channels(app_id, linked_by);

-- جلسة ربط واحدة: تبدأ من البرنامج، تمر بفيسبوك، وتنتهي باختيار الصفحة. تنتهي خلال 15 دقيقة.
CREATE TABLE IF NOT EXISTS fb_logins (
  id TEXT PRIMARY KEY,                       -- عشوائي، يُرسل لفيسبوك كـ state
  shop_id TEXT NOT NULL,
  stage TEXT NOT NULL,                       -- new → begun → authorized → done | failed
  cookie_hash TEXT,                          -- sha256 لقيمة الكوكي التي تربط الجلسة بالمتصفح الذي بدأها
  csrf_hash TEXT,                            -- sha256 لرمز نموذج اختيار الصفحة
  data_enc TEXT,                             -- {userId, pages:[...مع توكناتها]} مشفّرة، وتُمسح عند الانتهاء
  expires_at INTEGER NOT NULL,               -- ميلي ثانية
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_fb_logins_exp ON fb_logins(expires_at);

-- طلبات حذف البيانات الواردة من ميتا (Data Deletion Callback)
CREATE TABLE IF NOT EXISTS data_deletions (
  code TEXT PRIMARY KEY,
  removed INTEGER NOT NULL,
  created_at TEXT NOT NULL
);
