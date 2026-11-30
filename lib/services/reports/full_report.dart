// lib/services/reports/full_report.dart
//
// 📑 «التقرير الشامل» — صورة كاملة للمتجر من الفواتير لأي فترة، بجمل مفهومة
// وجداول قليلة وقائمة «ماذا أفعل الآن» في آخره.
//
// • للقراءة فقط: لا يغيّر أي فاتورة أو رصيد أو مادة.
// • قواعد ثابتة على بياناتك (لا ذكاء اصطناعي ولا إنترنت): الأرقام نفسها تعطي الجمل نفسها.
// • المبيعات والربح من المحرك الموحّد [SalesFacts] (نفس أرقام باقي التقارير)،
//   وأعمار الديون من [DebtAnalytics] (الأقدم يُسدَّد أولاً)، فلا يختلف رقم بين شاشتين.
// • الشاشة وملف PDF يرسمان الشيء نفسه: [FullReport] قائمة أقسام وكتل جاهزة.
//
// الحساب على مرحلتين: [FullReportData.load] يقرأ القاعدة، و[FullReport.compose]
// حساب خالص (يُختبر بلا قاعدة).

import 'dart:math';

import 'package:intl/intl.dart' show NumberFormat;
import 'package:sqflite/sqflite.dart';

import '../../erp/debts/debt_analytics.dart';
import '../../erp/erp_common.dart' show erpDb;
import '../database/business/customer_name_rule.dart';
import '../customer_name_clean.dart';
import '../debt_return_service.dart';
import '../reports_service.dart';

// ═══════════════════════════ نموذج التقرير (ما يُرسم) ═══════════════════════════

sealed class FrBlock {
  const FrBlock();
}

/// فقرة. [muted] = ملاحظة جانبية بخط أهدأ.
class FrText extends FrBlock {
  const FrText(this.text, {this.muted = false});
  final String text;
  final bool muted;
}

class FrBullets extends FrBlock {
  const FrBullets(this.items);
  final List<String> items;
}

/// جدول. العمود الأول نص، والباقي أرقام غالباً.
class FrTable extends FrBlock {
  const FrTable(this.headers, this.rows);
  final List<String> headers;
  final List<List<String>> rows;
}

class FrChecklist extends FrBlock {
  const FrChecklist(this.items);
  final List<String> items;
}

class FrSection {
  const FrSection(this.title, this.blocks, {this.lead});
  final String title;

  /// الجملة الأهم في القسم — تُعرض أولاً وبخط أوضح.
  final String? lead;
  final List<FrBlock> blocks;
}

class FullReport {
  const FullReport({
    required this.title,
    required this.period,
    required this.headline,
    required this.kpis,
    required this.sections,
    required this.empty,
  });
  final String title;
  final String period;
  final String headline;

  /// (العنوان، القيمة) — أرقام الصفحة الأولى.
  final List<(String, String)> kpis;
  final List<FrSection> sections;
  final bool empty;

  // ───────────────────────── الحساب ─────────────────────────

  static FullReport compose(FullReportData d) => _Composer(d).build();
}

// ═══════════════════════════ المدخلات ═══════════════════════════

class FrDebtor {
  const FrDebtor(this.customerId, this.name, this.balance, this.oldest, this.lastPayment, this.buckets);
  final int customerId;
  final String name;
  final double balance;
  final DateTime? oldest;
  final DateTime? lastPayment;

  /// 13 فترة × 30 يوماً (الأخيرة: 360 يوماً فأكثر).
  final List<double> buckets;
}

class FrHeld {
  const FrHeld(this.count, this.total, this.oldest);
  final int count;
  final double total;
  final DateTime? oldest;
}

/// كل ما يحتاجه التقرير، مقروءاً من القاعدة.
class FullReportData {
  FullReportData({
    required this.from,
    required this.to,
    required this.today,
    required this.facts,
    this.firstInvoice = const {},
    this.debtors = const [],
    this.collectedByMonth = const {},
    this.manualDebtByMonth = const {},
    this.installerOf = const {},
    this.productNames = const [],
    this.productsWithoutCost = 0,
    this.costlessLines = 0,
    this.costlessRevenue = 0,
    this.customerNames = const [],
    this.deletedCustomerInvoices = const [],
    this.held = const FrHeld(0, 0, null),
    this.purchaseInvoices,
    this.purchaseSuppliers = 0,
  });

  final DateTime from;
  final DateTime to;
  final DateTime today;
  final SalesFacts facts;

  /// أول فاتورة في عمر كل زبون (كل السنوات) — لمعرفة الزبون الجديد.
  final Map<int, DateTime> firstInvoice;
  final List<FrDebtor> debtors;

  /// yyyy-MM ⇐ ما حُصّل (تسديدات، بلا «دين راجع») / ديون يدوية.
  final Map<String, double> collectedByMonth;
  final Map<String, double> manualDebtByMonth;

  /// رقم الفاتورة ⇐ اسم الفني.
  final Map<int, String> installerOf;

  /// أسماء بطاقات المواد (غير المحذوفة).
  final List<String> productNames;
  final int productsWithoutCost;
  final int costlessLines;
  final double costlessRevenue;

  /// أسماء الزبائن (غير المحذوفين).
  final List<String> customerNames;

  /// فواتير الفترة لزبائن حُذفت سجلاتهم: (رقم، آجلة؟، المتبقي).
  final List<(int, bool, double)> deletedCustomerInvoices;
  final FrHeld held;

  /// null = لا يوجد جدول مشتريات.
  final int? purchaseInvoices;
  final int purchaseSuppliers;

  /// تاريخ المقارنة: نهاية الفترة، أو اليوم إن لم تنتهِ.
  DateTime get ref {
    final t = DateTime(today.year, today.month, today.day);
    final e = DateTime(to.year, to.month, to.day);
    return e.isAfter(t) ? t : e;
  }

  // ───────────────────────── القراءة من القاعدة ─────────────────────────

  static const _valid = "COALESCE(NULLIF(TRIM(i.status), ''), 'محفوظة') = 'محفوظة' AND COALESCE(i.is_deleted, 0) = 0";

