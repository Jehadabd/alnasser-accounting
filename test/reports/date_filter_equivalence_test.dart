// test/reports/date_filter_equivalence_test.dart
//
// ⚡ تسريع ملخص الفترة دون تغيير أي رقم:
//   1) شرط تاريخ الفواتير صار `col >= يوم` و `col < dayEnd(يوم)` (يستعمل الفهرس) بدل
//      `substr(col, 1, 10)` — يجب أن يختار الفواتير نفسها تماماً، حتى للصيغ الغريبة.
//   2) أحداث التعديل بالقلم تُرشَّح أولياً في SQL ثم تُفرز في Dart كما كانت — يجب أن تبقى
//      الأحداث نفسها بالإشارة نفسها والتاريخ نفسه لكل فترة، حتى للتواريخ الشاذة.
// المرجع في الاختبار هو المنطق القديم حرفياً (substr في SQL، وفرز Dart على كل الأحداث).
// التشغيل: flutter test test/reports/date_filter_equivalence_test.dart

import 'package:alnaser/accounting/accounting_schema.dart';
import 'package:alnaser/accounting/posting_engine.dart';
import 'package:alnaser/services/invoice_edit_events.dart';
import 'package:alnaser/services/reports/sales_facts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// صيغ تواريخ حقيقية وشاذة (فيضان يوم/شهر/ساعة، منطقة زمنية، أرقام غير مبطّنة، نص تالف).
const _dates = <String?>[
  '2026-09-10T10:00:00.000',
  '2026-09-10',
  '2026-9-10',
  '2026-09-10 23:59:59',
  '2026-09-09T23:59:59.999999',
  '2026-09-09T23:59:59.9999999',
  '2026-02-31T10:00:00',
  '2026-13-05',
  '2026-09-00',
  '2026-09-10T24:00:00',
  '2026-09-10T22:30:00+03:00',
  '2026-09-10T22:00:00Z',
  '2026-09-11t01:00:00',
  '20260910',
  'garbage',
  '2026-08-31T12:00:00',
  '2026-10-01T00:00:00',
  null,
];

/// _parseDate في sales_facts.dart حرفياً.
DateTime _parse(Object? v) {
  final s = v?.toString() ?? '';
  final d = DateTime.tryParse(s);
  if (d != null) return d;
  final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})').firstMatch(s);
  if (m != null) return DateTime(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
  return DateTime(1970);
}

bool _in(DateTime d, DateTime? from, DateTime? to) {
  final k = SalesFacts.day(d);
  if (from != null && k.compareTo(SalesFacts.day(from)) < 0) return false;
  if (to != null && k.compareTo(SalesFacts.day(to)) > 0) return false;
  return true;
}

final _windows = <(DateTime?, DateTime?)>[
  (null, null),
  (DateTime(2026, 9, 10), DateTime(2026, 9, 10)),
  (DateTime(2026, 9, 9), DateTime(2026, 9, 9)),
  (DateTime(2026, 9, 11), DateTime(2026, 9, 11)),
  (DateTime(2026, 9, 1), DateTime(2026, 9, 30)),
  (DateTime(2026, 3, 3), DateTime(2026, 3, 3)), // 02-31 بعد الفيضان
  (DateTime(2027, 1, 5), DateTime(2027, 1, 5)), // 2026-13-05 بعد الفيضان
  (DateTime(2026, 8, 31), DateTime(2026, 8, 31)), // 09-00 بعد الفيضان
  (DateTime(1970, 1, 1), DateTime(1970, 1, 1)), // نص تالف
  (null, DateTime(2026, 9, 10)),
  (DateTime(2026, 9, 10), null),
];

Future<Database> _db() async {
  final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false));
  await db.execute('''CREATE TABLE customers (id INTEGER PRIMARY KEY, name TEXT,
      current_total_debt REAL DEFAULT 0, is_deleted INTEGER DEFAULT 0)''');
  await db.execute('''CREATE TABLE categories (id INTEGER PRIMARY KEY, name TEXT, parent_id INTEGER)''');
  await db.execute('''CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT, unit TEXT, cost_price REAL,
      length_per_unit REAL, unit_costs TEXT, unit_hierarchy TEXT, category_id INTEGER, stock_quantity REAL DEFAULT 0)''');
  await db.execute('''CREATE TABLE invoices (id INTEGER PRIMARY KEY, invoice_number TEXT, customer_id INTEGER,
      customer_name TEXT, invoice_date TEXT, payment_type TEXT, total_amount REAL, discount REAL DEFAULT 0,
      loading_fee REAL DEFAULT 0, return_amount REAL DEFAULT 0, amount_paid_on_invoice REAL DEFAULT 0, status TEXT,
      is_deleted INTEGER DEFAULT 0, is_created_by_me INTEGER DEFAULT 1)''');
  await db.execute('''CREATE TABLE invoice_items (id INTEGER PRIMARY KEY, invoice_id INTEGER, product_name TEXT,
      product_id INTEGER, quantity_individual REAL, quantity_large_unit REAL, units_in_large_unit REAL,
      actual_cost_price REAL, applied_price REAL, sale_type TEXT, item_total REAL)''');
  await db.execute('''CREATE TABLE transactions (id INTEGER PRIMARY KEY, customer_id INTEGER,
      transaction_date TEXT, amount_changed REAL, transaction_type TEXT, invoice_id INTEGER,
      description TEXT, is_deleted INTEGER DEFAULT 0)''');
  await AccountingSchema.ensure(db);
  await db.insert('customers', {'id': 1, 'name': 'أحمد'});
  await db.insert('products', {'id': 1, 'name': 'سلك', 'unit': 'piece', 'cost_price': 700, 'stock_quantity': 100});
  return db;
}

