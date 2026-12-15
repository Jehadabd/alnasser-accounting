-- 💵 المبالغ المدفوعة فعلاً: دفعة لكل اشتراك أو تجديد أو فرق ترقية، تُدخَل من أداة الأدمن.
-- الدفعة تغطي مدة [from_ms, until_ms) وتُوزَّع بالتساوي على دورات الإيراد الشهرية التي تغطيها (انظر ledger.js):
-- دورة عليها دفعة = إيرادها المبلغ الفعلي، ودورة بلا دفعة = سعر الباقة الرسمي.
CREATE TABLE IF NOT EXISTS payments (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  shop_id TEXT NOT NULL,
  amount INTEGER NOT NULL,                   -- دينار عراقي
  plan_id TEXT NOT NULL DEFAULT '',
  from_ms INTEGER NOT NULL,
  until_ms INTEGER NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  paid_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_payments_shop ON payments(shop_id, until_ms);
CREATE INDEX IF NOT EXISTS idx_payments_until ON payments(until_ms);
