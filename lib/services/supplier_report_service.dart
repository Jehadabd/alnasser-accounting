// lib/services/supplier_report_service.dart
//
// 📊 تقرير المورد — قراءة فقط، لا يغيّر أي رقم.
//
//   • المشتريات في الفترة: فواتير الشراء المؤكدة (بتاريخ الفاتورة) لكل عملة:
//     الإجمالي، ما دُفع عند الشراء (نقد)، والباقي ديناً عليه — بالصيغة نفسها التي
//     يحفظ بها البرنامج دين المورد (الإجمالي − المدفوع، SupplierDebtReconciler).
//     ومرتجعات المشتريات له في الفترة.
//   • المواد ومبيعاتها: كل قطعة مباعة تُنسب إلى الدفعة التي دخلت بها (تتبّع الدفعات
//     بطريقة الوارد أولاً يخرج أولاً — كما في IAS 2 وأنظمة ERP الكبرى):
//       - بضاعة أول المدة، والجرد الزائد، وبضاعة الموردين الآخرين ⇒ لا تُحسب لهذا المورد.
//       - مرتجع المبيعات يعيد القطع إلى دفعاتها التي بيعت منها (من فاتورته الأصلية)،
//         ويُطرح من مبيعات المورد إن كانت قطعه.
//       - مرتجع المشتريات لمورد يُخرج من دفعات ذلك المورد نفسه.
//       - النقص (تالف، جرد ناقص، تحويل خارج) يستهلك الأقدم ولا يُعدّ مبيعاً.
//     الإيراد صافٍ بعد حصة البند من خصم الفاتورة، والكلفة كلفة البيع المحفوظة في البند.
//
// التتبع يعيد بناء الدفعات من الحركات كلها في كل مرة (لا عدّاد يُستهلك) ⇒ تعديل
// فاتورة قديمة أو مرتجع ينعكس فوراً وبالأرقام نفسها على كل جهاز.

import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

double _d(Object? v) => v is num ? v.toDouble() : (v is String ? double.tryParse(v) ?? 0 : 0);
DateTime _dt(Object? v) => DateTime.tryParse('${v ?? ''}') ?? DateTime(1970);

// ═══════════════════════════ التتبع (منطق خالص) ═══════════════════════════

enum TraceKind { opening, purchase, otherIn, saleReturn, purchaseReturn, otherOut, sale }

/// حركة واحدة لمادة واحدة. [qty] بالوحدة الأساسية وموجبة دائماً.
class TraceEvent {
  TraceEvent(this.kind, this.date, this.qty,
      {this.source = 0, this.amount = 0, this.cost = 0, this.invoiceId, this.order = 0});
  final TraceKind kind;
  final DateTime date;
  final double qty;

  /// الشراء/مرتجع الشراء: رقم المورد (0 = ليس من مورد).
  final int source;

  /// البيع/مرتجع البيع: الإيراد الصافي وكلفته للكمية كلها.
  final double amount;
  final double cost;

  /// فاتورة البيع (للبيع ولمرتجعه).
  final int? invoiceId;

  /// ترتيب ثابت بين حركات اللحظة نفسها.
  final int order;
}

class TraceResult {
  double soldQty = 0;
  double revenue = 0;
  double cost = 0;
  double returnedQty = 0;

  /// الباقي في المخزن من دفعات المورد الآن.
  double remaining = 0;
  double get profit => revenue - cost;
}

class _Lot {
  _Lot(this.source, this.qty);
  final int source;
  double qty;
}

class _Piece {
  _Piece(this.source, this.qty);
  final int source;
  double qty;
}

class SupplierTrace {
  SupplierTrace._();
  static const _eps = 1e-9;

