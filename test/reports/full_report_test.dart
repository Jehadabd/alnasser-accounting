// test/reports/full_report_test.dart
//
// «التقرير الشامل»: الحساب الخالص على وقائع حقيقية من قاعدة في الذاكرة (نفس محرك
// SalesFacts الذي تستعمله الشاشة).
// التشغيل: flutter test test/reports/full_report_test.dart

import 'package:alnaser/services/reports/full_report.dart';
import 'package:alnaser/services/reports/sales_facts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _db() async {
  final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false));
  await db.execute('CREATE TABLE customers (id INTEGER PRIMARY KEY, name TEXT)');
  await db.execute('CREATE TABLE categories (id INTEGER PRIMARY KEY, name TEXT, parent_id INTEGER)');
  await db.execute('''CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT, unit TEXT, cost_price REAL,
      length_per_unit REAL, unit_costs TEXT, unit_hierarchy TEXT, category_id INTEGER)''');
  await db.execute('''CREATE TABLE invoices (id INTEGER PRIMARY KEY, invoice_number TEXT, customer_id INTEGER,
      customer_name TEXT, invoice_date TEXT, payment_type TEXT, total_amount REAL, discount REAL,
      loading_fee REAL, return_amount REAL, amount_paid_on_invoice REAL, status TEXT,
      is_deleted INTEGER DEFAULT 0, is_created_by_me INTEGER DEFAULT 1)''');
  await db.execute('''CREATE TABLE invoice_items (id INTEGER PRIMARY KEY, invoice_id INTEGER, product_name TEXT,
      product_id INTEGER, quantity_individual REAL, quantity_large_unit REAL, units_in_large_unit REAL,
      actual_cost_price REAL, applied_price REAL, sale_type TEXT, item_total REAL)''');
  await db.execute('''CREATE TABLE invoice_adjustments (id INTEGER PRIMARY KEY, invoice_id INTEGER, type TEXT,
      amount_delta REAL, product_id INTEGER, product_name TEXT, quantity REAL, price REAL, sale_type TEXT,
      units_in_large_unit REAL, created_at TEXT)''');
  await db.execute('''CREATE TABLE sales_returns (id INTEGER PRIMARY KEY, return_no INTEGER, return_date TEXT,
      customer_id INTEGER, customer_name TEXT, original_invoice_id INTEGER, refund_mode TEXT, cash_amount REAL,
      total REAL, cost_total REAL, notes TEXT, status TEXT, created_by TEXT)''');
  await db.execute('''CREATE TABLE sales_return_items (id INTEGER PRIMARY KEY, return_id INTEGER, product_id INTEGER,
      product_name TEXT, sale_type TEXT, quantity REAL, base_qty REAL, price REAL, total REAL, unit_cost REAL)''');

  await db.insert('products', {'id': 1, 'name': 'سيمنس 2×2,5 بيرلي', 'unit': 'piece', 'cost_price': 900});
  await db.insert('products', {'id': 2, 'name': 'سويج ابيض', 'unit': 'piece', 'cost_price': 600});
  await db.insert('products', {'id': 3, 'name': 'كالة 25 ملم', 'unit': 'piece', 'cost_price': 100});

  var inv = 0;
  Future<void> sale(DateTime at, {int? cid, required String name, required bool credit, double paid = 0,
      required List<(int, String, double, double)> lines}) async {
    final id = ++inv;
    final total = lines.fold(0.0, (s, l) => s + l.$3 * l.$4);
    await db.insert('invoices', {
      'id': id, 'customer_id': cid, 'customer_name': name, 'invoice_date': at.toIso8601String(),
      'payment_type': credit ? 'دين' : 'نقد', 'total_amount': total, 'discount': 0, 'loading_fee': 0,
      'return_amount': 0, 'amount_paid_on_invoice': paid, 'status': 'محفوظة',
    });
    for (final (pid, pname, qty, price) in lines) {
      await db.insert('invoice_items', {
        'invoice_id': id, 'product_name': pname, 'product_id': pid, 'quantity_individual': qty,
        'quantity_large_unit': 0, 'units_in_large_unit': 1, 'applied_price': price, 'sale_type': 'قطعة',
        'item_total': qty * price,
      });
    }
  }

  // زبون كبير معتاد: كل أسبوع (12 فاتورة دين، يدفع 10,000 من كل واحدة) ثم انقطع بعد 21 آذار
  for (var w = 0; w < 12; w++) {
    await sale(DateTime(2026, 1, 3 + 7 * w, 10), cid: 1, name: 'ليفان', credit: true, paid: 10000,
        lines: [(1, 'سيمنس 2×2,5 بيرلي', 50, 1000)]);
  }
  // زبائن بلا اسم: 30 فاتورة نقد — لا يجب أن يُعدّوا «زبوناً واحداً له 30 فاتورة»
  for (var i = 0; i < 30; i++) {
    await sale(DateTime(2026, 1 + i % 11, 5 + i % 20, 16), name: 'بدون اسم', credit: false,
        lines: [(2, 'سويج ابيض', 5, 1000), (3, 'كالة 25 ملم', 2, 300)]);
  }
  // 11 زبوناً جديداً في شباط، عاد منهم واحد فقط (رقم 2) خلال 90 يوماً
  for (var c = 2; c <= 12; c++) {
    await sale(DateTime(2026, 2, c, 11), cid: c, name: 'زبون $c', credit: false, lines: [(2, 'سويج ابيض', 3, 1000)]);
  }
  await sale(DateTime(2026, 2, 20, 11), cid: 2, name: 'زبون 2', credit: false, lines: [(2, 'سويج ابيض', 3, 1000)]);
  return db;
}

