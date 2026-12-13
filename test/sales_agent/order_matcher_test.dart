// test/sales_agent/order_matcher_test.dart
//
// 🔗 ربط طلب الموظف الذكي بفاتورة كتبها صاحب المحل بنفسه: تلقائياً فقط حين يتطابق الزبون وتغطي
// الفاتورة كل المواد بكميتها؛ وبيع عادي لنفس المادة لزبون آخر يبقى اقتراحاً ولا يفك الحجز.
// التشغيل: flutter test test/sales_agent/order_matcher_test.dart

import 'dart:convert';

import 'package:alnaser/sales_agent/order_matcher.dart';
import 'package:alnaser/sales_agent/sales_agent_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _db() async {
  final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false));
  await db.execute('''CREATE TABLE invoices (id INTEGER PRIMARY KEY AUTOINCREMENT, customer_name TEXT, customer_phone TEXT,
      created_at TEXT NOT NULL, status TEXT DEFAULT 'محفوظة', is_deleted INTEGER DEFAULT 0)''');
  await db.execute('''CREATE TABLE invoice_items (id INTEGER PRIMARY KEY AUTOINCREMENT, invoice_id INTEGER NOT NULL,
      product_id INTEGER, quantity_individual REAL, quantity_large_unit REAL, units_in_large_unit REAL)''');
  await SalesAgentStore.ensure(db);
  return db;
}

final _orderAt = DateTime.utc(2026, 12, 13, 10);

Future<int> _order(Database db, int id, List<Map<String, Object>> items, {String name = 'علي كاطع', String? phone = '07701234567'}) async {
  await SalesAgentStore.saveOrders(db, [
    {'id': id, 'platform': 'messenger', 'customer_name': name, 'phone': phone, 'items': items, 'created_at': _orderAt.toIso8601String()},
  ]);
  return id;
}

Future<int> _invoice(Database db, List<(int, double)> lines,
    {String name = 'علي گاطع', String phone = '', Duration after = const Duration(hours: 1), String status = 'محفوظة', int deleted = 0, int carton = 0}) async {
  final id = await db.insert('invoices', {
    'customer_name': name,
    'customer_phone': phone,
    'created_at': _orderAt.add(after).toLocal().toIso8601String(),
    'status': status,
    'is_deleted': deleted,
  });
  for (final (pid, q) in lines) {
    await db.insert('invoice_items', {
      'invoice_id': id,
      'product_id': pid,
      // البيع بالكرتون: عدد الكراتين × القطع في الكرتون
      if (carton > 0) ...{'quantity_large_unit': q / carton, 'units_in_large_unit': carton} else 'quantity_individual': q,
    });
  }
  return id;
}

Future<Map<String, Object?>> _row(Database db, int id) async => (await SalesAgentStore.order(db, id))!;

