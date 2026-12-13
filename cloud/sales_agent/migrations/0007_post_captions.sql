-- نص المنشورات المربوطة بالمواد (يُجلب من فيسبوك وإنستغرام): ليعرف الموظف المادة حين ينسخ الزبون نص المنشور.
-- caption فارغ = حاولنا ولم نجد نصاً (يُعاد بعد 6 ساعات).
CREATE TABLE IF NOT EXISTS post_captions (
  shop_id TEXT NOT NULL,
  link_key TEXT NOT NULL,
  caption TEXT NOT NULL DEFAULT '',
  fetched_at INTEGER NOT NULL,
  PRIMARY KEY (shop_id, link_key)
);