String _allText(FullReport r) => [
      r.headline,
      for (final s in r.sections) ...[
        s.title,
        s.lead ?? '',
        for (final b in s.blocks)
          switch (b) {
            FrText(:final text) => text,
            FrBullets(:final items) => items.join('\n'),
            FrChecklist(:final items) => items.join('\n'),
            FrTable(:final headers, :final rows) => [headers.join('|'), for (final r in rows) r.join('|')].join('\n'),
          },
      ],
    ].join('\n');

void main() {
  sqfliteFfiInit();

  test('تقرير شامل من فواتير حقيقية: أرقام، أشهر بالأرقام، زبائن، ديون وتحصيل', () async {
    final db = await _db();
    final from = DateTime(2026, 1, 1), to = DateTime(2026, 11, 30);
    final facts = await SalesFacts.load(db, from: from, to: to);
    final data = FullReportData(
      from: from,
      to: to,
      today: DateTime(2026, 11, 30),
      facts: facts,
      firstInvoice: {1: DateTime(2026, 1, 3), for (var c = 2; c <= 12; c++) c: DateTime(2026, 2, c)},
      debtors: [
        FrDebtor(1, 'ليفان', 480000, DateTime(2026, 1, 3), null, [for (var i = 0; i < 13; i++) i == 10 ? 480000.0 : 0.0]),
      ],
      collectedByMonth: const {'2026-01': 50000, '2026-02': 200000},
    );
    final r = FullReport.compose(data);
    final text = _allText(r);

    expect(r.empty, isFalse);
    // 600,000 (ليفان) + 30 × 5,600 + 12 × 3,000 = 804,000
    expect(facts.totals().netSales, 804000);
    expect(r.headline, contains('بعت بـ 804 ألف'));

    // الأشهر بالأرقام، لا بأسمائها
    for (final name in ['يناير', 'فبراير', 'مارس', 'كانون', 'شباط', 'آذار', 'ديسمبر']) {
      expect(text, isNot(contains(name)), reason: name);
    }
    final months = r.sections.firstWhere((s) => s.title.contains('شهراً بشهر'));
    final mt = months.blocks.whereType<FrTable>().first;
    expect(mt.rows.first.first, 'شهر 1 / 2026');

    // الأسلاك: حصتها من الربح أقل بكثير من حصتها من المبيعات
    final cats = r.sections.firstWhere((s) => s.title.startsWith('المواد')).blocks.whereType<FrTable>().first;
    final simens = cats.rows.firstWhere((x) => x.first == 'سيمنس');
    expect(double.parse(simens[3].replaceAll('%', '')), lessThan(double.parse(simens[2].replaceAll('%', ''))));

    // الزبائن: «بدون اسم» خارج الفئات، وليفان وحده «11 فاتورة فأكثر»
    final cs = r.sections.firstWhere((s) => s.title.startsWith('الزبائن'));
    final segs = cs.blocks.whereType<FrTable>().first;
    expect(segs.rows.firstWhere((x) => x.first == '11 فاتورة فأكثر')[1], '1');
    expect(text, isNot(contains('«بدون اسم»')));
    // عاد 2 من 12 جديداً (ليفان والزبون 2)
    expect(text, contains('16.7% فقط منهم عادوا'));
    // ليفان معتاد كل 7 أيام وغاب منذ 21 آذار
    final lapsed = cs.blocks.whereType<FrTable>().firstWhere((t) => t.headers.contains('غائب منذ'));
    expect(lapsed.rows.single.first, 'ليفان');
    expect(lapsed.rows.single[3], '7 يوماً');

    // التحصيل مقابل الدين الجديد: الدين الجديد = فاتورة الدين − ما دُفع عند البيع
    final debts = r.sections.firstWhere((s) => s.title == 'الديون والتحصيل');
    final ct = debts.blocks.whereType<FrTable>().firstWhere((t) => t.headers.contains('حصّلت مقابل كل 100'));
    expect(ct.rows[0], ['شهر 1 / 2026', '200', '50', '25']); // 5 فواتير × 40,000
    expect(ct.rows[1], ['شهر 2 / 2026', '160', '200', '125']);
    expect(ct.rows[2], ['شهر 3 / 2026', '120', '0', '0']);

    // ماذا أفعل الآن: اتصل بالمدين الذي لم يدفع
    final actions = r.sections.last;
    expect(actions.title, 'ماذا أفعل الآن');
    expect((actions.blocks.single as FrChecklist).items.first, contains('اتصل بـليفان'));
    await db.close();
  });

  test('فترة بلا فواتير: تقرير فارغ بلا أقسام', () async {
    final db = await _db();
    final from = DateTime(2025, 1, 1), to = DateTime(2025, 1, 31);
    final r = FullReport.compose(FullReportData(
        from: from, to: to, today: DateTime(2026, 11, 30), facts: await SalesFacts.load(db, from: from, to: to)));
    expect(r.empty, isTrue);
    expect(r.sections, isEmpty);
    await db.close();
  });

  test('وحدة المبالغ تتبع حجم المتجر، والأشهر «شهر م / سنة»', () {
    expect(FrMoney(1347e6).s(132.1e6), '132.1 مليون');
    expect(FrMoney(1347e6).s(1347e6), '1,347 مليون');
    expect(FrMoney(804000).s(50000), '50 ألف');
    expect(FrMoney(5000).s(1234), '1,234 دينار');
    expect(frMonth('2025-12'), 'شهر 12 / 2025');
    expect(frIsWalkIn('بدون اسم'), isTrue);
  });
}
