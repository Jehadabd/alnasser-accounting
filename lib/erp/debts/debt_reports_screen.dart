// lib/erp/debts/debt_reports_screen.dart
//
// 📊 تقارير الديون: أعمار الديون (عملاء/موردين)، نسب التحصيل، الفواتير غير
// المسددة، والعملاء المتجاوزون لسقف الدين.

import 'package:flutter/material.dart';

import '../../accounting/screens/acc_ui.dart';
import '../../services/name_search.dart';
import '../../widgets/formatters.dart' show latinDigits;
import '../erp_common.dart';
import '../erp_ui.dart';
import '../report_export.dart';
import 'customer_card_screen.dart';
import 'debt_analytics.dart';

// ═══════════════════════════ أعمار الديون ═══════════════════════════

class AgingScreen extends StatefulWidget {
  const AgingScreen({super.key, this.suppliers = false});
  final bool suppliers;
  @override
  State<AgingScreen> createState() => _AgingScreenState();
}

class _AgingScreenState extends State<AgingScreen> {
  late bool _suppliers = widget.suppliers;
  String _currency = 'IQD';
  int _periodDays = 30;
  int _periods = 4;
  DateTime _asOf = DateTime.now();
  String _show = 'all'; // all | debit | credit
  List<AgingRow> _rows = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  int _seq = 0;

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() => _loading = true);
    final a = DebtAnalytics();
    var r = const <AgingRow>[];
    try {
      r = _suppliers
          ? await a.supplierAging(asOf: _asOf, periodDays: _periodDays, periods: _periods, currency: _currency)
          : await a.customerAging(asOf: _asOf, periodDays: _periodDays, periods: _periods);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذّر حساب الأعمار: $e')));
    }
    // تجاهل نتيجة طلب أقدم إن غيّر المستخدم الإعدادات أثناء الحساب
    if (mounted && seq == _seq) {
      setState(() {
        _rows = r;
        _loading = false;
      });
    }
  }

  List<AgingRow> get _visible => _rows.where((r) {
        if (_show == 'debit') return r.balance > 0;
        if (_show == 'credit') return r.balance < 0;
        return true;
      }).toList();

  List<String> get _bucketNames => [
        for (var i = 0; i < _periods; i++)
          i == _periods - 1 ? 'أكثر من ${i * _periodDays}' : '${i * _periodDays + (i == 0 ? 0 : 1)}-${(i + 1) * _periodDays}'
      ];

  List<String> get _headers => [_suppliers ? 'المورد' : 'العميل', 'الرصيد', ..._bucketNames, 'دائن', 'أقدم دين'];
  List<List<String>> get _data => [
        for (final r in _visible)
          [
            r.name,
            fmtMoney(r.balance),
            ...r.buckets.map(fmtMoney),
            fmtMoney(r.credit),
            r.oldestDate == null ? '' : fmtDate(r.oldestDate!),
          ],
      ];
  List<String> get _footer {
    final v = _visible;
    return [
      'المجموع (${fmtQty(v.length)})',
      fmtMoney(v.fold(0.0, (s, r) => s + r.balance)),
      for (var i = 0; i < _periods; i++) fmtMoney(v.fold(0.0, (s, r) => s + r.buckets[i])),
      fmtMoney(v.fold(0.0, (s, r) => s + r.credit)),
      '',
    ];
  }

  @override
  Widget build(BuildContext context) {
    final v = _visible;
    final totals = [for (var i = 0; i < _periods; i++) v.fold(0.0, (s, r) => s + r.buckets[i])];
    final all = totals.fold(0.0, (s, x) => s + x);
    const colors = [ErpColors.green, ErpColors.blue, ErpColors.orange, ErpColors.red, ErpColors.purple, ErpColors.navy];
    return ErpPage(
      title: 'أعمار الديون',
      subtitle: _suppliers ? 'ما علينا للموردين حسب عمر الدين' : 'ديون العملاء حسب عمرها (الأقدم يُسدَّد أولاً)',
      icon: Icons.hourglass_bottom,
      actions: exportActions(context,
          title: 'أعمار الديون', headers: () => _headers, rows: () => _data, footer: () => _footer,
          subtitle: () => 'حتى ${fmtDate(_asOf)} — فترة $_periodDays يوم'),
      body: Column(children: [
        Container(
          color: Colors.white,
          padding: const EdgeInsets.all(10),
          child: Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: false, label: Text('العملاء'), icon: Icon(Icons.people)),
                ButtonSegment(value: true, label: Text('الموردون'), icon: Icon(Icons.local_shipping)),
              ],
              selected: {_suppliers},
              onSelectionChanged: (s) {
                _suppliers = s.first;
                _load();
              },
            ),
            if (_suppliers)
              DropBox<String>(
                label: 'العملة',
                width: 120,
                value: _currency,
                items: const [
                  DropdownMenuItem(value: 'IQD', child: Text('دينار')),
                  DropdownMenuItem(value: 'USD', child: Text('دولار')),
                ],
                onChanged: (x) {
                  _currency = x ?? 'IQD';
                  _load();
                },
              ),
            DropBox<int>(
              label: 'مدة الفترة',
              width: 130,
              value: _periodDays,
              items: const [
                DropdownMenuItem(value: 15, child: Text('15 يوم')),
                DropdownMenuItem(value: 30, child: Text('شهر')),
                DropdownMenuItem(value: 60, child: Text('شهران')),
                DropdownMenuItem(value: 90, child: Text('ربع سنة')),
              ],
              onChanged: (x) {
                _periodDays = x ?? 30;
                _load();
              },
            ),
            DropBox<int>(
              label: 'عدد الفترات',
              width: 120,
              value: _periods,
              items: [for (final n in [3, 4, 5, 6]) DropdownMenuItem(value: n, child: Text('$n'))],
              onChanged: (x) {
                _periods = x ?? 4;
                _load();
              },
            ),
            DateButton(label: 'حتى تاريخ', value: _asOf, onChanged: (d) {
              _asOf = d;
              _load();
            }),
            DropBox<String>(
              label: 'إظهار',
              width: 150,
              value: _show,
              items: const [
                DropdownMenuItem(value: 'all', child: Text('المدينة والدائنة')),
                DropdownMenuItem(value: 'debit', child: Text('المدينة فقط')),
                DropdownMenuItem(value: 'credit', child: Text('الدائنة فقط')),
              ],
              onChanged: (x) => setState(() => _show = x ?? 'all'),
            ),
          ]),
        ),
        if (!_loading && all > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: Column(children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SizedBox(
                  height: 16,
                  child: Row(children: [
                    for (var i = 0; i < _periods; i++)
                      if (totals[i] > 0)
                        Expanded(
                          flex: (totals[i] / all * 1000).round().clamp(1, 1000).toInt(),
                          child: Container(color: colors[i % colors.length]),
                        ),
                  ]),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 10, runSpacing: 8, children: [
                for (var i = 0; i < _periods; i++)
                  StatCard(
                    width: 190,
                    label: '${_bucketNames[i]} يوم',
                    value: fmtMoney(totals[i]),
                    icon: Icons.timelapse,
                    color: colors[i % colors.length],
                    hint: '${(totals[i] / all * 100).toStringAsFixed(1)}%',
                  ),
              ]),
            ]),
          ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : v.isEmpty
                  ? const EmptyState('لا توجد ديون')
                  : Padding(
                      padding: const EdgeInsets.all(8),
                      child: SimpleTable(
                        headers: _headers,
                        rows: _data,
                        footer: _footer,
                        numericColumns: {for (var i = 1; i < _headers.length - 1; i++) i},
                        onRowTap: _suppliers
                            ? null
                            : (i) => Navigator.push(context,
                                MaterialPageRoute(builder: (_) => CustomerCardScreen(customerId: v[i].partyId))),
                      ),
                    ),
        ),
      ]),
    );
  }
}

