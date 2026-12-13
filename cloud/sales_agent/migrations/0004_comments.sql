-- 💬 الرد على تعليقات منشورات فيسبوك وإنستغرام: رد علني قصير + رسالة خاصة واحدة للمعلّق.
-- status: pending (ينتظر موافقة صاحب المحل) | sent | partial (نجح أحدهما) | skipped | failed
CREATE TABLE IF NOT EXISTS comment_replies (
  comment_id TEXT NOT NULL,
  platform TEXT NOT NULL,                    -- facebook | instagram
  shop_id TEXT NOT NULL,
  channel_id TEXT NOT NULL,                  -- الصفحة أو حساب إنستغرام
  post_id TEXT,
  from_id TEXT,
  from_name TEXT,
  text TEXT NOT NULL,                        -- نص التعليق (مقصوص)
  product_pid INTEGER,                       -- المادة المرتبطة بالمنشور إن عُرفت
  reply_public TEXT,
  reply_private TEXT,
  status TEXT NOT NULL,
  note TEXT,                                 -- سبب التخطي أو الفشل
  created_at INTEGER NOT NULL,               -- وقت التعليق (ms)
  updated_at INTEGER NOT NULL,
  sent_at INTEGER,
  PRIMARY KEY (platform, comment_id)
);
CREATE INDEX IF NOT EXISTS idx_comment_replies_shop ON comment_replies (shop_id, status, created_at);
CREATE INDEX IF NOT EXISTS idx_comment_replies_sent ON comment_replies (shop_id, sent_at);
