// lib/services/avco_cost_adjust.dart
//
// 💰 تعديل متوسط كلفة المادة حين تخرج منها كمية بقيمة معروفة (لا بالمتوسط):
//   • إلغاء/تعديل فاتورة شراء مؤكدة: تخرج كمية الشراء بكلفة شرائها.
//   • مرتجع مشتريات: تعود البضاعة للمورد بسعر الإرجاع، والقيد يُنقص حساب المخزون
//     بسعر الإرجاع نفسه — فالمتوسط يُعاد حسابه بالقيمة نفسها حتى تبقى قيمة المخزون
//     (الرصيد × الكلفة) مساوية لحساب المخزون في الدفتر (كما في Odoo: المرتجع بسعر الشراء).
//   • إلغاء مرتجع المشتريات: تعود الكمية بالكلفة التي خرجت بها.
// للمتوسط المرجّح وFIFO فقط (FIFO يُحدَّث عند الشراء بالمعادلة نفسها). «آخر سعر شراء»
// و«اسألني» لا تُمسّ، ولا المادة المكلَّفة بالدولار (لها متوسطها الدولاري).

import 'dart:convert';

import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../accounting/ledger.dart' show roundMoney;
import '../erp/inventory/usd_cost_service.dart' show UsdCostService;
import 'cost_method_policy.dart';
import 'settings_manager.dart';

class AvcoCostAdjust {
  AvcoCostAdjust._();

  /// هل يُعدَّل متوسط هذه المادة؟ (طريقتها المتوسط أو FIFO وكلفتها بالدينار)
  static Future<bool> applies(DatabaseExecutor d, int productId) async {
    var global = CostMethodPolicy.last;
    try {
      global = (await SettingsManager.getAppSettings()).costingMethod;
    } catch (_) {}
    final m = await CostMethodPolicy.effective(d, productId, global);
    if (m != CostMethodPolicy.avco && m != CostMethodPolicy.fifo) return false;
    return (await UsdCostService.read(d, productId)).currency != 'USD';
  }

  /// الرصيد والكلفة الحاليان للمادة (null إن لم توجد).
  static Future<({double stock, double cost})?> current(DatabaseExecutor d, int productId) async {
    final r = await d.query('products',
        columns: ['stock_quantity', 'cost_price'], where: 'id = ?', whereArgs: [productId], limit: 1);
    if (r.isEmpty) return null;
    return (
      stock: (r.first['stock_quantity'] as num?)?.toDouble() ?? 0,
      cost: (r.first['cost_price'] as num?)?.toDouble() ?? 0,
    );
  }

  /// كلفة المادة = [next]: الوحدات الأكبر بالنسبة نفسها، وأرباح ما بيع سابقاً تُثبَّت أولاً.
  static Future<void> setCost(DatabaseExecutor d, int productId, double next) async {
    final r = await d.query('products',
        columns: ['cost_price', 'unit_costs', 'unit'], where: 'id = ?', whereArgs: [productId], limit: 1);
    if (r.isEmpty) return;
    final cost = (r.first['cost_price'] as num?)?.toDouble() ?? 0;
    if ((next - cost).abs() < 0.005) return;
    await UsdCostService.freezePastCosts(d, {productId});
    Map<String, dynamic> unitCosts = {};
    final raw = r.first['unit_costs'] as String?;
    if (raw != null && raw.isNotEmpty) {
      try {
        unitCosts = Map<String, dynamic>.from(json.decode(raw));
      } catch (_) {}
    }
    if (cost > 0 && unitCosts.isNotEmpty) {
      final ratio = next / cost;
      unitCosts = {
        for (final e in unitCosts.entries) e.key: e.value is num ? roundMoney((e.value as num).toDouble() * ratio) : e.value,
      };
    }
    final base = (r.first['unit'] as String?) ?? 'piece';
    unitCosts[base == 'piece' ? 'قطعة' : (base == 'meter' ? 'متر' : base)] = next;
    await d.update('products', {'cost_price': next, 'unit_costs': json.encode(unitCosts)},
        where: 'id = ?', whereArgs: [productId]);
  }

  /// تخرج [qty] بكلفة [unitCost] للوحدة (قبل إخراج الكمية من الرصيد). يعيد الكلفة الجديدة
  /// أو null إن لم تتغير (طريقة لا تُعدَّل، أو لا يبقى رصيد بعدها).
  static Future<double?> removeAt(DatabaseExecutor d, int productId, {required double qty, required double unitCost}) async {
    if (qty <= 0 || unitCost < 0 || !await applies(d, productId)) return null;
    final c = await current(d, productId);
    if (c == null) return null;
    final next = CostMethodPolicy.averageWithout(stock: c.stock, cost: c.cost, qty: qty, unitCost: unitCost);
    if (next == null) return null;
    await setCost(d, productId, next);
    return next;
  }

  /// تعود [qty] بكلفة [unitCost] للوحدة (قبل إضافة الكمية للرصيد).
  static Future<double?> addAt(DatabaseExecutor d, int productId, {required double qty, required double unitCost}) async {
    if (qty <= 0 || unitCost < 0 || !await applies(d, productId)) return null;
    final c = await current(d, productId);
    if (c == null) return null;
    final next = CostMethodPolicy.average(stock: c.stock, cost: c.cost, qty: qty, newCost: unitCost);
    if (!next.isFinite || next <= 0) return null;
    await setCost(d, productId, next);
    return next;
  }
}
