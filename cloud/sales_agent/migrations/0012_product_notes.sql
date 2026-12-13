-- وصف قصير وأسماء شائعة لكل مادة (product_notes.js).
-- gen_*: يولّدها نموذج المحل مرة واحدة لكل اسم. owner_*: تعديل صاحب المحل، ويغلب دائماً.
-- جدول منفصل عن products لأن المزامنة الكاملة تحذف المواد وتعيد كتابتها، فلا يضيع تعديل صاحب المحل.
CREATE TABLE IF NOT EXISTS product_notes (
  shop_id TEXT NOT NULL,
  pid INTEGER NOT NULL,
  src TEXT NOT NULL DEFAULT '',          -- اسم المادة الذي وُلّد له النص: تغيّر الاسم = توليد جديد
  gen_desc TEXT,                         -- NULL: لم يُولَّد (أو فشل الطلب)، '': النموذج لم يفهم الاسم
  gen_names TEXT,                        -- JSON: ["اسم", ...]
  owner_desc TEXT,                       -- NULL: لم يعدّله صاحب المحل
  owner_names TEXT,                      -- JSON، NULL: لم يعدّلها
  tried_at INTEGER NOT NULL DEFAULT 0,   -- آخر محاولة توليد (ms)
  updated_at INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (shop_id, pid)
);

-- قفل قصير لعمل خلفي لكل محل (حتى لا يولّد طلبان متزامنان النص نفسه مرتين).
CREATE TABLE IF NOT EXISTS shop_jobs (
  shop_id TEXT NOT NULL,
  job TEXT NOT NULL,
  until INTEGER NOT NULL,
  PRIMARY KEY (shop_id, job)
);
