// lib/services/database/business/deep_check_watermark.dart
//
// 🔖 علامة «آخر فحص» للفحص العميق — كي لا يعيد فحص 100,000 فاتورة كل مرة.
//
// التاريخ وحده لا يكفي: تعديل فاتورة عمرها سنة، أو تغيير مبلغ معاملة قديمة، أو
// حزمة مزامنة لفاتورة قديمة — كلها تحدث «بعد آخر فحص» على سجل «قبله». لذلك
// العلامة هنا ليست تاريخاً بل «سجل ما تغيّر»: مشغّلات (TRIGGER) في القاعدة تكتب
// معرّف كل فاتورة/عميل/مورد/مادة/قيد يتغيّر، من أي مسار (الشاشات، المزامنة،
// الاستعادة، أدوات الإصلاح) — مثل الصندوق الأسود تماماً.
//
//   • الفحص السريع = ما في هذا السجل فقط + ما كان فيه ملاحظة في الفحص السابق
//     (الملاحظة المفتوحة تبقى تُفحص حتى تُحلّ، فلا «تختفي» بلا سبب).
//   • الفحص الكامل = كل شيء كما كان. أول فحص بعد التحديث كامل دائماً، وأي شك
//     (مشغّل ناقص، استعادة قاعدة بلا السجل) يجعله كاملاً.
//
// المشغّلات تسجّل فقط — لا تمنع ولا تغيّر أي رقم. سطر واحد لكل عنصر متغيّر
// (لا يتكرر)، فحجم السجل = عدد ما تغيّر منذ آخر فحص، لا عدد العمليات.
// أثناء الفحص: «الحدّ» = آخر سطر قُرئ؛ ما يتغيّر أثناء الفحص يُكتب سطراً جديداً
// فوق الحدّ ويبقى للفحص التالي.

import 'package:sqflite/sqflite.dart';

class DeepCheckWatermark {
  DeepCheckWatermark._();

  static const dirty = 'deep_check_dirty';
  static const mark = 'deep_check_mark';

  /// المشغّلات المتوقعة — نقص أيٍّ منها يعني أن السجل قد يكون فاته شيء ⇒ فحص كامل.
  static const _version = 'v1';