  static Future<FullReportData> load({required DateTime from, required DateTime to, String source = ReportSource.all}) async {
    final rs = ReportsService()..reportSourceFilter = source;
    final facts = await rs.loadFacts(from: from, to: to);
    final db = await erpDb();
    final today = DateTime.now();
    final d0 = SalesFacts.day(from), d1 = SalesFacts.day(to);

    Future<T> safe<T>(Future<T> Function() f, T fallback) async {
      try {
        return await f();
      } catch (_) {
        return fallback;
      }
    }

    final firstInvoice = await safe(() async {
      final rows = await db.rawQuery('''
        SELECT i.customer_id AS c, MIN(substr(i.invoice_date, 1, 10)) AS d FROM invoices i
        WHERE $_valid AND i.customer_id IS NOT NULL AND i.customer_id > 0 GROUP BY i.customer_id''');
      return {
        for (final r in rows)
          if (DateTime.tryParse('${r['d']}') != null) (r['c'] as num).toInt(): DateTime.parse('${r['d']}'),
      };
    }, const <int, DateTime>{});

    final ref = to.isAfter(today) ? today : to;
    final isRet = await safe(() => DebtReturnService.isReturnSqlFull(db, 't'), DebtReturnService.isReturnSql('t'));

    final debtors = await safe(() async {
      final aging = await DebtAnalytics().customerAging(asOf: ref, periodDays: 30, periods: 13);
      final pays = await db.rawQuery('''
        SELECT t.customer_id AS c, MAX(substr(t.transaction_date, 1, 10)) AS d FROM transactions t
        WHERE t.transaction_type = 'manual_payment' AND t.amount_changed < 0 AND COALESCE(t.is_deleted, 0) = 0
          AND substr(t.transaction_date, 1, 10) <= ? AND NOT $isRet
        GROUP BY t.customer_id''', [SalesFacts.day(ref)]);
      final last = {for (final r in pays) (r['c'] as num).toInt(): DateTime.tryParse('${r['d']}')};
      return [
        for (final a in aging)
          if (a.balance > 0.5) FrDebtor(a.partyId, a.name, a.balance, a.oldestDate, last[a.partyId], a.buckets),
      ];
    }, const <FrDebtor>[]);

    final (collected, manualDebt) = await safe(() async {
      final rows = await db.rawQuery('''
        SELECT substr(t.transaction_date, 1, 7) AS m,
          COALESCE(SUM(CASE WHEN t.transaction_type = 'manual_payment' AND NOT $isRet THEN -t.amount_changed ELSE 0 END), 0) AS paid,
          COALESCE(SUM(CASE WHEN t.transaction_type IN ('manual_debt', 'opening_balance') AND NOT $isRet THEN t.amount_changed ELSE 0 END), 0) AS debt
        FROM transactions t
        WHERE substr(t.transaction_date, 1, 10) >= ? AND substr(t.transaction_date, 1, 10) <= ?
          AND t.invoice_id IS NULL AND COALESCE(t.is_deleted, 0) = 0
          AND t.transaction_type IN ('manual_debt', 'opening_balance', 'manual_payment')
        GROUP BY substr(t.transaction_date, 1, 7)''', [d0, d1]);
      return (
        {for (final r in rows) '${r['m']}': (r['paid'] as num?)?.toDouble() ?? 0.0},
        {for (final r in rows) '${r['m']}': (r['debt'] as num?)?.toDouble() ?? 0.0},
      );
    }, (const <String, double>{}, const <String, double>{}));

    final installerOf = await safe(() async {
      final rows = await db.rawQuery('''
        SELECT i.id, COALESCE(NULLIF(TRIM(i.installer_name), ''), ins.name) AS n FROM invoices i
        LEFT JOIN installers ins ON ins.id = i.installer_id
        WHERE $_valid AND substr(i.invoice_date, 1, 10) >= ? AND substr(i.invoice_date, 1, 10) <= ?
          AND (i.installer_id IS NOT NULL OR TRIM(COALESCE(i.installer_name, '')) <> '')''', [d0, d1]);
      return {
        for (final r in rows)
          if ('${r['n'] ?? ''}'.trim().isNotEmpty) (r['id'] as num).toInt(): '${r['n']}'.trim(),
      };
    }, const <int, String>{});

    final (productNames, noCost) = await safe(() async {
      final rows = await db.rawQuery(
          'SELECT name, cost_price, unit_costs FROM products WHERE COALESCE(is_deleted, 0) = 0');
      var n = 0;
      for (final r in rows) {
        final uc = '${r['unit_costs'] ?? ''}';
        if (((r['cost_price'] as num?) ?? 0) <= 0 && !RegExp(r'[1-9]').hasMatch(uc)) n++;
      }
      return ([for (final r in rows) '${r['name'] ?? ''}'], n);
    }, (const <String>[], 0));

    final (costlessLines, costlessRevenue) = await safe(() async {
      final r = await db.rawQuery('''
        SELECT COUNT(*) AS n, COALESCE(SUM(ii.item_total), 0) AS t
        FROM invoice_items ii JOIN invoices i ON i.id = ii.invoice_id
        LEFT JOIN (SELECT name, MIN(id) AS id FROM products GROUP BY name) pn ON pn.name = ii.product_name
        LEFT JOIN products p ON p.id = COALESCE(pn.id, ii.product_id)
        WHERE $_valid AND substr(i.invoice_date, 1, 10) >= ? AND substr(i.invoice_date, 1, 10) <= ?
          AND ii.item_total > 0 AND COALESCE(ii.actual_cost_price, 0) <= 0
          AND COALESCE(p.cost_price, 0) <= 0''', [d0, d1]);
      return ((r.first['n'] as num?)?.toInt() ?? 0, (r.first['t'] as num?)?.toDouble() ?? 0.0);
    }, (0, 0.0));

    final customerNames = await safe(() async {
      final rows = await db.rawQuery('SELECT name FROM customers WHERE COALESCE(is_deleted, 0) = 0');
      return [for (final r in rows) '${r['name'] ?? ''}'];
    }, const <String>[]);

    final deleted = await safe(() async {
      final rows = await db.rawQuery('''
        SELECT i.id, i.payment_type AS pt, COALESCE(i.total_amount, 0) - COALESCE(i.return_amount, 0)
               - COALESCE(i.amount_paid_on_invoice, 0) AS rest
        FROM invoices i LEFT JOIN customers c ON c.id = i.customer_id
        WHERE $_valid AND i.customer_id IS NOT NULL AND i.customer_id > 0
          AND (c.id IS NULL OR COALESCE(c.is_deleted, 0) = 1)
          AND substr(i.invoice_date, 1, 10) >= ? AND substr(i.invoice_date, 1, 10) <= ?''', [d0, d1]);
      return [
        for (final r in rows)
          ((r['id'] as num).toInt(), '${r['pt'] ?? ''}' != 'نقد', max(0.0, (r['rest'] as num?)?.toDouble() ?? 0.0)),
      ];
    }, const <(int, bool, double)>[]);

    final held = await safe(() async {
      final r = await db.rawQuery('''
        SELECT COUNT(*) AS n, COALESCE(SUM(total_amount), 0) AS t, MIN(substr(invoice_date, 1, 10)) AS d
        FROM invoices WHERE status = 'معلقة' AND COALESCE(is_deleted, 0) = 0''');
      return FrHeld((r.first['n'] as num?)?.toInt() ?? 0, (r.first['t'] as num?)?.toDouble() ?? 0.0,
          DateTime.tryParse('${r.first['d']}'));
    }, const FrHeld(0, 0, null));

    final (purchases, suppliers) = await safe<(int?, int)>(() async {
      final r = await db.rawQuery('''
        SELECT COUNT(*) AS n, COUNT(DISTINCT supplier_id) AS s FROM purchase_invoices
        WHERE substr(date, 1, 10) >= ? AND substr(date, 1, 10) <= ?''', [d0, d1]);
      return ((r.first['n'] as num?)?.toInt() ?? 0, (r.first['s'] as num?)?.toInt() ?? 0);
    }, (null, 0));

    return FullReportData(
      from: from,
      to: to,
      today: today,
      facts: facts,
      firstInvoice: firstInvoice,
      debtors: debtors,
      collectedByMonth: collected,
      manualDebtByMonth: manualDebt,
      installerOf: installerOf,
      productNames: productNames,
      productsWithoutCost: noCost,
      costlessLines: costlessLines,
      costlessRevenue: costlessRevenue,
      customerNames: customerNames,
      deletedCustomerInvoices: deleted,
      held: held,
      purchaseInvoices: purchases,
      purchaseSuppliers: suppliers,
    );
  }
}

// ═══════════════════════════ الحساب الخالص ═══════════════════════════

/// أسماء تعني «زبون بلا اسم» — لا تُعدّ زبوناً واحداً له مئات الفواتير.
const _walkIn = {'بدون اسم', 'نقدي', 'زبون نقدي', 'عميل نقدي', 'زبون', 'عميل', 'cash'};

bool frIsWalkIn(String name) => _walkIn.contains(name.trim().toLowerCase());

/// شهر بالأرقام: «شهر 1 / 2026».
String frMonth(String ym) {
  final p = ym.split('-');
  if (p.length < 2) return ym;
  return 'شهر ${int.tryParse(p[1]) ?? p[1]} / ${p[0]}';
}

String frDate(DateTime? d) =>
    d == null ? '—' : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String frPct(num v) => '${v.toStringAsFixed(1)}%';