// ═══════════════════════════ نسب التحصيل ═══════════════════════════

class CollectionReportScreen extends StatefulWidget {
  const CollectionReportScreen({super.key});
  @override
  State<CollectionReportScreen> createState() => _CollectionReportScreenState();
}

class _CollectionReportScreenState extends State<CollectionReportScreen> {
  DateTime? _from = DateTime(DateTime.now().year, 1, 1);
  DateTime _to = DateTime.now();
  List<CollectionRow> _rows = const [];
  String _sort = 'closing';
  bool _loading = true;
  String? _error;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await DebtAnalytics().collection(from: _from ?? DateTime(2000), to: _to);
      if (!mounted || seq != _seq) return;
      setState(() {
        _rows = r;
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

  /// الصفوف بلا أساس (لا شيء مستحق) تُرتَّب في آخر القائمة عند الفرز بالنسبة.
  static int _byRatio(CollectionRow a, CollectionRow b, {required bool asc}) {
    final x = a.ratio, y = b.ratio;
    if (x == null && y == null) return 0;
    if (x == null) return 1;
    if (y == null) return -1;
    return asc ? x.compareTo(y) : y.compareTo(x);
  }

  List<CollectionRow> get _sorted {
    final l = [..._rows];
    switch (_sort) {
      case 'ratio_low':
        l.sort((a, b) => _byRatio(a, b, asc: true));
        break;
      case 'ratio_high':
        l.sort((a, b) => _byRatio(a, b, asc: false));
        break;
      case 'collected':
        l.sort((a, b) => b.collected.compareTo(a.collected));
        break;
      default:
        l.sort((a, b) => b.closing.compareTo(a.closing));
    }
    return l;
  }

  static String _pct(double? r) => r == null ? '—' : '${r.toStringAsFixed(1)}%';

  List<String> get _headers =>
      ['العميل', 'أول المدة', 'المستحق', 'تخفيضات غير نقدية', 'المحصّل', 'آخر المدة', 'نسبة التحصيل'];
  List<List<String>> get _data => [
        for (final r in _sorted)
          [
            r.name,
            fmtMoney(r.opening),
            fmtMoney(r.charged),
            fmtMoney(r.other),
            fmtMoney(r.collected),
            fmtMoney(r.closing),
            _pct(r.ratio),
          ],
      ];

  static Color _ratioColor(double? r) {
    if (r == null) return ErpColors.muted;
    if (r >= 70) return ErpColors.green;
    if (r >= 40) return ErpColors.orange;
    return ErpColors.red;
  }

  @override
  Widget build(BuildContext context) {
    final charged = _rows.fold(0.0, (s, r) => s + r.charged);
    final collected = _rows.fold(0.0, (s, r) => s + r.collected);
    final other = _rows.fold(0.0, (s, r) => s + r.other);
    final base = _rows.fold(0.0, (s, r) => s + r.base);
    final double? ratio = base <= 0 ? null : collected / base * 100;
    final rows = _sorted;
    return ErpPage(
      title: 'نسب التحصيل',
      subtitle: 'المحصّل نقداً/شيكاً ÷ (رصيد أول المدة + المستحق − التخفيضات غير النقدية)',
      icon: Icons.percent,
      actions: exportActions(context, title: 'نسب التحصيل', headers: () => _headers, rows: () => _data),
      headerExtra: Wrap(spacing: 10, runSpacing: 10, children: [
        StatCard(label: 'المستحق خلال الفترة', value: fmtMoney(charged), icon: Icons.trending_up, color: ErpColors.orange),
        StatCard(label: 'المحصّل فعلاً', value: fmtMoney(collected), icon: Icons.savings, color: ErpColors.green),
        StatCard(
            label: 'خصومات ومرتجعات وتعديلات',
            value: fmtMoney(other),
            icon: Icons.content_cut,
            color: ErpColors.muted,
            hint: 'ليست تحصيلاً'),
        StatCard(label: 'نسبة التحصيل العامة', value: _pct(ratio), icon: Icons.speed, color: ErpColors.blue),
      ]),
      body: Column(children: [
        PeriodBar(from: _from, to: _to, onChanged: (f, t) {
          _from = f;
          _to = t;
          _load();
        }),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Wrap(spacing: 8, children: [
            for (final e in const {
              'closing': 'الأكبر رصيداً',
              'ratio_low': 'الأضعف تحصيلاً',
              'ratio_high': 'الأفضل تحصيلاً',
              'collected': 'الأكثر سداداً',
            }.entries)
              ChoiceChip(label: Text(e.value), selected: _sort == e.key, onSelected: (_) => setState(() => _sort = e.key)),
          ]),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            child: _loading
                ? const Center(key: ValueKey('l'), child: CircularProgressIndicator())
                : _error != null
                    ? EmptyState('تعذّر تحميل التقرير:\n$_error', key: const ValueKey('e'), icon: Icons.error_outline)
                    : rows.isEmpty
                        ? const EmptyState('لا توجد حركات ديون في هذه الفترة', key: ValueKey('0'))
                        : ListView.builder(
                            key: const ValueKey('list'),
                            padding: const EdgeInsets.all(8),
                            itemCount: rows.length,
                            itemBuilder: (_, i) => _CollectionTile(row: rows[i], color: _ratioColor(rows[i].ratio)),
                          ),
          ),
        ),
      ]),
    );
  }
}

