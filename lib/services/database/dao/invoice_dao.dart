// lib/services/database/dao/invoice_dao.dart
// 📄 DAO المسئول عن الفواتير - Crud Operations

import 'package:sqflite/sqflite.dart';
import '../../../models/invoice.dart';
import '../../../models/invoice_item.dart';
import '../../../models/invoice_adjustment.dart';
import '../../invoice_safety/iqd_normalize.dart'; // 💵
import '../business/invoice_update_guard.dart'; // 🛡️ حارس تحديث الفاتورة المحفوظة

class InvoiceDao {
  // دالة للحصول على قاعدة البيانات
  final Future<Database> Function() getDatabase;

  InvoiceDao({required this.getDatabase});

  // 1️⃣ إدخال فاتورة (بدون Transaction Logic المعقد - فقط إدخال Row)
  Future<int> insertInvoice(Invoice invoice) async {
    final db = await getDatabase();
    // 💵 دنانير صحيحة: المعلّقة يُقرَّب رأسها كله (تُبنى من الشاشة)، وغيرها مبلغ الإرجاع
    IqdNormalize.invoice(invoice, headerToo: invoice.status == 'معلقة');
    final map = invoice.toMap();
    map.remove('id'); // auto-increment
    return await db.insert('invoices', map);
  }

  // 2️⃣ جلب فاتورة بواسطة ID
  Future<Invoice?> getInvoiceById(int id) async {
    final db = await getDatabase();
    final maps = await db.query(
      'invoices',
      where: 'id = ?',
      whereArgs: [id],
    );
    if (maps.isNotEmpty) {
      return Invoice.fromMap(maps.first);
    }
    return null;
  }

  // 3️⃣ جلب كل الفواتير
  Future<List<Invoice>> getAllInvoices({String orderBy = 'invoice_date DESC, id DESC'}) async {
    final db = await getDatabase();
    final maps = await db.query('invoices', orderBy: orderBy);
    return List.generate(maps.length, (i) => Invoice.fromMap(maps[i]));
  }
  
  // 📄 جلب الفواتير بشكل صفحات (Pagination)
  Future<List<Invoice>> getInvoicesPaginated({
    required int limit,
    required int offset,
    String? searchName,
    String? searchId,
    String? status, // 'محفوظة' | 'معلقة' | null = الكل
    String? paymentType, // 'نقد' | 'دين' | null = الكل
    int? productId, // 📦 فقط الفواتير التي فيها هذه المادة
    String? productName, // اسمها — لبنود قديمة حُفظت بلا رقم مادة
  }) async {
    final db = await getDatabase();
    
    // 🗑️ المحذوفة منطقياً (معلّقة أُلغيت، أو حذف وصل بالمزامنة) لا تُعرض للتعديل
    String whereClause = 'COALESCE(is_deleted, 0) = 0';
    List<dynamic> args = [];

    if (searchName != null && searchName.trim().isNotEmpty) {
      // بالكلمات (أي ترتيب) أو بلا مسافات كلياً: «عبدالرحمن» = «عبد الرحمن»
      final words = searchName.trim().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
      final parts = <String>[];
      for (final t in words) {
        parts.add('customer_name LIKE ?');
        args.add('%$t%');
      }
      whereClause += " AND ((${parts.join(' AND ')}) OR REPLACE(customer_name, ' ', '') LIKE ?)";
      args.add('%${searchName.replaceAll(RegExp(r'\s+'), '')}%');
    }
    
    if (status != null && status.isNotEmpty) {
      whereClause += " AND COALESCE(NULLIF(TRIM(status), ''), 'محفوظة') = ?";
      args.add(status);
    }
    if (paymentType != null && paymentType.isNotEmpty) {
      whereClause += paymentType == 'نقد' ? " AND payment_type = 'نقد'" : " AND COALESCE(payment_type, '') != 'نقد'";
    }

    // 🔢 رقم الفاتورة: «١٢٣» = «123»، بلا مسافات
    final no = normalizeInvoiceNo(searchId ?? '');
    if (no.isNotEmpty) {
      // ✅ البحث برقم الفاتورة التجاري فقط (invoice_number)؛ الـ id الداخلي للتتبع التقني حصراً
      // ⏱️ البحث داخل فهرس الرقم (idx_invoices_number: الرقم + المعرّف فقط) بدل صفوف
      //    الفواتير كاملة (44 عموداً): النتيجة نفسها بنصف الزمن تقريباً مع 20 سنة.
      whereClause += ' AND id IN (SELECT id FROM invoices WHERE invoice_number LIKE ?)';
      args.add('%$no%');
    }

    if (productId != null) {
      // 📦 الفواتير التي فيها هذه المادة: برقمها، أو باسمها للبنود القديمة بلا رقم
      whereClause += ' AND EXISTS (SELECT 1 FROM invoice_items ii WHERE ii.invoice_id = invoices.id '
          'AND (ii.product_id = ? OR (ii.product_id IS NULL AND ii.product_name = ?)))';
      args.addAll([productId, productName ?? '']);
    }
    
    // 🎯 بالرقم: المطابق تماماً أولاً، ثم ما يبدأ به، ثم ما يحتويه — ثم الأحدث.
    //    كان الترتيب بالتاريخ وحده: «12026128» تُطابقه كل «12026128xx» الأحدث منه،
    //    فتنزل الفاتورة المطلوبة نفسها إلى آخر القائمة (بعد 100 فاتورة وأكثر).
    final orderArgs = <Object?>[];
    var orderBy = 'invoice_date DESC, id DESC';
    if (no.isNotEmpty) {
      orderBy = 'CASE WHEN invoice_number = ? THEN 0 WHEN invoice_number LIKE ? THEN 1 ELSE 2 END, $orderBy';
      orderArgs.addAll([no, '$no%']);
    }
    final maps = await db.rawQuery(
      'SELECT * FROM invoices WHERE $whereClause ORDER BY $orderBy LIMIT ? OFFSET ?',
      [...args, ...orderArgs, limit, offset],
    );
    
    return List.generate(maps.length, (i) => Invoice.fromMap(maps[i]));
  }

