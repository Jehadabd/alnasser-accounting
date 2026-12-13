// lib/services/smart_search/smart_search_db.dart
// قاعدة بيانات منفصلة لنظام البحث الذكي

import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb, debugPrint; // 🌐
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'smart_search_models.dart';
import 'smart_search_prune.dart';
import 'recency_score.dart';

class SmartSearchDatabase {
  static SmartSearchDatabase? _instance;
  static Database? _database;

  SmartSearchDatabase._();

  static SmartSearchDatabase get instance {
    _instance ??= SmartSearchDatabase._();
    return _instance!;
  }

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  Future<Database> _initDatabase() async {

    // 🌐 الويب: اسم فقط — المحرك (IndexedDB) يدير التخزين، بلا مجلدات
    final String path;
    if (kIsWeb) {
      path = 'smart_search.db';
    } else {
      final Directory documentsDirectory = await getApplicationDocumentsDirectory();
      if (!await documentsDirectory.exists()) {
        await documentsDirectory.create(recursive: true);
      }
      path = join(documentsDirectory.path, 'smart_search.db');
    }

    debugPrint('📂 Smart Search DB path: $path');

    return await openDatabase(
      path,
      version: 4,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }

  Future<void> _onCreate(Database db, int version) async {
    debugPrint('🔧 Creating Smart Search database tables...');

    // جدول علاقات المنتجات (أي منتج يُشترى مع أي منتج)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_associations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id_a INTEGER NOT NULL,
        product_id_b INTEGER NOT NULL,
        product_name_a TEXT NOT NULL,
        product_name_b TEXT NOT NULL,
        co_occurrence_count INTEGER DEFAULT 1,
        strength REAL DEFAULT 0.0,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        UNIQUE(product_id_a, product_id_b)
      )
    ''');

    // فهرس للبحث السريع
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_associations_product_a 
      ON product_associations(product_id_a)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_associations_product_b 
      ON product_associations(product_id_b)
    ''');

    // جدول تفضيلات العملاء للعلامات التجارية
    await db.execute('''
      CREATE TABLE IF NOT EXISTS customer_brand_preferences (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        customer_id INTEGER,
        customer_name TEXT NOT NULL,
        brand TEXT NOT NULL,
        purchase_count INTEGER DEFAULT 1,
        percentage REAL DEFAULT 0.0,
        last_purchase TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        UNIQUE(customer_id, brand),
        UNIQUE(customer_name, brand)
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_customer_prefs_customer 
      ON customer_brand_preferences(customer_id)
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_customer_prefs_name 
      ON customer_brand_preferences(customer_name)
    ''');

    // جدول تفضيلات المُركّبين/المؤسسين للعلامات التجارية
    await db.execute('''
      CREATE TABLE IF NOT EXISTS installer_brand_preferences (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        installer_name TEXT NOT NULL,
        brand TEXT NOT NULL,
        purchase_count INTEGER DEFAULT 1,
        percentage REAL DEFAULT 0.0,
        last_purchase TEXT NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        UNIQUE(installer_name, brand)
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_installer_prefs_name 
      ON installer_brand_preferences(installer_name)
    ''');

    // جدول إحصائيات التدريب
    await db.execute('''
      CREATE TABLE IF NOT EXISTS training_stats (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        total_invoices INTEGER,
        total_items INTEGER,
        total_associations INTEGER,
        total_customer_preferences INTEGER,
        total_installer_preferences INTEGER,
        unique_brands INTEGER,
        trained_at TEXT NOT NULL,
        training_duration_ms INTEGER
      )
    ''');

    // جدول العلامات التجارية المكتشفة
    await db.execute('''
      CREATE TABLE IF NOT EXISTS discovered_brands (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        brand TEXT UNIQUE NOT NULL,
        occurrence_count INTEGER DEFAULT 1,
        created_at TEXT NOT NULL
      )
    ''');

