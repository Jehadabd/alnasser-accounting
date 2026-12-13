// lib/sales_agent/sales_agent_store.dart
//
// 🗄️ جداول الموظف الذكي في قاعدة البرنامج (تُنشأ عند أول استعمال، ولا تمس أي جدول مالي):
//   • product_social_links — روابط منشورات المادة (تيك توك، إنستغرام، فيسبوك).
//   • sales_agent_pushed   — بصمة آخر نسخة رُفعت من كل مادة، لرفع ما تغيّر فقط.
//   • sales_agent_orders   — طلبات الزبائن من السحابة. «موافقة» تفتح فاتورة جاهزة، وبعد حفظها يُغلق الطلب
//                            ويُربط برقم الفاتورة (invoice_id).
//   • sales_agent_aliases  — أسماء أخرى للمادة يستعملها الزبائن (شعبية، بالإنكليزي، بأخطاء شائعة).
//   • sales_agent_availability — «متاحة حتى» لكل مادة، لطريقة «مدة التوفر» بدل الكمية.

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'link_key.dart';

class SalesAgentStore {
  SalesAgentStore._();

  static bool _orderCols = false;
  static bool? _productCreatedAt;

  static Future<void> ensure(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_social_links (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        product_id INTEGER NOT NULL,
        link_key TEXT NOT NULL UNIQUE,
        url TEXT NOT NULL,
        created_at TEXT NOT NULL
      )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_social_links_product ON product_social_links(product_id)');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_agent_pushed (
        pid INTEGER PRIMARY KEY,
        fp TEXT NOT NULL
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_agent_orders (
        id INTEGER PRIMARY KEY,
        platform TEXT,
        customer_name TEXT,
        phone TEXT,
        address TEXT,
        items_json TEXT NOT NULL,
        note TEXT,
        created_at TEXT,
        status TEXT NOT NULL DEFAULT 'new',
        invoice_id INTEGER,
        reported TEXT,
        link_source TEXT,
        suggested_invoice_id INTEGER
      )''');
    if (!_orderCols) {
      final cols = await db.rawQuery('PRAGMA table_info(sales_agent_orders)');
      if (!cols.any((c) => c['name'] == 'invoice_id')) {
        try {
          await db.execute('ALTER TABLE sales_agent_orders ADD COLUMN invoice_id INTEGER');
        } catch (_) {}
      }
      // آخر حالة أُبلغ بها الخادم (invoiced / rejected / open) لفك حجز الكمية أو إعادته
      if (!cols.any((c) => c['name'] == 'reported')) {
        try {
          await db.execute('ALTER TABLE sales_agent_orders ADD COLUMN reported TEXT');
        } catch (_) {}
      }
      // كيف رُبط بفاتورته (approve / auto / manual)، وفاتورة مقترحة تغطي مواده لزبون غير مؤكد
      for (final c in const [('link_source', 'TEXT'), ('suggested_invoice_id', 'INTEGER')]) {
        if (!cols.any((x) => x['name'] == c.$1)) {
          try {
            await db.execute('ALTER TABLE sales_agent_orders ADD COLUMN ${c.$1} ${c.$2}');
          } catch (_) {}
        }
      }
      _orderCols = true;
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_agent_aliases (
        product_id INTEGER PRIMARY KEY,
        aliases TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_agent_availability (
        product_id INTEGER PRIMARY KEY,
        until_ms INTEGER NOT NULL,
        months INTEGER NOT NULL,
        updated_at TEXT NOT NULL
      )''');
  }

  // ───────────────────────── مدة التوفر ─────────────────────────

  /// «متاحة حتى» لمادة بالميلي ثانية، أو null.
  static Future<int?> availableUntil(DatabaseExecutor db, int productId) async {
    await ensure(db);
    final r = await db.query('sales_agent_availability', where: 'product_id = ?', whereArgs: [productId], limit: 1);
    return r.isEmpty ? null : (r.first['until_ms'] as num).toInt();
  }

  /// يجعل المادة متاحة لعدد أشهر من اليوم (0 = إلغاء). تُرفع مع المزامنة القادمة.
  static Future<void> setAvailableFor(DatabaseExecutor db, int productId, int months) async {
    await ensure(db);
    if (months <= 0) {
      await db.delete('sales_agent_availability', where: 'product_id = ?', whereArgs: [productId]);
      return;
    }
    final now = DateTime.now();
    final until = DateTime(now.year, now.month + months, now.day, 23, 59);
    await db.rawInsert(
        'INSERT OR REPLACE INTO sales_agent_availability (product_id, until_ms, months, updated_at) VALUES (?, ?, ?, ?)',
        [productId, until.millisecondsSinceEpoch, months, now.toIso8601String()]);
  }

  static Future<List<Map<String, Object?>>> allAvailability(DatabaseExecutor db) async {
    await ensure(db);
    return db.rawQuery('''
      SELECT v.product_id, v.until_ms, v.months, p.name AS product_name FROM sales_agent_availability v
      JOIN products p ON p.id = v.product_id AND COALESCE(p.is_deleted, 0) = 0
      ORDER BY v.until_ms DESC''');
  }

  // ───────────────────────── الأسماء الأخرى ─────────────────────────

  /// ينظف نصاً مفصولاً بفواصل أو أسطر إلى قائمة أسماء (15 كحد أعلى، كل اسم 60 حرفاً).
  static List<String> splitAliases(String text) {
    final out = <String>[];
    for (final a in text.split(RegExp(r'[\n,،;؛|]+'))) {
      var t = a.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (t.length > 60) t = t.substring(0, 60);
      if (t.isNotEmpty && !out.contains(t)) out.add(t);
      if (out.length == 15) break;
    }
    return out;
  }

  static Future<String> aliasesOf(DatabaseExecutor db, int productId) async {
    await ensure(db);
    final r = await db.query('sales_agent_aliases', where: 'product_id = ?', whereArgs: [productId], limit: 1);
    return r.isEmpty ? '' : '${r.first['aliases']}';
  }

  /// يحفظ أسماء المادة الأخرى (فارغ = حذف). تُرفع مع المزامنة القادمة.
  static Future<void> setAliases(DatabaseExecutor db, int productId, String text) async {
    await ensure(db);
    final list = splitAliases(text);
    if (list.isEmpty) {
      await db.delete('sales_agent_aliases', where: 'product_id = ?', whereArgs: [productId]);
      return;
    }
    await db.rawInsert('INSERT OR REPLACE INTO sales_agent_aliases (product_id, aliases, updated_at) VALUES (?, ?, ?)',
        [productId, list.join('، '), DateTime.now().toIso8601String()]);
  }

  static Future<List<Map<String, Object?>>> allAliases(DatabaseExecutor db) async {
    await ensure(db);
    return db.rawQuery('''
      SELECT a.product_id, a.aliases, p.name AS product_name FROM sales_agent_aliases a
      JOIN products p ON p.id = a.product_id AND COALESCE(p.is_deleted, 0) = 0
      ORDER BY a.updated_at DESC''');
  }

  // ───────────────────────── الروابط ─────────────────────────

  /// يضيف رابطاً لمادة. يعيد رسالة خطأ عربية، أو null عند النجاح.
  static Future<String?> addLink(DatabaseExecutor db, int productId, String url, {String? resolvedKey}) async {
    final key = resolvedKey ?? linkKeyOf(url);
    if (key == null || key.startsWith('facebookshare:')) return 'رابط غير معروف: الصق رابط فيديو أو منشور من تيك توك أو إنستغرام أو فيسبوك';
    await ensure(db);
    final other = await db.query('product_social_links', where: 'link_key = ?', whereArgs: [key], limit: 1);
    if (other.isNotEmpty && other.first['product_id'] != productId) return 'هذا المنشور مربوط بمادة أخرى';
    await db.rawInsert(
        'INSERT OR REPLACE INTO product_social_links (product_id, link_key, url, created_at) VALUES (?, ?, ?, ?)',
        [productId, key, url.trim(), DateTime.now().toIso8601String()]);
    return null;
  }

  static Future<void> removeLink(DatabaseExecutor db, int id) async {
    await ensure(db);
    await db.delete('product_social_links', where: 'id = ?', whereArgs: [id]);
  }

  static Future<List<Map<String, Object?>>> links(DatabaseExecutor db) async {
    await ensure(db);
    return db.rawQuery('''
      SELECT l.*, p.name AS product_name FROM product_social_links l
      LEFT JOIN products p ON p.id = l.product_id ORDER BY l.id DESC''');
  }

  // ───────────────────────── الكاتالوج ─────────────────────────

  /// المواد كما تُرفع: الاسم، الوحدة، سعر المفرد (سعر 1)، سعر الجملة (سعر 2)، الكمية، القسم، الباركود،
  /// والأسماء الأخرى، ووقت إضافة المادة و«متاحة حتى» (لطريقة مدة التوفر). سعر الكلفة لا يُرفع أبداً.
  /// [related]: مادة ← أقوى المواد التي تُباع معها (فقط عند تفعيل «اقتراح مواد مرتبطة»).
  static Future<List<Map<String, Object?>>> currentCatalog(DatabaseExecutor db, {Map<int, List<int>>? related}) async {
    await ensure(db);
    _productCreatedAt ??= (await db.rawQuery('PRAGMA table_info(products)')).any((c) => c['name'] == 'created_at');
    final created = _productCreatedAt! ? 'p.created_at' : 'NULL';
    final rows = await db.rawQuery('''
      SELECT p.id, p.name, p.unit,
             CASE WHEN COALESCE(p.price1, 0) > 0 THEN p.price1 ELSE p.unit_price END AS retail,
             p.price2 AS wholesale, p.stock_quantity AS qty, c.name AS category, p.barcode, a.aliases,
             $created AS created_at, v.until_ms AS avail_until
      FROM products p LEFT JOIN categories c ON c.id = p.category_id
      LEFT JOIN sales_agent_aliases a ON a.product_id = p.id
      LEFT JOIN sales_agent_availability v ON v.product_id = p.id
      WHERE COALESCE(p.is_deleted, 0) = 0 AND TRIM(COALESCE(p.name, '')) <> ''
      ORDER BY p.id''');
    return [
      for (final r in rows)
        {
          for (final e in r.entries)
            if (e.key != 'created_at' && e.key != 'avail_until') e.key: e.value,
          'addedAt': DateTime.tryParse('${r['created_at'] ?? ''}')?.millisecondsSinceEpoch,
          'availUntil': r['avail_until'],
          if (related != null && related[(r['id'] as num).toInt()] != null) 'related': related[(r['id'] as num).toInt()],
        },
    ];
  }

  /// بصمة مادة: تتغير بتغيّر أي حقل يُرفع.
  static String fingerprint(Map<String, Object?> p) => jsonEncode([
        p['name'], p['unit'], p['retail'], p['wholesale'], p['qty'], p['category'], p['barcode'], p['aliases'],
        p['addedAt'], p['availUntil'], p['related'],
      ]);

  /// ما تغيّر منذ آخر رفع: مواد جديدة/معدّلة، ومعرّفات حُذفت.
  static ({List<Map<String, Object?>> changed, List<int> deleted, Map<int, String> fps}) diff(
      List<Map<String, Object?>> current, Map<int, String> pushed) {
    final changed = <Map<String, Object?>>[];
    final fps = <int, String>{};
    final seen = <int>{};
    for (final p in current) {
      final id = (p['id'] as num).toInt();
      seen.add(id);
      final fp = fingerprint(p);
      fps[id] = fp;
      if (pushed[id] != fp) changed.add(p);
    }
    final deleted = [for (final id in pushed.keys) if (!seen.contains(id)) id];
    return (changed: changed, deleted: deleted, fps: fps);
  }

  static Future<Map<int, String>> pushedFingerprints(DatabaseExecutor db) async {
    await ensure(db);
    final r = await db.query('sales_agent_pushed');
    return {for (final x in r) (x['pid'] as num).toInt(): '${x['fp']}'};
  }

  /// بعد نجاح الرفع: تُحفظ بصمات ما رُفع ويُنسى ما حُذف.
  static Future<void> markPushed(DatabaseExecutor db, Map<int, String> fps, List<int> deleted, {bool full = false}) async {
    await ensure(db);
    final b = db.batch();
    if (full) b.delete('sales_agent_pushed');
    for (final id in deleted) {
      b.delete('sales_agent_pushed', where: 'pid = ?', whereArgs: [id]);
    }
    fps.forEach((id, fp) => b.rawInsert('INSERT OR REPLACE INTO sales_agent_pushed (pid, fp) VALUES (?, ?)', [id, fp]));
    await b.commit(noResult: true);
  }

  static Future<void> resetPushed(DatabaseExecutor db) async {
    await ensure(db);
    await db.delete('sales_agent_pushed');
  }

  // ───────────────────────── الطلبات ─────────────────────────

  static Future<int> lastOrderId(DatabaseExecutor db) async {
    await ensure(db);
    final r = await db.rawQuery('SELECT COALESCE(MAX(id), 0) AS m FROM sales_agent_orders');
    return (r.first['m'] as num).toInt();
  }

  static Future<void> saveOrders(DatabaseExecutor db, List<Map<String, dynamic>> orders) async {
    await ensure(db);
    for (final o in orders) {
      await db.rawInsert('''
        INSERT OR IGNORE INTO sales_agent_orders (id, platform, customer_name, phone, address, items_json, note, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)''', [
        o['id'], o['platform'], o['customer_name'], o['phone'], o['address'],
        jsonEncode(o['items'] ?? const []), o['note'], o['created_at'],
      ]);
    }
  }

  static Future<List<Map<String, Object?>>> orders(DatabaseExecutor db, {bool openOnly = true}) async {
    await ensure(db);
    return db.query('sales_agent_orders', where: openOnly ? "status = 'new'" : null, orderBy: 'id DESC', limit: 200);
  }

  /// [linkSource]: approve (زر الموافقة) / manual (اختيار يدوي). إغلاق بلا فاتورة يمسح الرقم.
  static Future<void> setOrderStatus(DatabaseExecutor db, int id, String status, {int? invoiceId, String? linkSource}) async {
    await ensure(db);
    final reopen = status == 'new';
    final values = <String, Object?>{'status': status};
    if (reopen) {
      values['invoice_id'] = null;
      values['link_source'] = null;
    } else {
      values['suggested_invoice_id'] = null;
      if (invoiceId != null) values['invoice_id'] = invoiceId;
      if (linkSource != null) values['link_source'] = linkSource;
    }
    await db.update('sales_agent_orders', values, where: 'id = ?', whereArgs: [id]);
  }

  /// الطلبات التي تغيّرت حالتها عما أُبلغ به الخادم: الحالة المطلوبة ← أرقامها.
  /// done → invoiced، dismissed → rejected، والمُرجَع بعد الرفض → open.
  static Future<Map<String, List<int>>> ordersToReport(DatabaseExecutor db) async {
    await ensure(db);
    final rows = await db.rawQuery('''
      SELECT id, CASE status WHEN 'done' THEN 'invoiced' WHEN 'dismissed' THEN 'rejected' ELSE 'open' END AS want
      FROM sales_agent_orders
      WHERE (status = 'done' AND COALESCE(reported, '') <> 'invoiced')
         OR (status = 'dismissed' AND COALESCE(reported, '') NOT IN ('rejected', 'invoiced'))
         OR (status = 'new' AND reported = 'rejected')
      ORDER BY id LIMIT 1000''');
    final out = <String, List<int>>{};
    for (final r in rows) {
      out.putIfAbsent('${r['want']}', () => []).add((r['id'] as num).toInt());
    }
    return out;
  }

  static Future<void> markReported(DatabaseExecutor db, List<int> ids, String status) async {
    if (ids.isEmpty) return;
    await db.rawUpdate('UPDATE sales_agent_orders SET reported = ? WHERE id IN (${List.filled(ids.length, '?').join(',')})', [status, ...ids]);
  }

  static Future<Map<String, Object?>?> order(DatabaseExecutor db, int id) async {
    await ensure(db);
    final r = await db.query('sales_agent_orders', where: 'id = ?', whereArgs: [id], limit: 1);
    return r.isEmpty ? null : r.first;
  }

  static Future<int> openOrdersCount(DatabaseExecutor db) async {
    await ensure(db);
    final r = await db.rawQuery("SELECT COUNT(*) AS n FROM sales_agent_orders WHERE status = 'new'");
    return (r.first['n'] as num).toInt();
  }
}