class _CollectionTile extends StatelessWidget {
  const _CollectionTile({required this.row, required this.color});
  final CollectionRow row;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final r = row;
    final ratio = r.ratio;
    return Semantics(
      button: true,
      label: '${r.name}، نسبة التحصيل ${ratio == null ? 'لا يوجد مستحق' : '${ratio.toStringAsFixed(0)}%'}',
      child: Card(
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 4),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16), side: const BorderSide(color: ErpColors.border)),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          onTap: () =>
              Navigator.push(context, MaterialPageRoute(builder: (_) => CustomerCardScreen(customerId: r.customerId))),
          title: Text(r.name, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('مستحق ${fmtMoney(r.charged)} • محصّل ${fmtMoney(r.collected)} • الرصيد ${fmtMoney(r.closing)}'
                '${r.other.abs() > 0.009 ? ' • تخفيضات ${fmtMoney(r.other)}' : ''}'),
            const SizedBox(height: 6),
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: ((ratio ?? 0) / 100).clamp(0.0, 1.0).toDouble()),
              duration: const Duration(milliseconds: 500),
              curve: Curves.easeOutCubic,
              builder: (_, v, __) => LinearProgressIndicator(
                value: v,
                color: color,
                backgroundColor: color.withValues(alpha: 0.12),
                minHeight: 6,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ]),
          trailing: Text(ratio == null ? '—' : '${ratio.toStringAsFixed(0)}%',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: color)),
        ),
      ),
    );
  }
}