  static Future<bool> _hasTable(DatabaseExecutor db, String t) async =>
      (await db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [t])).isNotEmpty;

  static Future<Set<String>> _cols(DatabaseExecutor db, String t) async =>
      {for (final c in await db.rawQuery('PRAGMA table_info($t)')) '${c['name']}'};

  /// يكتب سطراً لـ[kind]/[ref] ما لم يكن له سطر أحدث من «الحدّ» (بلا تكرار).
  static String _log(String kind, String ref) => '''
        INSERT INTO $dirty (kind, ref)
        SELECT '$kind', $ref
        WHERE $ref IS NOT NULL AND NOT EXISTS (
          SELECT 1 FROM $dirty d WHERE d.kind = '$kind' AND d.ref = $ref
            AND d.id > COALESCE((SELECT v FROM $mark WHERE k = 'floor'), 0));''';

  /// (اسم المشغّل، الجدول، الحدث، الأعمدة المطلوبة، الجسم)
  static List<(String, String, String, Set<String>, String)> _triggers() => [
        ('inv_ins', 'invoices', 'AFTER INSERT', {'id'}, _log('inv', 'NEW.id')),
        ('inv_upd', 'invoices', 'AFTER UPDATE', {'id'}, _log('inv', 'NEW.id')),
        ('inv_del', 'invoices', 'AFTER DELETE', {'id'}, _log('inv', 'OLD.id')),
        ('adj_ins', 'invoice_adjustments', 'AFTER INSERT', {'invoice_id'}, _log('inv', 'NEW.invoice_id')),
        ('adj_upd', 'invoice_adjustments', 'AFTER UPDATE', {'invoice_id'},
            _log('inv', 'NEW.invoice_id') + _log('inv', 'OLD.invoice_id')),
        ('adj_del', 'invoice_adjustments', 'AFTER DELETE', {'invoice_id'}, _log('inv', 'OLD.invoice_id')),
        ('tx_ins', 'transactions', 'AFTER INSERT', {'invoice_id', 'customer_id'},
            _log('inv', 'NEW.invoice_id') + _log('cust', 'NEW.customer_id')),
        ('tx_upd', 'transactions', 'AFTER UPDATE', {'invoice_id', 'customer_id'},
            _log('inv', 'NEW.invoice_id') +
                _log('inv', 'OLD.invoice_id') +
                _log('cust', 'NEW.customer_id') +
                _log('cust', 'OLD.customer_id')),
        ('tx_del', 'transactions', 'AFTER DELETE', {'invoice_id', 'customer_id'},
            _log('inv', 'OLD.invoice_id') + _log('cust', 'OLD.customer_id')),
        ('cu_ins', 'customers', 'AFTER INSERT', {'id'}, _log('cust', 'NEW.id')),
        ('cu_upd', 'customers', 'AFTER UPDATE', {'id'}, _log('cust', 'NEW.id')),
        ('sup_upd', 'suppliers', 'AFTER UPDATE', {'id'}, _log('sup', 'NEW.id')),
        ('stx_ins', 'supplier_transactions', 'AFTER INSERT', {'supplier_id'}, _log('sup', 'NEW.supplier_id')),
        ('stx_upd', 'supplier_transactions', 'AFTER UPDATE', {'supplier_id'},
            _log('sup', 'NEW.supplier_id') + _log('sup', 'OLD.supplier_id')),
        ('stx_del', 'supplier_transactions', 'AFTER DELETE', {'supplier_id'}, _log('sup', 'OLD.supplier_id')),
        ('mv_ins', 'stock_movements', 'AFTER INSERT', {'product_sync_uuid'}, _log('prod', 'NEW.product_sync_uuid')),
        ('mv_upd', 'stock_movements', 'AFTER UPDATE', {'product_sync_uuid'},
            _log('prod', 'NEW.product_sync_uuid') + _log('prod', 'OLD.product_sync_uuid')),
        ('mv_del', 'stock_movements', 'AFTER DELETE', {'product_sync_uuid'}, _log('prod', 'OLD.product_sync_uuid')),
        ('it_ins', 'invoice_items', 'AFTER INSERT', {'product_sync_uuid'}, _log('prod', 'NEW.product_sync_uuid')),
        ('it_upd', 'invoice_items', 'AFTER UPDATE', {'product_sync_uuid'},
            _log('prod', 'NEW.product_sync_uuid') + _log('prod', 'OLD.product_sync_uuid')),
        ('it_del', 'invoice_items', 'AFTER DELETE', {'product_sync_uuid'}, _log('prod', 'OLD.product_sync_uuid')),
        ('pr_upd', 'products', 'AFTER UPDATE OF stock_quantity', {'sync_uuid', 'stock_quantity'},
            _log('prod', 'NEW.sync_uuid')),
        ('jl_ins', 'journal_lines', 'AFTER INSERT', {'entry_id'}, _log('je', 'NEW.entry_id')),
        ('jl_upd', 'journal_lines', 'AFTER UPDATE', {'entry_id'},
            _log('je', 'NEW.entry_id') + _log('je', 'OLD.entry_id')),
        ('jl_del', 'journal_lines', 'AFTER DELETE', {'entry_id'}, _log('je', 'OLD.entry_id')),
      ];

  static String _name(String id) => 'trg_dcw_${id}_$_version';

  /// ينشئ السجل ومشغّلاته (مرة واحدة؛ ما بعدها لا يفعل شيئاً). جدول غير موجود بعد يُتخطّى
  /// (لا شيء فيه ليُتابَع، ومشغّله يُنشأ حين يظهر). يعيد عدد المشغّلات التي أُنشئت الآن:
  /// أي مشغّل جديد يعني أن ما تغيّر قبله لم يُسجَّل ⇒ يُلغى «السجل موثوق» حتى فحص كامل.
  static Future<int> ensure(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $dirty (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL,
        ref TEXT NOT NULL
      )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_dcw_kind_ref ON $dirty(kind, ref, id)');
    await db.execute('CREATE TABLE IF NOT EXISTS $mark (k TEXT PRIMARY KEY, v INTEGER)');
    var created = 0;
    for (final (id, table, event, need, body) in _triggers()) {
      final name = _name(id);
      final exists =
          (await db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'trigger' AND name = ?", [name])).isNotEmpty;
      if (exists) continue;
      if (!await _hasTable(db, table) || !(await _cols(db, table)).containsAll(need)) continue;
      try {
        await db.execute('CREATE TRIGGER IF NOT EXISTS $name $event ON $table BEGIN $body END');
        created++;
      } catch (_) {
        created++; // لم يُنشأ ⇒ السجل غير موثوق كذلك
      }
    }
    if (created > 0) await _set(db, 'complete_since', null);
    return created;
  }

  static Future<int?> _get(DatabaseExecutor db, String k) async {
    final r = await db.query(mark, columns: ['v'], where: 'k = ?', whereArgs: [k], limit: 1);
    return r.isEmpty ? null : (r.first['v'] as num?)?.toInt();
  }

  static Future<void> _set(DatabaseExecutor db, String k, int? v) =>
      db.insert(mark, {'k': k, 'v': v}, conflictAlgorithm: ConflictAlgorithm.replace);

  static DateTime? _at(int? ms) => ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);

  /// حالة السجل لعرضها قبل الفحص.
  static Future<DeepCheckMarkInfo> info(DatabaseExecutor db) async {
    await ensure(db);
    final lastRun = await _get(db, 'last_run_at');
    final lastFull = await _get(db, 'last_full_at');
    final n = await db.rawQuery('SELECT kind, COUNT(DISTINCT ref) AS n FROM $dirty GROUP BY kind');
    return DeepCheckMarkInfo(
      lastRun: _at(lastRun),
      lastFull: _at(lastFull),
      complete: lastRun != null && (await _get(db, 'complete_since')) != null,
      pending: {for (final r in n) '${r['kind']}': (r['n'] as num).toInt()},
    );
  }

  /// بداية فحص: يثبّت «الحدّ» ويعيده. ما يتغيّر بعده يُسجَّل فوقه.
  static Future<int> begin(DatabaseExecutor db) async {
    await ensure(db);
    final r = await db.rawQuery('SELECT COALESCE(MAX(id), 0) AS m FROM $dirty');
    final snap = (r.first['m'] as num).toInt();
    await _set(db, 'floor', snap);
    return snap;
  }

  /// نهاية فحص ناجح: يمسح ما فُحص (حتى الحدّ)، ويعيد تسجيل ما فيه ملاحظة كي يُفحص
  /// مرة أخرى في الفحص التالي حتى تُحل.
  static Future<void> finish(Database db,
      {required int snap, required bool full, required Set<(String, String)> open}) async {
    final createdNow = await ensure(db);
    await db.transaction((txn) async {
      await txn.delete(dirty, where: 'id <= ?', whereArgs: [snap]);
      await _set(txn, 'floor', 0);
      for (final (kind, ref) in open) {
        await txn.rawInsert(
            'INSERT INTO $dirty (kind, ref) SELECT ?, ? WHERE NOT EXISTS '
            '(SELECT 1 FROM $dirty WHERE kind = ? AND ref = ?)',
            [kind, ref, kind, ref]);
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      await _set(txn, 'last_run_at', now);
      if (full) await _set(txn, 'last_full_at', now);
      // السجل «موثوق» بعد فحص كامل بدأ والمشغّلات كلها موجودة (begin أنشأها قبل القراءة)
      if (full && createdNow == 0) await _set(txn, 'complete_since', now);
    });
  }

  /// فشل الفحص: الحدّ يعود صفراً، ولا يُمسح شيء.
  static Future<void> abort(DatabaseExecutor db) async {
    try {
      await _set(db, 'floor', 0);
    } catch (_) {}
  }
}

class DeepCheckMarkInfo {
  DeepCheckMarkInfo({required this.lastRun, required this.lastFull, required this.complete, required this.pending});
  final DateTime? lastRun;
  final DateTime? lastFull;

  /// السجل موثوق (فحص كامل سابق والمشغّلات كلها موجودة منذه) ⇒ الفحص السريع متاح.
  final bool complete;

  /// عدد ما تغيّر منذ آخر فحص لكل نوع: inv/cust/sup/prod/je
  final Map<String, int> pending;

  int get pendingInvoices => pending['inv'] ?? 0;
  int get pendingTotal => pending.values.fold(0, (a, b) => a + b);

  /// فحص كامل دوري: أكثر من 30 يوماً بلا فحص كامل.
  bool get fullDue => lastFull == null || DateTime.now().difference(lastFull!).inDays >= 30;
}
