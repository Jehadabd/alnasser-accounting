-- مواد تُشترى عادةً مع المادة (من «البحث الذكي» في البرنامج) لاقتراحها على الزبون، وفهرس لحجز كمية الطلبات المفتوحة
ALTER TABLE products ADD COLUMN related TEXT;          -- أرقام مواد مفصولة بفواصل، الأقوى أولاً
CREATE INDEX IF NOT EXISTS idx_orders_open ON orders(shop_id, status, created_at);
