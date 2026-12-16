-- 🚚 التوصيل عبر شركات لها واجهة برمجية (الوسيط أولاً).
-- الخصوصية: لا يُحفظ هنا اسم الزبون ولا هاتفه ولا عنوانه — تمر إلى الشركة فقط، ونسختها في البرنامج.

-- حساب المحل لدى الشركة: اسم المستخدم وكلمة المرور ورمز الدخول مشفّرة معاً (ENC_KEY) في secret
CREATE TABLE IF NOT EXISTS delivery_accounts (
  shop_id TEXT NOT NULL,
  provider TEXT NOT NULL,                 -- waseet
  secret TEXT NOT NULL,                   -- v1.iv.cipher ← {username, password, token}
  status TEXT NOT NULL DEFAULT 'ok',      -- ok | auth_failed (تغيّرت كلمة المرور عند الشركة)
  last_error TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (shop_id, provider)
);

-- الشحنات: معرّفات الشركة وحالتها وأجورها فقط
CREATE TABLE IF NOT EXISTS delivery_shipments (
  shop_id TEXT NOT NULL,
  ref TEXT NOT NULL,                      -- مفتاح يولّده البرنامج لكل إرسال: الإعادة لا تُنشئ طلباً ثانياً
  provider TEXT NOT NULL,
  ext_id TEXT,                            -- id عند الشركة (للاستعلام عن الحالة)
  qr_id TEXT,                             -- رقم الوصل (للتعديل وللطباعة)
  receipt_url TEXT,                       -- رابط وصل الشركة (PDF)
  state TEXT NOT NULL,                    -- sending | uncertain | pending | out | issue | delivered | returned | cancelled
  ext_status_id TEXT,
  ext_status TEXT,                        -- نص الحالة كما تكتبه الشركة
  issue_note TEXT,                        -- ملاحظة المندوب
  price INTEGER NOT NULL,                 -- المبلغ المطلوب من الزبون (مع أجور التوصيل)
  fee INTEGER,                            -- أجور التوصيل عند الشركة
  ext_invoice_id TEXT,                    -- فاتورة الشركة للتاجر (-1 = لم تدخل فاتورة)
  paid_by_driver INTEGER NOT NULL DEFAULT 0, -- استلمت الشركة المبلغ من المندوب
  notified_state TEXT,                    -- آخر حالة أُرسل عنها تنبيه
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  synced_at INTEGER,
  PRIMARY KEY (shop_id, ref)
);
CREATE INDEX IF NOT EXISTS idx_delivery_active ON delivery_shipments(state, synced_at);
CREATE INDEX IF NOT EXISTS idx_delivery_shop ON delivery_shipments(shop_id, updated_at);

-- قوائم الشركة العامة (المحافظات، المناطق، أحجام الطرود) — مخزّنة أسبوعاً
CREATE TABLE IF NOT EXISTS delivery_lookups (
  key TEXT PRIMARY KEY,                   -- waseet:citys | waseet:regions:<city> | waseet:sizes | waseet:statuses
  body TEXT NOT NULL,
  fetched_at INTEGER NOT NULL
);
