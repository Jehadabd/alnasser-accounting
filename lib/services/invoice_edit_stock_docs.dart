// lib/services/invoice_edit_stock_docs.dart
//
// 📄 مستندات البضاعة لتعديل الفاتورة بالقلم (طلب المالك 2026-12-07):
//   • «مرتجع مبيعات (تعديل) رقم N»: ما نقص من مواد الفاتورة — الكمية بالوحدة الأساسية،
//     كلفتها يوم البيع، وقيمتها بسعر البيع الأصلي.
//   • «إضافة على فاتورة رقم N»: ما زاد — كلفته اليوم (الشريحة الزائدة وحدها) وقيمته بالسعر الجديد.
//
// مستندات وصفية فقط: المخزون يتبع أسطر الفاتورة (مشغّلات دفتر المخزون)، والدين يحسبه
// InvoiceDebtReconciler، والكلفة EditCostKeeper، والقيد PostingEngine من حدث التعديل.
// لا شيء هنا يحرّك مخزوناً أو ديناً أو قيداً. فشل تسجيلها لا يُفشل الحفظ (كسجل التعديل).
//
// محلية على هذا الجهاز مثل أحداث التعديل (invoice_edit_events): التعديل الآتي بالمزامنة من
// جهاز آخر لا يُنشئ مستنداً هنا.

import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

class InvoiceEditStockDocs {
  InvoiceEditStockDocs._();

  static const kindReturn = 'return';
  static const kindAddition = 'addition';

  static String title(String kind) => kind == kindReturn ? 'مرتجع مبيعات (تعديل)' : 'إضافة على فاتورة';