const _weekdays = {6: 'السبت', 7: 'الأحد', 1: 'الاثنين', 2: 'الثلاثاء', 3: 'الأربعاء', 4: 'الخميس', 5: 'الجمعة'};

/// وحدة عرض المبالغ في التقرير كله (مليون / ألف / دينار) حسب حجم المبيعات.
class FrMoney {
  FrMoney(double scale)
      : div = scale >= 20e6 ? 1e6 : (scale >= 20e3 ? 1e3 : 1),
        unit = scale >= 20e6 ? 'مليون' : (scale >= 20e3 ? 'ألف' : 'دينار');
  final double div;
  final String unit;
  static final _int = NumberFormat('#,##0', 'en_US');
  static final _one = NumberFormat('#,##0.0', 'en_US');

  /// رقم بلا وحدة (للجداول — الوحدة في رأس العمود).
  /// 132.1 / 804 / 1,347 — كسر عشري واحد تحت الألف، بلا «.0» زائدة.
  String n(num v) {
    if (div == 1) return _int.format(v);
    final x = v / div;
    if (x.abs() >= 1000) return _int.format(x);
    final s = _one.format(x);
    return s == '-0.0' ? '0' : (s.endsWith('.0') ? s.substring(0, s.length - 2) : s);
  }

  /// رقم مع الوحدة (للجمل).
  String s(num v) => div == 1 ? '${_int.format(v)} دينار' : '${n(v)} $unit';

  /// رأس عمود: «المبيعات (مليون)».
  String h(String label) => '$label ($unit)';

  /// مبلغ صغير بالدينار مهما كانت الوحدة (سعر قطعة، أكبر خصم).
  static String exact(num v) => _int.format(v);
}

class _Cust {
  _Cust(this.key, this.id, this.name);
  final String key;
  final int? id;
  final String name;
  final List<DateTime> dates = [];
  double sales = 0;
  double profit = 0;
}

class _Composer {
  _Composer(this.d)
      : f = d.facts,
        t = d.facts.totals();
  final FullReportData d;
  final SalesFacts f;
  final SalesTotals t;
  late final FrMoney m = FrMoney(t.netSales.abs());

  double share(double part, double whole) => whole.abs() < 1e-9 ? 0 : part / whole * 100;

  FullReport build() {
    final period = 'من ${frDate(d.from)} إلى ${frDate(d.to)}';
    if (t.isEmpty) {
      return FullReport(
        title: 'تقرير متجري — صورة كاملة من الفواتير',
        period: period,
        headline: 'لا توجد فواتير محفوظة في هذه الفترة.',
        kpis: const [],
        sections: const [],
        empty: true,
      );
    }
    final debtTotal = d.debtors.fold(0.0, (s, x) => s + x.balance);
    final headline = StringBuffer('بعت بـ ${m.s(t.netSales)} ')
      ..write('في هذه الفترة (${t.invoiceCount} فاتورة)، وربحت منها نحو ${m.s(t.profit)} (${frPct(t.margin)}).');
    if (debtTotal > t.profit && t.profit > 0) {
      headline.write(' لكن مالك المتروك عند الناس (${m.s(debtTotal)}) أكبر من ربحك في الفترة كلها.');
    }

    final cust = _customers();
    final sections = <FrSection>[
      _summary(cust, debtTotal),
      _months(),
      _products(),
      _customersSection(cust),
      _debts(debtTotal),
      _times(),
      _extras(),
      _records(),
    ].where((s) => s.blocks.isNotEmpty || s.lead != null).toList();
    sections.add(_actions(cust));

    return FullReport(
      title: 'تقرير متجري — صورة كاملة من الفواتير',
      period: period,
      headline: headline.toString(),
      kpis: [
        ('صافي المبيعات', m.s(t.netSales)),
        ('الربح', m.s(t.profit)),
        ('هامش الربح', frPct(t.margin)),
        ('الفواتير', '${t.invoiceCount}'),
        ('الديون عند الناس', m.s(debtTotal)),
      ],
      sections: sections.where((s) => s.blocks.isNotEmpty || s.lead != null).toList(),
      empty: false,
    );
  }

  // ───────────────────────── الزبائن (يُستعمل في أكثر من قسم) ─────────────────────────

  Map<String, _Cust> _customers() {
    final map = <String, _Cust>{};
    for (final i in f.invoices) {
      if (frIsWalkIn(i.customerName)) continue;
      final key = i.customerId != null && i.customerId! > 0 ? 'id:${i.customerId}' : 'n:${i.customerName}';
      final c = map.putIfAbsent(key, () => _Cust(key, i.customerId, i.customerName));
      c.dates.add(i.date);
      c.sales += i.netSales;
      c.profit += i.profit;
    }
    for (final c in map.values) {
      c.dates.sort();
    }
    return map;
  }

  // ───────────────────────── 1) الخلاصة ─────────────────────────

  late final Map<String, SalesTotals> _byMonth = f.byMonth();
  late final List<String> _monthKeys = (_byMonth.keys.toList()..sort());

  bool _fullMonth(String ym) {
    final p = ym.split('-');
    final y = int.parse(p[0]), mo = int.parse(p[1]);
    final first = DateTime(y, mo, 1), last = DateTime(y, mo + 1, 0);
    return !first.isBefore(DateTime(d.from.year, d.from.month, d.from.day)) &&
        !last.isAfter(DateTime(d.to.year, d.to.month, d.to.day)) &&
        !last.isAfter(d.ref);
  }

  late final List<_Cat> _cats = _categories();

  FrSection _summary(Map<String, _Cust> cust, double debtTotal) {
    final out = <String>[];
    // النمو: أول 3 أشهر كاملة مقابل آخر 3 أشهر كاملة
    final full = _monthKeys.where(_fullMonth).toList();
    if (full.length >= 6) {
      double avg(Iterable<String> ks) => ks.fold(0.0, (s, k) => s + _byMonth[k]!.netSales) / ks.length;
      final a = avg(full.take(3)), b = avg(full.skip(full.length - 3));
      final change = share(b - a, a);
      final verdict = change >= 10 ? 'النمو قوي' : (change <= -10 ? 'المبيعات تتراجع' : 'المبيعات ثابتة تقريباً');
      out.add('$verdict. متوسط المبيعات ${m.s(a)} شهرياً في ${frMonth(full.first)} – ${frMonth(full[2])}، '
          'و ${m.s(b)} في ${frMonth(full[full.length - 3])} – ${frMonth(full.last)}.');
    }
    if (_cats.isNotEmpty) {
      final c = _cats.first;
      final ps = share(c.profit, t.profit), ss = share(c.sales, t.netSales);
      out.add(ps < ss * 0.6
          ? '«${c.name}» ${frPct(ss)} من المبيعات، و ${frPct(ps)} فقط من الربح (هامش ${frPct(c.margin)}).'
          : '«${c.name}» أكبر ما تبيع: ${frPct(ss)} من المبيعات و ${frPct(ps)} من الربح (هامش ${frPct(c.margin)}).');
    }
    final big = cust.values.where((c) => c.dates.length >= 11).toList();
    if (big.isNotEmpty) {
      final s = big.fold(0.0, (a, c) => a + c.sales), p = big.fold(0.0, (a, c) => a + c.profit);
      out.add('${big.length} زبوناً (11 فاتورة فأكثر) جلبوا ${frPct(share(s, t.netSales))} من المبيعات '
          'و ${frPct(share(p, t.profit))} من الربح.');
    }
    if (debtTotal > 0) {
      final old = _debtOlderThan(90);
      final silent = _silentDebtors();
      out.add('الديون ${m.s(debtTotal)} عند ${d.debtors.length} زبوناً. منها ${m.s(old)} أقدم من 90 يوماً'
          '${silent.isEmpty ? '' : '، و ${silent.length} زبوناً لم يدفعوا شيئاً منذ 90 يوماً (${m.s(silent.fold(0.0, (s, x) => s + x.balance))})'}.');
    }
    final (newOnes, back) = _retention(cust);
    final lapsed = _lapsed(cust);
    if (newOnes >= 10 || lapsed.isNotEmpty) {
      out.add([
        if (newOnes >= 10) '${frPct(share(back, newOnes))} من الزبائن الجدد اشتروا مرة ثانية خلال 90 يوماً',
        if (lapsed.isNotEmpty) '${lapsed.length} زبوناً معتاداً انقطعوا',
      ].join('، و ') +
          '.');
    }
    return FrSection('الخلاصة', [
      if (out.isNotEmpty) FrBullets(out),
      FrText(
          'الربح محسوب بالكلفة المسجلة لكل سطر، كما في باقي التقارير.'
          '${d.costlessLines > 0 ? ' ${d.costlessLines} سطراً بلا كلفة (${frPct(share(d.costlessRevenue, t.netSales))} من المبيعات) ربحها تقديري.' : ''}',
          muted: true),
    ]);
  }