// ═══════════════════════════ الفواتير غير المسددة ═══════════════════════════

class OpenInvoicesScreen extends StatefulWidget {
  const OpenInvoicesScreen({super.key, this.customerId});
  final int? customerId;
  @override
  State<OpenInvoicesScreen> createState() => _OpenInvoicesScreenState();
}

class _OpenInvoicesScreenState extends State<OpenInvoicesScreen> {
  List<OpenInvoice> _rows = const [];
  String _q = '';
  bool _loading = true;
  @override
  void initState() {
    super.initState();
    DebtAnalytics().openInvoices(customerId: widget.customerId).then((r) {
      if (mounted) {
        setState(() {
          _rows = r;
          _loading = false;
        });
      }
    }, onError: (Object e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذّر التحميل: $e')));
    });
  }

  List<OpenInvoice> get _visible {
    if (_q.isEmpty) return _rows;
    final digits = latinDigits(_q).replaceAll('#', '');
    return _rows
        .where((r) =>
            NameSearch.matches(r.customerName, _q) ||
            '${r.invoiceId}' == digits ||
            latinDigits(r.invoiceNumber ?? '').replaceAll('#', '') == digits)
        .toList();
  }

  List<String> get _headers => ['الفاتورة', 'العميل', 'التاريخ', 'العمر (يوم)', 'المبلغ الآجل', 'المسدد', 'المتبقي'];
  List<List<String>> get _data => [
        for (final r in _visible)
          [
            r.label,
            r.customerName,
            fmtDate(r.date),
            '${r.ageDays}',
            fmtMoney(r.debtAmount),
            fmtMoney(r.debtAmount - r.remaining),
            fmtMoney(r.remaining),
          ],
      ];

