-- 🛍️ الموظف الذكي للمبيعات — قاعدة Cloudflare D1 (متعددة المحلات: shop_id = حساب الترخيص)

CREATE TABLE IF NOT EXISTS shops (
  id TEXT PRIMARY KEY,                       -- حساب الترخيص (lic)
  settings_json TEXT NOT NULL DEFAULT '{}',  -- اسم المحل، الأسلوب، الإيقاف... (بلا أسرار)
  secrets_enc TEXT,                          -- مفاتيح الذكاء وتيليجرام: AES-GCM بمفتاح ENC_KEY
  catalog_synced_at TEXT,
  llm_day TEXT,                              -- يوم عدّاد الاستدعاءات
  llm_calls INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL
);

-- قناة مرتبطة بمحل: صفحة فيسبوك، حساب إنستغرام، رقم واتساب (phone_number_id)، تيك توك
CREATE TABLE IF NOT EXISTS channels (
  platform TEXT NOT NULL,                    -- facebook | instagram | whatsapp | tiktok
  external_id TEXT NOT NULL,
  shop_id TEXT NOT NULL,
  token_enc TEXT NOT NULL,
  label TEXT,
  created_at TEXT NOT NULL,
  PRIMARY KEY (platform, external_id)
);
CREATE INDEX IF NOT EXISTS idx_channels_shop ON channels(shop_id);

CREATE TABLE IF NOT EXISTS products (
  shop_id TEXT NOT NULL,
  pid INTEGER NOT NULL,
  name TEXT NOT NULL,
  unit TEXT,
  retail REAL,
  wholesale REAL,
  qty REAL,
  category TEXT,
  barcode TEXT,
  updated_at TEXT NOT NULL,
  PRIMARY KEY (shop_id, pid)
);

-- بحث نصي (الاسم والقسم والباركود بعد التطبيع العربي). rowid = rowid جدول products
CREATE VIRTUAL TABLE IF NOT EXISTS products_fts USING fts5(
  norm, shop_id UNINDEXED, pid UNINDEXED, tokenize = 'unicode61 remove_diacritics 2'
);

-- روابط ومعرّفات المنشورات المرتبطة بمادة (فيديو تيك توك، ريل إنستغرام، منشور فيسبوك)
CREATE TABLE IF NOT EXISTS product_links (
  shop_id TEXT NOT NULL,
  link_key TEXT NOT NULL,                    -- tiktok:7310... | instagram:Cx1Ab | facebook:1234
  pid INTEGER NOT NULL,
  url TEXT,
  PRIMARY KEY (shop_id, link_key)
);

CREATE TABLE IF NOT EXISTS conversations (
  id TEXT PRIMARY KEY,                       -- shop|platform|user
  shop_id TEXT NOT NULL,
  platform TEXT NOT NULL,
  channel_id TEXT NOT NULL,
  user_id TEXT NOT NULL,
  user_name TEXT,
  summary TEXT NOT NULL DEFAULT '',          -- ذاكرة مضغوطة لما قبل آخر الرسائل
  facts_json TEXT NOT NULL DEFAULT '{}',     -- اسم/هاتف/عنوان الزبون إن ذكرها
  state TEXT NOT NULL DEFAULT 'bot',         -- bot | human
  state_until TEXT,                          -- عودة الرد الآلي تلقائياً بعد هذا الوقت
  latest_in INTEGER NOT NULL DEFAULT 0,      -- آخر رسالة واردة (لتجميع الرسائل المتتالية)
  last_in_at TEXT,
  last_out_at TEXT,
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_conv_shop ON conversations(shop_id, last_in_at);

CREATE TABLE IF NOT EXISTS messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  conv_id TEXT NOT NULL,
  role TEXT NOT NULL,                        -- user | assistant | human
  content TEXT NOT NULL,
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_messages_conv ON messages(conv_id, id);

-- منع معالجة الرسالة نفسها مرتين (ميتا تعيد الإرسال عند التأخر)
CREATE TABLE IF NOT EXISTS processed (
  msg_key TEXT PRIMARY KEY,
  at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS orders (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  shop_id TEXT NOT NULL,
  conv_id TEXT NOT NULL,
  platform TEXT NOT NULL,
  customer_name TEXT,
  phone TEXT,
  address TEXT,
  items_json TEXT NOT NULL,
  note TEXT,
  status TEXT NOT NULL DEFAULT 'new',        -- new | pulled
  created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_orders_shop ON orders(shop_id, id);