  // ───────────────────────── 2) شهراً بشهر ─────────────────────────

  FrSection _months() {
    if (_monthKeys.isEmpty) return const FrSection('', []);
    final rows = <List<String>>[];
    String? jumpText;
    var bestJump = 0.0;
    double? lo, hi;
    for (var i = 0; i < _monthKeys.length; i++) {
      final k = _monthKeys[i];
      final s = _byMonth[k]!;
      final partial = !_fullMonth(k);
      rows.add([
        '${frMonth(k)}${partial ? ' (جزء)' : ''}',
        m.n(s.netSales),
        m.n(s.profit),
        frPct(s.margin),
        '${s.invoiceCount}',
      ]);
      if (!partial) {
        lo = lo == null ? s.margin : min(lo, s.margin);
        hi = hi == null ? s.margin : max(hi, s.margin);
      }
      if (i > 0 && !partial && _fullMonth(_monthKeys[i - 1])) {
        final prev = _byMonth[_monthKeys[i - 1]]!.netSales;
        final jump = s.netSales - prev;
        if (prev > 0 && jump > bestJump && jump / prev >= 0.2) {
          bestJump = jump;
          jumpText = 'أكبر قفزة في ${frMonth(k)} (من ${m.s(prev)} إلى ${m.s(s.netSales)}).';
        }
      }
    }
    final notes = <String>[
      if (jumpText != null) jumpText,
      if (lo != null && hi != null && _monthKeys.length > 1) 'هامش الربح الشهري بين ${frPct(lo)} و ${frPct(hi)}.',
    ];
    // الشهر الجاري: تقدير نهايته بنفس الوتيرة
    final last = _monthKeys.last;
    final r = d.ref;
    if (!_fullMonth(last) && last == SalesFacts.monthKey(r) && r.day >= 7) {
      final days = DateTime(r.year, r.month + 1, 0).day;
      final est = _byMonth[last]!.netSales / r.day * days;
      notes.add('إن استمر ${frMonth(last)} على وتيرته فسينتهي قرب ${m.s(est)} [تقدير].');
    }
    return FrSection('المبيعات والربح شهراً بشهر', [
      FrTable(['الشهر', m.h('المبيعات'), m.h('الربح'), 'الهامش', 'الفواتير'], rows),
    ], lead: notes.isEmpty ? null : notes.join(' '));
  }

  // ───────────────────────── 3) المواد ─────────────────────────

  late final List<ProductAgg> _prods = (f.byProduct()..sort((a, b) => b.netRevenue.compareTo(a.netRevenue)));

  List<_Cat> _categories() {
    final map = <String, _Cat>{};
    for (final p in _prods) {
      final w = p.name.trim().split(RegExp(r'\s+')).first;
      if (w.isEmpty) continue;
      final c = map.putIfAbsent(w, () => _Cat(w));
      c.sales += p.netRevenue;
      c.profit += p.profit;
    }
    return map.values.toList()..sort((a, b) => b.sales.compareTo(a.sales));
  }

  /// أسطر البيع الحقيقية (بلا تسويات).
  Iterable<SalesItemFact> get _lines => f.invoices.expand((i) => i.items).where((x) => x.kind == SalesItemKind.sale);

  FrSection _products() {
    if (_prods.isEmpty) return const FrSection('', []);
    final blocks = <FrBlock>[];
    final total = _prods.fold(0.0, (s, p) => s + max(0.0, p.netRevenue));
    var acc = 0.0, n80 = 0;
    for (final p in _prods) {
      if (acc >= total * 0.8) break;
      acc += max(0.0, p.netRevenue);
      n80++;
    }
    final top10 = _prods.take(10).fold(0.0, (s, p) => s + p.netRevenue);
    final lead = 'ما يبيع أكثر ليس بالضرورة ما يربحك أكثر. $n80 مادة من أصل ${_prods.length} تصنع 80% من مبيعاتك، '
        'وأول ${min(10, _prods.length)} مواد وحدها ${frPct(share(top10, total))}.';

    if (_cats.length >= 3) {
      blocks.add(const FrText('حسب نوع المادة (أول كلمة من اسمها):'));
      blocks.add(FrTable(['النوع', m.h('المبيعات'), 'من مبيعاتك', 'من ربحك', 'هامش الربح'], [
        for (final c in _cats.take(10))
          [c.name, m.n(c.sales), frPct(share(c.sales, t.netSales)), frPct(share(c.profit, t.profit)), frPct(c.margin)],
      ]));
    }
    blocks.add(const FrText('المواد الأكثر مبيعاً:'));
    blocks.add(FrTable(['المادة', m.h('المبيعات'), m.h('الربح'), 'الهامش', 'فواتير'], [
      for (final p in _prods.take(8)) [p.name, m.n(p.netRevenue), m.n(p.profit), frPct(p.margin), '${p.invoiceCount}'],
    ]));
    // مادة بمبيعات أقل بكثير وربح مقارب للأولى
    final first = _prods.first;
    final byProfit = [..._prods]..sort((a, b) => b.profit.compareTo(a.profit));
    for (final p in byProfit.take(20)) {
      if (p == first || first.netRevenue <= 0) continue;
      if (p.profit >= first.profit * 0.8 && p.netRevenue <= first.netRevenue * 0.5) {
        blocks.add(FrText('«${p.name}» باع بـ ${frPct(share(p.netRevenue, first.netRevenue))} من مبيعات «${first.name}» '
            'وربحك منه ${p.profit >= first.profit ? 'أكثر' : 'تقريباً مثله'}.'));
        break;
      }
    }
    // مواد صغيرة عالية الهامش تُطلب كثيراً
    final minInv = max(10, (t.invoiceCount * 0.03).round());
    final gems = _prods.where((p) => p.margin >= 40 && p.invoiceCount >= minInv && p.netRevenue > 0).toList()
      ..sort((a, b) => b.invoiceCount.compareTo(a.invoiceCount));
    if (gems.isNotEmpty) {
      blocks.add(FrText('مواد بهامش عالٍ وتُطلب كثيراً: '
          '${gems.take(5).map((p) => '${p.name} (${frPct(p.margin)}، ${p.invoiceCount} فاتورة)').join('، ')}. '
          'هذه لا يجب أن تنفد من الرف.'));
    }
    // توقف بيعها
    final stopped = _stopped();
    if (stopped.isNotEmpty) {
      blocks.add(FrText('مواد توقف بيعها: ${stopped.length} مادة بِيعت في 5 فواتير فأكثر ثم لم تُبع منذ 60 يوماً. أهمها:'));
      blocks.add(FrBullets([
        for (final p in stopped.take(5))
          '${p.name}: ${p.invoiceCount} فاتورة (${m.s(p.netRevenue)})، آخر بيع ${frDate(p.lastSale)}.',
      ]));
    }
    // البيع تحت الكلفة (بلا الأسطر التي كلفتها بوحدة خاطئة غالباً)
    var below = 0, loss = 0.0;
    for (final x in _lines) {
      if (x.revenue > 0 && x.cost > x.revenue + 0.5 && x.cost <= x.revenue * 3) {
        below++;
        loss += x.cost - x.revenue;
      }
    }
    if (below > 0) blocks.add(FrText('البيع تحت الكلفة: $below سطراً في الفترة، بخسارة ${m.s(loss)}.'));
    return FrSection('المواد: ما يبيع وما يربح وما توقف', blocks, lead: lead);
  }

