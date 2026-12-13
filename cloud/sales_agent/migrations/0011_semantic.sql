-- 🧠 البحث بالمعنى: متجه لكل مادة (embeddinggemma-300m، int8 بصيغة base64). انظر src/semantic.js.
-- h = بصمة نص المادة والنموذج: تتغير فيُعاد الحساب. تُحذف مع حذف المادة (syncVectors).
CREATE TABLE IF NOT EXISTS product_vecs (
  shop_id TEXT NOT NULL,
  pid INTEGER NOT NULL,
  h TEXT NOT NULL,
  v TEXT NOT NULL,
  PRIMARY KEY (shop_id, pid)
);
