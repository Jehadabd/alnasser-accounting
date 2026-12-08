// lib/screens/suppliers/supplier_report_screen.dart
//
// 📊 تقارير المورد: لفترة تختارها (اليوم، الشهر، السنة، الكل، أو من–إلى):
//   • كم اشتريت منه، كم منها نقداً وكم ديناً، ومرتجعاتك له.
//   • المواد التي اشتريتها منه، وكم بيع من قطعه هو فقط ومبيعاتها وربحها والباقي منها.
//     (بضاعة أول المدة أو من مورد آخر لا تُحسب — SupplierReportService)
// قراءة فقط. تصدير Excel وطباعة PDF.

import 'package:flutter/material.dart';

import '../../accounting/screens/acc_ui.dart';
import '../../erp/erp_common.dart' show erpDb, fmtQty;
import '../../erp/erp_ui.dart';
import '../../erp/report_export.dart';
import '../../models/supplier.dart';
import '../../services/supplier_report_service.dart';
import 'supplier_ui.dart';

class SupplierReportScreen extends StatefulWidget {
  const SupplierReportScreen({super.key, required this.supplier});
  final Supplier supplier;

  @override
  State<SupplierReportScreen> createState() => _SupplierReportScreenState();
}

class _SupplierReportScreenState extends State<SupplierReportScreen> {
  static const _buy = Color(0xFF2563EB);
  static const _cash = Color(0xFF047857);
  static const _debt = Color(0xFFB91C1C);
  static const _sales = Color(0xFF7C3AED);
  static const _profit = Color(0xFF0E7490);