  List<ProductAgg> _stopped() {
    final cut = d.ref.subtract(const Duration(days: 60));
    final out = _prods.where((p) => p.invoiceCount >= 5 && p.lastSale != null && p.lastSale!.isBefore(cut)).toList()
      ..sort((a, b) => b.netRevenue.compareTo(a.netRevenue));
    return out;
  }

  // ───────────────────────── 4) الزبائن ─────────────────────────

  (int, int) _retention(Map<String, _Cust> cust) {
    final cut = d.ref.subtract(const Duration(days: 90));
    var newOnes = 0, back = 0;
    for (final c in cust.values) {
      if (c.id == null || c.id! <= 0 || c.dates.isEmpty) continue;
      final first = d.firstInvoice[c.id];
      if (first == null) continue;
      final f0 = DateTime(first.year, first.month, first.day);
      final firstHere = DateTime(c.dates.first.year, c.dates.first.month, c.dates.first.day);
      if (f0 != firstHere || f0.isAfter(cut)) continue; // ليس جديداً في الفترة، أو لم تمرّ 90 يوماً بعد
      newOnes++;
      if (c.dates.any((x) => x.isAfter(c.dates.first.add(const Duration(hours: 12))) &&
          !x.isAfter(c.dates.first.add(const Duration(days: 90))))) {
        back++;
      }
    }
    return (newOnes, back);
  }

  /// زبائن معتادون (4 فواتير فأكثر، كل شهر أو أقل) غابوا أكثر من 60 يوماً وأكثر من 3 أضعاف عادتهم.
  List<(_Cust, int, int)> _lapsed(Map<String, _Cust> cust) {
    final out = <(_Cust, int, int)>[];
    for (final c in cust.values) {
      if (c.dates.length < 4) continue;
      final span = c.dates.last.difference(c.dates.first).inDays;
      final gap = (span / (c.dates.length - 1)).round();
      if (gap > 31 || gap < 1) continue;
      final away = d.ref.difference(DateTime(c.dates.last.year, c.dates.last.month, c.dates.last.day)).inDays;
      if (away > max(60, gap * 3)) out.add((c, gap, away));
    }
    out.sort((a, b) => b.$1.sales.compareTo(a.$1.sales));
    return out;
  }

  FrSection _customersSection(Map<String, _Cust> cust) {
    if (cust.isEmpty) return const FrSection('', []);
    final blocks = <FrBlock>[];
    final segs = <(String, bool Function(int))>[
      ('فاتورة واحدة', (n) => n == 1),
      ('2–3 فواتير', (n) => n >= 2 && n <= 3),
      ('4–10 فواتير', (n) => n >= 4 && n <= 10),
      ('11 فاتورة فأكثر', (n) => n >= 11),
    ];
    final rows = <List<String>>[];
    final margins = <double>[];
    for (final (label, test) in segs) {
      final g = cust.values.where((c) => test(c.dates.length)).toList();
      final s = g.fold(0.0, (a, c) => a + c.sales), p = g.fold(0.0, (a, c) => a + c.profit);
      margins.add(share(p, s));
      if (g.isEmpty) continue;
      rows.add([label, '${g.length}', frPct(share(s, t.netSales)), frPct(share(p, t.profit)), frPct(share(p, s))]);
    }
    final walk = f.invoices.where((i) => frIsWalkIn(i.customerName)).fold(0.0, (s, i) => s + i.netSales);
    var lead = 'اشترى منك ${cust.length} زبوناً باسم في هذه الفترة.';
    if (margins.first > margins.last + 2 && cust.values.any((c) => c.dates.length >= 11)) {
      lead += ' الزبون العابر يترك هامشاً أعلى من الزبون الدائم (${frPct(margins.first)} مقابل ${frPct(margins.last)}).';
    }
    blocks.add(const FrText('الزبائن حسب عدد فواتيرهم:'));
    blocks.add(FrTable(['الفئة', 'العدد', 'من مبيعاتك', 'من ربحك', 'هامش الربح'], rows));
    if (walk > 0) blocks.add(FrText('فواتير بلا اسم زبون: ${frPct(share(walk, t.netSales))} من المبيعات (غير محسوبة أعلاه).', muted: true));

    final top = cust.values.toList()..sort((a, b) => b.sales.compareTo(a.sales));
    blocks.add(const FrText('أكبر الزبائن:'));
    blocks.add(FrTable(['الزبون', m.h('المشتريات'), m.h('ربحك منه'), 'الهامش', 'فواتير'], [
      for (final c in top.take(8)) [c.name, m.n(c.sales), m.n(c.profit), frPct(share(c.profit, c.sales)), '${c.dates.length}'],
    ]));
    final low = _lowMarginBig(top);
    final top10 = top.take(10).fold(0.0, (s, c) => s + c.sales);
    blocks.add(FrText([
      if (low != null) '«${low.name}» اشترى بـ ${m.s(low.sales)} وربحت منه ${m.s(low.profit)} فقط (${frPct(share(low.profit, low.sales))}).',
      'أول ${min(10, top.length)} زبائن = ${frPct(share(top10, t.netSales))} من مبيعاتك.',
    ].join(' ')));

    // الزبائن الجدد
    final perMonth = <String, int>{};
    for (final c in cust.values) {
      final fi = c.id == null ? null : d.firstInvoice[c.id];
      if (fi == null || c.dates.isEmpty) continue;
      if (SalesFacts.day(fi) != SalesFacts.day(c.dates.first)) continue;
      perMonth.update(SalesFacts.monthKey(fi), (v) => v + 1, ifAbsent: () => 1);
    }
    final full = perMonth.entries.where((e) => _fullMonth(e.key)).toList();
    final (newOnes, back) = _retention(cust);
    if (full.isNotEmpty || newOnes >= 10) {
      final parts = <String>[];
      if (full.isNotEmpty) {
        full.sort((a, b) => a.value.compareTo(b.value));
        final hiM = full.last;
        parts.add(full.length == 1
            ? '${hiM.value} زبوناً جديداً في ${frMonth(hiM.key)}.'
            : 'بين ${full.first.value} و ${hiM.value} زبوناً جديداً كل شهر، والأعلى في ${frMonth(hiM.key)}.');
      }
      if (newOnes >= 10) parts.add('${frPct(share(back, newOnes))} فقط منهم عادوا واشتروا خلال 90 يوماً.');
      blocks.add(FrText('الزبائن الجدد: ${parts.join(' ')}'));
    }

    // معتادون انقطعوا
    final lapsed = _lapsed(cust);
    if (lapsed.isNotEmpty) {
      blocks.add(FrText('زبائن معتادون انقطعوا: ${lapsed.length} زبوناً لهم 4 فواتير فأكثر، كانوا يشترون كل شهر أو أقل، ثم غابوا:'));
      blocks.add(FrTable(['الزبون', m.h('مشترياته'), 'فواتير', 'كان يشتري كل', 'غائب منذ'], [
        for (final (c, gap, away) in lapsed.take(8)) [c.name, m.n(c.sales), '${c.dates.length}', '$gap يوماً', '$away يوماً'],
      ]));
      final byId = {for (final x in d.debtors) x.customerId: x};
      for (final (c, _, _) in lapsed.take(8)) {
        final debt = c.id == null ? null : byId[c.id];
        if (debt != null && debt.balance > 0) {
          blocks.add(FrText('«${c.name}» عليه دين ${m.s(debt.balance)}، '
              '${debt.lastPayment == null ? 'ولا توجد منه دفعة' : 'وآخر دفعة منه في ${frDate(debt.lastPayment)}'}. '
              'قد يكون الدين سبب غيابه [تخمين].'));
          break;
        }
      }
    }
    return FrSection('الزبائن: من يشتري ومن عاد ومن انقطع', blocks, lead: lead);
  }

