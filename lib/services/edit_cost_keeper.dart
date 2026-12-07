// lib/services/edit_cost_keeper.dart
//
// ✏️ القلم = «مرتجع من هذه الفاتورة» في الكلفة (قرار المالك 2026-12-07).
//
// كان حفظ التعديل بالقلم يعيد حساب كلفة كل سطر بكلفة المادة اليوم، حتى السطر الذي لم
// يُلمس، ولا يعدّل المتوسط للكمية الراجعة. اختبار edit_vs_return_test أثبت الفرق: إرجاع
// قطعتين بيعتا بكلفة 1000 والمتوسط اليوم 1625 ⇒ كلفة المبيعات 3250 بدل 2000، والمتوسط
// 1625 بدل 1555.56، وحساب المخزون أقل من قيمة المخزون بـ2500.
//
// القاعدة الآن (كما في المرتجع وكما في أنظمة ERP):
//   • الكمية الباقية من البيع الأصلي تبقى بكلفة يوم البيع.
//   • الكمية المُرجعة تعود بكلفة يوم البيع، ويُعدَّل بها المتوسط قبل أن تعود للرصيد
//     (AvcoCostAdjust.addAt — الدالة نفسها التي يستعملها مرتجع المبيعات).
//   • الكمية الزائدة فقط تُكلَّف كبيع جديد (المتوسط اليوم، أو FIFO للشريحة الزائدة وحدها).
//
// لا يمسّ: الفاتورة الجديدة، الفاتورة المعلّقة حين تُحفظ، والمادة التي كانت كلفتها في
// الفاتورة غير معروفة (صفر) — هذه تبقى كما كانت (كلفة اليوم).

import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import 'avco_cost_adjust.dart';
import 'fifo_cost.dart';
import 'settings_manager.dart';

class EditCostKeeper {
  EditCostKeeper._();

  static double _d(Object? v) => (v as num?)?.toDouble() ?? double.tryParse('${v ?? ''}') ?? 0;

  /// الكمية بالوحدة الأساسية، وعدد الوحدات الأساسية في وحدة السطر.
  static ({double base, double perUnit, double count}) _qty(Map<String, Object?> m) {
    final ql = _d(m['quantity_large_unit']);
    if (ql > 0) {
      final u = _d(m['units_in_large_unit']) > 0 ? _d(m['units_in_large_unit']) : 1.0;
      return (base: ql * u, perUnit: u, count: ql);
    }
    final qi = _d(m['quantity_individual']);
    return (base: qi, perUnit: 1.0, count: qi);
  }

  /// قبل حذف البنود القديمة: لكل مادة (product_sync_uuid) كميتها الأساسية وقيمة كلفتها كما
  /// بيعت. المادة التي في أحد أسطرها كلفة غير معروفة (≤ 0) لا تُحفظ كلفتها (تبقى كاليوم).
  static Future<Map<String, ({double base, double value})>> oldCosts(DatabaseExecutor txn, int invoiceId) async {
    final rows = await txn.query('invoice_items',
        columns: ['product_sync_uuid', 'quantity_large_unit', 'units_in_large_unit', 'quantity_individual', 'actual_cost_price'],
        where: 'invoice_id = ?',
        whereArgs: [invoiceId]);
    final base = <String, double>{}, value = <String, double>{};
    final unknown = <String>{};
    for (final r in rows) {
      final uuid = '${r['product_sync_uuid'] ?? ''}'.trim();
      if (uuid.isEmpty) continue;
      final q = _qty(r);
      if (q.base <= 0) continue;
      final c = _d(r['actual_cost_price']);
      if (c <= 0) unknown.add(uuid);
      base[uuid] = (base[uuid] ?? 0) + q.base;
      value[uuid] = (value[uuid] ?? 0) + c * q.count;
    }
    return {
      for (final e in base.entries)
        if (!unknown.contains(e.key) && e.value > 0) e.key: (base: e.value, value: value[e.key] ?? 0),
    };
  }