  static Future<void> ensure(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS invoice_edit_stock_docs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoice_id INTEGER NOT NULL,
        kind TEXT NOT NULL,
        doc_no INTEGER NOT NULL,
        edited_at TEXT NOT NULL,
        edited_by TEXT,
        qty_total REAL NOT NULL DEFAULT 0,
        cost_value REAL NOT NULL DEFAULT 0,
        sale_value REAL NOT NULL DEFAULT 0
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS invoice_edit_stock_doc_lines (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        doc_id INTEGER NOT NULL,
        product_sync_uuid TEXT,
        product_name TEXT NOT NULL,
        unit TEXT,
        qty REAL NOT NULL,
        unit_cost REAL NOT NULL DEFAULT 0,
        cost REAL NOT NULL DEFAULT 0,
        sale_amount REAL NOT NULL DEFAULT 0
      )''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_iesd_inv ON invoice_edit_stock_docs(invoice_id)');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_iesdl_doc ON invoice_edit_stock_doc_lines(doc_id)');
  }

  static double _d(Object? v) => (v as num?)?.toDouble() ?? double.tryParse('${v ?? ''}') ?? 0;

  static ({double base, double count}) _qty(Map<String, Object?> m) {
    final ql = _d(m['quantity_large_unit']);
    if (ql > 0) {
      final u = _d(m['units_in_large_unit']) > 0 ? _d(m['units_in_large_unit']) : 1.0;
      return (base: ql * u, count: ql);
    }
    final qi = _d(m['quantity_individual']);
    return (base: qi, count: qi);
  }

  static String _key(Map<String, Object?> m) {
    final u = '${m['product_sync_uuid'] ?? ''}'.trim();
    return u.isNotEmpty ? u : 'name:${'${m['product_name'] ?? ''}'.trim()}';
  }

  static Map<String, ({double base, double cost, double sale, String name, String? uuid})> _group(
      Iterable<Map<String, Object?>> rows) {
    final out = <String, ({double base, double cost, double sale, String name, String? uuid})>{};
    for (final m in rows) {
      final name = '${m['product_name'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      final q = _qty(m);
      if (q.base <= 0) continue;
      final k = _key(m);
      final p = out[k];
      final uuid = '${m['product_sync_uuid'] ?? ''}'.trim();
      out[k] = (
        base: (p?.base ?? 0) + q.base,
        cost: (p?.cost ?? 0) + _d(m['actual_cost_price']) * q.count,
        sale: (p?.sale ?? 0) + _d(m['item_total']),
        name: p?.name ?? name,
        uuid: uuid.isEmpty ? null : uuid,
      );
    }
    return out;
  }

  /// أسطر الفاتورة قبل التعديل (تُقرأ قبل حذفها).
  static Future<List<Map<String, Object?>>> readOld(DatabaseExecutor txn, int invoiceId) => txn.query('invoice_items',
      columns: [
        'product_sync_uuid',
        'product_name',
        'quantity_individual',
        'quantity_large_unit',
        'units_in_large_unit',
        'actual_cost_price',
        'item_total'
      ],
      where: 'invoice_id = ?',
      whereArgs: [invoiceId]);

  static Future<String> _unitOf(DatabaseExecutor d, String? uuid) async {
    if (uuid == null) return '';
    final r = await d.query('products', columns: ['unit'], where: 'sync_uuid = ?', whereArgs: [uuid], limit: 1);
    final u = r.isEmpty ? '' : '${r.first['unit'] ?? ''}';
    return switch (u) { 'piece' || '' => 'قطعة', 'meter' => 'متر', _ => u };
  }

  /// يُنشئ مستند المرتجع و/أو الإضافة لهذا الحفظ. [newItems] الأسطر النهائية (بعد الكلفة).
  /// [keptValue]: قيمة الكلفة الأصلية لكل مادة حُفظت كلفتها (EditCostKeeper) — لحساب كلفة
  /// الشريحة الزائدة وحدها. يعيد معرّفات المستندات المنشأة.
  static Future<List<int>> record(
    DatabaseExecutor txn, {
    required int invoiceId,
    required List<Map<String, Object?>> oldItems,
    required List<Map<String, Object?>> newItems,
    Map<String, double> keptValue = const {},
    String? editedBy,
  }) async {
    final before = _group(oldItems);
    final after = _group(newItems);
    final ret = <Map<String, Object?>>[], add = <Map<String, Object?>>[];
    for (final k in {...before.keys, ...after.keys}) {
      final b = before[k], a = after[k];
      final ob = b?.base ?? 0, nb = a?.base ?? 0;
      final name = a?.name ?? b!.name;
      final uuid = a?.uuid ?? b?.uuid;
      if (nb < ob - 1e-9) {
        final q = ob - nb;
        final unitCost = (b!.cost > 0) ? b.cost / ob : 0.0;
        ret.add({
          'product_sync_uuid': uuid,
          'product_name': name,
          'qty': q,
          'unit_cost': unitCost,
          'cost': unitCost * q,
          'sale_amount': b.sale / ob * q,
        });
      } else if (nb > ob + 1e-9) {
        final q = nb - ob;
        final kept = keptValue[k];
        final cost = (kept != null && ob > 0) ? a!.cost - kept : a!.cost * q / nb;
        add.add({
          'product_sync_uuid': uuid,
          'product_name': name,
          'qty': q,
          'unit_cost': q > 0 ? cost / q : 0.0,
          'cost': cost,
          'sale_amount': a.sale / nb * q,
        });
      }
    }
    if (ret.isEmpty && add.isEmpty) return const [];
    await ensure(txn);
    final now = DateTime.now().toIso8601String();
    final ids = <int>[];
    for (final (kind, lines) in [(kindReturn, ret), (kindAddition, add)]) {
      if (lines.isEmpty) continue;
      final n = await txn.rawQuery(
          'SELECT COALESCE(MAX(doc_no), 0) + 1 AS n FROM invoice_edit_stock_docs WHERE kind = ?', [kind]);
      double qty = 0, cost = 0, sale = 0;
      for (final l in lines) {
        qty += _d(l['qty']);
        cost += _d(l['cost']);
        sale += _d(l['sale_amount']);
      }
      final id = await txn.insert('invoice_edit_stock_docs', {
        'invoice_id': invoiceId,
        'kind': kind,
        'doc_no': (n.first['n'] as num).toInt(),
        'edited_at': now,
        'edited_by': editedBy,
        'qty_total': qty,
        'cost_value': cost,
        'sale_value': sale,
      });
      for (final l in lines) {
        await txn.insert('invoice_edit_stock_doc_lines', {
          ...l,
          'doc_id': id,
          'unit': await _unitOf(txn, l['product_sync_uuid'] as String?),
        });
      }
      ids.add(id);
    }
    return ids;
  }

  /// مستندات فاتورة (الأحدث أولاً) مع أسطرها.
  static Future<List<Map<String, Object?>>> forInvoice(DatabaseExecutor db, int invoiceId) async {
    try {
      await ensure(db);
      final docs = await db.query('invoice_edit_stock_docs',
          where: 'invoice_id = ?', whereArgs: [invoiceId], orderBy: 'edited_at DESC, id DESC');
      final out = <Map<String, Object?>>[];
      for (final d in docs) {
        final lines =
            await db.query('invoice_edit_stock_doc_lines', where: 'doc_id = ?', whereArgs: [d['id']], orderBy: 'id');
        out.add({...d, 'lines': lines});
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static Future<Map<String, Object?>?> byId(DatabaseExecutor db, int id) async {
    await ensure(db);
    final r = await db.query('invoice_edit_stock_docs', where: 'id = ?', whereArgs: [id], limit: 1);
    if (r.isEmpty) return null;
    final lines = await db.query('invoice_edit_stock_doc_lines', where: 'doc_id = ?', whereArgs: [id], orderBy: 'id');
    return {...r.first, 'lines': lines};
  }
}
