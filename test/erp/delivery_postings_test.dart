// test/erp/delivery_postings_test.dart
//
// 📒 محاسبة التوصيل عبر الوسيط:
//   • التسوية تنقل دين الفاتورة المسلَّمة من الزبون إلى الشركة، وأجور المحل فقط مصروف،
//     فيصير رصيد الشركة = الصافي الذي يدفعه الوسيط (ووصل القبض به يصفّره).
//   • انقطاع في منتصف التسجيل ثم إعادة: لا تكرار؛ ومعاملة حُذفت تُسجَّل بمعرّف جديد.
//   • «الوسيط» يُربط بحساب في سجل الديون مرة واحدة.
//   • فاتورة الوسيط لا تُحفظ «نقد»، وقسم التوصيل يبقى مع الفاتورة المعلّقة والمسودة.

import 'package:alnaser/accounting/accounting_schema.dart';
import 'package:alnaser/erp/debts/customer_money.dart' show CustomerTxKind, CustomerTxKindX;
import 'package:alnaser/erp/delivery/delivery_models.dart';
import 'package:alnaser/erp/delivery/delivery_postings.dart';
import 'package:alnaser/erp/delivery/delivery_store.dart';
import 'package:alnaser/erp/delivery/invoice_delivery_section.dart';
import 'package:alnaser/erp/erp_posting.dart';
import 'package:alnaser/erp/erp_schema.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _db() async {
  final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath, options: OpenDatabaseOptions(singleInstance: false));
  await db.execute('CREATE TABLE invoices (id INTEGER PRIMARY KEY, invoice_number TEXT, customer_name TEXT, invoice_date TEXT, status TEXT, is_deleted INTEGER DEFAULT 0)');
  await db.execute('CREATE TABLE customers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, is_deleted INTEGER DEFAULT 0)');
  await db.execute('''CREATE TABLE transactions (id INTEGER PRIMARY KEY AUTOINCREMENT, customer_id INTEGER, amount_changed REAL,
      transaction_uuid TEXT UNIQUE, note TEXT, kind TEXT, is_deleted INTEGER DEFAULT 0)''');
  await AccountingSchema.ensure(db);
  await ErpSchema.ensure(db);
  await DeliveryStore.ensureSchema(db);
  return db;
}

/// سجل ديون مزيف بنفس قاعدة CustomerMoney.post: معرّف موجود (ولو محذوفاً) لا يُسجَّل مرتين.
class _Ledger {
  _Ledger(this.db);
  final Database db;
  int calls = 0;
  int? failAt;

  Future<String> post({
    required int customerId,
    required double amount,
    required CustomerTxKind kind,
    required String note,
    required DateTime date,
    required String refType,
    required int refId,
    required String presetUuid,
  }) async {
    calls++;
    if (failAt == calls) throw StateError('انقطع التيار');
    final had = await db.query('transactions', where: 'transaction_uuid = ?', whereArgs: [presetUuid]);
    if (had.isEmpty) {
      await db.insert('transactions',
          {'customer_id': customerId, 'amount_changed': amount, 'transaction_uuid': presetUuid, 'note': note, 'kind': kind.key});
    }
    return presetUuid;
  }

  Future<double> balance(int customerId) async {
    final r = await db.rawQuery(
        'SELECT COALESCE(SUM(amount_changed), 0) AS b FROM transactions WHERE customer_id = ? AND COALESCE(is_deleted, 0) = 0',
        [customerId]);
    return (r.first['b'] as num).toDouble();
  }
}

/// طلب وسيط مسلَّم/راجع. المبالغ بالدينار.
DeliveryOrder _order(int companyId, String ref,
        {required int customer, required int due, required int cod, required int fee, ExtState state = ExtState.delivered, FeePayer payer = FeePayer.customer}) =>
    DeliveryOrder(
      companyId: companyId,
      invoiceNumber: 'F-$ref',
      customerName: 'زبون $customer',
      codFils: cod * 100,
      feeFils: fee * 100,
      status: state.local,
      createdAt: DateTime(2026, 12, 1),
      ext: DeliveryExt(ref: ref, qrId: 'Q$ref', state: state, feePayer: payer, customerId: customer, dueFils: due * 100),
    );

