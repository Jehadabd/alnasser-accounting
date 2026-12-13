-- أسماء أخرى للمادة (يكتبها المحل في البرنامج): تُفهرس للبحث مع الاسم.
ALTER TABLE products ADD COLUMN aliases TEXT;
-- نسخة الفهرس: عند تغيّر طريقة التطبيع يُعاد فهرسة مواد المحل تلقائياً عند أول بحث.
ALTER TABLE shops ADD COLUMN fts_v INTEGER NOT NULL DEFAULT 0;