  /// ينسب حركات مادة واحدة لدفعاتها، ويعيد ما يخص [supplierId]: مبيعات (وما رُدّ منها)
  /// بتاريخ البيع/المرتجع داخل [from]..[to]، والباقي من دفعاته الآن.
  static TraceResult run(List<TraceEvent> events, int supplierId, {DateTime? from, DateTime? to}) {
    bool inPeriod(DateTime d) => (from == null || !d.isBefore(from)) && (to == null || d.isBefore(to));
    // ترتيب ثابت: التاريخ، ثم الداخل قبل الخارج في اللحظة نفسها، ثم ترتيب الإدخال
    final idx = List<int>.generate(events.length, (i) => i)
      ..sort((i, j) {
        final a = events[i], b = events[j];
        final c = a.date.compareTo(b.date);
        if (c != 0) return c;
        final k = a.kind.index.compareTo(b.kind.index);
        if (k != 0) return k;
        final o = a.order.compareTo(b.order);
        return o != 0 ? o : i.compareTo(j);
      });
    final evs = [for (final i in idx) events[i]];
    final lots = <_Lot>[]; // الأول = الأقدم
    final sold = <int, List<_Piece>>{}; // فاتورة البيع ⇒ القطع ومصادرها
    final soldStack = <_Piece>[]; // كل المبيعات بالترتيب (لمرتجع بلا فاتورة)
    final r = TraceResult();

    List<_Piece> take(double qty, {int? onlySource}) {
      final out = <_Piece>[];
      var left = qty;
      for (final l in lots) {
        if (left <= _eps) break;
        if (onlySource != null && l.source != onlySource) continue;
        if (l.qty <= _eps) continue;
        final t = l.qty < left ? l.qty : left;
        l.qty -= t;
        left -= t;
        out.add(_Piece(l.source, t));
      }
      lots.removeWhere((l) => l.qty <= _eps);
      if (left > _eps) out.add(_Piece(-1, left)); // أكثر من الرصيد (سالب): مصدر مجهول
      return out;
    }

    for (final e in evs) {
      if (e.qty <= _eps) continue;
      switch (e.kind) {
        case TraceKind.opening:
        case TraceKind.otherIn:
          lots.add(_Lot(0, e.qty));
        case TraceKind.purchase:
          lots.add(_Lot(e.source, e.qty));
        case TraceKind.otherOut:
          take(e.qty);
        case TraceKind.purchaseReturn:
          // يخرج من دفعات المورد الذي رُدّت إليه؛ الزائد (نادر) من الأقدم
          final own = take(e.qty, onlySource: e.source);
          final short = own.where((p) => p.source == -1).fold(0.0, (a, p) => a + p.qty);
          if (short > _eps) take(short);
        case TraceKind.sale:
          final pieces = take(e.qty);
          if (e.invoiceId != null) (sold[e.invoiceId!] ??= []).addAll(pieces);
          soldStack.addAll(pieces);
          if (inPeriod(e.date)) {
            for (final p in pieces) {
              if (p.source != supplierId) continue;
              final share = p.qty / e.qty;
              r.soldQty += p.qty;
              r.revenue += e.amount * share;
              r.cost += e.cost * share;
            }
          }
        case TraceKind.saleReturn:
          // يرجع آخر ما بيع من فاتورته (وإن لم تُعرف: آخر ما بيع من المادة)
          final list = (e.invoiceId != null && (sold[e.invoiceId!]?.isNotEmpty ?? false))
              ? sold[e.invoiceId!]!
              : soldStack;
          var left = e.qty;
          final back = <_Piece>[];
          while (left > _eps && list.isNotEmpty) {
            final last = list.last;
            final t = last.qty < left ? last.qty : left;
            last.qty -= t;
            left -= t;
            back.add(_Piece(last.source, t));
            if (last.qty <= _eps) list.removeLast();
          }
          // القطع نفسها (الكائنات نفسها) في سجل الفاتورة والسجل العام: يكفي تنظيف الفارغ
          soldStack.removeWhere((p) => p.qty <= _eps);
          if (left > _eps) back.add(_Piece(0, left));
          // تعود إلى المخزن وتُباع أولاً (الأقدم)
          for (final p in back.reversed) {
            if (p.source >= 0) lots.insert(0, _Lot(p.source, p.qty));
          }
          if (inPeriod(e.date)) {
            for (final p in back) {
              if (p.source != supplierId) continue;
              final share = p.qty / e.qty;
              r.returnedQty += p.qty;
              r.soldQty -= p.qty;
              r.revenue -= e.amount * share;
              r.cost -= e.cost * share;
            }
          }
      }
    }
    r.remaining = lots.where((l) => l.source == supplierId).fold(0.0, (a, l) => a + l.qty);
    return r;
  }
}