  /// من أول 5 زبائن: أقلهم هامشاً إن كان أقل من نصف هامش المحل.
  _Cust? _lowMarginBig(List<_Cust> top) {
    _Cust? low;
    for (final c in top.take(5)) {
      final mg = share(c.profit, c.sales);
      if (mg < t.margin / 2 && (low == null || mg < share(low.profit, low.sales))) low = c;
    }
    return low;
  }

  // ───────────────────────── 5) الديون ─────────────────────────

  double _debtOlderThan(int days) {
    final from = days ~/ 30; // فترات 30 يوماً
    return d.debtors.fold(0.0, (s, x) => s + x.buckets.skip(from).fold(0.0, (a, b) => a + b));
  }

  List<FrDebtor> _silentDebtors() {
    final cut = d.ref.subtract(const Duration(days: 90));
    return d.debtors
        .where((x) =>
            (x.lastPayment == null || x.lastPayment!.isBefore(cut)) && x.oldest != null && x.oldest!.isBefore(cut))
        .toList();
  }

  FrSection _debts(double total) {
    if (d.debtors.isEmpty && d.collectedByMonth.isEmpty) return const FrSection('', []);
    final blocks = <FrBlock>[];
    String? lead;
    if (total > 0) {
      lead = 'لك عند الناس ${m.s(total)} عند ${d.debtors.length} زبوناً'
          '${total > t.profit && t.profit > 0 ? '، أي أكثر من ربح الفترة كلها' : ''}. '
          'باعتبار أن كل دفعة تسدّد أقدم دين أولاً، هذا عمر الديون:';
      double sum(int a, int b) => d.debtors.fold(0.0, (s, x) {
            var v = 0.0;
            for (var i = a; i <= b && i < x.buckets.length; i++) {
              v += x.buckets[i];
            }
            return s + v;
          });
      blocks.add(FrTable(['عمر الدين', m.h('المبلغ')], [
        ['حتى 30 يوماً', m.n(sum(0, 0))],
        ['30 – 90 يوماً', m.n(sum(1, 2))],
        ['90 – 180 يوماً', m.n(sum(3, 5))],
        ['180 – 360 يوماً', m.n(sum(6, 11))],
        ['أكثر من 360 يوماً', m.n(sum(12, 12))],
      ]));
      final silent = _silentDebtors();
      if (silent.isNotEmpty) {
        blocks.add(FrText('${silent.length} زبوناً لم يدفعوا أي شيء منذ 90 يوماً، وعليهم ${m.s(silent.fold(0.0, (s, x) => s + x.balance))}.'));
      }
      final top = [...d.debtors]..sort((a, b) => b.balance.compareTo(a.balance));
      final top10 = top.take(10).fold(0.0, (s, x) => s + x.balance);
      blocks.add(FrText('أكبر المدينين (أول ${min(10, top.length)} = ${frPct(share(top10, total))} من الديون):'));
      blocks.add(FrTable(['الزبون', m.h('الدين'), 'أقدم دين متبقٍ', 'آخر دفعة'], [
        for (final x in top.take(10))
          [x.name, m.n(x.balance), frDate(x.oldest), x.lastPayment == null ? 'لا توجد دفعة' : frDate(x.lastPayment)],
      ]));
      final cut = d.ref.subtract(const Duration(days: 90));
      final stuck = top.take(10).where((x) => x.lastPayment == null || x.lastPayment!.isBefore(cut)).map((x) => x.name).toList();
      if (stuck.isNotEmpty) {
        blocks.add(FrText('${stuck.map((n) => '«$n»').join('، ')}: لم يدفعوا شيئاً منذ 90 يوماً أو إطلاقاً.'));
      }
    }
    // التحصيل مقابل الدين الجديد — شهراً بشهر
    final newDebt = <String, double>{};
    for (final i in f.invoices) {
      if (i.isCash) continue;
      final rest = i.netSales - i.paid;
      if (rest > 0) newDebt.update(SalesFacts.monthKey(i.date), (v) => v + rest, ifAbsent: () => rest);
    }
    final months = {...newDebt.keys, ...d.collectedByMonth.keys}.toList()..sort();
    if (months.isNotEmpty) {
      blocks.add(const FrText('التحصيل مقابل الدين الجديد (الدين الجديد = فواتير الدين ناقص ما دُفع منها عند البيع):'));
      final rows = <List<String>>[];
      var gap = 0.0;
      final behind = <String>[];
      for (final k in months) {
        final nd = newDebt[k] ?? 0, c = d.collectedByMonth[k] ?? 0;
        rows.add([
          frMonth(k),
          m.n(nd),
          m.n(c),
          nd > 0 ? (c / nd * 100).round().toString() : '—',
        ]);
        if (c < nd) {
          gap += nd - c;
          behind.add(k);
        }
      }
      blocks.add(FrTable(['الشهر', m.h('دين جديد'), m.h('حصّلت'), 'حصّلت مقابل كل 100'], rows));
      final notes = <String>[];
      if (behind.isEmpty) {
        notes.add('في كل الأشهر حصّلت أكثر مما بعت ديناً.');
      } else {
        notes.add('في ${behind.length} من ${months.length} أشهر حصّلت أقل مما بعت ديناً، بفرق ${m.s(gap)} في المجموع.');
      }
      final lastTwo = months.length >= 2 ? months.sublist(months.length - 2) : const <String>[];
      if (lastTwo.isNotEmpty && lastTwo.every((k) => (d.collectedByMonth[k] ?? 0) >= (newDebt[k] ?? 0))) {
        notes.add('في آخر شهرين يسبق التحصيل الدين الجديد: المشكلة في الديون القديمة التي لا تتحرك، لا في التحصيل الجاري.');
      }
      final manual = d.manualDebtByMonth.values.fold(0.0, (s, v) => s + v);
      if (manual > 0) notes.add('أُدخل ${m.s(manual)} في الفترة كديون يدوية (خارج الفواتير).');
      blocks.add(FrText(notes.join(' ')));
    }
    return FrSection('الديون والتحصيل', blocks, lead: lead);
  }

  // ───────────────────────── 6) متى يشتري الناس ─────────────────────────

