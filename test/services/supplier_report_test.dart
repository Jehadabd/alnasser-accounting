// test/services/supplier_report_test.dart
// 📊 تقرير المورد: المبيعات تُنسب للدفعة التي دخلت بها القطعة — بضاعة أول المدة
// وبضاعة المورد الآخر لا تُحسب للمورد، والمرتجعات تعود لمصدرها.

import 'package:alnaser/services/supplier_report_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  DateTime d(int day) => DateTime(2026, 11, day, 10);

  group('التتبع (منطق خالص)', () {
    test('أول المدة يُباع أولاً، ثم المورد أ، ثم المورد ب', () {
      final e = [
        TraceEvent(TraceKind.opening, DateTime(1900), 5),
        TraceEvent(TraceKind.purchase, d(1), 10, source: 1),
        TraceEvent(TraceKind.purchase, d(2), 10, source: 2),
        // 18 قطعة بـ 1800: 5 من أول المدة + 10 من أ + 3 من ب
        TraceEvent(TraceKind.sale, d(3), 18, amount: 1800, cost: 900, invoiceId: 7),
      ];
      final a = SupplierTrace.run(e, 1);
      expect(a.soldQty, 10);
      expect(a.revenue, closeTo(1000, 1e-9));
      expect(a.cost, closeTo(500, 1e-9));
      expect(a.remaining, 0);
      final b = SupplierTrace.run(e, 2);
      expect(b.soldQty, 3);
      expect(b.revenue, closeTo(300, 1e-9));
      expect(b.remaining, 7);
    });

    test('مرتجع المبيعات يعود لمصدر قطعه ويُطرح من مبيعات المورد', () {
      final e = [
        TraceEvent(TraceKind.purchase, d(1), 4, source: 1),
        TraceEvent(TraceKind.purchase, d(1), 4, source: 2),
        TraceEvent(TraceKind.sale, d(2), 6, amount: 600, cost: 300, invoiceId: 9), // 4 من أ + 2 من ب
        TraceEvent(TraceKind.saleReturn, d(3), 3, amount: 300, cost: 150, invoiceId: 9), // آخر 3: 2 ب + 1 أ
      ];
      final a = SupplierTrace.run(e, 1);
      expect(a.soldQty, 3);
      expect(a.revenue, closeTo(400 - 100, 1e-9));
      expect(a.remaining, 1);
      final b = SupplierTrace.run(e, 2);
      expect(b.soldQty, 0);
      expect(b.remaining, 4);
    });

    test('مرتجع المشتريات يخرج من دفعات مورده فقط، والنقص يستهلك الأقدم بلا مبيعات', () {
      final e = [
        TraceEvent(TraceKind.purchase, d(1), 10, source: 1),
        TraceEvent(TraceKind.purchase, d(2), 10, source: 2),
        TraceEvent(TraceKind.purchaseReturn, d(3), 3, source: 2),
        TraceEvent(TraceKind.otherOut, d(4), 2), // تالف — من الأقدم (أ)
        TraceEvent(TraceKind.sale, d(5), 10, amount: 1000, cost: 0), // 8 أ + 2 ب
      ];
      final a = SupplierTrace.run(e, 1);
      expect(a.soldQty, 8);
      expect(a.remaining, 0);
      final b = SupplierTrace.run(e, 2);
      expect(b.soldQty, 2);
      expect(b.remaining, 5);
    });

    test('الفترة: البيع خارجها يستهلك الدفعات ولا يُحسب فيها', () {
      final e = [
        TraceEvent(TraceKind.purchase, d(1), 10, source: 1),
        TraceEvent(TraceKind.sale, d(2), 4, amount: 400, cost: 0),
        TraceEvent(TraceKind.sale, d(20), 3, amount: 330, cost: 0),
      ];
      final r = SupplierTrace.run(e, 1, from: DateTime(2026, 11, 15), to: DateTime(2026, 12, 1));
      expect(r.soldQty, 3);
      expect(r.revenue, closeTo(330, 1e-9));
      expect(r.remaining, 3);
    });
  });

  group('من قاعدة البيانات', () {
    sqfliteFfiInit();
    late Database db;
    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
          options: OpenDatabaseOptions(singleInstance: false));
      await db.execute('CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT, unit TEXT, sync_uuid TEXT)');
      await db.execute('CREATE TABLE purchase_invoices (id INTEGER PRIMARY KEY, supplier_id INTEGER, total_amount REAL, '
          "paid_amount REAL, currency TEXT DEFAULT 'IQD', status TEXT, date TEXT)");
      await db.execute('CREATE TABLE purchase_invoice_items (id INTEGER PRIMARY KEY, invoice_id INTEGER, product_id INTEGER, '
          'quantity REAL, conversion_factor REAL, total_price REAL)');
      await db.execute('CREATE TABLE invoices (id INTEGER PRIMARY KEY, invoice_date TEXT, discount REAL, '
          'is_deleted INTEGER DEFAULT 0, status TEXT)');
      await db.execute('CREATE TABLE invoice_items (id INTEGER PRIMARY KEY, invoice_id INTEGER, product_sync_uuid TEXT, '
          'quantity_individual REAL, quantity_large_unit REAL, units_in_large_unit REAL, item_total REAL, '
          'actual_cost_price REAL, cost_price REAL)');
      await db.execute('CREATE TABLE stock_movements (id INTEGER PRIMARY KEY, movement_uuid TEXT, product_sync_uuid TEXT, '
          'delta REAL, kind TEXT, note TEXT, created_at TEXT)');
      await db.insert('products', {'id': 1, 'name': 'كيبل', 'unit': 'قطعة', 'sync_uuid': 'P1'});
      // أول المدة 5
      await db.insert('stock_movements', {
        'movement_uuid': 'opening_P1', 'product_sync_uuid': 'P1', 'delta': 5, 'kind': 'opening',
        'created_at': '2026-10-01T00:00:00'
      });
      // المورد 1: كرتونان × 6 = 12 قطعة بـ 12000، دفع 5000 والباقي دين
      await db.insert('purchase_invoices', {
        'id': 1, 'supplier_id': 1, 'total_amount': 12000, 'paid_amount': 5000, 'status': 'confirmed',
        'date': '2026-11-02T00:00:00'
      });
      await db.insert('purchase_invoice_items',
          {'invoice_id': 1, 'product_id': 1, 'quantity': 2, 'conversion_factor': 6, 'total_price': 12000});
      // حركة الشراء نفسها في الدفتر (يجب ألا تُحسب مرتين)
      await db.insert('stock_movements', {
        'movement_uuid': 'm1', 'product_sync_uuid': 'P1', 'delta': 12, 'kind': 'purchase', 'note': 'فاتورة شراء',
        'created_at': '2026-11-02T09:00:00'
      });
      // المورد 2: 10 قطع لاحقاً
      await db.insert('purchase_invoices', {
        'id': 2, 'supplier_id': 2, 'total_amount': 9000, 'paid_amount': 9000, 'status': 'confirmed',
        'date': '2026-11-03T00:00:00'
      });
      await db.insert('purchase_invoice_items',
          {'invoice_id': 2, 'product_id': 1, 'quantity': 10, 'conversion_factor': 1, 'total_price': 9000});
      // مسودة للمورد 1: لا تُحسب
      await db.insert('purchase_invoices', {
        'id': 3, 'supplier_id': 1, 'total_amount': 777, 'paid_amount': 0, 'status': 'draft',
        'date': '2026-11-04T00:00:00'
      });
      // بيع 20 قطعة بخصم 10%: 5 أول المدة + 12 المورد 1 + 3 المورد 2
      await db.insert('invoices', {'id': 50, 'invoice_date': '2026-11-10T12:00:00', 'discount': 2000, 'status': 'محفوظة'});
      await db.insert('invoice_items', {
        'invoice_id': 50, 'product_sync_uuid': 'P1', 'quantity_individual': 20, 'quantity_large_unit': 0,
        'units_in_large_unit': 1, 'item_total': 20000, 'actual_cost_price': 900
      });
      // فاتورة معلّقة: لا تُحسب
      await db.insert('invoices', {'id': 51, 'invoice_date': '2026-11-11T12:00:00', 'discount': 0, 'status': 'معلقة'});
      await db.insert('invoice_items', {
        'invoice_id': 51, 'product_sync_uuid': 'P1', 'quantity_individual': 2, 'quantity_large_unit': 0,
        'units_in_large_unit': 1, 'item_total': 2000, 'actual_cost_price': 900
      });
    });
    tearDown(() => db.close());

    test('المورد 1: مشترياته ونقده ودينه، ومبيعات قطعه فقط', () async {
      final r = await SupplierReportService(db).build(1, from: null, to: DateTime(2026, 11, 30));
      final iqd = r.byCurrency['IQD']!;
      expect(iqd.invoices, 1, reason: 'المسودة لا تُحسب');
      expect(iqd.total, 12000);
      expect(iqd.cash, 5000);
      expect(iqd.debt, 7000);
      expect(r.items.length, 1);
      final it = r.items.single;
      expect(it.boughtQty, 12);
      expect(it.sales.soldQty, closeTo(12, 1e-9), reason: 'أول المدة (5) ومورد 2 (3) لا تُحسب');
      expect(it.sales.revenue, closeTo(12 * 900, 1e-6), reason: '12/20 من 18000 الصافي');
      expect(it.sales.cost, closeTo(12 * 900, 1e-6));
      expect(it.sales.remaining, 0);
    });

    test('المورد 2: 3 قطع مباعة و7 باقية', () async {
      final r = await SupplierReportService(db).build(2, from: null, to: DateTime(2026, 11, 30));
      final it = r.items.single;
      expect(it.sales.soldQty, closeTo(3, 1e-9));
      expect(it.sales.remaining, closeTo(7, 1e-9));
      expect(r.byCurrency['IQD']!.cash, 9000);
      expect(r.byCurrency['IQD']!.debt, 0);
    });

    test('فترة قبل البيع: مشتريات بلا مبيعات', () async {
      final r = await SupplierReportService(db).build(1, from: DateTime(2026, 11, 1), to: DateTime(2026, 11, 5));
      expect(r.byCurrency['IQD']!.total, 12000);
      expect(r.items.single.sales.soldQty, 0);
    });
  });
}