  @override
  Widget build(BuildContext context) {
    final total = _visible.fold(0.0, (s, r) => s + r.remaining);
    return ErpPage(
      title: 'الفواتير غير المسددة',
      subtitle: '${fmtQty(_visible.length)} فاتورة — المتبقي ${fmtMoney(total)} '
          '(التسديد العام يُخصم من الأقدم أولاً، وتعديل الفاتورة من فاتورته)',
      icon: Icons.receipt_outlined,
      actions: exportActions(context, title: 'الفواتير غير المسددة', headers: () => _headers, rows: () => _data),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: SearchBox(hint: 'بحث باسم العميل أو رقم الفاتورة', onChanged: (v) => setState(() => _q = v.trim())),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _visible.isEmpty
                    ? const EmptyState('لا توجد فواتير آجلة غير مسددة', icon: Icons.task_alt)
                    : SimpleTable(headers: _headers, rows: _data, numericColumns: const {3, 4, 5, 6}),
          ),
        ),
      ]),
    );
  }
}

// ═══════════════════════════ المتجاوزون لسقف الدين ═══════════════════════════

class OverLimitScreen extends StatefulWidget {
  const OverLimitScreen({super.key});
  @override
  State<OverLimitScreen> createState() => _OverLimitScreenState();
}

class _OverLimitScreenState extends State<OverLimitScreen> {
  List<Map<String, Object?>> _rows = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await DebtAnalytics().overCreditLimit();
      if (!mounted) return;
      setState(() {
        _rows = r;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalOver = _rows.fold(0.0, (s, r) => s + d0(r['balance']) - d0(r['credit_limit']));
    return ErpPage(
      title: 'المتجاوزون لسقف الدين',
      subtitle: _loading ? '…' : '${fmtQty(_rows.length)} عميل — مجموع التجاوز ${fmtMoney(totalOver)}',
      icon: Icons.block,
      actions: exportActions(context,
          title: 'المتجاوزون لسقف الدين',
          headers: () => ['العميل', 'الهاتف', 'الرصيد', 'السقف', 'التجاوز'],
          rows: () => [
                for (final r in _rows)
                  [
                    '${r['name']}',
                    '${r['phone'] ?? ''}',
                    fmtMoney(d0(r['balance'])),
                    fmtMoney(d0(r['credit_limit'])),
                    fmtMoney(d0(r['balance']) - d0(r['credit_limit'])),
                  ],
              ]),
      body: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        child: _loading
            ? const Center(key: ValueKey('l'), child: CircularProgressIndicator())
            : _error != null
                ? EmptyState('تعذّر التحميل:\n$_error', key: const ValueKey('e'), icon: Icons.error_outline)
                : _rows.isEmpty
                    ? const EmptyState('لا يوجد عميل تجاوز سقفه',
                        key: ValueKey('0'), icon: Icons.verified_user_outlined)
                    : RefreshIndicator(
                        key: const ValueKey('list'),
                        onRefresh: _load,
                        child: ListView.builder(
                          padding: const EdgeInsets.all(8),
                          itemCount: _rows.length,
                          itemBuilder: (_, i) {
                            final r = _rows[i];
                            final over = d0(r['balance']) - d0(r['credit_limit']);
                            return Semantics(
                              button: true,
                              label: '${r['name']}، تجاوز السقف بمبلغ ${fmtMoney(over)}',
                              child: Card(
                                elevation: 0,
                                margin: const EdgeInsets.symmetric(vertical: 4),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(16),
                                    side: const BorderSide(color: ErpColors.border)),
                                clipBehavior: Clip.antiAlias,
                                child: ListTile(
                                  leading: const CircleAvatar(
                                      backgroundColor: Color(0x1FB91C1C),
                                      child: Icon(Icons.warning_amber, color: ErpColors.red)),
                                  title: Text('${r['name']}'),
                                  subtitle: Text(
                                      'الرصيد ${fmtMoney(d0(r['balance']))} • السقف ${fmtMoney(d0(r['credit_limit']))}'),
                                  trailing: Text('+${fmtMoney(over)}',
                                      style: const TextStyle(color: ErpColors.red, fontWeight: FontWeight.bold)),
                                  // بعد الرجوع من بطاقة العميل قد يكون سدّد أو تغيّر سقفه
                                  onTap: () => Navigator.push(context,
                                          MaterialPageRoute(builder: (_) => CustomerCardScreen(customerId: r['id'] as int)))
                                      .then((_) => _load()),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
      ),
    );
  }
}
