// lib/services/database/core/database_migrations.dart
// إنشاء الجداول وترقيتها

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:sqflite/sqflite.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../dao/product_dao.dart';
import 'package:alnaser/services/database/core/database_helpers.dart'; // ✅ Explicit import
import '../dao/audit_dao.dart'; // 🗜️ أدوات تنظيف وضغط اللقطات
import '../business/snapshot_chain.dart'; // 🧬 النسخ المحفوظة فروقاً
import 'database_doctor.dart' show MaintenanceLog; // 🧰 ما فعلته الصيانة التلقائية
import '../business/stock_ledger.dart'; // 📦 دفتر المخزون المشترك
import 'catch_up_index.dart'; // ⏱️ التدارك عبر فهارس جزئية

/// فئة مسؤولة عن إدارة مخطط قاعدة البيانات والترقيات
class DatabaseMigrations {
  
  /// إنشاء الجداول الأساسية
  static Future<void> createTables(Database db) async {
    // 👥 جدول العملاء
    await db.execute('''
      CREATE TABLE IF NOT EXISTS customers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        phone TEXT,
        address TEXT,
        current_total_debt REAL NOT NULL,
        last_modified_at TEXT,
        sync_uuid TEXT,
        is_deleted INTEGER DEFAULT 0,
        sync_last_update_at TEXT,
        audio_note_path TEXT,
        UNIQUE(name, phone)
      )
    ''');

    // 💰 جدول المعاملات
    await db.execute('''
      CREATE TABLE IF NOT EXISTS transactions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        customer_id INTEGER NOT NULL,
        amount_changed REAL NOT NULL,
        transaction_date TEXT NOT NULL,
        transaction_note TEXT,
        balance_before_transaction REAL,
        new_balance_after_transaction REAL,
        invoice_id INTEGER,
        is_created_by_me INTEGER DEFAULT 1,
        is_uploaded INTEGER DEFAULT 0,
        transaction_uuid TEXT,
        checksum TEXT,
        transaction_type TEXT,
        description TEXT,
        audio_note_path TEXT,
        is_read_by_others INTEGER DEFAULT 0,
        created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (customer_id) REFERENCES customers (id) ON DELETE CASCADE,
        FOREIGN KEY (invoice_id) REFERENCES invoices (id) ON DELETE SET NULL
      )
    ''');
    
    // فهرس لجدول المعاملات لتحسين الأداء
    await db.execute('CREATE INDEX IF NOT EXISTS idx_transactions_customer_id ON transactions(customer_id);');
    // قاعدة قديمة جداً بلا العمود (الإصدار الأول): الفهرس كان يُفشل الترقية كلها
    // فتُرفض الاستعادة. يُنشأ هنا إن وُجد العمود، وإلا في ensureSchema بعد إضافته.
    if (await DatabaseHelpers.columnExists(db, 'transactions', 'transaction_uuid')) {
      await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS ux_transactions_uuid ON transactions(transaction_uuid) WHERE transaction_uuid IS NOT NULL;');
    }

    // 📦 جدول المنتجات
    await db.execute('''
      CREATE TABLE IF NOT EXISTS products (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        unit TEXT NOT NULL,
        unit_price REAL NOT NULL DEFAULT 0,
        cost_price REAL NOT NULL,
        pieces_per_unit INTEGER DEFAULT 1,
        length_per_unit REAL DEFAULT 1,
        price1 REAL NOT NULL DEFAULT 0,
        price2 REAL,
        price3 REAL,
        price4 REAL,
        price5 REAL,
        price6 REAL,
        image_path TEXT,
        category_id INTEGER,
        is_weighable INTEGER DEFAULT 0,
        base_weight REAL,
        weight_unit TEXT,
        has_expiry INTEGER DEFAULT 0,
        barcode TEXT,
        stock_quantity REAL DEFAULT 0.0,
        unit_costs TEXT,
        unit_hierarchy TEXT,
        alert_quantity REAL,
        alert_unit TEXT,
        sku TEXT,
        product_type TEXT,
        invoice_policy TEXT,
        name_norm TEXT,
        created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        last_modified_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
      )
    ''');

    // 🧾 جدول الفواتير
    await db.execute('''
      CREATE TABLE IF NOT EXISTS invoices (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_date TEXT NOT NULL,
        total_amount REAL NOT NULL,
        customer_name TEXT,
        customer_phone TEXT,
        customer_address TEXT,
        notes TEXT,
        items_json TEXT, 
        created_at TEXT NOT NULL,
        installer_id INTEGER,
        installer_name TEXT,
        final_total REAL DEFAULT 0,
        loading_fee REAL DEFAULT 0,
        return_amount REAL DEFAULT 0,
        is_locked INTEGER DEFAULT 0,
        discount REAL DEFAULT 0,
        status TEXT DEFAULT 'محفوظة',
        customer_id INTEGER,
        amount_paid_on_invoice REAL DEFAULT 0,
        points_rate REAL DEFAULT 1.0,
        is_created_by_me INTEGER DEFAULT 1,
        prepaid_by_receipts REAL DEFAULT 0, -- متقاعد: لا يُقرأ ولا يُكتب (الإصدار 50)
        FOREIGN KEY (installer_id) REFERENCES installers (id) ON DELETE SET NULL,
        FOREIGN KEY (customer_id) REFERENCES customers (id) ON DELETE SET NULL
      )
    ''');

    // 📦 جدول بنود الفاتورة
    await db.execute('''
      CREATE TABLE IF NOT EXISTS invoice_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER NOT NULL,
        product_name TEXT NOT NULL,
        unit TEXT NOT NULL,
        unit_price REAL NOT NULL,
        cost_price REAL NOT NULL,
        quantity_individual REAL NOT NULL,
        quantity_large_unit REAL NOT NULL,
        applied_price REAL NOT NULL,
        item_total REAL NOT NULL,
        product_id INTEGER,
        actual_cost_price REAL,
        sale_type TEXT,
        units_in_large_unit REAL,
        unique_id TEXT,
        FOREIGN KEY (invoice_id) REFERENCES invoices (id) ON DELETE CASCADE
      )
    ''');

    // 👷 جدول الفنيين
    await db.execute('''
      CREATE TABLE IF NOT EXISTS installers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        phone TEXT,
        points REAL DEFAULT 0,
        billed_amount REAL DEFAULT 0,
        total_points REAL DEFAULT 0.0
      )
    ''');

    // 🔧 جدول التسويات وتعديلات الفواتير
    await db.execute('''
      CREATE TABLE IF NOT EXISTS invoice_adjustments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER NOT NULL,
        adjustment_type TEXT NOT NULL,
        amount_delta REAL NOT NULL,
        reason TEXT,
        created_at TEXT NOT NULL,
        product_id INTEGER,
        product_name TEXT,
        quantity REAL,
        price REAL,
        unit TEXT,
        sale_type TEXT,
        units_in_large_unit REAL,
        settlement_payment_type TEXT,
        FOREIGN KEY (invoice_id) REFERENCES invoices (id) ON DELETE CASCADE
      )
    ''');

    // 📝 جدول سجلات الفواتير (Invoice Logs)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS invoice_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER NOT NULL,
        action TEXT NOT NULL,
        details TEXT,
        created_at TEXT NOT NULL,
        created_by TEXT,
        FOREIGN KEY (invoice_id) REFERENCES invoices (id) ON DELETE CASCADE
      )
    ''');

    // 🔍 جدول التدقيق المالي
    await db.execute('''
      CREATE TABLE IF NOT EXISTS financial_audit_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        operation_type TEXT NOT NULL,
        entity_type TEXT NOT NULL,
        entity_id INTEGER NOT NULL,
        old_values TEXT,
        new_values TEXT,
        notes TEXT,
        created_at TEXT NOT NULL
      )
    ''');

    // 📸 جدول لقطات الفواتير
    await db.execute('''
      CREATE TABLE IF NOT EXISTS invoice_snapshots (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER NOT NULL,
        version_number INTEGER NOT NULL DEFAULT 1,
        snapshot_type TEXT NOT NULL,
        customer_name TEXT,
        customer_phone TEXT,
        customer_address TEXT,
        invoice_date TEXT,
        payment_type TEXT,
        total_amount REAL,
        discount REAL,
        amount_paid REAL,
        loading_fee REAL,
        items_json TEXT,
        created_at TEXT NOT NULL,
        notes TEXT,
        FOREIGN KEY (invoice_id) REFERENCES invoices (id) ON DELETE CASCADE
      )
    ''');

    // 📑 جدول التصنيفات
    await db.execute('''
      CREATE TABLE IF NOT EXISTS categories (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        parent_id INTEGER,
        description TEXT,
        FOREIGN KEY (parent_id) REFERENCES categories (id) ON DELETE SET NULL
      )
    ''');

    // 📏 جدول الوحدات
    await db.execute('''
      CREATE TABLE IF NOT EXISTS units (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        is_default INTEGER DEFAULT 0,
        created_at TEXT NOT NULL
      )
    ''');
    
    // 🏷️ جدول باركودات المنتجات (متعددة لكل منتج)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_barcodes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        barcode TEXT NOT NULL,
        variant_label TEXT,
        cost_price REAL,
        sell_price REAL,
        is_default INTEGER DEFAULT 0,
        created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE,
        UNIQUE(barcode)
      )
    ''');
    
    // فهرس للبحث السريع بالباركود
    await db.execute('CREATE INDEX IF NOT EXISTS idx_product_barcodes_barcode ON product_barcodes(barcode);');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_product_barcodes_product_id ON product_barcodes(product_id);');
    
    // ⭐ جدول نقاط الفنيين
    await db.execute('''
      CREATE TABLE IF NOT EXISTS installer_points (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        installer_id INTEGER NOT NULL,
        invoice_id INTEGER,
        points REAL NOT NULL,
        reason TEXT,
        created_at TEXT NOT NULL,
        FOREIGN KEY (installer_id) REFERENCES installers (id) ON DELETE CASCADE,
        FOREIGN KEY (invoice_id) REFERENCES invoices (id) ON DELETE SET NULL
      )
    ''');
    
    // 📄 جدول أرشيف سندات القبض
    await db.execute('''
      CREATE TABLE IF NOT EXISTS customer_receipt_vouchers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        receipt_number INTEGER NOT NULL,
        customer_id INTEGER NOT NULL,
        customer_name TEXT NOT NULL,
        before_payment REAL NOT NULL,
        paid_amount REAL NOT NULL,
        after_payment REAL NOT NULL,
        transaction_id INTEGER,
        notes TEXT,
        created_at TEXT NOT NULL,
        FOREIGN KEY (customer_id) REFERENCES customers (id) ON DELETE CASCADE,
        FOREIGN KEY (transaction_id) REFERENCES transactions (id) ON DELETE SET NULL
      )
    ''');
    
    // 👤 جدول المستخدمين
    await db.execute('''
      CREATE TABLE IF NOT EXISTS users (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT NOT NULL UNIQUE,
        password_hash TEXT NOT NULL,
        role TEXT NOT NULL DEFAULT 'accountant',
        created_at TEXT NOT NULL
      )
    ''');
    
    // 🔑 جدول صلاحيات المستخدمين
    await db.execute('''
      CREATE TABLE IF NOT EXISTS user_permissions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        permission_key TEXT NOT NULL,
        FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
        UNIQUE(user_id, permission_key)
      )
    ''');
    
    // 🏭 جدول الموردين
    await db.execute('''
      CREATE TABLE IF NOT EXISTS suppliers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        phone TEXT,
        address TEXT,
        currency TEXT NOT NULL DEFAULT 'IQD',
        payment_terms TEXT DEFAULT 'cash',
        credit_days INTEGER DEFAULT 0,
        total_debt_iqd REAL NOT NULL DEFAULT 0.0,
        total_debt_usd REAL NOT NULL DEFAULT 0.0,
        total_invoices INTEGER DEFAULT 0,
        total_payments INTEGER DEFAULT 0,
        notes TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    
    // 📥 جدول فواتير المشتريات
    await db.execute('''
      CREATE TABLE IF NOT EXISTS purchase_invoices (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_number TEXT NOT NULL,
        supplier_id INTEGER NOT NULL,
        total_amount REAL NOT NULL DEFAULT 0.0,
        paid_amount REAL NOT NULL DEFAULT 0.0,
        currency TEXT NOT NULL DEFAULT 'IQD',
        status TEXT NOT NULL DEFAULT 'draft',
        date TEXT NOT NULL,
        due_date TEXT,
        created_by_user_id INTEGER,
        notes TEXT,
        last_modified_at TEXT,
        delegate_id INTEGER,
        attachment_path TEXT,
        FOREIGN KEY (supplier_id) REFERENCES suppliers (id) ON DELETE CASCADE,
        FOREIGN KEY (delegate_id) REFERENCES supplier_delegates (id) ON DELETE SET NULL
      )
    ''');

    // 👤 جدول المندوبين (Delegates) - New for ERP
    await db.execute('''
      CREATE TABLE IF NOT EXISTS supplier_delegates (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        supplier_id INTEGER NOT NULL,
        name TEXT NOT NULL,
        phone TEXT,
        notes TEXT,
        is_active INTEGER DEFAULT 1,
        created_at TEXT NOT NULL,
        FOREIGN KEY (supplier_id) REFERENCES suppliers (id) ON DELETE CASCADE
      )
    ''');
    
    // 📦 جدول بنود فواتير المشتريات
    await db.execute('''
      CREATE TABLE IF NOT EXISTS purchase_invoice_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER NOT NULL,
        product_id INTEGER NOT NULL,
        unit_name TEXT NOT NULL,
        quantity REAL NOT NULL,
        unit_price REAL NOT NULL,
        conversion_factor REAL NOT NULL DEFAULT 1.0,
        total_price REAL NOT NULL,
        received_quantity REAL DEFAULT 0.0,
        FOREIGN KEY (invoice_id) REFERENCES purchase_invoices (id) ON DELETE CASCADE,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE RESTRICT
      )
    ''');
    
    // 💳 جدول مدفوعات الموردين
    await db.execute('''
      CREATE TABLE IF NOT EXISTS supplier_payments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        payment_number TEXT NOT NULL,
        supplier_id INTEGER NOT NULL,
        invoice_id INTEGER,
        amount REAL NOT NULL,
        currency TEXT NOT NULL DEFAULT 'IQD',
        payment_method TEXT NOT NULL,
        reference_number TEXT,
        date TEXT NOT NULL,
        notes TEXT,
        created_by_user_id INTEGER,
        FOREIGN KEY (supplier_id) REFERENCES suppliers (id) ON DELETE CASCADE,
        FOREIGN KEY (invoice_id) REFERENCES purchase_invoices (id) ON DELETE SET NULL
      )
    ''');
    
    // 🔄 جدول عمليات المزامنة
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_operations (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          local_sequence INTEGER,
          operation_id TEXT UNIQUE,
          operation_type TEXT,
          entity_table TEXT,
          entity_id INTEGER,
          data_payload TEXT,
          timestamp TEXT,
          device_id TEXT,
          status TEXT DEFAULT 'pending',
          uploaded_at TEXT
      )
    ''');
    
    // 🔄 جدول العمليات المطبقة
    await db.execute('''
        CREATE TABLE IF NOT EXISTS sync_applied_operations (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            operation_id TEXT UNIQUE,
            device_id TEXT,
            applied_at TEXT
        )
    ''');
    
    // 🔄 جدول حالة المزامنة
    await db.execute('''
        CREATE TABLE IF NOT EXISTS sync_state (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            device_id TEXT,
            device_name TEXT,
            local_sequence INTEGER DEFAULT 0,
            synced_up_to_global INTEGER DEFAULT 0,
            last_sync_at TEXT,
            secret_key_hash TEXT
        )
    ''');
    
    // 🔄 جدول سجل المزامنة
    await db.execute('''
        CREATE TABLE IF NOT EXISTS sync_audit_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            sync_start_time TEXT NOT NULL,
            sync_end_time TEXT,
            sync_type TEXT, -- Auto/Manual/Full/Delta
            operations_uploaded INTEGER DEFAULT 0,
            operations_downloaded INTEGER DEFAULT 0,
            operations_applied INTEGER DEFAULT 0,
            operations_failed INTEGER DEFAULT 0,
            success INTEGER DEFAULT 0, -- 1 success, 0 failure
            error_message TEXT,
            affected_customers TEXT, -- JSON Array of IDs
            warnings TEXT,
            device_id TEXT,
            backup_path TEXT
        )
    ''');

    // 🔒 جدول الأقفال (للمنع من التعديل المتزامن)
    await db.execute('''
        CREATE TABLE IF NOT EXISTS resource_locks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            resource_type TEXT NOT NULL, -- 'customer', 'invoice'
            resource_id INTEGER NOT NULL,
            locked_by_device_id TEXT NOT NULL,
            locked_by_user_name TEXT,
            locked_at TEXT NOT NULL,
            expires_at TEXT NOT NULL,
            UNIQUE(resource_type, resource_id)
        )
    ''');

    await _createFtsTable(db);
    await _createProductSpecsTable(db);
    
    // 📊 View: product_price_stats
    await db.execute('''
      CREATE VIEW IF NOT EXISTS product_price_stats AS
      SELECT 
        product_id,
        AVG(applied_price) as median_price,
        COUNT(*) as sales_count
      FROM invoice_items
      GROUP BY product_id
    ''');

    // 📊 View: recent_sales_buffer
    await db.execute('''
      CREATE VIEW IF NOT EXISTS recent_sales_buffer AS
      SELECT 
        ii.product_id,
        ii.applied_price as price,
        i.invoice_date
      FROM invoice_items ii
      JOIN invoices i ON ii.invoice_id = i.id
    ''');

    // 🏷️ 1NF: جدول شرائح الأسعار المنفصل لكل منتج (إلغاء price1..price6)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_prices (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        tier_index INTEGER NOT NULL,
        tier_name TEXT NOT NULL,
        price_cents INTEGER NOT NULL DEFAULT 0,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE,
        UNIQUE(product_id, tier_index)
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_product_prices_product_id ON product_prices(product_id);');

    // 📏 1NF: جدول الوحدات وتدرج الوحدات المنفصل لكل منتج
    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_units (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        unit_name TEXT NOT NULL,
        conversion_factor REAL NOT NULL DEFAULT 1.0,
        cost_price_cents INTEGER,
        is_base_unit INTEGER DEFAULT 0,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_product_units_product_id ON product_units(product_id);');

    // ⚡ فهارس الأداء على كافة المفاتيح الأجنبية لضمان سرعة الاستعلام 100%
    await db.execute('CREATE INDEX IF NOT EXISTS idx_invoice_items_invoice_id ON invoice_items(invoice_id);');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_invoice_items_product_id ON invoice_items(product_id);');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_invoices_customer_id ON invoices(customer_id);');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_invoices_date ON invoices(invoice_date);');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_purchase_invoices_supplier ON purchase_invoices(supplier_id);');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_purchase_invoice_items_invoice ON purchase_invoice_items(invoice_id);');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_purchase_invoice_items_product ON purchase_invoice_items(product_id);');

    // 📊 3NF Views: حساب الأرصدة والديون ديناميكياً بدون تناقض (Data Consistency Views)
    await db.execute('''
      CREATE VIEW IF NOT EXISTS customer_balances_view AS
      SELECT 
        c.id as customer_id,
        c.name,
        c.phone,
        c.address,
        COALESCE(c.current_total_debt, 0) as current_total_debt,
        COALESCE(SUM(t.amount_changed), 0) as calculated_total_debt
      FROM customers c
      LEFT JOIN transactions t ON c.id = t.customer_id AND (t.is_deleted IS NULL OR t.is_deleted = 0)
      WHERE (c.is_deleted IS NULL OR c.is_deleted = 0)
      GROUP BY c.id;
    ''',);

    await db.execute('''
      CREATE VIEW IF NOT EXISTS supplier_balances_view AS
      SELECT 
        s.id as supplier_id,
        s.name,
        s.phone,
        s.total_debt_iqd,
        s.total_debt_usd
      FROM suppliers s;
    ''',);
  }

  // إنشاء جدول FTS5 للبحث السريع
  static Future<void> _createFtsTable(Database db) async {
    try {
      // ⏱️ سليم ⇒ لا شيء. كان يُحذف ويُعاد بناؤه عند كل فتح (مرتين: هنا وفي المخطط
      //    المرجعي) فيُعاد فهرسة كل المواد في كل تشغيل. المشغّلات الثلاثة تُبقيه
      //    مطابقاً لجدول المواد؛ يُعاد بناؤه فقط إن نقص الجدول أو مشغّل أو اختلف شكله.
      if (await _ftsHealthy(db)) return;
      // إجبار إعادة بناء الجدول والترايغرز في حال كان الهيكل القديم تالفاً
      await db.execute('DROP TRIGGER IF EXISTS products_ai;');
      await db.execute('DROP TRIGGER IF EXISTS products_ad;');
      await db.execute('DROP TRIGGER IF EXISTS products_au;');
      await db.execute('DROP TABLE IF EXISTS products_fts;');
      
      await db.execute('''
        CREATE VIRTUAL TABLE products_fts USING fts5(
          name, 
          unit, 
          content='products', 
          content_rowid='id'
        );
      ''');
      
      // الترايغرز
      await db.execute('''
        CREATE TRIGGER products_ai AFTER INSERT ON products BEGIN
          INSERT INTO products_fts(rowid, name, unit) VALUES (new.id, new.name, new.unit);
        END;
      ''');
      await db.execute('''
        CREATE TRIGGER products_ad AFTER DELETE ON products BEGIN
          INSERT INTO products_fts(products_fts, rowid, name, unit) VALUES('delete', old.id, old.name, old.unit);
        END;
      ''');
      await db.execute('''
        CREATE TRIGGER products_au AFTER UPDATE OF name, unit ON products BEGIN
          INSERT INTO products_fts(products_fts, rowid, name, unit) VALUES('delete', old.id, old.name, old.unit);
          INSERT INTO products_fts(rowid, name, unit) VALUES (new.id, new.name, new.unit);
        END;
      ''');
      
      // rebuild index
      await ProductDao(getDatabase: () async => db).rebuildFTSIndex();
    } catch (e) {
      debugPrint('FTS5 Error: $e');
    }
  }

  static Future<bool> _ftsHealthy(Database db) async {
    try {
      final rows = await db.rawQuery(
          "SELECT name, sql FROM sqlite_master WHERE name IN ('products_fts', 'products_ai', 'products_ad', 'products_au')");
      final sql = {for (final r in rows) '${r['name']}': '${r['sql'] ?? ''}'};
      final t = sql['products_fts'] ?? '';
      if (!t.contains('fts5') || !t.contains("content='products'") || !t.contains('unit')) return false;
      for (final trg in const ['products_ai', 'products_ad', 'products_au']) {
        final s = sql[trg];
        if (s == null || !s.contains('products_fts') || !s.contains('unit')) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _createProductSpecsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_specs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER,
        spec_key TEXT,
        spec_value TEXT,
        is_searchable INTEGER DEFAULT 1,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE
      )
    ''');
  }


  // ═══════════════════════════════════════════════════════════════════════════
  // 🗜️ هجرات تصغير قاعدة البيانات
  // ═══════════════════════════════════════════════════════════════════════════

  /// 🧹 حذف بقايا مزامنة Google Drive.
  /// هذه الجداول طابور رفع محلي لم يعد له كاتب واحد في التطبيق (المزامنة عبر
  /// Firebase ولها جداولها المستقلة)، ولا معنى له في قاعدة مستعادة على جهاز
  /// آخر — بل هو ضارّ: جهاز جديد لا يجوز أن يرث طابور رفع جهاز قديم.
  /// ⚠️ جدول sync_state لا يُمسّ: مزامنة Firebase تستعمله لتاريخ آخر مزامنة.
  /// تعمل على أي قاعدة: إن وُجدت صفوف حُذفت، وإن لم توجد فلا شيء يحدث.
  static Future<int> purgeDriveSyncLeftovers(Database db) async {
    const leftovers = <String>[
      'sync_operations',
      'sync_applied_operations',
      'sync_audit_log',
    ];
    int purged = 0;
    for (final table in leftovers) {
      try {
        purged += await db.delete(table);
      } catch (_) {
        // الجدول غير موجود على هذه القاعدة
      }
    }
    if (purged > 0) {
      debugPrint('🧹 هجرة: حُذف $purged صفاً من بقايا مزامنة Google Drive');
      MaintenanceLog.add('حُذف $purged صفاً من بقايا مزامنة Google Drive القديمة (سجلات تقنية، ليست بيانات مالية)');
    }
    return purged;
  }

  /// 🗜️ ضغط اللقطات النصية (القديمة) وحذف المطابقة حرفياً لسابقتها.
  ///
  /// يعمل متى وُجدت في القاعدة لقطة نصية — لا علَم على الجهاز: كان العلَم في
  /// إعدادات الجهاز، فقاعدةٌ استُعيدت بعد أول تشغيل لا تُضغط أبداً (وُجد هذا فعلاً:
  /// 11,174 لقطة نصية و4,035 مكررة = 60 من 89 ميغابايت). اللقطات الجديدة تُكتب
  /// مضغوطة، فبعد مرور واحد لا يبقى ما يُشغّله.
  ///   • دفعات من 200 داخل معاملة واحدة لكل دفعة، وبمؤشّر (invoice_id, id).
  ///   • لا تُحذف إلا لقطة مطابقة لسابقتها في كل حقل — لا يضيع شيء من التاريخ.
  ///   • لقطة أصنافها لا تُقرأ (JSON تالف): تُضغط كما هي حرفياً، لا تُستبدل بقائمة فارغة.
  ///   • ⏱️ البحث عن لقطة نصية كان يمرّ على كل اللقطات عند كل تشغيل (140 ألفاً بعد
  ///     اختبار المئة ألف = ثوانٍ قبل ظهور البرنامج). الآن علامة داخل القاعدة نفسها
  ///     (db_meta): آخر لقطة فُحصت، فلا يُفحص إلا ما بعدها. القاعدة المستعادة تحمل
  ///     علامتها أو لا علامة لها فتُفحص كلها مرة — كما كان.
  static Future<int> compactInvoiceSnapshotsOnce(Database db) async {
    int checkedUpTo = 0, maxId = 0;
    try {
      await db.execute('CREATE TABLE IF NOT EXISTS db_meta (k TEXT PRIMARY KEY, v INTEGER)');
      final m = await db.rawQuery("SELECT v FROM db_meta WHERE k = 'snap_text_checked_upto'");
      checkedUpTo = m.isEmpty ? 0 : ((m.first['v'] as num?)?.toInt() ?? 0);
      maxId = ((await db.rawQuery('SELECT COALESCE(MAX(id), 0) AS m FROM invoice_snapshots')).first['m'] as num)
          .toInt();
      final pending = await db.rawQuery(
          "SELECT 1 FROM invoice_snapshots WHERE id > ? AND typeof(items_json) = 'text' LIMIT 1", [checkedUpTo]);
      if (pending.isEmpty) {
        if (maxId > checkedUpTo) await _markSnapshotsChecked(db, maxId);
        return 0;
      }
    } catch (_) {
      return 0; // لا جدول لقطات في هذه القاعدة
    }
    final n = await _compactInvoiceSnapshots(db);
    // بعد الضغط لا يبقى نص حتى maxId (الضغط يمرّ على كل اللقطات)
    try {
      final left = await db.rawQuery(
          "SELECT 1 FROM invoice_snapshots WHERE id <= ? AND typeof(items_json) = 'text' LIMIT 1", [maxId]);
      if (left.isEmpty) await _markSnapshotsChecked(db, maxId);
    } catch (_) {}
    return n;
  }

  static Future<void> _markSnapshotsChecked(Database db, int upTo) => db.rawInsert(
      "INSERT OR REPLACE INTO db_meta (k, v) VALUES ('snap_text_checked_upto', ?)", [upTo]);

  static Future<int> _compactInvoiceSnapshots(Database db) async {
    try {
      int scanned = 0, removed = 0, rewritten = 0;
      int cursorInvoiceId = -1, cursorId = -1;
      int prevInvoiceId = -1;
      String prevItemsJson = '';
      Map<String, Object?> prevRow = <String, Object?>{};

      while (true) {
        final rows = await db.rawQuery('''
          SELECT id, invoice_id, customer_name, customer_phone, customer_address,
                 invoice_date, payment_type, total_amount, discount, amount_paid,
                 loading_fee, invoice_notes, items_json
          FROM invoice_snapshots
          WHERE (invoice_id > ?) OR (invoice_id = ? AND id > ?)
          ORDER BY invoice_id ASC, id ASC
          LIMIT 200
        ''', [cursorInvoiceId, cursorInvoiceId, cursorId]);
        if (rows.isEmpty) break;

        final batch = db.batch();
        for (final row in rows) {
          final id = (row['id'] as int?) ?? 0;
          final invoiceId = (row['invoice_id'] as int?) ?? 0;
          cursorInvoiceId = invoiceId;
          cursorId = id;
          scanned++;

          final raw = row['items_json'];
          // 🧬 نسخة محفوظة فرقاً: لا تُقارن ولا تُستبدل — تُضغط كما هي حرفياً فقط
          final decodedText = AuditDao.decodeSnapshotItems(raw);
          if (SnapshotChain.isDelta(decodedText)) {
            if (raw is String) {
              batch.update('invoice_snapshots', {'items_json': AuditDao.encodeSnapshotItems(decodedText)},
                  where: 'id = ?', whereArgs: [id]);
              rewritten++;
            }
            prevInvoiceId = -1; // لا تُعدّ النسخة التالية مكررة لما قبل الفرق
            continue;
          }
          final parsed = AuditDao.decodeSnapshotItemRows(raw);
          final rawText = raw is String ? raw.trim() : '';
          // نص غير فارغ لم يُقرأ منه شيء = JSON تالف: يُحفظ حرفياً
          final unreadable = parsed.isEmpty && rawText.isNotEmpty && rawText != '[]';
          final itemsJson = unreadable ? rawText : AuditDao.buildSnapshotItemsJson(parsed);

          final bool duplicate = !unreadable &&
              invoiceId == prevInvoiceId &&
              itemsJson == prevItemsJson &&
              (row['customer_name'] as String?) == (prevRow['customer_name'] as String?) &&
              (row['customer_phone'] as String?) == (prevRow['customer_phone'] as String?) &&
              (row['customer_address'] as String?) == (prevRow['customer_address'] as String?) &&
              (row['invoice_date'] as String?) == (prevRow['invoice_date'] as String?) &&
              (row['payment_type'] as String?) == (prevRow['payment_type'] as String?) &&
              (row['invoice_notes'] as String?) == (prevRow['invoice_notes'] as String?) &&
              AuditDao.sameSnapshotNum(row['total_amount'], prevRow['total_amount']) &&
              AuditDao.sameSnapshotNum(row['discount'], prevRow['discount']) &&
              AuditDao.sameSnapshotNum(row['amount_paid'], prevRow['amount_paid']) &&
              AuditDao.sameSnapshotNum(row['loading_fee'], prevRow['loading_fee']);

          if (duplicate) {
            batch.delete('invoice_snapshots', where: 'id = ?', whereArgs: [id]);
            removed++;
            continue;
          }
          if (raw is String) {
            batch.update('invoice_snapshots', {'items_json': AuditDao.encodeSnapshotItems(itemsJson)},
                where: 'id = ?', whereArgs: [id]);
            rewritten++;
          }
          prevInvoiceId = invoiceId;
          prevItemsJson = itemsJson;
          prevRow = Map<String, Object?>.from(row)..remove('items_json');
        }
        await batch.commit(noResult: true);
      }
      if (removed > 0 || rewritten > 0) {
        debugPrint('🗜️ هجرة اللقطات: فُحصت $scanned لقطة — ضُغطت $rewritten وحُذفت $removed مكررة');
        MaintenanceLog.add('ضُغطت $rewritten لقطة من سجل تعديل الفواتير، وحُذفت $removed لقطة مكررة '
            '(مطابقة تماماً للتي قبلها — لا يضيع شيء من السجل)');
      }
      return removed + rewritten;
    } catch (e) {
      // ما كُتب من دفعات سليم؛ الباقي يُكمَّل في التشغيل القادم (ما زالت نصية)
      debugPrint('⚠️ هجرة ضغط اللقطات تعذّرت: $e');
      return 0;
    }
  }

  /// ضمان وجود جميع الأعمدة المطلوبة في الجداول
  static Future<void> ensureSchema(Database db) async {
    // 🛡️ قبل أي شيء: قيد UNIQUE قديم على رقم الفاتورة وحده (موجود في قواعد
    //    debt_book وإصدارات قديمة). بقاؤه أثناء إكمال الترقيم أدناه يسبّب
    //    «UNIQUE constraint failed: invoices.invoice_number». الرقم ليس هوية
    //    (الهوية invoice_uuid)؛ يُستبدل بفهرس بحث عادي. آمن التكرار.
    await dropLegacyUniqueInvoiceNumber(db);

    // 0. 👥 أعمدة العملاء الأساسية المفقودة في قواعد البيانات القديمة
    //    (تُضاف أولاً حتى لا يمنعها أي خطأ لاحق في هذه الدالة)
    //    سبب الخطأ: no such column: sync_last_update_at عند حذف عميل
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'sync_uuid', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'is_deleted', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'sync_last_update_at', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'audio_note_path', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'last_modified_at', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'current_total_debt_cents', 'INTEGER DEFAULT 0');

    // 1. إصلاح مشكلة price6 (إضافة العمود إذا لم يكن موجوداً)
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'price6', 'REAL');
    
    // 2. إضافة عمود تاريخ الانتهاء (للميزة الجديدة)
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'expiry_date', 'TEXT');
    
    // 3. إضافة عمود تنبيه الصلاحية (اختياري، إذا كنا سنستخدمه)
    // await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'expiry_alert_threshold', 'INTEGER');

    // 4. التأكد من وجود جدول المندوبين (للميزة الجديدة)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS supplier_delegates (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        supplier_id INTEGER NOT NULL,
        name TEXT NOT NULL,
        phone TEXT,
        notes TEXT,
        is_active INTEGER DEFAULT 1,
        FOREIGN KEY (supplier_id) REFERENCES suppliers (id) ON DELETE CASCADE
      )
    ''');

    // 5. إضافة عمود delegate_id لجدول فواتير الشراء (إذا لم يكن موجوداً)
    // نستخدم rawQuery للتأكد لأن addColumnIfNotExists قد لا تدعم FK حالياً
    try {
      final cols = await db.rawQuery('PRAGMA table_info(purchase_invoices);');
      final hasDelegateId = cols.any((c) => (c['name'] == 'delegate_id'));
      if (!hasDelegateId) {
        await db.execute('ALTER TABLE purchase_invoices ADD COLUMN delegate_id INTEGER REFERENCES supplier_delegates(id) ON DELETE SET NULL;');
      }
      
      // 6. إضافة عمود last_modified_at لجدول فواتير الشراء
      final hasLastMod = cols.any((c) => (c['name'] == 'last_modified_at'));
      if (!hasLastMod) {
         await db.execute('ALTER TABLE purchase_invoices ADD COLUMN last_modified_at TEXT;');
      }

      // 7. إضافة عمود attachment_path لجدول فواتير الشراء
      final hasAttachment = cols.any((c) => (c['name'] == 'attachment_path'));
      if (!hasAttachment) {
         await db.execute('ALTER TABLE purchase_invoices ADD COLUMN attachment_path TEXT;');
      }

      // 8. إضافة أعمدة Odoo (sku, product_type, invoice_policy)
      await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'sku', 'TEXT');
      await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'product_type', 'TEXT');
      await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'invoice_policy', 'TEXT');

    } catch (_) {
      // قد تفشل إذا كان الجدول غير موجود أصلاً (سيتم إنشاؤه بالكامل لاحقاً)
    }
    
    // 9. إضافة أعمدة المنتج الجديدة (has_expiry, expiry_alert_days)
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'has_expiry', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'expiry_alert_days', 'INTEGER');
    
    // 10. إضافة أعمدة الفاتورة الجديدة (created_by_user_id, created_by_username, payment_type)
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'created_by_user_id', 'INTEGER');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'created_by_username', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'payment_type', 'TEXT DEFAULT \'دين\'');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'last_modified_at', 'TEXT');

    // 🔥 أعمدة مزامنة Firebase للفواتير (مفاتيح الهوية وحل التعارضات)
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'invoice_uuid', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'creator_device_id', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'version', 'INTEGER DEFAULT 1');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'is_synced', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'monthly_sequence_number', 'INTEGER');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'notes', 'TEXT');
    // عمود متقاعد (الإصدار 50 — انظر DatabaseConfig.databaseVersion): لا يُقرأ ولا يُكتب. يبقى
    // كي يكون شكل القاعدة واحداً على كل الأجهزة.
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'prepaid_by_receipts', 'REAL DEFAULT 0');
    // فهرس فريد على invoice_uuid (يسمح بـ NULL لأداء آمن للفواتير القديمة)
    try {
      await db.execute(
          'CREATE UNIQUE INDEX IF NOT EXISTS ux_invoices_invoice_uuid ON invoices(invoice_uuid) WHERE invoice_uuid IS NOT NULL;');
    } catch (_) {}

    // 11. إضافة أعمدة العملاء المفقودة
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'general_note', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'created_at', 'TEXT');
    
    // 12. إضافة عمود name_norm للبحث العربي المطبع
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'name_norm', 'TEXT');

    // 13. إضافة أعمدة بنود الفاتورة المفقودة (حرجة لنظام المخزون)
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_items', 'product_id', 'INTEGER');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_items', 'unique_id', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_items', 'actual_cost_price', 'REAL');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_items', 'sale_type', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_items', 'units_in_large_unit', 'REAL');

    // 14. إضافة أعمدة التعديلات (لضمان عمل الاسترجاع)
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_adjustments', 'product_id', 'INTEGER');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_adjustments', 'sale_type', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_adjustments', 'units_in_large_unit', 'REAL');
    
    // 15. إضافة أعمدة الموردين المفقودة
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'current_balance', 'REAL DEFAULT 0.0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'total_purchases', 'REAL DEFAULT 0.0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'last_modified_at', 'TEXT');

    // 16. إضافة عمود created_by لجدول لقطات الفواتير
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_snapshots', 'created_by', 'TEXT');
    
    // 17. إضافة عمود invoice_notes لفصل ملاحظات الفاتورة عن ملاحظات النظام/السجل
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_snapshots', 'invoice_notes', 'TEXT');

    // 18. إضافة عمود sync_uuid لجدول المعاملات (مفقود ويسبب خطأ)
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'sync_uuid', 'TEXT');
    
    // 19. إضافة أعمدة التنبيهات للمنتجات (alert_quantity, alert_unit)
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'alert_quantity', 'REAL');
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'alert_unit', 'TEXT');
    
    // 20. إضافة عمود المخزون إذا لم يكن موجوداً
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'stock_quantity', 'REAL DEFAULT 0.0');

    // 21. إضافة عمود الملاحظات للفواتير (مفقود ويسبب خطأ)
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'notes', 'TEXT');

    // 22. إصلاحات المزامنة: إضافة أعمدة مفقودة تسبب أخطاء SQL
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'is_deleted', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'synced_at', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'is_created_by_me', 'INTEGER DEFAULT 1');
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'last_debt_added', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'last_modified_at', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'is_created_by_me', 'INTEGER DEFAULT 1');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'is_deleted', 'INTEGER DEFAULT 0');

    // 22.أ. 🔒 الربط الذري بين المعاملة والفاتورة عبر UUID (مزامنة ذرية)
    // ضروري لنقل "حزمة الفاتورة" (فاتورة + معاملاتها) كوحدة واحدة غير قابلة للتجزئة،
    // بحيث يصل أثرها المالي للعميل على كل الأجهزة مع الفاتورة نفسها.
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'invoice_sync_uuid', 'TEXT');
    // فهرس لتسرييع البحث عن معاملات الفاتورة أثناء الاستقبال
    try {
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_transactions_invoice_sync_uuid
        ON transactions(invoice_sync_uuid) WHERE invoice_sync_uuid IS NOT NULL
      ''');
    } catch (_) {}
    // ⚡ فهرس تاريخ القيود: ملخص الفترة («اليوم بلمحة»، التقارير) يقرأ أيام الفترة فقط
    //    بدل المرور على كل القيود. لا يغيّر أي بيانات (CREATE INDEX IF NOT EXISTS).
    await _tryExecQuiet(db, 'CREATE INDEX IF NOT EXISTS idx_transactions_date ON transactions(transaction_date)');

    // 22.ب. 🛡️ أعمدة سلامة المزامنة (محاكاة 10 أجهزة — tools/sync_sim)
    //   origin_device_id   : الجهاز المالك لمعاملة وصلت من المزامنة.
    //   remote_ver         : وقت الخادم لآخر نسخة طُبّقت (يمنع تطبيق نسخة أقدم بعد أحدث).
    //   remote_modified_at : lastModifiedAt كما كتبه المالك (يُعاد بثّه للأجهزة الجديدة).
    //   last_uploaded_at   : متى رفع هذا الجهاز آخر نسخة من معاملته.
    //   restored_mark      : صف جاء من نسخة احتياطية مستعادة ولم يُعدَّل بعدها.
    //   customers.tombstoned: 0 لا شيء، 1 محذوف (شاهد مرفوع أو وارد)،
    //                         2 حذفٌ محلي بانتظار الرفع، 3 إعادة تنشيط بانتظار الرفع.
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'origin_device_id', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'remote_ver', 'INTEGER');
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'remote_modified_at', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'last_uploaded_at', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'restored_mark', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'restored_mark', 'INTEGER DEFAULT 0');
    //   invoices.owner_device_id: معرّف Firebase للجهاز المالك لفاتورة واردة.
    //   إعادة البثّ لجهاز جديد/مستعيد تحمله، فيتعرّف المالك على فاتورته.
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'owner_device_id', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'tombstoned', 'INTEGER DEFAULT 0');
    // العملاء المحذوفون قبل هذا العمود: نثبّت وسم حذفهم كي لا تُظهرهم قاعدة
    // الظهور الجديدة (مخفي ⇔ موسوم ولا معاملات نشطة). آمن التكرار.
    try {
      await db.execute(
          'UPDATE customers SET tombstoned = 1 WHERE is_deleted = 1 AND (tombstoned IS NULL OR tombstoned = 0)');
    } catch (_) {}

    // 22.ج. 🛡️ هوية العميل فريدة: صف واحد لكل sync_uuid.
    //   مسارات الاستقبال (مستمع العملاء، حزم الفواتير، المطابقة) تتحقق ثم تُدرج
    //   دون قيد فريد، فتسابقها يُنشئ صفّين بنفس الهوية: أحدهما عليه المعاملات
    //   والآخر فارغ برصيد صفر، فيظهر العميل مرتين برصيدين
    //   (اختبار الكود الحقيقي: test/sync_harness). ندمج أي تكرار موجود ثم نمنعه.
    await mergeDuplicateCustomerIdentities(db);

    // 23. إضافة رقم الفاتورة التجاري المركّب (Surrogate Key + Natural Key pattern)
    //     يبقى id تسلسلياً تقنياً، invoice_number هو الرقم المرئي للمستخدم
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'invoice_number', 'TEXT');
    // فهرس للبحث السريع برقم الفاتورة
    try {
      await db.execute('CREATE INDEX IF NOT EXISTS idx_invoices_number ON invoices(invoice_number)');
    } catch (_) {}

    // 24. أعمدة مساعدة (السنة/الشهر) لقيد التفرّد المركّب وسرعة الاستعلام
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'invoice_year', 'INTEGER');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'invoice_month', 'INTEGER');

    // تعبئة invoice_year/invoice_month للفواتير القديمة منها بدون قيم
    try {
      await db.execute('''
        UPDATE invoices
        SET invoice_year = CAST(strftime('%Y', invoice_date) AS INTEGER),
            invoice_month = CAST(strftime('%m', invoice_date) AS INTEGER)
        WHERE invoice_year IS NULL OR invoice_month IS NULL
      ''');
    } catch (_) {}

    // 25. قيد فريد مركّب: لا تكرار لنفس (الجهاز + السنة + الشهر + التسلسل الشهري)
    //     رقم الجهاز مختلف بين الأجهزة → لا تعارض ممكن بين الأجهزة المتزامنة.
    try {
      await db.execute('''
        CREATE UNIQUE INDEX IF NOT EXISTS idx_invoices_unique_composite
        ON invoices(creator_device_id, invoice_year, invoice_month, monthly_sequence_number)
      ''');
    } catch (_) {}

    // تشغيل هجرة أرقام الفواتير دائماً للتأكد من عدم وجود فواتير بدون أرقام
    // 🛡️ تعثّر الترقيم لا يُوقف ما بعده (أعمدة المزامنة للمواد، الفهارس...):
    //    كان استثناؤه يخرج من ensureSchema كلها فتنقص القاعدة المستوردة أعمدة.
    try {
      await _migrateInvoiceNumbers(db);
    } catch (e) {
      debugPrint('⚠️ ترقيم الفواتير القديمة: $e');
    }

    // ════════════════════════════════════════════════════════════════════════
    // 24. نظام مزامنة المنتجات + سجل تعديلات المنتجات (كتالوج موحد مركزياً)
    // ════════════════════════════════════════════════════════════════════════

    // 24.أ. أعمدة المزامنة لجدول products
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'sync_uuid', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'created_by_device_id', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'last_modified_by_device_id', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'last_synced_at', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'is_deleted', 'INTEGER DEFAULT 0');

    // فهرس فريد على sync_uuid (جزئي - فقط للقيم غير الفارغة)
    try {
      await db.execute('''
        CREATE UNIQUE INDEX IF NOT EXISTS ux_products_sync_uuid
        ON products(sync_uuid) WHERE sync_uuid IS NOT NULL
      ''');
    } catch (_) {}
    // فهرس لتسريع البحث عن المنتجات غير المُزامَنة
    try {
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_products_not_synced
        ON products(last_synced_at) WHERE last_synced_at IS NULL
      ''');
    } catch (_) {}

    // 24.ب. ربط ذري لأصناف الفاتورة بالمنتجات عبر sync_uuid (بدل product_id المحلي)
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_items', 'product_sync_uuid', 'TEXT');
    try {
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_invoice_items_product_sync_uuid
        ON invoice_items(product_sync_uuid) WHERE product_sync_uuid IS NOT NULL
      ''');
    } catch (_) {}

    // 24.ج. جدول سجل تعديلات المنتجات (تتبع كامل: من، متى، ماذا تغير)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_edit_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        product_sync_uuid TEXT,
        field_changed TEXT NOT NULL,
        old_value TEXT,
        new_value TEXT,
        edit_type TEXT NOT NULL,
        device_id TEXT,
        user_id INTEGER,
        username TEXT,
        invoice_uuid TEXT,
        note TEXT,
        created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE
      )
    ''');
    try {
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_product_edit_history_product
        ON product_edit_history(product_id)
      ''');
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_product_edit_history_device
        ON product_edit_history(device_id)
      ''');
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_product_edit_history_type
        ON product_edit_history(edit_type)
      ''');
    } catch (_) {}

    // 25. هجرة المنتجات الموجودة: توليد sync_uuid لكل منتج محلي بلا UUID
    await _migrateProductSyncUuids(db);

    // 26. هجرة بيانات أسعار المنتجات القديمة (price1..price6) إلى جدول product_prices المنظم (1NF)
    await _migrateProductPricesAndUnits(db);

    // 28. الأعمدة المالية الدقيقة (INTEGER cents/fils) لمنع أخطاء الفاصلة العائمة
    await DatabaseHelpers.addColumnIfNotExists(db, 'customers', 'current_total_debt_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'amount_changed_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'balance_before_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'new_balance_after_cents', 'INTEGER DEFAULT 0');
    // 👤 من أنشأ المعاملة (اسم المستخدم)
    await DatabaseHelpers.addColumnIfNotExists(db, 'transactions', 'created_by_username', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'total_amount_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'final_total_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'discount_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoices', 'amount_paid_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_items', 'unit_price_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_items', 'cost_price_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_items', 'applied_price_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'invoice_items', 'item_total_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'unit_price_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'products', 'cost_price_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'total_debt_iqd_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'total_debt_usd_cents', 'INTEGER DEFAULT 0');

    // 28.4 🔒 جدول الأقفال — كان يُنشأ في createTables فقط (أي للقواعد الجديدة
    //      وحدها)، فأي قاعدة بيانات أُنشئت قبل إضافته أو بمخطط آخر تبقى بلا
    //      جدول أقفال. ولأن كل إدراج معاملة يمرّ على acquireLock، كان ذلك
    //      يمنع تسجيل أي دين أو تسديد:
    //      «no such table: resource_locks».
    //      مكانه الصحيح هنا: ensureSchema تُنفَّذ عند كل فتح.
    //
    //      قيد UNIQUE ضروري لا تجميلي: منطق acquireLock يعتمد على فشل
    //      الإدراج لاكتشاف وجود قفل سابق. بدونه ينجح كل إدراج ويصبح القفل
    //      بلا أثر — أي حماية وهمية من التعديل المتزامن.
    await db.execute('''
        CREATE TABLE IF NOT EXISTS resource_locks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            resource_type TEXT NOT NULL,
            resource_id INTEGER NOT NULL,
            locked_by_device_id TEXT NOT NULL,
            locked_by_user_name TEXT,
            locked_at TEXT NOT NULL,
            expires_at TEXT NOT NULL,
            UNIQUE(resource_type, resource_id)
        )
    ''');
    await _tryExecQuiet(db,
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_resource_locks_unique ON resource_locks(resource_type, resource_id);');

    // 28.5 🏭 إصلاح مخطط الموردين — انظر _ensureSupplierSchema
    await _ensureSupplierSchema(db);

    // 28.6 فهرس معرّف المعاملة الفريد — للقواعد التي لم يكن فيها العمود عند createTables
    if (await DatabaseHelpers.columnExists(db, 'transactions', 'transaction_uuid')) {
      await _tryExecQuiet(db,
          'CREATE UNIQUE INDEX IF NOT EXISTS ux_transactions_uuid ON transactions(transaction_uuid) WHERE transaction_uuid IS NOT NULL;');
    }

    // 29. هجرة القيم المالية الحالية إلى أعمدة الأعداد الصحيحة الدقيقة (cents)
    await _migrateFinancialCents(db);

    // 30. إنشاء مشغلات قواعد البيانات الذرية (SQLite Triggers) لضمان اتساق البيانات وتحديث المخزون والديون
    await _setupDatabaseTriggers(db);

    // 27. التأكد من إعادة بناء جدول FTS والترايغرز بشكل سليم دائماً عند فتح قاعدة البيانات
    await _createFtsTable(db);
  }

  /// 🏭 إصلاح مخطط الموردين — يُنفَّذ عند كل فتح لقاعدة البيانات.
  ///
  /// كان في المشروع تعريفان متعارضان لجدول `suppliers`: واحد هنا (نظام
  /// المشتريات) وآخر في SuppliersService، وكلاهما `CREATE TABLE IF NOT EXISTS`.
  /// من ينشئ الجدول أولاً يفرض تعريفه، والآخر يجد جدولاً ينقصه كل ما يحتاجه —
  /// والخطأ يُبتلع بصمت. النتيجة أن وحدة الموردين لم تكن تعمل إطلاقاً.
  ///
  /// هذه الدالة تجعل مخطط نظام المشتريات هو المرجع: تُضيف الأعمدة الناقصة
  /// لقواعد البيانات القديمة، تنقل القيم من الأسماء القديمة، وتُنشئ الجداول
  /// الغائبة — بما فيها دفتر حركات المورد الذي يجعل الرصيد قابلاً للتحقق.
  static Future<void> _ensureSupplierSchema(Database db) async {
    // 0) الجدول نفسه أولاً: قاعدة قديمة بلا نظام مشتريات لا تحويه، فكانت كل
    //    إضافات الأعمدة أدناه (والخطوة 15 والسنتات) تُتخطّى بصمت في أول فتح بعد
    //    الاستعادة، ثم يُنشأ الجدول لاحقاً ناقص الأعمدة حتى الفتح التالي.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS suppliers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        phone TEXT,
        address TEXT,
        currency TEXT NOT NULL DEFAULT 'IQD',
        payment_terms TEXT DEFAULT 'cash',
        credit_days INTEGER DEFAULT 0,
        total_debt_iqd REAL NOT NULL DEFAULT 0.0,
        total_debt_usd REAL NOT NULL DEFAULT 0.0,
        total_invoices INTEGER DEFAULT 0,
        total_payments INTEGER DEFAULT 0,
        notes TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'last_modified_at', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'total_debt_iqd_cents', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'total_debt_usd_cents', 'INTEGER DEFAULT 0');

    // 1) أعمدة نظام المشتريات على جدول suppliers
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'name', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'phone', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'address', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(
        db, 'suppliers', 'currency', "TEXT NOT NULL DEFAULT 'IQD'");
    await DatabaseHelpers.addColumnIfNotExists(
        db, 'suppliers', 'payment_terms', "TEXT DEFAULT 'cash'");
    await DatabaseHelpers.addColumnIfNotExists(
        db, 'suppliers', 'credit_days', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(
        db, 'suppliers', 'total_debt_iqd', 'REAL NOT NULL DEFAULT 0.0');
    await DatabaseHelpers.addColumnIfNotExists(
        db, 'suppliers', 'total_debt_usd', 'REAL NOT NULL DEFAULT 0.0');
    await DatabaseHelpers.addColumnIfNotExists(
        db, 'suppliers', 'total_purchases', 'REAL NOT NULL DEFAULT 0.0');
    await DatabaseHelpers.addColumnIfNotExists(
        db, 'suppliers', 'current_balance', 'REAL NOT NULL DEFAULT 0.0');
    await DatabaseHelpers.addColumnIfNotExists(
        db, 'suppliers', 'total_invoices', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(
        db, 'suppliers', 'total_payments', 'INTEGER DEFAULT 0');
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'notes', 'TEXT');
    await DatabaseHelpers.addColumnIfNotExists(db, 'suppliers', 'updated_at', 'TEXT');

    // 2) نقل القيم من الأسماء القديمة (مخطط SuppliersService) إن وُجدت
    try {
      if (await DatabaseHelpers.columnExists(db, 'suppliers', 'company_name')) {
        await db.execute(
            "UPDATE suppliers SET name = company_name WHERE (name IS NULL OR name = '') AND company_name IS NOT NULL;");
      }
      if (await DatabaseHelpers.columnExists(db, 'suppliers', 'phone_number')) {
        await db.execute(
            "UPDATE suppliers SET phone = phone_number WHERE (phone IS NULL OR phone = '') AND phone_number IS NOT NULL;");
      }
      if (await DatabaseHelpers.columnExists(db, 'suppliers', 'last_modified_at')) {
        await db.execute(
            "UPDATE suppliers SET updated_at = last_modified_at WHERE updated_at IS NULL;");
      }
      await db.execute(
          "UPDATE suppliers SET updated_at = created_at WHERE updated_at IS NULL;");
      await db.execute("UPDATE suppliers SET name = '' WHERE name IS NULL;");
    } catch (e) {
      debugPrint('⚠️ نقل أعمدة الموردين القديمة: $e');
    }

    // 3) جداول نظام المشتريات — تُنشأ إن كانت غائبة
    await db.execute('''
      CREATE TABLE IF NOT EXISTS purchase_invoices (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_number TEXT NOT NULL,
        supplier_id INTEGER NOT NULL,
        total_amount REAL NOT NULL DEFAULT 0.0,
        paid_amount REAL NOT NULL DEFAULT 0.0,
        currency TEXT NOT NULL DEFAULT 'IQD',
        status TEXT NOT NULL DEFAULT 'draft',
        date TEXT NOT NULL,
        due_date TEXT,
        created_by_user_id INTEGER,
        notes TEXT,
        last_modified_at TEXT,
        attachment_path TEXT,
        delegate_id INTEGER,
        FOREIGN KEY (supplier_id) REFERENCES suppliers (id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS purchase_invoice_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER NOT NULL,
        product_id INTEGER NOT NULL,
        unit_name TEXT NOT NULL,
        quantity REAL NOT NULL,
        unit_price REAL NOT NULL,
        conversion_factor REAL NOT NULL DEFAULT 1.0,
        total_price REAL NOT NULL,
        received_quantity REAL DEFAULT 0.0,
        FOREIGN KEY (invoice_id) REFERENCES purchase_invoices (id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS supplier_payments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        payment_number TEXT,
        receipt_number TEXT,
        supplier_id INTEGER NOT NULL,
        invoice_id INTEGER,
        delegate_id INTEGER,
        amount REAL NOT NULL,
        currency TEXT NOT NULL DEFAULT 'IQD',
        payment_method TEXT NOT NULL DEFAULT 'cash',
        reference_number TEXT,
        date TEXT NOT NULL,
        notes TEXT,
        created_by_user_id INTEGER,
        FOREIGN KEY (supplier_id) REFERENCES suppliers (id) ON DELETE CASCADE
      )
    ''');

    // 4) 📒 دفتر حركات المورد — الأساس الذي يجعل الرصيد قابلاً للتحقق.
    //    رصيد المورد = مجموع حركاته لكل عملة، تماماً كسجل ديون العملاء.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS supplier_transactions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        supplier_id INTEGER NOT NULL,
        transaction_date TEXT NOT NULL,
        amount_changed REAL NOT NULL DEFAULT 0.0,
        currency TEXT NOT NULL DEFAULT 'IQD',
        balance_before REAL DEFAULT 0.0,
        balance_after REAL DEFAULT 0.0,
        transaction_type TEXT,
        description TEXT,
        invoice_id INTEGER,
        payment_id INTEGER,
        transaction_uuid TEXT,
        is_deleted INTEGER DEFAULT 0,
        created_at TEXT NOT NULL,
        FOREIGN KEY (supplier_id) REFERENCES suppliers (id) ON DELETE CASCADE
      )
    ''');

    // 5) عمود created_at للمندوبين: نموذج SupplierDelegate يكتبه، وتعريف
    //    supplier_delegates في ensureSchema لا يحتوي عليه ⇒ كان الإدراج يفشل.
    await DatabaseHelpers.addColumnIfNotExists(
        db, 'supplier_delegates', 'created_at', 'TEXT');
    await _tryExecQuiet(db,
        "UPDATE supplier_delegates SET created_at = datetime('now') WHERE created_at IS NULL;");

    await _tryExecQuiet(db,
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_supplier_tx_uuid ON supplier_transactions(transaction_uuid);');
    await _tryExecQuiet(db,
        'CREATE INDEX IF NOT EXISTS idx_supplier_tx_supplier ON supplier_transactions(supplier_id);');
    await _tryExecQuiet(db,
        'CREATE INDEX IF NOT EXISTS idx_supplier_tx_invoice ON supplier_transactions(invoice_id);');
    await _tryExecQuiet(db,
        'CREATE INDEX IF NOT EXISTS idx_purchase_invoices_supplier2 ON purchase_invoices(supplier_id);');
  }

  static Future<void> _tryExecQuiet(Database db, String sql) async {
    try {
      await db.execute(sql);
    } catch (_) {}
  }

  /// هجرة وتصحيح القيم المالية إلى أعمدة الأعداد الصحيحة (cents/fils) لضمان الدقة المالية 100%
  ///
  /// ⏱️ الخطوات نفسها حرفياً (الجدول، ما يُضبط، الشرط)، لكن كل شرط له فهرس جزئي
  /// بالنص نفسه (CatchUpIndex): يُقرأ الصف الناقص فقط بدل كل صفوف الجدول في كل تشغيل.
  /// كل خطوة مستقلة: عمود ناقص في قاعدة قديمة يُسقط خطوته وحدها لا الخطوات بعدها.
  /// العمود REAL يبقى المصدر (النماذج تعيد حساب الفلس إن اختلف)، فلا أثر على أي رقم.
  /// الرصيد قبل/بعد = 0: فلسه 0 أصلاً، فلم يعد يُعاد كتابته في كل تشغيل (كان كل صف
  /// رصيده صفر يُكتب من جديد عند كل فتح — النتيجة نفسها بلا كتابة).
  static const centsCatchUp = <(String, String, String)>[
    ("customers", "current_total_debt_cents = CAST(ROUND(current_total_debt * 100) AS INTEGER)", "current_total_debt_cents = 0 AND current_total_debt != 0"),
    ("transactions", "amount_changed_cents = CAST(ROUND(amount_changed * 100) AS INTEGER)", "amount_changed_cents = 0 AND amount_changed != 0"),
    ("transactions", "balance_before_cents = CAST(ROUND(balance_before_transaction * 100) AS INTEGER)", "balance_before_cents = 0 AND balance_before_transaction IS NOT NULL AND balance_before_transaction != 0"),
    ("transactions", "new_balance_after_cents = CAST(ROUND(new_balance_after_transaction * 100) AS INTEGER)", "new_balance_after_cents = 0 AND new_balance_after_transaction IS NOT NULL AND new_balance_after_transaction != 0"),
    ("invoices", "total_amount_cents = CAST(ROUND(total_amount * 100) AS INTEGER)", "(total_amount_cents = 0 AND total_amount != 0) OR (total_amount > 0 AND total_amount_cents = 0)"),
    ("invoices", "final_total_cents = CAST(ROUND(final_total * 100) AS INTEGER)", "(final_total_cents = 0 AND final_total != 0) OR (final_total > 0 AND final_total_cents = 0)"),
    ("invoices", "discount_cents = CAST(ROUND(discount * 100) AS INTEGER)", "discount_cents = 0 AND discount != 0"),
    ("invoices", "amount_paid_cents = CAST(ROUND(amount_paid_on_invoice * 100) AS INTEGER)", "amount_paid_cents = 0 AND amount_paid_on_invoice != 0"),
    ("invoice_items", "unit_price_cents = CAST(ROUND(unit_price * 100) AS INTEGER)", "(unit_price_cents = 0 AND unit_price != 0) OR (unit_price > 0 AND unit_price_cents = 0)"),
    ("invoice_items", "cost_price_cents = CAST(ROUND(cost_price * 100) AS INTEGER)", "cost_price_cents = 0 AND cost_price != 0"),
    ("invoice_items", "applied_price_cents = CAST(ROUND(applied_price * 100) AS INTEGER)", "(applied_price_cents = 0 AND applied_price != 0) OR (applied_price > 0 AND applied_price_cents = 0)"),
    ("invoice_items", "item_total_cents = CAST(ROUND(item_total * 100) AS INTEGER)", "(item_total_cents = 0 AND item_total != 0) OR (item_total > 0 AND item_total_cents = 0)"),
    ("products", "unit_price_cents = CAST(ROUND(unit_price * 100) AS INTEGER)", "unit_price_cents = 0 AND unit_price != 0"),
    ("products", "cost_price_cents = CAST(ROUND(cost_price * 100) AS INTEGER)", "cost_price_cents = 0 AND cost_price != 0"),
    ("suppliers", "total_debt_iqd_cents = CAST(ROUND(total_debt_iqd * 100) AS INTEGER)", "total_debt_iqd_cents = 0 AND total_debt_iqd != 0"),
  ];

  static Future<void> _migrateFinancialCents(Database db) async {
    for (final (table, set, where) in centsCatchUp) {
      try {
        await CatchUpIndex.update(db, table, set, where);
      } catch (e) {
        debugPrint('Financial Cents Migration Error ($table): $e');
      }
    }
  }

  /// مشغّلات المخزون: دفتر المخزون المشترك (StockLedger).
  ///
  /// 🛡️ كان هنا مشغّلان يخصمان quantity_individual عند إدراج بند له product_id
  /// ويعيدانه عند حذفه — فوق خصم كود التطبيق نفسه (InventoryHelpers): خصم
  /// مزدوج على الجهاز البائع للبيع بالقطعة/المتر، ومرة واحدة على الأجهزة الأخرى
  /// (بنودها الواردة بلا product_id) — فتختلف الكمية بين الأجهزة. حلّ محلهما
  /// حساب الكمية من الدفتر (انظر stock_ledger.dart).
  static Future<void> _setupDatabaseTriggers(Database db) async {
    try {
      await StockLedger.ensureSchema(db);
      await StockLedger.setupTriggers(db);
    } catch (e) {
      debugPrint('Setup Database Triggers Error: $e');
    }
  }

  /// هجرة تلقائية لنقل الأسعار من الأعمدة القديمة (price1..price6) لجدول product_prices المنظم (1NF)
  static Future<void> _migrateProductPricesAndUnits(Database db) async {
    try {
      // 1. التأكد من وجود جدول product_prices
      await db.execute('''
        CREATE TABLE IF NOT EXISTS product_prices (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          product_id INTEGER NOT NULL,
          tier_index INTEGER NOT NULL,
          tier_name TEXT NOT NULL,
          price_cents INTEGER NOT NULL DEFAULT 0,
          FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE,
          UNIQUE(product_id, tier_index)
        );
      ''');

      // 2. التأكد من وجود جدول product_units
      await db.execute('''
        CREATE TABLE IF NOT EXISTS product_units (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          product_id INTEGER NOT NULL,
          unit_name TEXT NOT NULL,
          conversion_factor REAL NOT NULL DEFAULT 1.0,
          cost_price_cents INTEGER,
          is_base_unit INTEGER DEFAULT 0,
          FOREIGN KEY (product_id) REFERENCES products (id) ON DELETE CASCADE
        );
      ''');

      // 3. فحص إذا كان هناك منتجات تحتاج ترحيل أسعارها
      final List<Map<String, dynamic>> products = await db.rawQuery('''
        SELECT p.id, p.price1, p.price2, p.price3, p.price4, p.price5, p.price6, p.unit, p.cost_price
        FROM products p
        LEFT JOIN product_prices pp ON p.id = pp.product_id
        WHERE pp.id IS NULL
      ''');

      if (products.isEmpty) return;

      final batch = db.batch();
      for (final prod in products) {
        final productId = prod['id'] as int;
        final prices = [
          prod['price1'] as num? ?? 0.0,
          prod['price2'] as num? ?? 0.0,
          prod['price3'] as num? ?? 0.0,
          prod['price4'] as num? ?? 0.0,
          prod['price5'] as num? ?? 0.0,
          prod['price6'] as num? ?? 0.0,
        ];

        for (int i = 0; i < prices.length; i++) {
          final priceVal = prices[i];
          final cents = (priceVal * 1000).round();
          batch.rawInsert('''
            INSERT OR IGNORE INTO product_prices (product_id, tier_index, tier_name, price_cents)
            VALUES (?, ?, ?, ?)
          ''', [productId, i + 1, 'سعر ${i + 1}', cents]);
        }

        // إضافة الوحدة الأساسية إذا لم تكن موجودة
        final unitName = prod['unit'] as String? ?? 'قطعة';
        final costCents = ((prod['cost_price'] as num? ?? 0.0) * 1000).round();
        batch.rawInsert('''
          INSERT OR IGNORE INTO product_units (product_id, unit_name, conversion_factor, cost_price_cents, is_base_unit)
          VALUES (?, ?, 1.0, ?, 1)
        ''', [productId, unitName, costCents]);
      }

      await batch.commit(noResult: true);
    } catch (e) {
      debugPrint('Product Prices Migration Error: $e');
    }
  }

  /// يُسقط كل فهرس فريد على invoices يحوي invoice_number وحده، ويُبقي فهرس بحث
  /// عادياً. القيد المكتوب داخل تعريف الجدول (origin='u') لا يُسقط إلا بإعادة
  /// بناء الجدول — يُسجَّل فقط، وإكمال الترقيم يحافظ على الأرقام فلا يصطدم.
  static Future<void> dropLegacyUniqueInvoiceNumber(DatabaseExecutor db) async {
    try {
      final list = await db.rawQuery("PRAGMA index_list('invoices')");
      for (final ix in list) {
        if (((ix['unique'] as num?)?.toInt() ?? 0) != 1) continue;
        final name = '${ix['name']}';
        final info = await db.rawQuery("PRAGMA index_info('$name')");
        final cols = info.map((r) => '${r['name']}').toList();
        if (cols.length != 1 || cols.first != 'invoice_number') continue;
        if ('${ix['origin']}' == 'c') {
          await db.execute('DROP INDEX IF EXISTS "$name"');
          debugPrint('🛡️ هجرة: أُسقط القيد الفريد القديم على رقم الفاتورة ($name)');
        } else {
          debugPrint('⚠️ هجرة: رقم الفاتورة فريد داخل تعريف الجدول ($name) — يُترك');
        }
      }
      await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_invoices_number ON invoices(invoice_number)');
    } catch (e) {
      debugPrint('⚠️ هجرة: فحص قيد رقم الفاتورة تعذّر: $e');
    }
  }

  /// ترقية قاعدة البيانات
  static Future<void> upgradeDatabase(Database db, int oldVersion, int newVersion) async {
    await createTables(db);
    // استدعاء ensureSchema للتأكد من إضافة الأعمدة الجديدة عند الترقية أيضاً
    await ensureSchema(db);
  }
  
  /// 🛡️ يدمج صفوف العملاء التي تحمل نفس sync_uuid في صف واحد، ثم ينشئ قيداً
  /// فريداً يمنع التكرار. آمن التكرار (يعمل عند كل تشغيل ولا يفعل شيئاً إن لم
  /// يوجد تكرار). الصف الباقي هو الأقدم؛ تُنقل إليه معاملات وفواتير وسندات قبض
  /// الصفوف الأخرى، ويُعاد حساب رصيده من مجموع معاملاته.
  static Future<void> mergeDuplicateCustomerIdentities(DatabaseExecutor db) async {
    try {
      final groups = await db.rawQuery('''
        SELECT sync_uuid AS u, MIN(id) AS keep FROM customers
        WHERE sync_uuid IS NOT NULL AND sync_uuid != ''
        GROUP BY sync_uuid HAVING COUNT(*) > 1
      ''');
      // الجداول التي تشير إلى العميل (تُحسب مرة؛ الجديدة منها تُكتشف تلقائياً)
      final childTables = <String>[];
      if (groups.isNotEmpty) {
        for (final r in await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name != 'customers'")) {
          final name = '${r['name']}';
          try {
            final cols = await db.rawQuery('PRAGMA table_info("$name")');
            if (cols.any((c) => c['name'] == 'customer_id')) childTables.add(name);
          } catch (_) {}
        }
      }
      for (final g in groups) {
        final uuid = g['u'] as String;
        final keep = g['keep'] as int;
        {
          final rows = await db.query('customers',
              where: 'sync_uuid = ? AND id != ?', whereArgs: [uuid, keep]);
          int tomb = 0;
          bool mine = false;
          final keepRow = await db.query('customers',
              columns: ['tombstoned', 'is_created_by_me'], where: 'id = ?', whereArgs: [keep]);
          if (keepRow.isNotEmpty) {
            tomb = (keepRow.first['tombstoned'] as int?) ?? 0;
            mine = ((keepRow.first['is_created_by_me'] as int?) ?? 1) != 0;
          }
          for (final r in rows) {
            final dup = r['id'] as int;
            // كل جدول فيه customer_id ينتقل إلى الصف الباقي — لا الثلاثة المعروفة فقط:
            // حذف الصف المكرر بعدها يحذف بالتتابع (ON DELETE CASCADE) ما بقي يشير
            // إليه، فكان «تسديد دين راجع» (جدول returns) يضيع بصمت.
            for (final child in childTables) {
              try {
                await db.rawUpdate(
                    'UPDATE OR IGNORE "$child" SET customer_id = ? WHERE customer_id = ?', [keep, dup]);
              } catch (e) {
                debugPrint('⚠️ دمج العميل: تعذّر نقل $child: $e');
              }
            }
            final t = (r['tombstoned'] as int?) ?? 0;
            if (t > tomb) tomb = t;
            if (((r['is_created_by_me'] as int?) ?? 1) != 0) mine = true;
            await db.delete('customers', where: 'id = ?', whereArgs: [dup]);
          }
          final sum = await db.rawQuery(
              'SELECT COALESCE(SUM(amount_changed), 0) AS s, COUNT(*) AS n FROM transactions '
              'WHERE customer_id = ? AND (is_deleted IS NULL OR is_deleted = 0)',
              [keep]);
          final total = (sum.first['s'] as num?)?.toDouble() ?? 0.0;
          final active = (sum.first['n'] as num?)?.toInt() ?? 0;
          await db.update(
            'customers',
            {
              'current_total_debt': total,
              'tombstoned': tomb,
              'is_created_by_me': mine ? 1 : 0,
              // قاعدة الظهور: مخفي ⇔ موسوم بالحذف ولا معاملة نشطة
              'is_deleted': ((tomb == 1 || tomb == 2) && active == 0) ? 1 : 0,
            },
            where: 'id = ?',
            whereArgs: [keep],
          );
        }
        debugPrint('🧹 دُمج ${uuid.substring(0, 12)}…: صفوف مكررة لنفس العميل في صف واحد');
        final kn = await db.query('customers', columns: ['name'], where: 'id = ?', whereArgs: [keep]);
        MaintenanceLog.add('دُمج صفّان للعميل «${kn.isEmpty ? keep : kn.first['name']}» (نفس الهوية من المزامنة): '
            'معاملاتهما كلها في صف واحد ورصيده مجموعها — لا معاملة أُضيفت أو حُذفت');
      }
      await db.execute('''
        CREATE UNIQUE INDEX IF NOT EXISTS ux_customers_sync_uuid
        ON customers(sync_uuid) WHERE sync_uuid IS NOT NULL AND sync_uuid != ''
      ''');
    } catch (e) {
      debugPrint('⚠️ دمج هويات العملاء المكررة: $e');
    }
  }

  /// يقوم بتوليد أرقام فواتير (Natural Keys) للفواتير القديمة التي لا تملك رقماً.
  ///
  /// الاستراتيجية:
  /// 1. نُسقط القيد الفريد المركّب مؤقتاً (إن وُجد) لتفادي فشل التحديث أثناء الهجرة.
  /// 2. نُجمّع الفواتير التي تنقصها بيانات (invoice_number أو monthly_sequence_number أو invoice_year/month).
  /// 3. نُرقّم التسلسل الشهري من الصفر داخل كل مجموعة (creator_device_id + سنة + شهر)
  ///    مرتبة حسب تاريخ الفاتورة تصاعدياً (الأقدم أولاً).
  /// 4. نبني invoice_number = [جهاز][سنة][شهر][تسلسل].
  /// 5. نُعيد إنشاء القيد الفريد المركّب.
  static Future<void> _migrateInvoiceNumbers(Database db) async {
    // 1) إسقاط القيد الفريد مؤقتاً أثناء الهجرة (إن وُجد)
    try {
      await db.execute('DROP INDEX IF EXISTS idx_invoices_unique_composite');
    } catch (_) {}

    // 2) جلب الفواتير التي تنقصها أي من الحقول المركّبة، مرتبة زمنياً تصاعدياً
    final List<Map<String, dynamic>> invoices = await db.rawQuery('''
      SELECT id, invoice_date, creator_device_id, invoice_number,
             monthly_sequence_number, invoice_year, invoice_month
      FROM invoices
      WHERE invoice_number IS NULL OR invoice_number = ''
         OR monthly_sequence_number IS NULL
         OR invoice_year IS NULL OR invoice_month IS NULL
      ORDER BY creator_device_id ASC,
               CAST(strftime('%Y', invoice_date) AS INTEGER) ASC,
               CAST(strftime('%m', invoice_date) AS INTEGER) ASC,
               invoice_date ASC,
               id ASC
    ''');

    if (invoices.isEmpty) {
      // إعادة إنشاء القيد الفريد حتى لو لم تكن هناك هجرة
      try {
        await db.execute('''
          CREATE UNIQUE INDEX IF NOT EXISTS idx_invoices_unique_composite
          ON invoices(creator_device_id, invoice_year, invoice_month, monthly_sequence_number)
        ''');
      } catch (_) {}
      return;
    }

    // 3) جلب رقم هذا الجهاز من SharedPreferences (افتراضياً 1)
    int deviceIdNum = 1;
    try {
      final prefs = await SharedPreferences.getInstance();
      deviceIdNum = prefs.getInt('invoice_device_id') ?? 1;
    } catch (_) {}

    // 4) تجميع الفواتير حسب (creator_device_id + سنة + شهر) وإعادة ترقيم التسلسل
    // المفتاح: "creatorDeviceId|year|month"
    final Map<String, int> seqCounters = {};
    final batch = db.batch();
    int migratedCount = 0;

    // 🛡️ الأرقام المستعملة فعلاً (فواتير مرقّمة مسبقاً، أو قاعدة مستوردة من برنامج
    //    آخر): التسلسل يتخطاها. كان يبدأ من 1 دائماً فيصطدم برقم موجود ⇒
    //    UNIQUE constraint failed: invoices.invoice_number ⇒ تتوقف كل الهجرات بعده.
    final takenNumbers = <String>{};
    final takenComposite = <String>{};
    try {
      for (final r in await db.rawQuery('''
        SELECT invoice_number AS n, creator_device_id AS d, invoice_year AS y, invoice_month AS m,
               monthly_sequence_number AS s
        FROM invoices WHERE invoice_number IS NOT NULL AND invoice_number <> '' ''')) {
        takenNumbers.add('${r['n']}');
        if (r['s'] != null) takenComposite.add('${r['d']}|${r['y']}|${r['m']}|${r['s']}');
      }
    } catch (_) {}

    for (final row in invoices) {
      final int id = row['id'] as int;
      final String dateStr = row['invoice_date'] as String;
      final DateTime date = DateTime.tryParse(dateStr) ?? DateTime.now();

      // رقم الجهاز: نحترم creator_device_id الموجود، وإن لم يكن نستخدم رقم الجهاز الحالي
      String creatorDeviceIdStr = (row['creator_device_id'] as String?) ?? '';
      int effectiveDeviceId;
      if (creatorDeviceIdStr.isNotEmpty) {
        effectiveDeviceId = int.tryParse(creatorDeviceIdStr) ?? deviceIdNum;
      } else {
        effectiveDeviceId = deviceIdNum;
        creatorDeviceIdStr = deviceIdNum.toString();
      }

      final int year = (row['invoice_year'] as int?) ?? date.year;
      final int month = (row['invoice_month'] as int?) ?? date.month;
      final String groupKey = '$creatorDeviceIdStr|$year|$month';

      // 🛡️ فاتورة لها رقم تجاري فعلاً (قاعدة مستوردة ينقصها التسلسل فقط): يبقى رقمها
      //    كما هو — هو المطبوع عند العميل. كان يُستبدل برقم جديد فيتغيّر رقم فاتورة
      //    قديمة، ويصطدم أحياناً برقم فاتورة أخرى فتتوقف الهجرات كلها.
      final String existingNumber = '${row['invoice_number'] ?? ''}'.trim();
      final bool keepNumber = existingNumber.isNotEmpty && existingNumber != 'null';

      // التسلسل داخل المجموعة (يبدأ من 1) متخطياً المستعمل
      var seq = (seqCounters[groupKey] ?? 0) + 1;
      while ((!keepNumber && takenNumbers.contains('$effectiveDeviceId$year$month$seq')) ||
          takenComposite.contains('$creatorDeviceIdStr|$year|$month|$seq')) {
        seq++;
      }
      seqCounters[groupKey] = seq;

      // بناء الرقم التجاري: [جهاز][سنة][شهر][تسلسل] — فقط لفاتورة بلا رقم
      final invoiceNumberStr = keepNumber ? existingNumber : '$effectiveDeviceId$year$month$seq';
      takenNumbers.add(invoiceNumberStr);
      takenComposite.add('$creatorDeviceIdStr|$year|$month|$seq');

      batch.update(
        'invoices',
        {
          'invoice_number': invoiceNumberStr,
          'monthly_sequence_number': seq,
          'invoice_year': year,
          'invoice_month': month,
          'creator_device_id': creatorDeviceIdStr,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      migratedCount++;
    }

    await batch.commit(noResult: true);
    debugPrint('✅ تمت هجرة $migratedCount فاتورة (أُكملت حقول الترقيم؛ الأرقام الموجودة بقيت كما هي).');

    // 5) إعادة إنشاء القيد الفريد المركّب
    try {
      await db.execute('''
        CREATE UNIQUE INDEX IF NOT EXISTS idx_invoices_unique_composite
        ON invoices(creator_device_id, invoice_year, invoice_month, monthly_sequence_number)
      ''');
    } catch (e) {
      debugPrint('⚠️ تعذّر إنشاء القيد الفريد المركّب (يوجد تكرار في البيانات): $e');
    }
  }

  /// يولّد sync_uuid لكل منتج محلي بلا UUID، ويعيّن created_by_device_id.
  /// هذا ضروري لتمكين مزامنة المنتجات (كتالوج موحد) بين الأجهزة.
  static Future<void> _migrateProductSyncUuids(Database db) async {
    // جلب رقم هذا الجهاز للمزامنة (نستخدمه كـ created_by_device_id للمنتجات المحلية)
    String deviceId = 'local';
    try {
      final prefs = await SharedPreferences.getInstance();
      final firebaseDeviceId = prefs.getString('firebase_sync_device_id');
      if (firebaseDeviceId != null && firebaseDeviceId.isNotEmpty) {
        deviceId = firebaseDeviceId;
      } else {
        // نسقط لرقم الفاتورة المحلي كاحتياط
        final invoiceDeviceId = prefs.getInt('invoice_device_id') ?? 1;
        deviceId = invoiceDeviceId.toString();
      }
    } catch (_) {}

    // جلب المنتجات بلا sync_uuid
    final List<Map<String, dynamic>> products = await db.rawQuery(
        "SELECT id FROM products WHERE sync_uuid IS NULL OR sync_uuid = '' ORDER BY id ASC");

    if (products.isEmpty) return;

    final batch = db.batch();
    int migrated = 0;

    for (final row in products) {
      final int id = row['id'] as int;
      // توليد UUID حتمي (مبني على id المحلي) لضمان ثباته عبر إعادة التشغيل
      // الصيغة: prod_local_<id> — هذا يضمن عدم تكرار التوليد في كل مرة
      final String syncUuid = 'prod_local_$id';
      batch.update(
        'products',
        {
          'sync_uuid': syncUuid,
          'created_by_device_id': deviceId,
          'last_modified_by_device_id': deviceId,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      migrated++;
    }

    await batch.commit(noResult: true);
    debugPrint('✅ تمت هجرة $migrated منتج وتم توليد sync_uuid لها (device=$deviceId).');
  }
}