    // 🆕 جدول تتابع المنتجات (أ يليه ب) مع المسافة (Distance)
    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_sequences (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        from_product_id INTEGER NOT NULL,
        to_product_id INTEGER NOT NULL,
        distance INTEGER NOT NULL DEFAULT 1,
        count INTEGER DEFAULT 1,
        last_occurred TEXT NOT NULL,
        UNIQUE(from_product_id, to_product_id, distance)
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_sequences_from 
      ON product_sequences(from_product_id)
    ''');

    // 🆕 جدول علاقات مستويات الأسعار
    await db.execute('''
      CREATE TABLE IF NOT EXISTS price_level_associations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id_a INTEGER NOT NULL,
        product_id_b INTEGER NOT NULL,
        price_level_a TEXT NOT NULL,
        price_level_b TEXT NOT NULL,
        co_occurrence_count INTEGER DEFAULT 1,
        updated_at TEXT NOT NULL,
        UNIQUE(product_id_a, product_id_b, price_level_a, price_level_b)
      )
    ''');

    await _addRecencyColumns(db);
    debugPrint('✅ Smart Search database tables created successfully');
  }

  /// ⏳ v4: قوة العلاقة حسب تاريخ كل مرة (RecencyScore). العلاقات الموجودة تبدأ من عددها
  /// (أفضل تقدير بلا تواريخها)؛ «إعادة التدريب» تحسبها بدقة من تواريخ الفواتير.
  static Future<void> _addRecencyColumns(Database db) async {
    for (final t in const ['product_associations', 'product_sequences']) {
      final cols = await db.rawQuery('PRAGMA table_info($t)');
      if (!cols.any((c) => c['name'] == 'recency_score')) {
        await db.execute('ALTER TABLE $t ADD COLUMN recency_score REAL');
      }
    }
    await db.execute('UPDATE product_associations SET recency_score = co_occurrence_count WHERE recency_score IS NULL');
    await db.execute('UPDATE product_sequences SET recency_score = count WHERE recency_score IS NULL');
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    // للترقيات المستقبلية
    if (oldVersion < 2) {
      debugPrint('🔄 Upgrading Smart Search database to version 2...');
      await db.execute('DROP TABLE IF EXISTS product_sequences');
      
      // 🆕 جدول تتابع المنتجات (أ يليه ب) مع المسافة (Distance)
      await db.execute('''
        CREATE TABLE IF NOT EXISTS product_sequences (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          from_product_id INTEGER NOT NULL,
          to_product_id INTEGER NOT NULL,
          distance INTEGER NOT NULL DEFAULT 1,
          count INTEGER DEFAULT 1,
          last_occurred TEXT NOT NULL,
          UNIQUE(from_product_id, to_product_id, distance)
        )
      ''');

      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_sequences_from 
        ON product_sequences(from_product_id)
      ''');
      debugPrint('✅ Upgrade to version 2 completed.');
    }
    
    if (oldVersion < 3) {
      debugPrint('🔄 Upgrading Smart Search database to version 3...');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS price_level_associations (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          product_id_a INTEGER NOT NULL,
          product_id_b INTEGER NOT NULL,
          price_level_a TEXT NOT NULL,
          price_level_b TEXT NOT NULL,
          co_occurrence_count INTEGER DEFAULT 1,
          updated_at TEXT NOT NULL,
          UNIQUE(product_id_a, product_id_b, price_level_a, price_level_b)
        )
      ''');
      debugPrint('✅ Upgrade to version 3 completed.');
    }

    if (oldVersion < 4) {
      await _addRecencyColumns(db);
      debugPrint('✅ Upgrade to version 4 completed (recency_score).');
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // دوال علاقات المنتجات
  // ═══════════════════════════════════════════════════════════════════════════

  /// إضافة أو تحديث علاقة بين منتجين.
  /// [occurredAt]: تاريخ الفاتورة (التدريب يمرّره؛ كان يُسجَّل «الآن» فتبدو كل العلاقات حديثة
  /// بعد إعادة التدريب ولا يعمل التقادم).
  Future<void> upsertProductAssociation({
    required int productIdA,
    required int productIdB,
    required String productNameA,
    required String productNameB,
    DateTime? occurredAt,
  }) async {
    final db = await database;
    final nowDt = DateTime.now();
    final at = occurredAt == null || occurredAt.isAfter(nowDt) ? nowDt : occurredAt;

    // ترتيب المنتجات لتجنب التكرار (A,B) و (B,A)
    final int idA = productIdA < productIdB ? productIdA : productIdB;
    final int idB = productIdA < productIdB ? productIdB : productIdA;
    final String nameA = productIdA < productIdB ? productNameA : productNameB;
    final String nameB = productIdA < productIdB ? productNameB : productNameA;

    final old = await db.rawQuery(
        'SELECT recency_score, co_occurrence_count, updated_at FROM product_associations WHERE product_id_a = ? AND product_id_b = ?',
        [idA, idB]);
    if (old.isEmpty) {
      final iso = at.toIso8601String();
      await db.rawInsert('''
        INSERT OR IGNORE INTO product_associations
          (product_id_a, product_id_b, product_name_a, product_name_b,
           co_occurrence_count, created_at, updated_at, recency_score)
        VALUES (?, ?, ?, ?, 1, ?, ?, 1.0)
      ''', [idA, idB, nameA, nameB, iso, iso]);
      return;
    }
    final o = old.first;
    final (score, ref) = RecencyScore.add(
      (o['recency_score'] as num?)?.toDouble() ?? (o['co_occurrence_count'] as num?)?.toDouble(),
      DateTime.tryParse('${o['updated_at']}'),
      at,
    );
    await db.rawUpdate('''
      UPDATE product_associations
      SET co_occurrence_count = co_occurrence_count + 1, recency_score = ?, updated_at = ?
      WHERE product_id_a = ? AND product_id_b = ?
    ''', [score, ref.toIso8601String(), idA, idB]);
  }

  /// للموظف الذكي: لكل مادة أقوى [perProduct] مواد تُباع معها، بشرط أن تكون اجتمعتا في [minCount] فواتير على الأقل.
  /// الأقوى أولاً (عدد مرات الاجتماع ثم حداثته).
  Future<Map<int, List<int>>> strongAssociations({int minCount = 3, int perProduct = 4}) async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT product_id_a AS a, product_id_b AS b FROM product_associations
      WHERE co_occurrence_count >= ? AND product_id_a <> product_id_b
      ORDER BY co_occurrence_count DESC, COALESCE(recency_score, 0) DESC
      LIMIT 20000
    ''', [minCount]);
    final out = <int, List<int>>{};
    void add(int from, int to) {
      final l = out.putIfAbsent(from, () => <int>[]);
      if (l.length < perProduct && !l.contains(to)) l.add(to);
    }
    for (final r in rows) {
      final a = (r['a'] as num?)?.toInt();
      final b = (r['b'] as num?)?.toInt();
      if (a == null || b == null) continue;
      add(a, b);
      add(b, a);
    }
    return out;
  }

  /// جلب المنتجات المرتبطة بمنتج معين
  Future<List<ProductAssociation>> getAssociatedProducts(int productId) async {
    final db = await database;
    final results = await db.rawQuery('''
      SELECT * FROM product_associations 
      WHERE product_id_a = ? OR product_id_b = ?
      ORDER BY co_occurrence_count DESC
      LIMIT 50
    ''', [productId, productId]);

    return results.map((m) => ProductAssociation.fromMap(m)).toList();
  }

  /// جلب المنتجات المرتبطة بقائمة منتجات.
  /// لكل مادة: 'score' = مجموع قوة علاقاتها الآن (RecencyScore)، و'count'/'updated_at' كما كانا.
  Future<Map<int, Map<String, dynamic>>> getAssociatedProductsForList(List<int> productIds) async {
    if (productIds.isEmpty) return {};

    final db = await database;
    final placeholders = productIds.map((_) => '?').join(',');

    final results = await db.rawQuery('''
      SELECT
        CASE
          WHEN product_id_a IN ($placeholders) THEN product_id_b
          ELSE product_id_a
        END as associated_product_id,
        co_occurrence_count, recency_score, updated_at
      FROM product_associations
      WHERE product_id_a IN ($placeholders) OR product_id_b IN ($placeholders)
    ''', [...productIds, ...productIds, ...productIds]);

    final now = DateTime.now();
    final Map<int, Map<String, dynamic>> associations = {};
    for (final row in results) {
      final productId = row['associated_product_id'] as int;
      // تجاهل المنتجات الموجودة في القائمة الأصلية
      if (productIds.contains(productId)) continue;
      final count = (row['co_occurrence_count'] as num?)?.toInt() ?? 0;
      final updated = '${row['updated_at']}';
      final ref = DateTime.tryParse(updated) ?? now;
      final value = RecencyScore.valueAt(
          (row['recency_score'] as num?)?.toDouble() ?? count.toDouble(), ref, now);
      final cur = associations[productId];
      if (cur == null) {
        associations[productId] = {'count': count, 'updated_at': updated, 'score': value};
      } else {
        cur['count'] = (cur['count'] as int) + count;
        cur['score'] = (cur['score'] as double) + value;
        if (updated.compareTo(cur['updated_at'] as String) > 0) cur['updated_at'] = updated;
      }
    }
    return associations;
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 🆕 دوال تتابع المنتجات
  // ═══════════════════════════════════════════════════════════════════════════

  /// إضافة أو تحديث تتابع منتجين ([occurredAt] = تاريخ الفاتورة).
  Future<void> upsertProductSequence({
    required int fromProductId,
    required int toProductId,
    int distance = 1,
    DateTime? occurredAt,
  }) async {
    final db = await database;
    final nowDt = DateTime.now();
    final at = occurredAt == null || occurredAt.isAfter(nowDt) ? nowDt : occurredAt;

    final old = await db.rawQuery(
        'SELECT recency_score, count, last_occurred FROM product_sequences WHERE from_product_id = ? AND to_product_id = ? AND distance = ?',
        [fromProductId, toProductId, distance]);
    if (old.isEmpty) {
      await db.rawInsert('''
        INSERT OR IGNORE INTO product_sequences
          (from_product_id, to_product_id, distance, count, last_occurred, recency_score)
        VALUES (?, ?, ?, 1, ?, 1.0)
      ''', [fromProductId, toProductId, distance, at.toIso8601String()]);
      return;
    }
    final o = old.first;
    final (score, ref) = RecencyScore.add(
      (o['recency_score'] as num?)?.toDouble() ?? (o['count'] as num?)?.toDouble(),
      DateTime.tryParse('${o['last_occurred']}'),
      at,
    );
    await db.rawUpdate('''
      UPDATE product_sequences SET count = count + 1, recency_score = ?, last_occurred = ?
      WHERE from_product_id = ? AND to_product_id = ? AND distance = ?
    ''', [score, ref.toIso8601String(), fromProductId, toProductId, distance]);
  }

  /// جلب المنتجات التي تلي منتجاً معيناً
  Future<List<ProductSequence>> getSequencesFollowing(int fromProductId) async {
    final db = await database;
    final results = await db.query(
      'product_sequences',
      where: 'from_product_id = ?',
      whereArgs: [fromProductId],
      orderBy: 'count DESC',
      limit: 50,
    );

    return results.map((m) => ProductSequence.fromMap(m)).toList();
  }

  /// 🆕 جلب التتابعات لقائمة من المنتجات
  Future<List<ProductSequence>> getSequencesForList(List<int> productIds) async {
    if (productIds.isEmpty) return [];
    
    final db = await database;
    final placeholders = productIds.map((_) => '?').join(',');
    
    final results = await db.rawQuery('''
      SELECT * FROM product_sequences 
      WHERE from_product_id IN ($placeholders)
      ORDER BY count DESC
    ''', productIds);

    return results.map((m) => ProductSequence.fromMap(m)).toList();
  }

  /// جلب العلاقات المرتبطة بقائمة مع بيانات الوقت للتحلل الزمني
  Future<List<Map<String, dynamic>>> getAssociationsWithTime(List<int> productIds) async {
    if (productIds.isEmpty) return [];
    
    final db = await database;
    final placeholders = productIds.map((_) => '?').join(',');
    
    return await db.rawQuery('''
      SELECT 
        CASE 
          WHEN product_id_a IN ($placeholders) THEN product_id_b 
          ELSE product_id_a 
        END as associated_product_id,
        co_occurrence_count,
        updated_at
      FROM product_associations 
      WHERE product_id_a IN ($placeholders) OR product_id_b IN ($placeholders)
    ''', [...productIds, ...productIds, ...productIds]);
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 🆕 دوال علاقات مستويات الأسعار
  // ═══════════════════════════════════════════════════════════════════════════

  /// إضافة أو تحديث علاقة سعرية بين منتجين
  Future<void> upsertPriceLevelAssociation({
    required int productIdA,
    required int productIdB,
    required String priceLevelA,
    required String priceLevelB,
  }) async {
    final db = await database;
    final now = DateTime.now().toIso8601String();

    // ترتيب المنتجات لضمان الاتساق
    final int idA = productIdA < productIdB ? productIdA : productIdB;
    final int idB = productIdA < productIdB ? productIdB : productIdA;
    final String levelA = productIdA < productIdB ? priceLevelA : priceLevelB;
    final String levelB = productIdA < productIdB ? priceLevelB : priceLevelA;

    await db.rawInsert('''
      INSERT INTO price_level_associations 
        (product_id_a, product_id_b, price_level_a, price_level_b, co_occurrence_count, updated_at)
      VALUES (?, ?, ?, ?, 1, ?)
      ON CONFLICT(product_id_a, product_id_b, price_level_a, price_level_b) DO UPDATE SET
        co_occurrence_count = co_occurrence_count + 1,
        updated_at = ?
    ''', [idA, idB, levelA, levelB, now, now]);
  }

  /// الاستعلام عن المستوى السعري المتوقع للمنتج ب بناءً على مستوى المنتج أ
  Future<String?> getExpectedPriceLevel({
    required int queryProductId,
    required List<Map<String, dynamic>> contextProducts, // [{ 'id': 1, 'level': 'wholesale' }]
  }) async {
    if (contextProducts.isEmpty) return null;
    
    final db = await database;
    final Map<String, int> levelScores = {'wholesale': 0, 'average': 0, 'retail': 0};

    for (var contextItem in contextProducts) {
      final int contextId = contextItem['id'];
      final String contextLevel = contextItem['level'];

      final int idA = queryProductId < contextId ? queryProductId : contextId;
      final int idB = queryProductId < contextId ? contextId : queryProductId;

      final results = await db.query(
        'price_level_associations',
        where: 'product_id_a = ? AND product_id_b = ? AND '
            '${queryProductId < contextId ? 'price_level_b = ?' : 'price_level_a = ?'}',
        whereArgs: [idA, idB, contextLevel],
      );

      for (var row in results) {
        final String queryLevel = queryProductId < contextId 
            ? row['price_level_a'] as String 
            : row['price_level_b'] as String;
        final int count = row['co_occurrence_count'] as int;
        
        if (levelScores.containsKey(queryLevel)) {
          levelScores[queryLevel] = levelScores[queryLevel]! + count;
        }
      }
    }

    // إرجاع المستوى ذو الرصيد الأعلى
    String? bestLevel;
    int maxScore = 0;
    
    levelScores.forEach((level, score) {
      if (score > maxScore) {
        maxScore = score;
        bestLevel = level;
      }
    });

    return bestLevel;
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // دوال تفضيلات العملاء
  // ═══════════════════════════════════════════════════════════════════════════

  /// إضافة أو تحديث تفضيل علامة تجارية لعميل
  Future<void> upsertCustomerBrandPreference({
    int? customerId,
    required String customerName,
    required String brand,
    required DateTime purchaseDate,
  }) async {
    final db = await database;
    final now = DateTime.now().toIso8601String();
    final purchaseDateStr = purchaseDate.toIso8601String();

    if (customerId != null) {
      await db.rawInsert('''
        INSERT INTO customer_brand_preferences 
          (customer_id, customer_name, brand, purchase_count, last_purchase, created_at, updated_at)
        VALUES (?, ?, ?, 1, ?, ?, ?)
        ON CONFLICT(customer_id, brand) DO UPDATE SET
          purchase_count = purchase_count + 1,
          last_purchase = ?,
          updated_at = ?
      ''', [customerId, customerName, brand, purchaseDateStr, now, now, purchaseDateStr, now]);
    } else {
      await db.rawInsert('''
        INSERT INTO customer_brand_preferences 
          (customer_id, customer_name, brand, purchase_count, last_purchase, created_at, updated_at)
        VALUES (NULL, ?, ?, 1, ?, ?, ?)
        ON CONFLICT(customer_name, brand) DO UPDATE SET
          purchase_count = purchase_count + 1,
          last_purchase = ?,
          updated_at = ?
      ''', [customerName, brand, purchaseDateStr, now, now, purchaseDateStr, now]);
    }
  }

  /// جلب تفضيلات العميل
  Future<List<CustomerBrandPreference>> getCustomerPreferences({
    int? customerId,
    String? customerName,
  }) async {
    final db = await database;
    List<Map<String, dynamic>> results;

    if (customerId != null) {
      results = await db.query(
        'customer_brand_preferences',
        where: 'customer_id = ?',
        whereArgs: [customerId],
        orderBy: 'purchase_count DESC',
      );
    } else if (customerName != null) {
      results = await db.query(
        'customer_brand_preferences',
        where: 'customer_name = ?',
        whereArgs: [customerName],
        orderBy: 'purchase_count DESC',
      );
    } else {
      return [];
    }

    return results.map((m) => CustomerBrandPreference.fromMap(m)).toList();
  }

  /// جلب أفضل علامة تجارية للعميل
  Future<String?> getCustomerTopBrand({int? customerId, String? customerName}) async {
    final prefs = await getCustomerPreferences(
      customerId: customerId,
      customerName: customerName,
    );
    if (prefs.isEmpty) return null;
    return prefs.first.brand;
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // دوال تفضيلات المُركّبين
  // ═══════════════════════════════════════════════════════════════════════════

  /// إضافة أو تحديث تفضيل علامة تجارية لمُركّب
  Future<void> upsertInstallerBrandPreference({
    required String installerName,
    required String brand,
    required DateTime purchaseDate,
  }) async {
    final db = await database;
    final now = DateTime.now().toIso8601String();
    final purchaseDateStr = purchaseDate.toIso8601String();

    await db.rawInsert('''
      INSERT INTO installer_brand_preferences 
        (installer_name, brand, purchase_count, last_purchase, created_at, updated_at)
      VALUES (?, ?, 1, ?, ?, ?)
      ON CONFLICT(installer_name, brand) DO UPDATE SET
        purchase_count = purchase_count + 1,
        last_purchase = ?,
        updated_at = ?
    ''', [installerName, brand, purchaseDateStr, now, now, purchaseDateStr, now]);
  }

  /// جلب تفضيلات المُركّب
  Future<List<InstallerBrandPreference>> getInstallerPreferences(String installerName) async {
    final db = await database;
    final results = await db.query(
      'installer_brand_preferences',
      where: 'installer_name = ?',
      whereArgs: [installerName],
      orderBy: 'purchase_count DESC',
    );

    return results.map((m) => InstallerBrandPreference.fromMap(m)).toList();
  }

  /// جلب أفضل علامة تجارية للمُركّب
  Future<String?> getInstallerTopBrand(String installerName) async {
    final prefs = await getInstallerPreferences(installerName);
    if (prefs.isEmpty) return null;
    return prefs.first.brand;
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // دوال العلامات التجارية
  // ═══════════════════════════════════════════════════════════════════════════

  /// إضافة علامة تجارية مكتشفة
  Future<void> addDiscoveredBrand(String brand) async {
    final db = await database;
    final now = DateTime.now().toIso8601String();

    await db.rawInsert('''
      INSERT INTO discovered_brands (brand, occurrence_count, created_at)
      VALUES (?, 1, ?)
      ON CONFLICT(brand) DO UPDATE SET
        occurrence_count = occurrence_count + 1
    ''', [brand, now]);
  }
  
  /// 🆕 إضافة علامة تجارية مكتشفة تلقائياً مع عدد التكرار
  Future<void> addAutoDiscoveredBrand(String brand, int occurrenceCount) async {
    final db = await database;
    final now = DateTime.now().toIso8601String();

    await db.rawInsert('''
      INSERT INTO discovered_brands (brand, occurrence_count, created_at)
      VALUES (?, ?, ?)
      ON CONFLICT(brand) DO UPDATE SET
        occurrence_count = ?
    ''', [brand, occurrenceCount, now, occurrenceCount]);
  }
  
  /// 🆕 جلب الماركات المكتشفة تلقائياً (التي تظهر في 5+ منتجات)
  Future<List<String>> getAutoDiscoveredBrands({int minOccurrence = 5}) async {
    final db = await database;
    final results = await db.query(
      'discovered_brands',
      where: 'occurrence_count >= ?',
      whereArgs: [minOccurrence],
      orderBy: 'occurrence_count DESC',
    );
    return results.map((m) => m['brand'] as String).toList();
  }

  /// جلب جميع العلامات التجارية المكتشفة
  Future<List<String>> getDiscoveredBrands() async {
    final db = await database;
    final results = await db.query(
      'discovered_brands',
      orderBy: 'occurrence_count DESC',
    );
    return results.map((m) => m['brand'] as String).toList();
  }
  
  /// 🆕 جلب جميع العلامات التجارية مع عدد التكرار
  Future<List<Map<String, dynamic>>> getDiscoveredBrandsWithCount() async {
    final db = await database;
    final results = await db.query(
      'discovered_brands',
      orderBy: 'occurrence_count DESC',
    );
    return results.map((m) => <String, dynamic>{
      'brand': m['brand'] as String,
      'count': m['occurrence_count'] as int,
      'created_at': m['created_at'] as String,
    }).toList();
  }
  
  /// 🆕 حذف علامة تجارية
  Future<bool> deleteBrand(String brand) async {
    final db = await database;
    final deleted = await db.delete(
      'discovered_brands',
      where: 'brand = ?',
      whereArgs: [brand],
    );
    debugPrint('🗑️ Deleted brand: $brand (rows: $deleted)');
    return deleted > 0;
  }
  
  /// 🆕 إضافة علامة تجارية يدوياً
  Future<void> addManualBrand(String brand) async {
    final db = await database;
    final now = DateTime.now().toIso8601String();
    
    // إضافة مع عدد تكرار عالي (999) لضمان ظهورها دائماً
    await db.rawInsert('''
      INSERT INTO discovered_brands (brand, occurrence_count, created_at)
      VALUES (?, 999, ?)
      ON CONFLICT(brand) DO UPDATE SET
        occurrence_count = 999
    ''', [brand, now]);
    debugPrint('➕ Added manual brand: $brand');
  }
  
  /// 🆕 التحقق من وجود علامة تجارية
  Future<bool> brandExists(String brand) async {
    final db = await database;
    final results = await db.query(
      'discovered_brands',
      where: 'brand = ?',
      whereArgs: [brand],
    );
    return results.isNotEmpty;
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // دوال الإحصائيات
  // ═══════════════════════════════════════════════════════════════════════════

  /// جلب إحصائيات بيانات التدريب
  Future<Map<String, dynamic>> getTrainingDataStats() async {
    final db = await database;

    final assocResult = await db.rawQuery('SELECT COUNT(*) as cnt FROM product_associations');
    final assocCount = (assocResult.first['cnt'] as int?) ?? 0;

    final seqResult = await db.rawQuery('SELECT COUNT(*) as cnt FROM product_sequences');
    final seqCount = (seqResult.first['cnt'] as int?) ?? 0;

    final custPrefResult = await db.rawQuery('SELECT COUNT(*) as cnt FROM customer_brand_preferences');
    final custPrefCount = (custPrefResult.first['cnt'] as int?) ?? 0;

    final instPrefResult = await db.rawQuery('SELECT COUNT(*) as cnt FROM installer_brand_preferences');
    final instPrefCount = (instPrefResult.first['cnt'] as int?) ?? 0;

    final brandsResult = await db.rawQuery('SELECT COUNT(*) as cnt FROM discovered_brands');
    final brandsCount = (brandsResult.first['cnt'] as int?) ?? 0;

    final hasData = (assocCount + seqCount + custPrefCount + instPrefCount + brandsCount) > 0;

    // آخر تدريب
    String? lastTraining;
    final lastStats = await db.query(
      'training_stats',
      orderBy: 'id DESC',
      limit: 1,
    );
    if (lastStats.isNotEmpty) {
      lastTraining = lastStats.first['trained_at'] as String?;
    }

    return {
      'has_data': hasData,
      'associations_count': assocCount,
      'sequences_count': seqCount,
      'customer_preferences_count': custPrefCount,
      'installer_preferences_count': instPrefCount,
      'brands_count': brandsCount,
      'last_training': lastTraining,
    };
  }

  /// حفظ إحصائيات التدريب
  Future<void> saveTrainingStats(TrainingStats stats) async {
    final db = await database;
    await db.insert('training_stats', stats.toMap());
  }

  /// جلب آخر إحصائيات تدريب
  Future<TrainingStats?> getLastTrainingStats() async {
    final db = await database;
    final results = await db.query(
      'training_stats',
      orderBy: 'id DESC',
      limit: 1,
    );
    if (results.isEmpty) return null;
    return TrainingStats.fromMap(results.first);
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // دوال الصيانة
  // ═══════════════════════════════════════════════════════════════════════════

  /// تنظيف العلاقات والترتيبات القديمة (أقدم من سنة)
  /// ✂️ أقوى 20 رفيقاً لكل مادة (وأقوى 20 تالياً لكل مادة عند كل مسافة) — مرة في اليوم.
  static const int kKeepPartners = 20;
  static const int kGraceDays = 30;
  static DateTime? _lastPrune;

  Future<int> pruneWeakRelations({DateTime? now}) async {
    final t = now ?? DateTime.now();
    final last = _lastPrune;
    if (now == null && last != null && t.difference(last).inHours < 24) return 0;
    _lastPrune = t;
    final db = await database;
    final cutoff = t.subtract(const Duration(days: kGraceDays)).toIso8601String();
    var deleted = 0;
    try {
      final assoc = await db.rawQuery(
          'SELECT id, product_id_a, product_id_b, co_occurrence_count, updated_at FROM product_associations');
      final ids = SmartSearchPrune.idsToDelete([
        for (final r in assoc)
          PruneRow(r['id'] as int, r['product_id_a'] as int, r['product_id_b'] as int,
              (r['co_occurrence_count'] as int?) ?? 1, '${r['updated_at'] ?? ''}'),
      ], keep: kKeepPartners, cutoffIso: cutoff);
      deleted += await _deleteIds(db, 'product_associations', ids);

      final seq = await db.rawQuery(
          'SELECT id, from_product_id, distance, count, last_occurred FROM product_sequences');
      final sids = SmartSearchPrune.idsToDelete([
        for (final r in seq)
          PruneRow(r['id'] as int, '${r['from_product_id']}:${r['distance']}', null,
              (r['count'] as int?) ?? 1, '${r['last_occurred'] ?? ''}'),
      ], keep: kKeepPartners, cutoffIso: cutoff);
      deleted += await _deleteIds(db, 'product_sequences', sids);
      if (deleted > 0) debugPrint('✂️ البحث الذكي: حُذفت $deleted علاقة ضعيفة (أقوى $kKeepPartners لكل مادة باقية)');
    } catch (e) {
      debugPrint('⚠️ تقليم علاقات البحث الذكي: $e');
    }
    return deleted;
  }

  static Future<int> _deleteIds(Database db, String table, List<int> ids) async {
    var n = 0;
    for (var i = 0; i < ids.length; i += 500) {
      final chunk = ids.sublist(i, i + 500 > ids.length ? ids.length : i + 500);
      n += await db.delete(table, where: 'id IN (${List.filled(chunk.length, '?').join(',')})', whereArgs: chunk);
    }
    return n;
  }

  Future<void> cleanUpOldData() async {
    await pruneWeakRelations();
    final db = await database;
    // نحصل على التاريخ قبل سنة
    final oneYearAgo = DateTime.now().subtract(const Duration(days: 365)).toIso8601String();
    
    int deletedAssoc = await db.delete('product_associations', where: 'updated_at <= ?', whereArgs: [oneYearAgo]);
    int deletedSeq = await db.delete('product_sequences', where: 'last_occurred <= ?', whereArgs: [oneYearAgo]);
    
    if (deletedAssoc > 0 || deletedSeq > 0) {
      debugPrint('🧹 Cleaned up old data: $deletedAssoc associations, $deletedSeq sequences (older than 1 year)');
    }
  }

  /// مسح جميع البيانات (لإعادة التدريب)
  Future<void> clearAllData() async {
    final db = await database;
    await db.delete('product_associations');
    await db.delete('customer_brand_preferences');
    await db.delete('installer_brand_preferences');
    await db.delete('discovered_brands');
    debugPrint('🗑️ Smart Search data cleared');
  }

  /// تحديث قوة العلاقات (بعد التدريب)
  Future<void> updateAssociationStrengths() async {
    final db = await database;
    
    // حساب أقصى عدد تكرار
    final maxResult = await db.rawQuery(
      'SELECT MAX(co_occurrence_count) as max_count FROM product_associations'
    );
    final maxCount = (maxResult.first['max_count'] as int?) ?? 1;

    // تحديث القوة كنسبة من الأقصى
    await db.rawUpdate('''
      UPDATE product_associations 
      SET strength = CAST(co_occurrence_count AS REAL) / ?
    ''', [maxCount]);

    debugPrint('✅ Association strengths updated (max: $maxCount)');
  }

  /// تحديث نسب تفضيلات العملاء
  Future<void> updateCustomerPreferencePercentages() async {
    final db = await database;

    // حساب إجمالي مشتريات كل عميل
    await db.rawUpdate('''
      UPDATE customer_brand_preferences 
      SET percentage = (
        SELECT CAST(purchase_count AS REAL) * 100 / 
          (SELECT SUM(purchase_count) FROM customer_brand_preferences cp2 
           WHERE cp2.customer_id = customer_brand_preferences.customer_id 
              OR cp2.customer_name = customer_brand_preferences.customer_name)
      )
    ''');

    debugPrint('✅ Customer preference percentages updated');
  }

  /// تحديث نسب تفضيلات المُركّبين
  Future<void> updateInstallerPreferencePercentages() async {
    final db = await database;

    await db.rawUpdate('''
      UPDATE installer_brand_preferences 
      SET percentage = (
        SELECT CAST(purchase_count AS REAL) * 100 / 
          (SELECT SUM(purchase_count) FROM installer_brand_preferences ip2 
           WHERE ip2.installer_name = installer_brand_preferences.installer_name)
      )
    ''');

    debugPrint('✅ Installer preference percentages updated');
  }

  /// إغلاق قاعدة البيانات
  Future<void> close() async {
    if (_database != null) {
      await _database!.close();
      _database = null;
    }
  }
}