  DateTime? _from = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _to = DateTime.now();
  SupplierReport? _r;
  bool _loading = true;
  String? _error;
  String _query = '';
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final id = widget.supplier.id;
    if (id == null) return;
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await SupplierReportService(await erpDb()).build(id, from: _from, to: _to);
      if (!mounted || seq != _seq) return;
      setState(() {
        _r = r;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  String get _periodText => _from == null ? 'حتى ${fmtDate(_to)}' : 'من ${fmtDate(_from!)} إلى ${fmtDate(_to)}';

  Map<String, double> _cur(double Function(SupplierPurchaseTotals t) f) =>
      {for (final e in (_r?.byCurrency ?? const <String, SupplierPurchaseTotals>{}).entries) e.key: f(e.value)};

  List<SupplierItemRow> get _rows {
    final all = _r?.items ?? const <SupplierItemRow>[];
    final q = _query.trim();
    return q.isEmpty ? all : all.where((i) => i.name.contains(q)).toList();
  }

  // ─────────── التصدير ───────────

  static const _headers = ['المادة', 'اشتريت منه', 'قيمة الشراء', 'بيع منه', 'المبيعات', 'الكلفة', 'الربح', 'الباقي منه'];

  List<List<String>> _tableRows() => [
        for (final i in _rows)
          [
            i.name,
            fmtQty(i.boughtQty),
            supTotals(i.boughtValue),
            fmtQty(i.sales.soldQty),
            fmtMoney(i.sales.revenue),
            fmtMoney(i.sales.cost),
            fmtMoney(i.sales.profit),
            fmtQty(i.sales.remaining),
          ],
      ];

  List<String> _summary() {
    final r = _r!;
    return [
      'المشتريات: ${supTotals(_cur((t) => t.total))} — نقداً ${supTotals(_cur((t) => t.cash))} — ديناً ${supTotals(_cur((t) => t.debt))}',
      'مرتجعات له: ${supTotals(_cur((t) => t.returns))}',
      'مبيعات بضاعته: ${fmtMoney(r.revenue)} — الكلفة ${fmtMoney(r.cost)} — الربح ${fmtMoney(r.profit)}',
      'تُحسب القطع التي دخلت من هذا المورد فقط (الوارد أولاً يخرج أولاً).',
    ];
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final ready = r != null && !_loading && _error == null;
    return ErpPage(
      title: 'تقارير المورد',
      subtitle: '${widget.supplier.name} — $_periodText',
      icon: Icons.insights_rounded,
      actions: [
        IconButton(
          tooltip: 'تصدير Excel',
          icon: const Icon(Icons.table_view_rounded),
          onPressed: !ready
              ? null
              : () => ReportExport.exportCsv(context,
                  title: 'تقرير المورد ${widget.supplier.name}', headers: _headers, rows: _tableRows()),
        ),
        IconButton(
          tooltip: 'PDF / طباعة',
          icon: const Icon(Icons.picture_as_pdf_rounded),
          onPressed: !ready
              ? null
              : () => ReportExport.exportPdf(context,
                  title: 'تقرير المورد',
                  subtitle: '${widget.supplier.name} — $_periodText',
                  headers: _headers,
                  rows: _tableRows(),
                  summaryLines: _summary()),
        ),
        IconButton(tooltip: 'تحديث', icon: const Icon(Icons.refresh_rounded), onPressed: _load),
      ],
      body: Column(children: [
        PeriodBar(
          from: _from,
          to: _to,
          onChanged: (f, t) {
            setState(() {
              _from = f;
              _to = t;
            });
            _load();
          },
        ),
        Expanded(
          child: _error != null
              ? Center(
                  child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('هنا وقع خطأ أثناء إعداد التقرير: $_error',
                      textAlign: TextAlign.center, style: const TextStyle(color: _debt)),
                ))
              : r == null
                  ? const Center(child: CircularProgressIndicator())
                  : Stack(children: [
                      _body(r),
                      if (_loading)
                        const Positioned(top: 0, left: 0, right: 0, child: LinearProgressIndicator(minHeight: 3)),
                    ]),
        ),
      ]),
    );
  }

  Widget _body(SupplierReport r) {
    final rows = _rows;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1240),
        child: ListView(padding: const EdgeInsets.fromLTRB(4, 0, 4, 28), children: [
          _kpis(r),
          _cashDebtBar(),
          ErpSection(
            title: 'المواد التي اشتريتها منه',
            icon: Icons.inventory_2_rounded,
            color: _sales,
            trailing: SizedBox(
              width: 220,
              height: 38,
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'بحث عن مادة',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const _Note(),
              const SizedBox(height: 10),
              if (rows.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: Text('لا مشتريات ولا مبيعات لبضاعة هذا المورد في الفترة',
                        style: TextStyle(color: ErpColors.muted)),
                  ),
                )
              else
                LayoutBuilder(builder: (context, c) {
                  if (c.maxWidth < 760) {
                    return Column(children: [for (final i in rows) _ItemCard(i)]);
                  }
                  return _ItemsTable(rows);
                }),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _kpis(SupplierReport r) {
    final count = r.byCurrency.values.fold(0, (a, t) => a + t.invoices);
    final ret = _cur((t) => t.returns);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: LayoutBuilder(builder: (context, c) {
        final cols = c.maxWidth >= 1000 ? 4 : (c.maxWidth >= 560 ? 2 : 1);
        final w = (c.maxWidth - (cols - 1) * 10) / cols;
        final cards = [
          _Kpi(
            color: _buy,
            icon: Icons.shopping_bag_rounded,
            label: 'اشتريت منه',
            value: supTotals(_cur((t) => t.total)),
            foot: '$count فاتورة مؤكدة${ret.values.any((v) => v > 0.004) ? ' • مرتجعات ${supTotals(ret)}' : ''}',
          ),
          _Kpi(
            color: _sales,
            icon: Icons.point_of_sale_rounded,
            label: 'مبيعات بضاعته',
            value: '${fmtMoney(r.revenue)} د.ع',
            foot: '${fmtQty(r.soldQty)} قطعة من قطعه هو',
          ),
          _Kpi(
            color: r.profit >= 0 ? _profit : _debt,
            icon: Icons.trending_up_rounded,
            label: 'ربح بضاعته',
            value: '${fmtMoney(r.profit)} د.ع',
            foot: r.revenue > 0 ? 'هامش ${(r.profit / r.revenue * 100).toStringAsFixed(1)}٪' : 'لا مبيعات في الفترة',
          ),
          _Kpi(
            color: const Color(0xFFB7791F),
            icon: Icons.warehouse_rounded,
            label: 'الباقي من بضاعته',
            value: '${fmtQty(r.remaining)} قطعة',
            foot: 'في المخزن الآن، من دفعاته فقط',
          ),
        ];
        return Wrap(spacing: 10, runSpacing: 10, children: [
          for (var i = 0; i < cards.length; i++) SizedBox(width: w, child: FadeSlideIn(index: i, child: cards[i])),
        ]);
      }),
    );
  }

  /// نقد مقابل دين لكل عملة — شريط نسبة واضح.
  Widget _cashDebtBar() {
    final entries = (_r?.byCurrency.entries ?? const <MapEntry<String, SupplierPurchaseTotals>>[])
        .where((e) => e.value.total > 0.004)
        .toList();
    return ErpSection(
      title: 'نقداً أم ديناً',
      icon: Icons.account_balance_wallet_rounded,
      color: _buy,
      child: entries.isEmpty
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Text('لا فواتير شراء مؤكدة في الفترة', style: TextStyle(color: ErpColors.muted)),
            )
          : Column(children: [
              for (final e in entries) _split(e.key, e.value),
            ]),
    );
  }

  Widget _split(String cur, SupplierPurchaseTotals t) {
    final cashPart = t.total > 0 ? (t.cash / t.total).clamp(0.0, 1.0) : 0.0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: 18, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          _legend(_cash, 'نقداً عند الشراء', supMoney(t.cash, cur)),
          _legend(_debt, 'ديناً عليك له', supMoney(t.debt, cur)),
          Text('الإجمالي ${supMoney(t.total, cur)}',
              style: const TextStyle(fontWeight: FontWeight.w800, color: ErpColors.text)),
        ]),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            height: 12,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: cashPart),
              duration: const Duration(milliseconds: 500),
              curve: Curves.easeOutCubic,
              builder: (_, v, __) => Row(children: [
                Expanded(flex: (v * 1000).round(), child: Container(color: _cash)),
                Expanded(flex: ((1 - v) * 1000).round(), child: Container(color: _debt.withValues(alpha: 0.85))),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text('${(cashPart * 100).toStringAsFixed(0)}٪ نقداً • ${((1 - cashPart) * 100).toStringAsFixed(0)}٪ ديناً',
            style: const TextStyle(fontSize: 12, color: ErpColors.muted)),
      ]),
    );
  }

  Widget _legend(Color c, String label, String value) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 10, height: 10, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))),
        const SizedBox(width: 6),
        Text('$label: ', style: const TextStyle(fontSize: 12.5, color: ErpColors.muted)),
        Text(value, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: c)),
      ]);
}