  /// الكمية الأساسية لكل مادة في الأسطر الجديدة.
  static Map<String, double> _newBase(List<Map<String, dynamic>> items) {
    final out = <String, double>{};
    for (final m in items) {
      final uuid = '${m['product_sync_uuid'] ?? ''}'.trim();
      if (uuid.isEmpty) continue;
      out[uuid] = (out[uuid] ?? 0) + _qty(m).base;
    }
    return out;
  }

  static Future<int?> _productId(DatabaseExecutor d, String uuid) async {
    final r = await d.query('products', columns: ['id'], where: 'sync_uuid = ?', whereArgs: [uuid], limit: 1);
    return r.isEmpty ? null : r.first['id'] as int;
  }

  /// قبل حذف البنود القديمة (الرصيد لم يعد بعد): الكمية المُرجعة من كل مادة تعيد حساب
  /// المتوسط بكلفة يوم بيعها — كمرتجع المبيعات. يعيد معرّفات المواد التي عدّل متوسطها.
  static Future<Set<int>> returnToAverage(
    DatabaseExecutor txn, {
    required Map<String, ({double base, double value})> old,
    required List<Map<String, dynamic>> newItems,
  }) async {
    final now = _newBase(newItems);
    final adjusted = <int>{};
    for (final e in old.entries) {
      final returned = e.value.base - (now[e.key] ?? 0);
      if (returned <= 1e-9) continue;
      final pid = await _productId(txn, e.key);
      if (pid == null) continue;
      final unitCost = e.value.value / e.value.base;
      if (await AvcoCostAdjust.addAt(txn, pid, qty: returned, unitCost: unitCost) != null) adjusted.add(pid);
    }
    return adjusted;
  }

  /// بعد حساب كلفة اليوم للأسطر الجديدة (والـFIFO) وقبل إدراجها: الكمية الباقية من البيع
  /// الأصلي تأخذ كلفة يوم البيع، والزائدة وحدها كلفة اليوم (FIFO: الشريحة الزائدة بعد
  /// تخطّي الباقية). الرصيد هنا بعد إرجاع البنود القديمة.
  static Future<void> keepSoldCost(
    DatabaseExecutor txn, {
    required Map<String, ({double base, double value})> old,
    required List<Map<String, dynamic>> newItems,
  }) async {
    if (old.isEmpty) return;
    final now = _newBase(newItems);
    String? global;
    try {
      global = (await SettingsManager.getAppSettings()).costingMethod;
    } catch (_) {}
    for (final e in old.entries) {
      final newBase = now[e.key] ?? 0;
      if (newBase <= 0) continue;
      final oldBaseCost = e.value.value / e.value.base;
      final retained = newBase < e.value.base ? newBase : e.value.base;
      final extra = newBase - retained;
      final r = retained / newBase;

      // FIFO: كلفة الشريحة الزائدة وحدها (بعد الكمية الباقية من البيع الأصلي)
      double? extraBaseCost;
      if (extra > 1e-9) {
        final pid = await _productId(txn, e.key);
        if (pid != null && await FifoCost.isFifo(txn, pid, global)) {
          final p = await txn.query('products', columns: ['stock_quantity', 'cost_price'], where: 'id = ?', whereArgs: [pid], limit: 1);
          if (p.isNotEmpty) {
            final layers = await FifoCost.remaining(txn, pid, _d(p.first['stock_quantity']), fallbackCost: _d(p.first['cost_price']));
            if (layers != null) extraBaseCost = FifoCost.takeCost(layers, extra, skip: retained);
          }
        }
      }

      for (final m in newItems) {
        if ('${m['product_sync_uuid'] ?? ''}'.trim() != e.key) continue;
        final q = _qty(m);
        if (q.base <= 0) continue;
        final today = extraBaseCost != null ? extraBaseCost * q.perUnit : _d(m['actual_cost_price']);
        m['actual_cost_price'] = r * oldBaseCost * q.perUnit + (1 - r) * today;
      }
    }
  }
}
