// lib/erp/delivery/delivery_store.dart
//
// 🗄️ جداول شركات التوصيل (محلية، لا تمس الفواتير ولا الديون):
//   delivery_companies • delivery_orders • delivery_settlements
// التسوية تُعلِّم الطلبات «مُسوّاة» وتحفظ مبالغها داخل معاملة واحدة. قبض المال نفسه
// يُسجَّل بوصل قبض من سجل الديون (المسار المحاسبي المعتمد) — هذا الملف لا يقبض شيئاً.
// 🚚 أجور التسوية تُسجَّل (بموافقة المستخدم من الشاشة) على حساب الشركة بنوع «أجور توصيل»
//    = مصروف «أجور شركات التوصيل» لا «خصم مسموح». معرّف المعاملة يُحجز هنا أولاً
//    (fee_tx_uuid) فلا تُسجَّل الأجرة مرتين وإن انقطع التسجيل في منتصفه.

import 'package:sqflite/sqflite.dart';

import '../../services/database_service.dart';
import '../erp_common.dart';
import 'delivery_models.dart';

class DeliveryStore {
  DeliveryStore({Future<Database> Function()? db}) : _getDb = db ?? (() => DatabaseService().database);
  final Future<Database> Function() _getDb;

  static int _readyGen = -1;

  Future<Database> _db() async {
    final db = await _getDb();
    if (_readyGen != DatabaseService.openGeneration) {
      await ensureSchema(db);
      _readyGen = DatabaseService.openGeneration;
    }
    return db;
  }