  FrSection _times() {
    final byDay = <int, (Set<String>, double, int)>{};
    for (final i in f.invoices) {
      final w = i.date.weekday;
      final cur = byDay[w] ?? (<String>{}, 0.0, 0);
      cur.$1.add(SalesFacts.day(i.date));
      byDay[w] = (cur.$1, cur.$2 + i.netSales, cur.$3 + 1);
    }
    if (byDay.isEmpty) return const FrSection('', []);
    final rows = <(int, double, double)>[];
    for (final e in byDay.entries) {
      final days = e.value.$1.length;
      rows.add((e.key, e.value.$2 / days, e.value.$3 / days));
    }
    rows.sort((a, b) => b.$2.compareTo(a.$2));
    final openDays = byDay.values.fold(0, (s, v) => s + v.$1.length);
    final missing = _weekdays.keys.where((w) => !byDay.containsKey(w)).map((w) => _weekdays[w]!).toList();
    final blocks = <FrBlock>[
      FrTable(['اليوم', m.h('متوسط المبيعات في اليوم'), 'متوسط الفواتير في اليوم'], [
        for (final r in rows) [_weekdays[r.$1]!, m.n(r.$2), r.$3.toStringAsFixed(1)],
      ]),
      FrText('${missing.isEmpty ? '' : 'لا توجد مبيعات يوم ${missing.join(' و')}. '}'
          'فتح المحل $openDays يوماً في الفترة، بمتوسط ${m.s(t.netSales / max(1, openDays))} في اليوم.'),
    ];
    // ساعات اليوم — فقط إن كانت الفواتير تحفظ الوقت
    final withTime = f.invoices.where((i) => i.date.hour != 0 || i.date.minute != 0).toList();
    String when = '';
    if (withTime.length >= f.invoices.length * 0.5 && withTime.length >= 20) {
      final hours = List<double>.filled(24, 0);
      for (final i in withTime) {
        hours[i.date.hour] += i.netSales;
      }
      final all = hours.fold(0.0, (a, b) => a + b);
      double block(int a, int b) => [for (var h = a; h < b; h++) hours[h]].fold(0.0, (x, y) => x + y);
      var topH = 0;
      for (var h = 1; h < 24; h++) {
        if (hours[h] > hours[topH]) topH = h;
      }
      final night = block(19, 24) + block(0, 8);
      blocks.add(const FrText('ساعات اليوم:'));
      blocks.add(FrBullets([
        'الصباح 8 – 12: ${frPct(share(block(8, 12), all))} من المبيعات. الساعة $topH وحدها ${frPct(share(hours[topH], all))}.',
        'الظهر 12 – 3: ${frPct(share(block(12, 15), all))}.',
        'العصر 3 – 7: ${frPct(share(block(15, 19), all))}.',
        'بعد 7 مساءً وقبل 8 صباحاً: ${frPct(share(night, all))}.',
      ]));
      when = topH < 12 ? 'صباح ' : (topH < 15 ? 'ظهر ' : (topH < 19 ? 'عصر ' : 'مساء '));
    }
    blocks.add(FrText('أكثر ما تحتاجه من موظفين وبضاعة جاهزة هو $when${_weekdays[rows.first.$1]}.'));
    return FrSection('متى يشتري الناس', blocks,
        lead: rows.length > 1
            ? '${_weekdays[rows.first.$1]} أقوى أيامك و${_weekdays[rows.last.$1]} أضعفها.'
            : null);
  }

  // ───────────────────────── 7) الفنيون والمرتجعات والخصومات ─────────────────────────

  FrSection _extras() {
    final blocks = <FrBlock>[];
    String? lead;
    if (d.installerOf.isNotEmpty) {
      final per = <String, (double, int)>{};
      var s = 0.0, p = 0.0, n = 0;
      for (final i in f.invoices) {
        final who = d.installerOf[i.id];
        if (who == null) continue;
        n++;
        s += i.netSales;
        p += i.profit;
        final cur = per[who] ?? (0.0, 0);
        per[who] = (cur.$1 + i.netSales, cur.$2 + 1);
      }
      if (n > 0) {
        final restS = t.netSales - s, restP = t.profit - p;
        final mi = share(p, s), mo = share(restP, restS);
        if (mi > mo + 1) lead = 'الفواتير التي يأتي بها فني أربح من غيرها: هامشها ${frPct(mi)} مقابل ${frPct(mo)}.';
        blocks.add(FrText('الفنيون: ${per.length} فنياً جاؤوا بـ $n فاتورة (${frPct(share(n.toDouble(), t.invoiceCount.toDouble()))} من الفواتير)، '
            'وهي ${frPct(share(s, t.netSales))} من المبيعات.'));
        final top = per.entries.toList()..sort((a, b) => b.value.$1.compareTo(a.value.$1));
        blocks.add(FrTable(['الفني', m.h('مبيعات جاء بها'), 'فواتير'], [
          for (final e in top.take(6)) [e.key, m.n(e.value.$1), '${e.value.$2}'],
        ]));
      }
    }
    final retCount = f.returns.length + f.invoices.where((i) => i.returnAmount > 0).length;
    if (t.totalReturns > 0) {
      final r = share(t.totalReturns, t.sales);
      blocks.add(FrText('المرتجعات: $retCount مرتجعاً بـ ${m.s(t.totalReturns)}، أي ${frPct(r)} من المبيعات'
          '${r < 2 ? '. هذه نسبة منخفضة.' : (r > 5 ? '. هذه نسبة مرتفعة تستحق المراجعة.' : '.')}'));
    }
    final disc = f.invoices.where((i) => i.discount > 0).toList();
    if (disc.isNotEmpty) {
      final pcts = [for (final i in disc) i.discount / (i.total + i.discount) * 100]..sort();
      final big = disc.reduce((a, b) => a.discount >= b.discount ? a : b);
      blocks.add(FrText('الخصومات على الفاتورة: ${disc.length} فاتورة بخصم مجموعه ${m.s(t.discount)}، '
          'والخصم المعتاد ${frPct(pcts[pcts.length ~/ 2])} من الفاتورة. أكبر خصم ${FrMoney.exact(big.discount)} في ${frDate(big.date)}.'));
    }
    final months = _monthKeys.length;
    if (d.purchaseInvoices != null && d.purchaseInvoices! < months) {
      blocks.add(FrText('المشتريات من الموردين: مسجل في البرنامج ${d.purchaseInvoices} فاتورة شراء فقط'
          '${d.purchaseSuppliers > 0 ? ' من ${d.purchaseSuppliers} موردين' : ''} في هذه الفترة. '
          'لذلك لا يمكن معرفة مخزونك الحالي أو ما عليك للموردين من البرنامج.'));
    }
    return FrSection('الفنيون والمرتجعات والخصومات', blocks, lead: lead);
  }

  // ───────────────────────── 8) أخطاء في السجلات ─────────────────────────

  late final List<String> _issues = _findIssues();