class _Kpi extends StatelessWidget {
  const _Kpi({required this.color, required this.icon, required this.label, required this.value, required this.foot});
  final Color color;
  final IconData icon;
  final String label;
  final String value;
  final String foot;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: ErpColors.border),
        boxShadow: [BoxShadow(color: color.withValues(alpha: 0.08), blurRadius: 14, offset: const Offset(0, 4))],
      ),
      child: Row(children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(13)),
          child: Icon(icon, color: color, size: 23),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontSize: 12.5, color: ErpColors.muted)),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(value, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: color)),
            ),
            const SizedBox(height: 2),
            Text(foot, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11.5, color: ErpColors.muted)),
          ]),
        ),
      ]),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note();
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0xFFF5F3FF),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFDDD6FE)),
        ),
        child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline_rounded, size: 18, color: Color(0xFF6D28D9)),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              'المبيعات هنا لقطع هذا المورد فقط: كل قطعة مباعة تُنسب للدفعة التي دخلت بها (الأقدم يخرج أولاً). '
              'بضاعة أول المدة والجرد الزائد وبضاعة الموردين الآخرين لا تُحسب، ومرتجع المبيعات يعود لدفعته.',
              style: TextStyle(fontSize: 12.5, height: 1.5, color: Color(0xFF4C1D95)),
            ),
          ),
        ]),
      );
}