void main() {
  sqfliteFfiInit();

  test('📒 التسوية: الدين ينتقل للشركة، وأجور المحل وحدها مصروف، ورصيد الشركة = الصافي', () async {
    final db = await _db();
    addTearDown(db.close);
    final store = DeliveryStore(db: () async => db);
    final ledger = _Ledger(db);
    final p = DeliveryPostings(store: store, post: ledger.post);
    var co = await store.waseetCompany();
    var created = 0;
    Future<int> create(String name) async {
      created++;
      return db.insert('customers', {'name': name});
    }

    co = await p.ensureAccount(co, db, create);
    expect(co.customerId, isNotNull);
    expect((await p.ensureAccount(await store.waseetCompany(), db, create)).customerId, co.customerId);
    expect(created, 1, reason: 'حساب واحد للوسيط');

    // أ: الزبون يدفع الأجور (تقدير 5000، الفعلية 6000) • ب: المحل يدفع 5000 • ج: راجع بأجرة 2000
    await store.saveOrder(_order(co.id!, 'a', customer: 11, due: 25000, cod: 30000, fee: 6000));
    await store.saveOrder(_order(co.id!, 'b', customer: 12, due: 10000, cod: 10000, fee: 5000, payer: FeePayer.shop));
    await store.saveOrder(_order(co.id!, 'c', customer: 13, due: 8000, cod: 8000, fee: 2000, state: ExtState.returned, payer: FeePayer.shop));

    final r = await store.settle(co.id!);
    expect(r.balance.netFils, 2700000, reason: 'التحصيل 40000 − أجور الشركة 13000');
    expect(r.balance.transferFils, 3500000, reason: 'أ 25000 + ب 10000 (الراجع لا يُنقل)');
    expect(r.balance.expenseFils, 800000, reason: 'أ 6000−5000 + ب 5000 + ج 2000');

    final pend = await p.pending(co.id!);
    expect(pend.transfers.map((t) => t.customerId), [11, 12]);
    expect(pend.feeFils, 800000);

    // انقطاع بعد معاملة واحدة ⇒ الإعادة تكمل بلا تكرار
    ledger.failAt = 2;
    await expectLater(p.postAll(co), throwsStateError);
    expect((await p.pending(co.id!)).isEmpty, isFalse);
    ledger.failAt = null;
    await p.postAll(co);
    expect((await p.pending(co.id!)).isEmpty, isTrue);
    expect(await db.query('transactions'), hasLength(5), reason: 'نقلان (×2) + أجور');

    expect(await ledger.balance(11), -25000);
    expect(await ledger.balance(12), -10000);
    expect(await ledger.balance(13), 0, reason: 'الراجع: دينه يبقى حتى مرتجع المبيعات');
    expect(await ledger.balance(co.customerId!), 27000, reason: 'رصيد الشركة = الصافي ⇒ وصل القبض به يصفّره');

    // معاملة حُذفت ⇒ تظهر منتظرة وتُسجَّل بمعرّف جديد
    await db.update('transactions', {'is_deleted': 1}, where: 'customer_id = ?', whereArgs: [11]);
    expect((await p.pending(co.id!)).transfers.single.customerId, 11);
    await p.postAll(co);
    expect(await ledger.balance(11), -25000);
    expect(await ledger.balance(co.customerId!), 27000, reason: 'طرف الشركة لم يتكرر');
  });

  test('📒 تسوية فاتورة الوسيط: طلباتها فقط، وطلب غير مسلَّم يوقفها', () async {
    final db = await _db();
    addTearDown(db.close);
    final store = DeliveryStore(db: () async => db);
    final co = await store.waseetCompany();
    final a = await store.saveOrder(_order(co.id!, 'a', customer: 11, due: 1000, cod: 1000, fee: 0));
    final b = await store.saveOrder(_order(co.id!, 'b', customer: 12, due: 2000, cod: 2000, fee: 0));
    final c = await store.saveOrder(_order(co.id!, 'c', customer: 13, due: 3000, cod: 3000, fee: 0, state: ExtState.out));
    await expectLater(store.settle(co.id!, orderIds: [a, c]), throwsA(anything));
    final r = await store.settle(co.id!, orderIds: [a]);
    expect(r.balance.orders.map((o) => o.id), [a]);
    expect((await store.orderById(b))!.settled, isFalse);
    expect((await store.orderById(a))!.settled, isTrue);
  });

  test('📒 الدفتر: نقل الدين على حساب وسيط خاص (لا إيراد ولا صندوق)', () async {
    final db = await _db();
    addTearDown(db.close);
    final acc = await ErpPosting.customerCounter(db, 'delivery_transfer');
    final row = (await db.query('accounts', where: 'id = ?', whereArgs: [acc])).single;
    expect(row['system_key'], 'delivery_transit');
    expect(ErpPosting.customerKindLabel('delivery_transfer'), contains('شركة التوصيل'));
  });

  test('💰 تغيير المبلغ قبل الإرسال: ما يخص الفاتورة = المبلغ دون أجور الزبون', () {
    final o = _order(1, 'x', customer: 1, due: 25000, cod: 30000, fee: 5000);
    expect(o.withCod(3200000).ext!.dueFils, 2700000);
    expect(o.withCod(100000).ext!.dueFils, 0, reason: 'لا سالب');
    final shop = _order(1, 'y', customer: 1, due: 10000, cod: 10000, fee: 5000, payer: FeePayer.shop);
    expect(shop.withCod(1200000).ext!.dueFils, 1200000);
  });

  testWidgets('🚚 فاتورة الوسيط لا تُحفظ «نقد»، وقسم التوصيل يبقى مع المعلّقة والمسودة', (tester) async {
    final db = await tester.runAsync(_db);
    addTearDown(() => db!.close());
    final store = DeliveryStore(db: () async => db!);
    final d = InvoiceDeliveryDraft(store: store, db: () async => db!);
    addTearDown(d.dispose);
    expect(d.saveBlocker(paymentType: 'نقد'), isNull, reason: 'ليست توصيلاً');
    d.enabled = true;
    expect(d.saveBlocker(paymentType: 'نقد'), contains('دين'));
    expect(d.saveBlocker(paymentType: 'دين'), isNull);

    d.ext = const DeliveryExt(cityId: '1', cityName: 'بغداد', regionId: '5', regionName: 'الكرادة', packageSize: '2', feePayer: FeePayer.shop);
    d.location.text = 'قرب الجسر';
    d.goods.text = 'ملابس';
    d.items.text = '3';
    d.fee.text = '5000';
    await tester.runAsync(() => d.saveHeld(42));

    final back = InvoiceDeliveryDraft(store: store, db: () async => db!);
    addTearDown(back.dispose);
    await tester.runAsync(() => back.loadFor(42));
    expect(back.enabled, isTrue);
    expect(back.current().regionName, 'الكرادة');
    expect(back.current().feePayer, FeePayer.shop);
    expect(back.current().items, 3);
    expect(back.location.text, 'قرب الجسر');
    expect(back.feeFils, 500000);
    expect(back.saved, isNull, reason: 'لا طلب ولا مفتاح إرسال من المسودة');

    // المسودة (JSON): نفس القيم؛ والتالف يُترك بلا خطأ
    back.restoreDraft(d.toDraft());
    expect(back.current().cityName, 'بغداد');
    back.restoreDraft({'v': 99});
    expect(back.enabled, isFalse);
    back.restoreDraft('خطأ');
    expect(back.enabled, isFalse);

    // إلغاء التوصيل قبل التعليق يمسح ما حُفظ
    d.enabled = false;
    await tester.runAsync(() => d.saveHeld(42));
    await tester.runAsync(() => back.loadFor(42));
    expect(back.enabled, isFalse);
  });
}