  static Future<void> ensureSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS delivery_companies (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        phone TEXT,
        notes TEXT,
        customer_id INTEGER,
        default_fee_fils INTEGER NOT NULL DEFAULT 0,
        active INTEGER NOT NULL DEFAULT 1
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS delivery_orders (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        company_id INTEGER NOT NULL,
        invoice_id INTEGER,
        invoice_number TEXT,
        customer_name TEXT NOT NULL,
        phone TEXT,
        area TEXT,
        address TEXT,
        cod_fils INTEGER NOT NULL DEFAULT 0 CHECK (cod_fils >= 0),
        fee_fils INTEGER NOT NULL DEFAULT 0 CHECK (fee_fils >= 0),
        status TEXT NOT NULL DEFAULT 'pending',
        note TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT,
        settlement_id INTEGER
      )''');
    await db.execute('CREATE INDEX IF NOT EXISTS ix_delivery_orders_company ON delivery_orders (company_id, settlement_id)');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS delivery_settlements (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        company_id INTEGER NOT NULL,
        settled_at TEXT NOT NULL,
        cod_fils INTEGER NOT NULL,
        fee_fils INTEGER NOT NULL,
        net_fils INTEGER NOT NULL,
        orders_count INTEGER NOT NULL,
        note TEXT,
        created_by TEXT
      )''');
    // expense_fils: أجور يتحملها المحل (null في تسويات قديمة = fee_fils)
    await _addColumns(db, 'delivery_settlements', const {'fee_tx_uuid': 'TEXT', 'expense_fils': 'INTEGER'});
    // 📒 نقل دين فاتورة «الوسيط» المسلَّمة من الزبون إلى حساب الشركة: سطر لكل طلب، بمعرّفي
    //    معاملتيه محجوزين قبل التسجيل (الإعادة لا تكرر).
    await db.execute('''
      CREATE TABLE IF NOT EXISTS delivery_transfers (
        order_id INTEGER PRIMARY KEY,
        settlement_id INTEGER NOT NULL,
        customer_id INTEGER NOT NULL,
        amount_fils INTEGER NOT NULL,
        out_uuid TEXT,
        in_uuid TEXT,
        created_at TEXT NOT NULL
      )''');
    // 🔗 الربط مع الوسيط (أعمدة تُضاف لقواعد قديمة؛ القيم الفارغة = طلب يدوي)
    await _addColumns(db, 'delivery_companies', const {'provider': 'TEXT'});
    await _addColumns(db, 'delivery_orders', const {
      'ext_ref': 'TEXT',
      'ext_qr': 'TEXT',
      'ext_state': 'TEXT',
      'ext_status': 'TEXT',
      'ext_note': 'TEXT',
      'phone2': 'TEXT',
      'city_id': 'TEXT',
      'city_name': 'TEXT',
      'region_id': 'TEXT',
      'region_name': 'TEXT',
      'goods': 'TEXT',
      'items': 'INTEGER',
      'package_size': 'TEXT',
      'fee_payer': 'TEXT',
      'ext_paid': 'INTEGER',
      'ext_invoice': 'TEXT',
      'synced_at': 'TEXT',
      'return_stock': 'TEXT',
      'inv_customer_id': 'INTEGER',
      'due_fils': 'INTEGER',
    });
    await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS ux_delivery_orders_ref ON delivery_orders (ext_ref) WHERE ext_ref IS NOT NULL');
    await db.execute('CREATE INDEX IF NOT EXISTS ix_delivery_orders_invoice ON delivery_orders (invoice_id)');
  }

  static Future<void> _addColumns(DatabaseExecutor db, String table, Map<String, String> cols) async {
    final have = {for (final c in await db.rawQuery('PRAGMA table_info($table)')) c['name']};
    for (final e in cols.entries) {
      if (!have.contains(e.key)) await db.execute('ALTER TABLE $table ADD COLUMN ${e.key} ${e.value}');
    }
  }

  // ───────────── الشركات ─────────────

  Future<List<DeliveryCompany>> companies({bool activeOnly = false}) async {
    final db = await _db();
    return (await db.query('delivery_companies', where: activeOnly ? 'active = 1' : null, orderBy: 'active DESC, name'))
        .map(DeliveryCompany.fromMap)
        .toList();
  }

  Future<int> saveCompany(DeliveryCompany c) async {
    if (c.name.trim().isEmpty) throw ErpException('اكتب اسم الشركة');
    if (c.defaultFeeFils < 0) throw ErpException('الأجرة لا تكون سالبة');
    final db = await _db();
    if (c.id == null) return db.insert('delivery_companies', c.toMap());
    await db.update('delivery_companies', c.toMap(), where: 'id = ?', whereArgs: [c.id]);
    return c.id!;
  }

  /// 🔗 شركة «الوسيط» (تُنشأ أول مرة). واحدة فقط مهما استُدعيت.
  Future<DeliveryCompany> waseetCompany() async {
    final db = await _db();
    return db.transaction((txn) async {
      final r = await txn.query('delivery_companies', where: 'provider = ?', whereArgs: [DeliveryExt.waseet], orderBy: 'id', limit: 1);
      if (r.isNotEmpty) return DeliveryCompany.fromMap(r.first);
      final c = DeliveryCompany(name: 'الوسيط', provider: DeliveryExt.waseet, notes: 'مربوطة عبر خادم الناصر');
      final id = await txn.insert('delivery_companies', c.toMap());
      return DeliveryCompany.fromMap({...c.toMap(), 'id': id});
    });
  }

  // ───────────── الطلبات ─────────────

  /// طلب التوصيل المرتبط بفاتورة (الأحدث غير الملغى)، أو null.
  Future<DeliveryOrder?> orderOfInvoice(int invoiceId) async {
    final db = await _db();
    final r = await db.query('delivery_orders',
        where: "invoice_id = ? AND status != 'cancelled'", whereArgs: [invoiceId], orderBy: 'id DESC', limit: 1);
    return r.isEmpty ? null : DeliveryOrder.fromMap(r.first);
  }

  Future<DeliveryOrder?> orderById(int id) async {
    final db = await _db();
    final r = await db.query('delivery_orders', where: 'id = ?', whereArgs: [id], limit: 1);
    return r.isEmpty ? null : DeliveryOrder.fromMap(r.first);
  }

  Future<DeliveryOrder?> orderByRef(String ref) async {
    final db = await _db();
    final r = await db.query('delivery_orders', where: 'ext_ref = ?', whereArgs: [ref], limit: 1);
    return r.isEmpty ? null : DeliveryOrder.fromMap(r.first);
  }

  /// يحجز مفتاح إرسال للطلب مرة واحدة (يبقى هو نفسه لكل إعادة).
  Future<String> sendRef(int orderId, String Function() fresh) async {
    final db = await _db();
    return db.transaction((txn) async {
      final r = await txn.query('delivery_orders', columns: ['ext_ref'], where: 'id = ?', whereArgs: [orderId]);
      if (r.isEmpty) throw ErpException('الطلب غير موجود');
      final cur = r.first['ext_ref'] as String?;
      if (cur != null && cur.isNotEmpty) return cur;
      final ref = fresh();
      await txn.update('delivery_orders', {'ext_ref': ref, 'ext_state': ExtState.sending.name}, where: 'id = ?', whereArgs: [orderId]);
      return ref;
    });
  }

  /// يترك مفتاح إرسال «غير مؤكد» بعد أن تحقق المستخدم أنه لم يصل للوسيط.
  Future<void> dropRef(int orderId) async {
    final db = await _db();
    await db.update('delivery_orders', {'ext_ref': null, 'ext_state': null}, where: 'id = ? AND ext_qr IS NULL', whereArgs: [orderId]);
  }

  /// 🔄 حالة من الخادم (بمفتاح الإرسال): تُحدَّث بيانات الشركة دائماً، والحالة والأجرة
  /// المحليتان فقط لطلب غير مُسوّى (أرقام تسوية دُفعت لا تتغيّر). يعيد الطلب بعد التحديث أو null.
  Future<DeliveryOrder?> applyRemote({
    required String ref,
    required ExtState state,
    String? qrId,
    String statusText = '',
    String driverNote = '',
    int? feeFils,
    int? codFils,
    bool paidByDriver = false,
    String? extInvoiceId,
  }) async {
    final db = await _db();
    return db.transaction((txn) async {
      final r = await txn.query('delivery_orders', where: 'ext_ref = ?', whereArgs: [ref], limit: 1);
      if (r.isEmpty) return null;
      final o = DeliveryOrder.fromMap(r.first);
      final ext = (o.ext ?? DeliveryExt.none).copyWith(
        qrId: qrId,
        state: state,
        statusText: statusText,
        driverNote: driverNote == 'لا يوجد' ? '' : driverNote,
        paidByDriver: paidByDriver,
        extInvoiceId: extInvoiceId,
        syncedAt: DateTime.now(),
      );
      final row = <String, Object?>{...ext.toMap()};
      if (!o.settled) {
        row['status'] = state.local.name;
        if (feeFils != null && feeFils >= 0) row['fee_fils'] = feeFils;
        if (codFils != null && codFils >= 0) row['cod_fils'] = codFils;
      }
      if (row['status'] != o.status.name || o.ext?.state != state) row['updated_at'] = DateTime.now().toIso8601String();
      await txn.update('delivery_orders', row, where: 'id = ?', whereArgs: [o.id]);
      return DeliveryOrder.fromMap({...r.first, ...row});
    });
  }

  Future<void> setReturnStock(int orderId, ReturnStock v) async {
    final db = await _db();
    await db.update('delivery_orders', {'return_stock': v.name}, where: 'id = ?', whereArgs: [orderId]);
  }

  Future<List<DeliveryOrder>> orders({int? companyId, DeliveryStatus? status, bool unsettledOnly = false, int limit = 1000}) async {
    final db = await _db();
    final w = <String>[];
    final a = <Object?>[];
    if (companyId != null) {
      w.add('company_id = ?');
      a.add(companyId);
    }
    if (status != null) {
      w.add('status = ?');
      a.add(status.name);
    }
    if (unsettledOnly) w.add('settlement_id IS NULL');
    return (await db.query('delivery_orders',
            where: w.isEmpty ? null : w.join(' AND '), whereArgs: a, orderBy: 'created_at DESC, id DESC', limit: limit))
        .map(DeliveryOrder.fromMap)
        .toList();
  }

  Future<int> saveOrder(DeliveryOrder o) async {
    if (o.customerName.trim().isEmpty) throw ErpException('اكتب اسم الزبون');
    if (o.codFils < 0 || o.feeFils < 0) throw ErpException('المبالغ لا تكون سالبة');
    final db = await _db();
    if (o.id == null) return db.insert('delivery_orders', o.toMap());
    final cur = await db.query('delivery_orders', columns: ['settlement_id', 'status'], where: 'id = ?', whereArgs: [o.id]);
    if (cur.isEmpty) throw ErpException('الطلب غير موجود');
    if (cur.first['settlement_id'] != null) throw ErpException('طلب مُسوّى — لا يُعدَّل');
    // الحالة لا تتغير من نموذج التعديل (لها زرها وانتقالاتها) — والطلب يبقى غير مُسوّى لحظة الحفظ
    final n = await db.update('delivery_orders', {...o.toMap(), 'status': cur.first['status'], 'settlement_id': null},
        where: 'id = ? AND settlement_id IS NULL', whereArgs: [o.id]);
    if (n != 1) throw ErpException('سُوّي الطلب من مكان آخر — حدّث القائمة');
    return o.id!;
  }

  /// يغيّر الحالة إن كان الانتقال مسموحاً والطلب غير مُسوّى.
  Future<void> setStatus(DeliveryOrder o, DeliveryStatus to) async {
    if (o.settled) throw ErpException('طلب مُسوّى — لا تتغير حالته');
    if (!o.status.next.contains(to)) throw ErpException('لا ينتقل الطلب من «${o.status.label}» إلى «${to.label}»');
    final db = await _db();
    final n = await db.update(
      'delivery_orders',
      {'status': to.name, 'updated_at': DateTime.now().toIso8601String()},
      where: 'id = ? AND status = ? AND settlement_id IS NULL',
      whereArgs: [o.id, o.status.name],
    );
    if (n != 1) throw ErpException('تغيّر الطلب من مكان آخر — حدّث القائمة');
  }

  // ───────────── التسوية ─────────────

  /// يسوّي طلبات الشركة غير المُسوّاة (سُلّم/راجع) في معاملة واحدة، ويعيد رقم التسوية
  /// والأرقام المحسوبة من قاعدة البيانات لحظة التسوية (لا من الشاشة).
  /// [orderIds] لتسوية طلبات بعينها (فاتورة الوسيط)؛ null = كل ما ينتظر.
  Future<({int id, DeliveryBalance balance})> settle(int companyId, {String note = '', List<int>? orderIds}) async {
    if (orderIds != null && orderIds.isEmpty) throw ErpException('لا طلبات للتسوية');
    final db = await _db();
    return db.transaction((txn) async {
      final only = orderIds == null ? '' : ' AND id IN (${List.filled(orderIds.length, '?').join(',')})';
      final rows = await txn.query('delivery_orders',
          where: "company_id = ? AND settlement_id IS NULL AND status IN ('delivered', 'returned')$only",
          whereArgs: [companyId, ...?orderIds]);
      final b = DeliveryBalance.of(rows.map(DeliveryOrder.fromMap));
      if (b.orders.isEmpty) throw ErpException('لا طلبات مسلّمة أو راجعة تنتظر التسوية');
      if (orderIds != null && b.orders.length != orderIds.length) {
        throw ErpException('بعض طلبات الفاتورة غير مسلّمة أو مُسوّاة من قبل — حدّث من الوسيط ثم أعد المحاولة');
      }
      final now = DateTime.now().toIso8601String();
      final id = await txn.insert('delivery_settlements', {
        'company_id': companyId,
        'settled_at': now,
        'cod_fils': b.codFils,
        'fee_fils': b.feeFils,
        'expense_fils': b.expenseFils,
        'net_fils': b.netFils,
        'orders_count': b.orders.length,
        'note': note.trim(),
        'created_by': currentUserName(),
      });
      final ids = [for (final o in b.orders) o.id];
      final n = await txn.rawUpdate(
          'UPDATE delivery_orders SET settlement_id = ? WHERE settlement_id IS NULL AND id IN (${List.filled(ids.length, '?').join(',')})',
          [id, ...ids]);
      if (n != ids.length) throw ErpException('تغيّرت الطلبات أثناء التسوية — أعد المحاولة');
      for (final o in b.orders) {
        if (o.transferFils <= 0) continue;
        await txn.insert(
            'delivery_transfers',
            {
              'order_id': o.id,
              'settlement_id': id,
              'customer_id': o.ext!.customerId,
              'amount_fils': o.transferFils,
              'created_at': now,
            },
            conflictAlgorithm: ConflictAlgorithm.abort);
      }
      return (id: id, balance: b);
    });
  }

  /// تسويات الشركة التي لها أجور لم تُسجَّل بعد على حسابها (لا معاملة بمعرّفها المحجوز).
  Future<List<({int id, int feeFils, DateTime settledAt})>> unpostedFees(int companyId) async {
    final db = await _db();
    final rows = await db.rawQuery('''
      SELECT s.id, COALESCE(s.expense_fils, s.fee_fils) AS fee_fils, s.settled_at FROM delivery_settlements s
      WHERE s.company_id = ? AND COALESCE(s.expense_fils, s.fee_fils) <> 0
        AND (s.fee_tx_uuid IS NULL OR NOT EXISTS (
          SELECT 1 FROM transactions t WHERE t.transaction_uuid = s.fee_tx_uuid AND COALESCE(t.is_deleted, 0) = 0))
      ORDER BY s.id''', [companyId]);
    return [
      for (final r in rows)
        (
          id: (r['id'] as num).toInt(),
          feeFils: (r['fee_fils'] as num).toInt(),
          settledAt: DateTime.tryParse('${r['settled_at']}') ?? DateTime.now(),
        )
    ];
  }

  /// يحجز (أو يعيد) معرّف معاملة أجور التسوية — قبل تسجيلها.
  Future<String> feeTxUuid(int settlementId, String Function() fresh) =>
      _reserveUuid('delivery_settlements', 'id', settlementId, 'fee_tx_uuid', fresh);

  /// يحجز (أو يعيد) معرّف إحدى معاملتي نقل الدين: [leg] = 'out_uuid' (الزبون) أو 'in_uuid' (الشركة).
  Future<String> transferUuid(int orderId, String leg, String Function() fresh) {
    if (leg != 'out_uuid' && leg != 'in_uuid') throw ArgumentError.value(leg, 'leg');
    return _reserveUuid('delivery_transfers', 'order_id', orderId, leg, fresh);
  }

  /// المعرّف المحجوز إن وُجد؛ وإن كانت معاملته حُذفت يُحجز غيره (المحذوفة لا تُعاد بمعرّفها).
  Future<String> _reserveUuid(String table, String key, int id, String col, String Function() fresh) async {
    final db = await _db();
    return db.transaction((txn) async {
      final r = await txn.query(table, columns: [col], where: '$key = ?', whereArgs: [id]);
      if (r.isEmpty) throw ErpException('السجل غير موجود');
      final cur = r.first[col] as String?;
      if (cur != null && cur.isNotEmpty) {
        final del = await txn.query('transactions',
            columns: ['id'], where: 'transaction_uuid = ? AND COALESCE(is_deleted, 0) = 1', whereArgs: [cur], limit: 1);
        if (del.isEmpty) return cur;
      }
      final u = fresh();
      await txn.update(table, {col: u}, where: '$key = ?', whereArgs: [id]);
      return u;
    });
  }

  /// نقل ديون لم تكتمل معاملتاه (لم يُسجَّل أحد طرفيه أو حُذف) لطلبات الشركة.
  Future<List<({int orderId, int settlementId, int customerId, int amountFils, String invoiceNumber, DateTime at})>>
      pendingTransfers(int companyId) async {
    final db = await _db();
    const done = 'SELECT 1 FROM transactions t WHERE t.transaction_uuid = %s AND COALESCE(t.is_deleted, 0) = 0';
    final rows = await db.rawQuery('''
      SELECT x.order_id, x.settlement_id, x.customer_id, x.amount_fils, x.created_at, o.invoice_number
      FROM delivery_transfers x JOIN delivery_orders o ON o.id = x.order_id
      WHERE o.company_id = ? AND (
        x.out_uuid IS NULL OR x.in_uuid IS NULL
        OR NOT EXISTS (${done.replaceFirst('%s', 'x.out_uuid')})
        OR NOT EXISTS (${done.replaceFirst('%s', 'x.in_uuid')}))
      ORDER BY x.order_id''', [companyId]);
    return [
      for (final r in rows)
        (
          orderId: (r['order_id'] as num).toInt(),
          settlementId: (r['settlement_id'] as num).toInt(),
          customerId: (r['customer_id'] as num).toInt(),
          amountFils: (r['amount_fils'] as num).toInt(),
          invoiceNumber: '${r['invoice_number'] ?? ''}',
          at: DateTime.tryParse('${r['created_at']}') ?? DateTime.now(),
        )
    ];
  }

  Future<List<Map<String, Object?>>> settlements(int companyId) async {
    final db = await _db();
    return db.query('delivery_settlements', where: 'company_id = ?', whereArgs: [companyId], orderBy: 'id DESC', limit: 200);
  }
}