void main() {
  sqfliteFfiInit();

  test('حاجة الطلب وتغطية الفاتورة', () {
    final need = OrderMatcher.needsOf({'items_json': jsonEncode([{'id': 1, 'qty': 2}, {'id': 1, 'qty': 1}, {'id': 2, 'qty': 5}])});
    expect(need, {1: 3.0, 2: 5.0});
    expect(OrderMatcher.covers(need, {1: 3, 2: 5}), isTrue);
    expect(OrderMatcher.covers(need, {1: 4, 2: 6, 9: 1}), isTrue, reason: 'أكثر من الطلب ومعها مواد أخرى');
    expect(OrderMatcher.covers(need, {1: 3, 2: 4}), isFalse);
    expect(OrderMatcher.covers(const {}, {1: 1}), isFalse);
  });

  test('نفس الزبون: الهاتف يحسم، والاسم المطبَّع حين لا يوجد هاتفان', () {
    final o = {'customer_name': 'علي كاطع', 'phone': '07701234567'};
    expect(OrderMatcher.sameCustomer(o, 'ابو حسين', '+964 770 123 4567'), isTrue);
    expect(OrderMatcher.sameCustomer(o, 'علي گاطع', ''), isTrue);
    expect(OrderMatcher.sameCustomer(o, 'علي كاطع', '07809999999'), isFalse, reason: 'هاتفان مختلفان');
    expect(OrderMatcher.sameCustomer({'customer_name': 'ع', 'phone': ''}, 'ع', ''), isFalse, reason: 'اسم قصير جداً');
  });

  test('فاتورة يدوية لنفس الزبون وفيها كل المواد: يُربط الطلب وحده ويُبلَّغ الخادم', () async {
    final db = await _db();
    final o = await _order(db, 7, [{'id': 1, 'qty': 2}, {'id': 2, 'qty': 24}]);
    final inv = await _invoice(db, [(1, 2), (2, 24), (5, 1)], carton: 0);
    expect(await OrderMatcher.reconcile(db), 1);
    final r = await _row(db, o);
    expect(r['status'], 'done');
    expect(r['invoice_id'], inv);
    expect(r['link_source'], 'auto');
    expect((await SalesAgentStore.ordersToReport(db))['invoiced'], [o]);
    expect(await OrderMatcher.reconcile(db), 0, reason: 'مرة واحدة فقط');
    await db.close();
  });

  test('الكمية بالكرتون تُحسب بالوحدة الأساسية', () async {
    final db = await _db();
    final o = await _order(db, 8, [{'id': 2, 'qty': 24}]);
    await _invoice(db, [(2, 24)], carton: 12);
    expect(await OrderMatcher.reconcile(db), 1);
    expect((await _row(db, o))['status'], 'done');
    await db.close();
  });

  test('بيع عادي لزبون آخر بنفس المواد: اقتراح فقط، والحجز باقٍ', () async {
    final db = await _db();
    final o = await _order(db, 9, [{'id': 1, 'qty': 1}]);
    final inv = await _invoice(db, [(1, 1)], name: 'زبون نقدي');
    expect(await OrderMatcher.reconcile(db), 0);
    final r = await _row(db, o);
    expect(r['status'], 'new');
    expect(r['suggested_invoice_id'], inv);
    // صاحب المحل يؤكد الاقتراح
    await SalesAgentStore.setOrderStatus(db, o, 'done', invoiceId: inv, linkSource: 'manual');
    final after = await _row(db, o);
    expect(after['suggested_invoice_id'], isNull);
    expect(after['link_source'], 'manual');
    await db.close();
  });

  test('لا ربط: كمية أقل، فاتورة قبل الطلب، معلّقة، محذوفة، أو هاتف آخر', () async {
    final db = await _db();
    final o = await _order(db, 10, [{'id': 1, 'qty': 3}]);
    await _invoice(db, [(1, 2)]);
    await _invoice(db, [(1, 3)], after: const Duration(hours: -2));
    await _invoice(db, [(1, 3)], status: 'معلقة');
    await _invoice(db, [(1, 3)], deleted: 1);
    await _invoice(db, [(1, 3)], phone: '07809999999');
    expect(await OrderMatcher.reconcile(db), 0);
    final r = await _row(db, o);
    expect(r['status'], 'new');
    // الأخيرة تغطي المواد لزبون آخر: تُقترح فقط
    expect(r['suggested_invoice_id'], isNotNull);
    await db.close();
  });

  test('فاتورتان مطابقتان: لا تخمين، وفاتورة واحدة لا تُربط بطلبين', () async {
    final db = await _db();
    final a = await _order(db, 11, [{'id': 1, 'qty': 1}]);
    await _invoice(db, [(1, 1)]);
    await _invoice(db, [(1, 1)]);
    expect(await OrderMatcher.reconcile(db), 0, reason: 'فاتورتان لنفس الزبون');
    expect((await _row(db, a))['status'], 'new');

    final db2 = await _db();
    final x = await _order(db2, 1, [{'id': 1, 'qty': 1}]);
    final y = await _order(db2, 2, [{'id': 1, 'qty': 1}]);
    final inv = await _invoice(db2, [(1, 1)]);
    expect(await OrderMatcher.reconcile(db2), 1);
    expect((await _row(db2, x))['invoice_id'], inv, reason: 'الأقدم أولاً');
    expect((await _row(db2, y))['status'], 'new');
    expect((await OrderMatcher.candidates(db2, await _row(db2, y))).map((c) => c.id), isNot(contains(inv)),
        reason: 'المربوطة لا تُعرض لطلب آخر');
    await db.close();
    await db2.close();
  });

  test('إرجاع الطلب المرفوض للمفتوحة يمسح أي ربط قديم', () async {
    final db = await _db();
    final o = await _order(db, 12, [{'id': 1, 'qty': 1}]);
    await SalesAgentStore.setOrderStatus(db, o, 'dismissed');
    await SalesAgentStore.setOrderStatus(db, o, 'new');
    final r = await _row(db, o);
    expect(r['invoice_id'], isNull);
    expect(r['link_source'], isNull);
    await db.close();
  });
}
