-- مدة التوفر بدل الكمية، وانتهاء ترخيص المحل (يُحدَّث من كل طلب موثّق من البرنامج)
ALTER TABLE products ADD COLUMN added_at INTEGER;      -- وقت إضافة المادة في البرنامج (ms)
ALTER TABLE products ADD COLUMN avail_until INTEGER;   -- «متاحة حتى» يضعها صاحب المحل يدوياً (ms)
ALTER TABLE shops ADD COLUMN license_until INTEGER;    -- نهاية الترخيص مع المهلة (ms)، 0 = بلا انتهاء
ALTER TABLE shops ADD COLUMN seen_at INTEGER;          -- آخر طلب موثّق من برنامج المحل (ms)