// ═══════════════════════════ التقرير ═══════════════════════════

class SupplierItemRow {
  SupplierItemRow(this.productId, this.name, this.unit);
  final int productId;
  final String name;
  final String unit;

  /// المشترى من المورد في الفترة (بالوحدة الأساسية) وقيمته لكل عملة.
  double boughtQty = 0;
  final Map<String, double> boughtValue = {};
  TraceResult sales = TraceResult();
}

class SupplierPurchaseTotals {
  int invoices = 0;
  double total = 0;
  double cash = 0;
  double debt = 0;
  double returns = 0;
}

class SupplierReport {
  SupplierReport(this.byCurrency, this.items, this.from, this.to);

  /// العملة ⇒ مجاميع فواتير الشراء في الفترة.
  final Map<String, SupplierPurchaseTotals> byCurrency;
  final List<SupplierItemRow> items;
  final DateTime? from;
  final DateTime to;

  double get soldQty => items.fold(0.0, (a, i) => a + i.sales.soldQty);
  double get revenue => items.fold(0.0, (a, i) => a + i.sales.revenue);
  double get cost => items.fold(0.0, (a, i) => a + i.sales.cost);
  double get profit => revenue - cost;
  double get remaining => items.fold(0.0, (a, i) => a + i.sales.remaining);
}

class SupplierReportService {
  SupplierReportService(this.db);
  final DatabaseExecutor db;