  /// رقم فاتورة كما كتبه المستخدم ⇒ كما يُخزَّن: أرقام عربية/فارسية إلى لاتينية، بلا مسافات.
  static String normalizeInvoiceNo(String input) {
    final b = StringBuffer();
    for (final r in input.runes) {
      if (r >= 0x0660 && r <= 0x0669) {
        b.writeCharCode(0x30 + r - 0x0660); // ٠-٩
      } else if (r >= 0x06F0 && r <= 0x06F9) {
        b.writeCharCode(0x30 + r - 0x06F0); // ۰-۹
      } else if (String.fromCharCode(r).trim().isNotEmpty) {
        b.writeCharCode(r);
      }
    }
    return b.toString();
  }
  
  // 📄 جلب تعديلات الفواتير لعدة فواتير دفعة واحدة
  Future<Map<int, List<InvoiceAdjustment>>> getInvoiceAdjustmentsMapForIds(List<int> invoiceIds) async {
    if (invoiceIds.isEmpty) return {};
    
    final db = await getDatabase();
    final placeholders = List.filled(invoiceIds.length, '?').join(',');
    
    final maps = await db.query(
      'invoice_adjustments',
      where: 'invoice_id IN ($placeholders)',
      whereArgs: invoiceIds,
      orderBy: 'created_at DESC',
    );
    
    final Map<int, List<InvoiceAdjustment>> result = {};
    for (var map in maps) {
      final adj = InvoiceAdjustment.fromMap(map);
      final invoiceId = adj.invoiceId;
      result.putIfAbsent(invoiceId, () => []);
      result[invoiceId]!.add(adj);
    }
    
    return result;
  }
  
  // 4️⃣ جلب الفواتير الأحدث من تاريخ معين
  Future<List<Invoice>> getInvoicesCreatedAfter(DateTime date) async {
    final db = await getDatabase();
    final maps = await db.query(
      'invoices',
      where: 'created_at > ?',
      whereArgs: [date.toIso8601String()],
    );
     return List.generate(maps.length, (i) => Invoice.fromMap(maps[i]));
  }