Future<void> _items(DatabaseExecutor d, int invoiceId, double qty) async {
  await d.delete('invoice_items', where: 'invoice_id = ?', whereArgs: [invoiceId]);
  await d.insert('invoice_items', {
    'invoice_id': invoiceId, 'product_name': 'سلك', 'product_id': 1, 'quantity_individual': qty,
    'quantity_large_unit': 0, 'units_in_large_unit': 1, 'applied_price': 1000, 'sale_type': 'قطعة',
    'item_total': qty * 1000,
  });
  await d.update('invoices', {'total_amount': qty * 1000}, where: 'id = ?', whereArgs: [invoiceId]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Database db;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    db = await _db();
    var id = 0;
    for (final inv in _dates) {
      for (final ev in _dates) {
        if (ev == null) continue; // event_date NOT NULL في الجدول الحقيقي
        id++;
        await db.insert('invoices', {
          'id': id, 'customer_id': 1, 'customer_name': 'أحمد', 'invoice_date': inv,
          'payment_type': 'نقد', 'total_amount': 0, 'status': 'محفوظة',
        });
        await _items(db, id, 2);
        await db.transaction((txn) async {
          Future<double> cost(DatabaseExecutor d, int i) => PostingEngine.invoiceCostOf(d, i, 0.1);
          final before = await InvoiceEditEvents.capture(txn, id, costOf: cost);
          await _items(txn, id, 3);
          final after = await InvoiceEditEvents.capture(txn, id, costOf: cost);
          final e = await InvoiceEditEvents.record(txn, invoiceId: id, before: before!, after: after!);
          await txn.update(InvoiceEditEvents.table, {'event_date': ev}, where: 'id = ?', whereArgs: [e]);
        });
        // التاريخ يُكتب بعد الحدث (record قد يقرؤه) ليبقى الشاذ كما هو
        await db.update('invoices', {'invoice_date': inv}, where: 'id = ?', whereArgs: [id]);
      }
    }
  });
  tearDownAll(() async => db.close());

  test('الفواتير: شرط النطاق الجديد يختار ما كان يختاره substr تماماً', () async {
    for (final (from, to) in _windows) {
      final old = await db.rawQuery('''
        SELECT id FROM invoices i WHERE COALESCE(i.is_deleted, 0) = 0
          ${from == null ? '' : 'AND substr(i.invoice_date, 1, 10) >= ?'}
          ${to == null ? '' : 'AND substr(i.invoice_date, 1, 10) <= ?'}
        ORDER BY id''', [if (from != null) SalesFacts.day(from), if (to != null) SalesFacts.day(to)]);
      final f = await SalesFacts.load(db, from: from, to: to, includeEdits: false);
      expect([for (final i in f.invoices) i.id]..sort(), [for (final r in old) (r['id'] as num).toInt()],
          reason: 'الفترة $from → $to');
    }
  });

  test('أحداث التعديل: الترشيح الأولي لا يغيّر حدثاً ولا إشارة ولا تاريخاً', () async {
    final all = await db.rawQuery('''
      SELECT e.id, e.event_date, i.invoice_date AS inv FROM ${InvoiceEditEvents.table} e
      JOIN invoices i ON i.id = e.invoice_id''');
    expect(all.length, _dates.length * (_dates.length - 1));
    for (final (from, to) in _windows) {
      final want = <String>{};
      for (final r in all) {
        final invD = _parse(r['inv']);
        final evD = _parse(r['event_date']);
        if (SalesFacts.day(invD) == SalesFacts.day(evD)) continue;
        if (_in(invD, from, to)) want.add('${r['id']}:-:${SalesFacts.day(invD)}');
        if (_in(evD, from, to)) want.add('${r['id']}:+:${SalesFacts.day(evD)}');
      }
      final f = await SalesFacts.load(db, from: from, to: to);
      final got = {for (final e in f.edits) '${e.eventId}:${e.sign < 0 ? '-' : '+'}:${SalesFacts.day(e.date)}'};
      expect(got, want, reason: 'الفترة $from → $to');
    }
  });
}
