// test/sync_harness/marathon_ops.dart
//
// 🏃 أفعال «الماراثون» (marathon_test.dart) داخل عزلة الجهاز — كلها عبر كود التطبيق نفسه:
//   • قراءات مجمّعة للفحص (100 عميل، كل المواد) في رحلة واحدة بدل مئة.
//   • مطابقة المخزون (PostingEngine.previewInventoryAlignment / postInventoryAlignment).
//   • إعادة تقييم الدولار (FxRevaluationService.preview / post) مع فحص المجموع.
//   • نقطة حفظ (checkpoint): نسخة متسقة من القاعدة + الإعدادات، للاستئناف بعد انقطاع.
// كل فعل يعيد نتيجته أو {'ok': false, 'err': ...} ولا يرمي.

import 'package:alnaser/accounting/posting_engine.dart';
import 'package:alnaser/erp/accounting_plus/accounting_plus_service.dart';
import 'package:alnaser/services/database_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

double _d(Object? v) => (v as num?)?.toDouble() ?? 0.0;

Future<Object?> maraOp(String op, Map<String, Object?> a) async {
  try {
    return await _maraOp(op, a);
  } catch (e) {
    return {'ok': false, 'err': '$e'.split('\n').first};
  }
}

Future<Object?> _maraOp(String op, Map<String, Object?> a) async {
  final db = await DatabaseService().database;
  switch (op) {
    case 'tune':
      // ⚡ ذاكرة أكبر لـSQLite على اتصال البرنامج نفسه (للاختبار فقط): ذاكرة صفحات، وقراءة الملف
      // من الذاكرة مباشرة (mmap)، والجداول المؤقتة في الذاكرة. لا يغيّر أي نتيجة، يسرّع القراءة فقط.
      final cacheMb = (a['cacheMb'] as num?)?.toInt() ?? 0;
      final mmapMb = (a['mmapMb'] as num?)?.toInt() ?? 0;
      if (cacheMb > 0) await db.execute('PRAGMA cache_size = -${cacheMb * 1024}');
      if (mmapMb > 0) await db.rawQuery('PRAGMA mmap_size = ${mmapMb * 1024 * 1024}');
      await db.execute('PRAGMA temp_store = MEMORY');
      final c = await db.rawQuery('PRAGMA cache_size');
      final mm = await db.rawQuery('PRAGMA mmap_size');
      return {'ok': true, 'cache': c.first.values.first, 'mmap': mm.first.values.first};

    case 'custAll':
      // دين كل عميل المخزّن + مجموع معاملاته غير المحذوفة + اسمه، بمعرّف المزامنة
      final rows = await db.rawQuery('''
        SELECT c.sync_uuid AS u, c.name AS name, c.current_total_debt AS debt, COALESCE(c.is_deleted, 0) AS del,
               (SELECT COALESCE(SUM(t.amount_changed), 0) FROM transactions t
                WHERE t.customer_id = c.id AND COALESCE(t.is_deleted, 0) = 0) AS txsum
        FROM customers c''');
      return {
        for (final r in rows)
          '${r['u']}': {'name': r['name'], 'debt': _d(r['debt']), 'txsum': _d(r['txsum']), 'del': r['del']}
      };

    case 'stockAll':
      final rows = await db.query('products',
          columns: ['id', 'stock_quantity'], where: 'COALESCE(is_deleted, 0) = 0');
      return {for (final r in rows) '${r['id']}': _d(r['stock_quantity'])};

    case 'counts':
      Future<int> n(String sql) async {
        try {
          return ((await db.rawQuery(sql)).first['n'] as num).toInt();
        } catch (_) {
          return -1;
        }
      }
      return {
        'invoices': await n('SELECT COUNT(*) AS n FROM invoices'),
        'snapshots': await n('SELECT COUNT(*) AS n FROM invoice_snapshots'),
        'transactions': await n('SELECT COUNT(*) AS n FROM transactions'),
        'liveTransactions': await n('SELECT COUNT(*) AS n FROM transactions WHERE COALESCE(is_deleted, 0) = 0'),
        'vouchers': await n('SELECT COUNT(*) AS n FROM vouchers'),
        'entries': await n('SELECT COUNT(*) AS n FROM journal_entries'),
        'lines': await n('SELECT COUNT(*) AS n FROM journal_lines'),
        'movements': await n('SELECT COUNT(*) AS n FROM stock_movements'),
        'purchases': await n('SELECT COUNT(*) AS n FROM purchase_invoices'),
      };

    case 'alignPreview':
      return {'ok': true, ..._pv(await PostingEngine().previewInventoryAlignment())};

    case 'alignPost':
      // كما في الشاشة: معاينة ← تأكيد بالفرق المعروض ← ترحيل ← معاينة ثانية (الفرق يجب أن يصير صفراً)
      final pe = PostingEngine();
      await pe.syncAll();
      final before = await pe.previewInventoryAlignment();
      if (before.diff.abs() < 1) return {'ok': true, 'skipped': true, 'before': _pv(before)};
      final posted = await pe.postInventoryAlignment(expectedDiff: before.diff);
      final after = await pe.previewInventoryAlignment();
      // الرفض الصحيح: فرق معروض قديم (تغيّر المخزون بعد المعاينة) ⇒ يجب أن يُرفض
      String? staleErr;
      var staleAccepted = false;
      try {
        await pe.postInventoryAlignment(expectedDiff: after.diff + 1000);
        staleAccepted = true;
      } catch (e) {
        staleErr = '$e'.split('\n').first;
      }
      return {
        'ok': true,
        'before': _pv(before),
        'posted': posted,
        'after': _pv(after),
        'staleAccepted': staleAccepted,
        'staleErr': staleErr,
      };

    case 'fxCycle':
      // إعادة تقييم الدولار: المجموع المرحّل = مجموع خسائر المعاينة، وإعادة التشغيل في اليوم
      // نفسه تستبدل قيد اليوم (قيد واحد، والمجموع نفسه) ولا تضاعفه.
      final fx = FxRevaluationService();
      final rate = _d(a['rate']);
      final when = DateTime.now();
      final rows = await fx.preview(when, rate: rate);
      final want = rows.fold<double>(0, (s, r) => s + r.loss);
      final total = await fx.post(when, rate: rate);
      final total2 = await fx.post(when, rate: rate);
      final today = await db.rawQuery(
          'SELECT COUNT(*) AS n FROM journal_entries WHERE source_type = ? AND source_id = ?',
          [FxRevaluationService.source, FxRevaluationService.dayKey(when)]);
      return {
        'ok': true,
        'rows': rows.length,
        'suppliers': rows.where((r) => r.supplierId != null).length,
        'accounts': rows.where((r) => r.accountId != null).length,
        'want': want,
        'total': total,
        'total2': total2,
        'todayEntries': (today.first['n'] as num).toInt(),
      };

    case 'accounts':
      // حسابات فرعية فعّالة غير نقدية وغير رقابية، بنوعها ومفتاحها (لاختيار الطرف المقابل للسندات)
      final rows = await db.rawQuery('''
        SELECT id, type, COALESCE(system_key, '') AS k, name FROM accounts
        WHERE is_group = 0 AND is_control = 0 AND is_active = 1
          AND id NOT IN (SELECT account_id FROM cash_boxes WHERE account_id IS NOT NULL)
        ORDER BY id''');
      return [for (final r in rows) {'id': r['id'], 'type': r['type'], 'key': r['k'], 'name': r['name']}];

    case 'checkpoint':
      // نسخة متسقة من القاعدة (VACUUM INTO) + الإعدادات كما هي الآن — دون إيقاف الجهاز
      final target = (a['path'] as String).replaceAll("'", "''");
      await db.execute("VACUUM INTO '$target'");
      final prefs = await SharedPreferences.getInstance();
      final prefMap = <String, Object>{};
      for (final k in prefs.getKeys()) {
        final v = prefs.get(k);
        if (v != null) prefMap[k] = v is List ? List<String>.from(v) : v;
      }
      final secure = await const FlutterSecureStorage().readAll();
      return {'ok': true, 'prefs': prefMap, 'secure': secure};
  }
  throw StateError('unknown mara op $op');
}

Map<String, Object?> _pv(InventoryAlignPreview p) => {
      'stock': p.stockValue,
      'ledger': p.ledgerBalance,
      'diff': p.diff,
      'negative': p.negativeValue,
      'items': p.itemsWithStock,
      'first': p.firstTime,
    };