  // 5️⃣ تحديث الفاتورة (بيانات أساسية فقط)
  // ⚠️ تنبيه: تحديث المبالغ هنا قد يسبب خلل محاسبي إذا لم يتم عبر Manager
  // هذه الدالة لتحديث الحالات، الملاحظات، أو البيانات غير المالية
  Future<int> updateInvoice(Invoice invoice) async {
    final db = await getDatabase();
    
    // 🛡️ حماية على مستوى قاعدة البيانات: منع تعديل فواتير مزامنة من أجهزة أخرى
    if (!invoice.isCreatedByMe) {
      throw Exception('لا يمكن تعديل هذه الفاتورة لأنها مستوردة من جهاز آخر.');
    }
    
    // 🛡️ رقم النسخة لا ينزل أبداً (المحاكاة: tools/sync_sim).
    // الكائن القادم من الشاشة قد يحمل نسخة أقدم من الصف (رفعتها التسوية أو
    // تعديل سابق)، وكتابته كما هو كانت تُنزل النسخة؛ فيأخذ التعديل التالي رقماً
    // سبق رفعه بمحتوى مختلف، وتتجاهله الأجهزة الأخرى فيبقى دينها القديم.
    // 💵 كما في insertInvoice: لا يتغير مبلغ فاتورة محفوظة بتحديث حقل آخر فيها
    IqdNormalize.invoice(invoice, headerToo: invoice.status == 'معلقة');
    return await db.transaction((txn) async {
      final cur = await txn.query('invoices',
          columns: ['version', ...InvoiceUpdateGuard.columns],
          where: 'id = ?', whereArgs: [invoice.id], limit: 1);
      final dbVersion =
          cur.isEmpty ? 0 : ((cur.first['version'] as num?)?.toInt() ?? 1);
      final map = invoice.toMap();
      // 🛡️ فاتورة محفوظة لا يتغير عميلها ولا مالها ولا حالتها من هنا (حادثة 1202610191)
      final blocked = InvoiceUpdateGuard.violation(cur.isEmpty ? null : cur.first, map);
      if (blocked != null) throw StateError(blocked);
      map['version'] =
          (dbVersion > invoice.version ? dbVersion : invoice.version) + 1;
      map['is_synced'] = 0;
      map['restored_mark'] = 0;
      return await txn.update(
        'invoices',
        map,
        where: 'id = ?',
        whereArgs: [invoice.id],
      );
    });
  }

  // 📦 التعامل مع عناصر الفاتورة (Invoice Items)
  Future<int> insertInvoiceItem(InvoiceItem item) async {
    final db = await getDatabase();
    final map = item.toMap();
    map.remove('id');
    return await db.insert('invoice_items', map);
  }

  Future<List<InvoiceItem>> getInvoiceItems(int invoiceId) async {
    final db = await getDatabase();
    final maps = await db.query(
      'invoice_items',
      where: 'invoice_id = ?',
      whereArgs: [invoiceId],
    );
    // 🔑 إيصالات قديمة حُفظت أسطرها بمفتاح واحد ⇒ مفتاح فريد لكل سطر عند القراءة
    final rows = InvoiceItem.uniqueRowIds(maps);
    return List.generate(rows.length, (i) => InvoiceItem.fromMap(rows[i]));
  }
  
  // 🔧 تعديلات الفاتورة (Adjustments): قراءة فقط. إضافتها (insertInvoiceAdjustment) حُذفت في p159 —
  //    لم يكن يستدعيها شيء، والتسويات القديمة المخزّنة تُقرأ كما هي.
  Future<List<InvoiceAdjustment>> getInvoiceAdjustments(int invoiceId) async {
    final db = await getDatabase();
    final maps = await db.query(
      'invoice_adjustments',
      where: 'invoice_id = ?',
      whereArgs: [invoiceId],
      orderBy: 'created_at DESC'
    );
    return maps.map((m) => InvoiceAdjustment.fromMap(m)).toList();
  }
  
  // 🔒 قفل وفتح الفواتير
  Future<void> lockInvoice(int invoiceId, {String? createdBy}) async {
    final db = await getDatabase();
    await db.update(
      'invoices', 
      {'is_locked': 1},
      where: 'id = ?',
      whereArgs: [invoiceId]
    );
  }
  
  Future<void> unlockInvoice(int invoiceId, {String? createdBy}) async {
     final db = await getDatabase();
    await db.update(
      'invoices', 
      {'is_locked': 0},
      where: 'id = ?',
      whereArgs: [invoiceId]
    );
  }
  
  // 🔎 استعلامات متقدمة
  
  /// الحصول على آخر N أسعار لمنتج معين مع عميل معين
  Future<List<Map<String, dynamic>>> getLastNPricesForCustomerProduct({
    required String customerName,
    String? customerPhone,
    required String productName,
    int limit = 3,
    String? saleType,
  }) async {
    final db = await getDatabase();
    String whereClause = 'i.customer_name = ? AND ii.product_name = ?';
    List<dynamic> args = [customerName, productName];

    if (saleType != null) {
      whereClause += ' AND ii.unit_name = ?';
      args.add(saleType);
    }

    final query = '''
      SELECT
        ii.applied_price,
        ii.unit_name,
        i.invoice_date,
        i.id as invoice_id,
        i.invoice_number
      FROM invoice_items ii
      JOIN invoices i ON ii.invoice_id = i.id
      WHERE $whereClause
      ORDER BY i.invoice_date DESC
      LIMIT ?
    ''';
    args.add(limit);

    return await db.rawQuery(query, args);
  }
}