class _ItemsTable extends StatelessWidget {
  const _ItemsTable(this.rows);
  final List<SupplierItemRow> rows;

  static const _h = TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: ErpColors.muted);

  @override
  Widget build(BuildContext context) {
    Widget cell(String t, {int flex = 2, bool bold = false, Color? color, bool end = true}) => Expanded(
          flex: flex,
          child: Text(t,
              textAlign: end ? TextAlign.end : TextAlign.start,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w500, color: color ?? ErpColors.text)),
        );
    Widget head(String t, {int flex = 2, bool end = true}) =>
        Expanded(flex: flex, child: Text(t, textAlign: end ? TextAlign.end : TextAlign.start, style: _h));
    return Container(
      decoration: BoxDecoration(border: Border.all(color: ErpColors.border), borderRadius: BorderRadius.circular(12)),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        Container(
          color: const Color(0xFFF8FAFC),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(children: [
            head('المادة', flex: 4, end: false),
            head('اشتريت منه'),
            head('قيمة الشراء', flex: 3),
            head('بيع منه'),
            head('المبيعات', flex: 3),
            head('الربح', flex: 3),
            head('الباقي منه'),
          ]),
        ),
        for (var k = 0; k < rows.length; k++)
          Container(
            color: k.isOdd ? const Color(0xFFFBFCFE) : Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(children: [
              cell(rows[k].name, flex: 4, bold: true, end: false),
              cell(fmtQty(rows[k].boughtQty)),
              cell(supTotals(rows[k].boughtValue), flex: 3),
              cell(fmtQty(rows[k].sales.soldQty), color: const Color(0xFF7C3AED)),
              cell(fmtMoney(rows[k].sales.revenue), flex: 3),
              cell(fmtMoney(rows[k].sales.profit),
                  flex: 3, bold: true, color: rows[k].sales.profit >= 0 ? const Color(0xFF047857) : const Color(0xFFB91C1C)),
              cell(fmtQty(rows[k].sales.remaining)),
            ]),
          ),
        Container(
          decoration: const BoxDecoration(
            color: Color(0xFFF1F5F9),
            border: Border(top: BorderSide(color: ErpColors.border)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(children: [
            cell('المجموع (${rows.length} مادة)', flex: 4, bold: true, end: false),
            cell(fmtQty(rows.fold(0.0, (a, i) => a + i.boughtQty)), bold: true),
            cell('', flex: 3),
            cell(fmtQty(rows.fold(0.0, (a, i) => a + i.sales.soldQty)), bold: true),
            cell(fmtMoney(rows.fold(0.0, (a, i) => a + i.sales.revenue)), flex: 3, bold: true),
            cell(fmtMoney(rows.fold(0.0, (a, i) => a + i.sales.profit)), flex: 3, bold: true),
            cell(fmtQty(rows.fold(0.0, (a, i) => a + i.sales.remaining)), bold: true),
          ]),
        ),
      ]),
    );
  }
}

class _ItemCard extends StatelessWidget {
  const _ItemCard(this.i);
  final SupplierItemRow i;

  @override
  Widget build(BuildContext context) {
    Widget kv(String k, String v, {Color? c}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text(k, style: const TextStyle(fontSize: 12.5, color: ErpColors.muted))),
            Text(v, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c ?? ErpColors.text)),
          ]),
        );
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: ErpColors.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(i.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
        const SizedBox(height: 6),
        kv('اشتريت منه', '${fmtQty(i.boughtQty)} • ${supTotals(i.boughtValue)}'),
        kv('بيع من قطعه', fmtQty(i.sales.soldQty), c: const Color(0xFF7C3AED)),
        kv('المبيعات', fmtMoney(i.sales.revenue)),
        kv('الربح', fmtMoney(i.sales.profit),
            c: i.sales.profit >= 0 ? const Color(0xFF047857) : const Color(0xFFB91C1C)),
        kv('الباقي منه في المخزن', fmtQty(i.sales.remaining)),
      ]),
    );
  }
}