  Future<bool> _has(String t) async =>
      (await db.rawQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [t])).isNotEmpty;

  /// [from] شامل (null = منذ البداية)، [to] حتى نهاية يومه.
  Future<SupplierReport> build(int supplierId, {DateTime? from, required DateTime to}) async {
    final fromDay = from == null ? null : DateTime(from.year, from.month, from.day);
    final toEnd = DateTime(to.year, to.month, to.day).add(const Duration(days: 1));
    bool inPeriod(DateTime d) => (fromDay == null || !d.isBefore(fromDay)) && d.isBefore(toEnd);

    // ─── 1) فواتير شراء المورد المؤكدة: المجاميع والمواد ───
    final byCur = <String, SupplierPurchaseTotals>{};
    final invRows = await db.rawQuery('''
      SELECT id, date, COALESCE(currency, 'IQD') AS cur, COALESCE(total_amount, 0) AS t, COALESCE(paid_amount, 0) AS p
      FROM purchase_invoices WHERE supplier_id = ? AND status = 'confirmed' ''', [supplierId]);
    for (final r in invRows) {
      if (!inPeriod(_dt(r['date']))) continue;
      final s = byCur.putIfAbsent('${r['cur']}', SupplierPurchaseTotals.new);
      final t = _d(r['t']), p = _d(r['p']);
      s.invoices++;
      s.total += t;
      final cash = p.clamp(0.0, t);
      s.cash += cash;
      s.debt += t - cash;
    }
    if (await _has('purchase_returns')) {
      final ret = await db.rawQuery('''
        SELECT return_date, COALESCE(currency, 'IQD') AS cur, total FROM purchase_returns
        WHERE supplier_id = ? AND status = 'posted' ''', [supplierId]);
      for (final r in ret) {
        if (!inPeriod(_dt(r['return_date']))) continue;
        byCur.putIfAbsent('${r['cur']}', SupplierPurchaseTotals.new).returns += _d(r['total']);
      }
    }

    final productIds = (await db.rawQuery('''
      SELECT DISTINCT pii.product_id AS id FROM purchase_invoice_items pii
      JOIN purchase_invoices pi ON pi.id = pii.invoice_id
      WHERE pi.supplier_id = ? AND pi.status = 'confirmed' ''', [supplierId]))
        .map((r) => (r['id'] as num).toInt())
        .toList();
    if (productIds.isEmpty) return SupplierReport(byCur, const [], fromDay, to);

    final ph = List.filled(productIds.length, '?').join(',');
    final prods = await db.rawQuery(
        "SELECT id, name, COALESCE(unit, '') AS unit, sync_uuid FROM products WHERE id IN ($ph)", productIds);
    final items = <int, SupplierItemRow>{};
    final uuidOf = <int, String>{};
    final idOfUuid = <String, int>{};
    for (final p in prods) {
      final id = (p['id'] as num).toInt();
      items[id] = SupplierItemRow(id, '${p['name'] ?? ''}', '${p['unit'] ?? ''}');
      final u = '${p['sync_uuid'] ?? ''}';
      if (u.isNotEmpty) {
        uuidOf[id] = u;
        idOfUuid[u] = id;
      }
    }
    final events = <int, List<TraceEvent>>{for (final id in items.keys) id: []};
    var order = 0;

    // ─── 2) كل مشتريات هذه المواد (من كل الموردين) ───
    final buys = await db.rawQuery('''
      SELECT pi.supplier_id AS sid, pi.date, COALESCE(pi.currency, 'IQD') AS cur, pii.product_id AS pid,
             pii.quantity * COALESCE(NULLIF(pii.conversion_factor, 0), 1) AS q, pii.total_price AS v
      FROM purchase_invoice_items pii JOIN purchase_invoices pi ON pi.id = pii.invoice_id
      WHERE pi.status = 'confirmed' AND pii.product_id IN ($ph)''', productIds);
    for (final b in buys) {
      final pid = (b['pid'] as num).toInt();
      final sid = (b['sid'] as num?)?.toInt() ?? 0;
      final date = _dt(b['date']);
      final q = _d(b['q']);
      events[pid]?.add(TraceEvent(TraceKind.purchase, date, q, source: sid, order: order++));
      if (sid == supplierId && inPeriod(date)) {
        final it = items[pid]!;
        it.boughtQty += q;
        it.boughtValue['${b['cur']}'] = (it.boughtValue['${b['cur']}'] ?? 0) + _d(b['v']);
      }
    }

    final uuids = uuidOf.values.toList();
    final uph = List.filled(uuids.length, '?').join(',');

    // ─── 3) حركات المخزون غير الشراء والمرتجعات (الرصيد الافتتاحي، الجرد، التالف…) ───
    if (uuids.isNotEmpty && await _has('stock_movements')) {
      final mv = await db.rawQuery('''
        SELECT product_sync_uuid AS u, delta, kind, note, created_at, movement_uuid FROM stock_movements
        WHERE product_sync_uuid IN ($uph)''', uuids);
      const skip = {
        'purchase_reverse', 'sales_return', 'sales_return_void', 'purchase_return', 'purchase_return_void', 'transfer'
      };
      for (final m in mv) {
        final pid = idOfUuid['${m['u']}'];
        if (pid == null) continue;
        final kind = '${m['kind']}';
        if (skip.contains(kind)) continue;
        // الشراء يأتي من فواتيره (بتاريخها ومورّدها)؛ حركة «فاتورة مورد» القديمة تبقى حركة
        if (kind == 'purchase' && '${m['note'] ?? ''}' != 'فاتورة مورد') continue;
        // الرصيد الافتتاحي المعتمد وحده (كما في دفتر المخزون)
        if (kind == 'opening' && '${m['movement_uuid']}' != 'opening_${m['u']}') continue;
        final delta = _d(m['delta']);
        if (delta.abs() < 1e-9) continue;
        if (kind == 'opening') {
          // أقدم من أي شيء: رصيد ما قبل البرنامج
          events[pid]!.add(TraceEvent(TraceKind.opening, DateTime(1900), delta.abs(), order: order++));
        } else {
          events[pid]!.add(TraceEvent(delta > 0 ? TraceKind.otherIn : TraceKind.otherOut, _dt(m['created_at']),
              delta.abs(),
              order: order++));
        }
      }
    }

    // ─── 4) المبيعات: الكمية بالأساسية، والإيراد صافياً بعد حصة الخصم ───
    if (uuids.isNotEmpty) {
      final sales = await db.rawQuery('''
        SELECT ii.invoice_id AS inv, i.invoice_date AS d, ii.product_sync_uuid AS u,
               CASE WHEN COALESCE(ii.quantity_large_unit, 0) > 0
                    THEN ii.quantity_large_unit * COALESCE(NULLIF(ii.units_in_large_unit, 0), 1)
                    ELSE COALESCE(ii.quantity_individual, 0) END AS q,
               COALESCE(ii.item_total, 0) AS t,
               COALESCE(i.discount, 0) AS disc,
               (SELECT COALESCE(SUM(x.item_total), 0) FROM invoice_items x WHERE x.invoice_id = i.id) AS gross,
               CASE WHEN COALESCE(ii.actual_cost_price, 0) > 0 THEN ii.actual_cost_price
                    ELSE COALESCE(ii.cost_price, 0) END
                 * CASE WHEN COALESCE(ii.quantity_large_unit, 0) > 0 THEN ii.quantity_large_unit
                        ELSE COALESCE(ii.quantity_individual, 0) END AS c
        FROM invoice_items ii JOIN invoices i ON i.id = ii.invoice_id
        WHERE ii.product_sync_uuid IN ($uph)
          AND COALESCE(i.is_deleted, 0) = 0 AND COALESCE(i.status, '') != 'معلقة' ''', uuids);
      for (final s in sales) {
        final pid = idOfUuid['${s['u']}'];
        if (pid == null) continue;
        final gross = _d(s['gross']);
        final share = gross > 0 ? (1 - _d(s['disc']) / gross).clamp(0.0, 1.0) : 1.0;
        events[pid]!.add(TraceEvent(TraceKind.sale, _dt(s['d']), _d(s['q']),
            amount: _d(s['t']) * share, cost: _d(s['c']), invoiceId: (s['inv'] as num?)?.toInt(), order: order++));
      }
    }

    // ─── 5) مرتجعات المبيعات والمشتريات ───
    if (await _has('sales_returns')) {
      final sr = await db.rawQuery('''
        SELECT r.return_date AS d, r.original_invoice_id AS inv, it.product_id AS pid, it.base_qty AS q,
               it.total AS t, it.unit_cost * it.base_qty AS c
        FROM sales_return_items it JOIN sales_returns r ON r.id = it.return_id
        WHERE r.status = 'posted' AND it.product_id IN ($ph)''', productIds);
      for (final s in sr) {
        final pid = (s['pid'] as num).toInt();
        events[pid]?.add(TraceEvent(TraceKind.saleReturn, _dt(s['d']), _d(s['q']),
            amount: _d(s['t']), cost: _d(s['c']), invoiceId: (s['inv'] as num?)?.toInt(), order: order++));
      }
    }
    if (await _has('purchase_returns')) {
      final pr = await db.rawQuery('''
        SELECT r.return_date AS d, r.supplier_id AS sid, it.product_id AS pid, it.base_qty AS q
        FROM purchase_return_items it JOIN purchase_returns r ON r.id = it.return_id
        WHERE r.status = 'posted' AND it.product_id IN ($ph)''', productIds);
      for (final s in pr) {
        final pid = (s['pid'] as num).toInt();
        events[pid]?.add(TraceEvent(TraceKind.purchaseReturn, _dt(s['d']), _d(s['q']),
            source: (s['sid'] as num?)?.toInt() ?? 0, order: order++));
      }
    }

    // ─── 6) التتبع لكل مادة ───
    final rows = <SupplierItemRow>[];
    for (final it in items.values) {
      it.sales = SupplierTrace.run(events[it.productId]!, supplierId, from: fromDay, to: toEnd);
      final active = it.boughtQty > 1e-9 || it.sales.soldQty.abs() > 1e-9 || it.sales.returnedQty > 1e-9;
      if (active || (fromDay == null && it.sales.remaining > 1e-9)) rows.add(it);
    }
    rows.sort((a, b) => b.sales.revenue.compareTo(a.sales.revenue));
    return SupplierReport(byCur, rows, fromDay, to);
  }
}