  List<String> _findIssues() {
    final out = <String>[];
    // 1) سعر بيع شاذ: أكثر من 10 أضعاف السعر المعتاد للمادة نفسها
    final prices = <String, List<double>>{};
    final lines = _lines.toList();
    for (final x in lines) {
      if (x.soldQty > 0 && x.revenue > 0) prices.putIfAbsent(x.productName, () => []).add(x.revenue / x.soldQty);
    }
    final median = <String, double>{};
    prices.forEach((k, v) {
      if (v.length >= 5) {
        v.sort();
        median[k] = v[v.length ~/ 2];
      }
    });
    final invById = {for (final i in f.invoices) i.id: i};
    final odd = <(SalesItemFact, double)>[];
    for (final x in lines) {
      final md = median[x.productName];
      if (md == null || md <= 0 || x.soldQty <= 0) continue;
      final unitP = x.revenue / x.soldQty;
      if (unitP > md * 10 && x.revenue > t.netSales * 0.002) odd.add((x, md));
    }
    odd.sort((a, b) => b.$1.revenue.compareTo(a.$1.revenue));
    for (final (x, md) in odd.take(2)) {
      final inv = invById[x.invoiceId];
      out.add('فاتورة ${inv?.displayNumber ?? '#${x.invoiceId}'} بـ ${m.s(x.revenue)} لـ«${inv?.customerName ?? ''}» (${frDate(x.date)}): '
          '${FrMoney.exact(x.soldQty)} × «${x.productName}» بـ ${FrMoney.exact(x.revenue / x.soldQty)} للواحدة، '
          'والمادة تُباع عادة بـ ${FrMoney.exact(md)}. غالباً خطأ إدخال [مرجح].');
    }
    // 2) فواتير تجربة
    final test = f.invoices.where((i) {
      final n = i.customerName.toLowerCase();
      return n.contains('تجرب') || n.contains('تجريب') || n.contains('test') || n.contains('تست');
    }).toList();
    if (test.isNotEmpty) {
      out.add('${test.length} فاتورة باسم «تجربة/test» بمجموع ${m.s(test.fold(0.0, (s, i) => s + i.netSales))}: '
          'غالباً فواتير تجربة [مرجح]، وما زالت تدخل في المبيعات.');
    }
    // 3) كلفة بوحدة خاطئة: الكلفة أكثر من 3 أضعاف سعر البيع
    final wrong = lines.where((x) => x.revenue > 0 && x.cost > x.revenue * 3).toList()
      ..sort((a, b) => (b.cost - b.revenue).compareTo(a.cost - a.revenue));
    if (wrong.isNotEmpty) {
      final w = wrong.first;
      out.add('${wrong.length} سطراً كلفتها أكثر من 3 أضعاف سعر بيعها، مثل «${w.productName}» بِيع بـ ${FrMoney.exact(w.revenue)} '
          'وكلفته المسجلة ${FrMoney.exact(w.cost)}. غالباً كلفة بوحدة خاطئة (لفة بكلفة متر أو العكس) [مرجح]، فربحها المعروض غير صحيح.');
    }
    // 4) أسماء بيعت بلا بطاقة مادة
    final noCard = <String>{for (final x in lines) if (x.productId == null) x.productName};
    final sold = <String>{for (final x in lines) x.productName};
    final never = d.productNames.where((n) => !sold.contains(n)).length;
    if (noCard.isNotEmpty) {
      out.add('${noCard.length} اسم مادة بِيع وليس له بطاقة مادة (كُتب باليد في الفاتورة): لا يُتابع مخزونها ولا سعرها.'
          '${never > 0 ? ' وفي المقابل $never مادة لها بطاقة ولم تُبع في هذه الفترة.' : ''}');
    }
    // 5) أسماء مكررة بفرق مسافة
    Map<String, List<String>> dup(Iterable<String> names, String Function(String) key) {
      final g = <String, Set<String>>{};
      for (final n in names) {
        final k = key(n);
        if (k.isNotEmpty) g.putIfAbsent(k, () => {}).add(n.trim());
      }
      return {for (final e in g.entries) if (e.value.length > 1) e.key: e.value.toList()};
    }

    final dp = dup(d.productNames, (n) => n.replaceAll(RegExp(r'\s+'), ''));
    final dc = dup(d.customerNames, (n) => CustomerNameRule.key(CustomerNameClean.clean(n)).toLowerCase());
    if (dp.isNotEmpty || dc.isNotEmpty) {
      final ex = dp.values.isEmpty ? '' : ' مثل «${dp.values.first.join('» و«')}».';
      out.add([
        if (dp.isNotEmpty) '${dp.length} اسم مادة مكتوب بأكثر من طريقة (فرق مسافة)$ex',
        if (dc.isNotEmpty) '${dc.length} اسم زبون مكرر، فقد تتوزع ديون الشخص الواحد على سجلين.',
      ].join(' '));
    }
    // 6) بلا كلفة
    if (d.productsWithoutCost > 0 || d.costlessLines > 0) {
      out.add([
        if (d.productsWithoutCost > 0) '${d.productsWithoutCost} بطاقة مادة بلا سعر كلفة',
        if (d.costlessLines > 0) '${d.costlessLines} سطر بيع بلا كلفة (${frPct(share(d.costlessRevenue, t.netSales))} من المبيعات)',
      ].join('، و') +
          '، فربحها غير معروف.');
    }
    // 7) زبائن محذوفون
    if (d.deletedCustomerInvoices.isNotEmpty) {
      final debt = d.deletedCustomerInvoices.where((x) => x.$2 && x.$3 > 0).toList();
      out.add('${d.deletedCustomerInvoices.length} فاتورة في الفترة لزبائن حُذفت سجلاتهم'
          '${debt.isEmpty ? '.' : '، منها ${debt.length} فاتورة دين بـ ${m.s(debt.fold(0.0, (s, x) => s + x.$3))}. تأكد أن هذه الديون ما زالت محسوبة على أصحابها.'}');
    }
    // 8) معلّقة
    if (d.held.count > 0) {
      out.add('${d.held.count} فاتورة معلّقة بـ ${m.s(d.held.total)}${d.held.oldest == null ? '' : '، أقدمها من ${frDate(d.held.oldest)}'}.');
    }
    return out;
  }

  FrSection _records() => FrSection('أشياء في السجلات تحتاج تصحيحاً', [
        if (_issues.isNotEmpty) ...[
          const FrText('بعض أرقام البرنامج مختلطة بأخطاء إدخال، وهذه أهمها:'),
          FrBullets([for (var i = 0; i < _issues.length; i++) '${i + 1}.  ${_issues[i]}']),
        ],
      ]);

  // ───────────────────────── 9) ماذا أفعل الآن ─────────────────────────

  FrSection _actions(Map<String, _Cust> cust) {
    final items = <String>[];
    final cut = d.ref.subtract(const Duration(days: 90));
    final top = [...d.debtors]..sort((a, b) => b.balance.compareTo(a.balance));
    final stuck = top.take(20).where((x) => x.lastPayment == null || x.lastPayment!.isBefore(cut)).take(4).toList();
    if (stuck.isNotEmpty) {
      items.add('اتصل بـ${stuck.map((x) => x.name).join(' و')}: ${m.s(stuck.fold(0.0, (s, x) => s + x.balance))} بلا دفعة منذ أشهر.');
    }
    final topC = cust.values.toList()..sort((a, b) => b.sales.compareTo(a.sales));
    final low = _lowMarginBig(topC);
    if (low != null) {
      items.add('راجع سعر «${low.name}»: ${m.s(low.sales)} مشتريات، وربحك منه ${frPct(share(low.profit, low.sales))} فقط.');
    }
    final minInv = max(10, (t.invoiceCount * 0.03).round());
    final gemCats = _cats.where((c) => c.margin >= 20 && c.sales > 0).take(4).map((c) => c.name).toList();
    if (gemCats.isNotEmpty && _prods.any((p) => p.margin >= 40 && p.invoiceCount >= minInv)) {
      items.add('اعرض المواد الصغيرة عالية الربح (${gemCats.join('، ')}) على كل من يشتري ${_cats.first.name}.');
    }
    final stopped = _stopped();
    if (stopped.isNotEmpty) {
      items.add('تأكد من مخزون ${stopped.take(2).map((p) => '«${p.name}»').join(' و')}: توقف بيعها فجأة.');
    }
    final lapsed = _lapsed(cust);
    if (lapsed.isNotEmpty) {
      items.add('اتصل بـ${lapsed.take(3).map((x) => x.$1.name).join(' و')}: زبائن معتادون انقطعوا.');
    }
    if (d.installerOf.isNotEmpty) {
      var s = 0.0, p = 0.0;
      for (final i in f.invoices) {
        if (d.installerOf.containsKey(i.id)) {
          s += i.netSales;
          p += i.profit;
        }
      }
      if (share(p, s) > t.margin + 1) items.add('امنح الفنيين النشطين اهتماماً أكبر: فواتيرهم أكبر وهامشها أعلى.');
    }
    if (_issues.isNotEmpty) items.add('راجع قسم «أشياء في السجلات تحتاج تصحيحاً» وصحّح ما فيه.');
    if (d.purchaseInvoices != null && d.purchaseInvoices! < _monthKeys.length) {
      items.add('سجّل فواتير الشراء من الموردين في البرنامج، لتعرف مخزونك وما عليك للموردين.');
    }
    if (d.held.count > 0) items.add('أغلِق الفواتير المعلّقة (${d.held.count}).');
    return FrSection('ماذا أفعل الآن', [if (items.isNotEmpty) FrChecklist(items)]);
  }
}

class _Cat {
  _Cat(this.name);
  final String name;
  double sales = 0;
  double profit = 0;
  double get margin => sales.abs() < 1e-9 ? 0 : profit / sales * 100;
}
