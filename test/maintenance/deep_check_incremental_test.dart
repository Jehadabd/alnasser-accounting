// test/maintenance/deep_check_incremental_test.dart
// 🔖 الفحص العميق السريع: يفحص ما تغيّر منذ آخر فحص فقط — ومع ذلك لا يفوته
// تعديل فاتورة قديمة أو معاملة قديمة، ولا «تختفي» ملاحظة قبل أن تُحل.

import 'package:alnaser/services/database/business/deep_check_watermark.dart';
import 'package:alnaser/services/database/business/financial_black_box.dart';
import 'package:alnaser/services/database/business/financial_deep_check.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Database db;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    await db.execute('CREATE TABLE customers (id INTEGER PRIMARY KEY, name TEXT, current_total_debt REAL DEFAULT 0, '
        'is_deleted INTEGER DEFAULT 0, sync_uuid TEXT)');
    await db.execute('CREATE TABLE invoices (id INTEGER PRIMARY KEY, invoice_number TEXT, customer_id INTEGER, '
        'customer_name TEXT, payment_type TEXT, total_amount REAL, amount_paid_on_invoice REAL DEFAULT 0, '
        'status TEXT, is_deleted INTEGER DEFAULT 0, is_created_by_me INTEGER DEFAULT 1)');
    await db.execute('CREATE TABLE transactions (id INTEGER PRIMARY KEY, customer_id INTEGER, amount_changed REAL, '
        'transaction_date TEXT, invoice_id INTEGER, transaction_uuid TEXT, transaction_type TEXT, '
        'is_deleted INTEGER DEFAULT 0, is_created_by_me INTEGER DEFAULT 1)');
    await FinancialBlackBox.ensure(db);
    // 300 فاتورة دين سليمة قديمة
    for (var c = 1; c <= 30; c++) {
      await db.insert('customers', {'id': c, 'name': 'عميل $c', 'current_total_debt': 10 * 100.0});
      for (var k = 0; k < 10; k++) {
        final id = c * 100 + k;
        await db.insert('invoices', {
          'id': id,
          'invoice_number': 'F$id',
          'customer_id': c,
          'customer_name': 'عميل $c',
          'payment_type': 'دين',
          'total_amount': 150.0,
          'amount_paid_on_invoice': 50.0,
        });
        await db.insert('transactions', {
          'customer_id': c,
          'amount_changed': 100.0,
          'transaction_date': '2020-01-01',
          'invoice_id': id,
          'transaction_uuid': 'u$id',
          'transaction_type': 'invoice_debt_sync',
        });
      }
    }
  });
  tearDown(() => db.close());

  Future<int> pending() async =>
      ((await db.rawQuery('SELECT COUNT(*) AS n FROM ${DeepCheckWatermark.dirty}')).first['n'] as num).toInt();

  test('أول فحص كامل، والتالي سريع لا يفحص إلا ما تغيّر', () async {
    final r1 = await FinancialDeepCheck.runTracked(db);
    expect(r1.full, isTrue, reason: 'أول مرة: لا سجل موثوق قبلها');
    expect(r1.errors, 0, reason: r1.asText());
    expect(r1.passed.any((p) => p.contains('300 فاتورة')), isTrue, reason: r1.asText());

    final r2 = await FinancialDeepCheck.runTracked(db);
    expect(r2.full, isFalse);
    expect(r2.errors, 0);
    expect(r2.passed.any((p) => p.contains('(0 فاتورة)')), isTrue, reason: r2.asText());

    final r3 = await FinancialDeepCheck.runTracked(db, forceFull: true);
    expect(r3.full, isTrue, reason: 'الفحص الكامل عند الطلب');
  });

  test('تعديل فاتورة قديمة بعد آخر فحص يُكشف في الفحص السريع، ويبقى حتى يُحل', () async {
    await FinancialDeepCheck.runTracked(db);
    // فاتورة من 2020 تُعدَّل اليوم بلا تحديث سجل الديون (خطأ مقصود)
    await db.update('invoices', {'total_amount': 250.0}, where: 'id = ?', whereArgs: [705]);

    final r = await FinancialDeepCheck.runTracked(db);
    expect(r.full, isFalse);
    expect(r.errors, greaterThan(0), reason: r.asText());
    expect(r.asText(), contains('F705'));

    // لا تغيير جديد — ومع ذلك الملاحظة تبقى (لا تختفي لأن الفاتورة «لم تتغير»)
    final again = await FinancialDeepCheck.runTracked(db);
    expect(again.full, isFalse);
    expect(again.asText(), contains('F705'), reason: 'الملاحظة المفتوحة تُفحص كل مرة حتى تُحل');

    // تُحل ⇒ تختفي، والسجل يفرغ
    await db.update('invoices', {'total_amount': 150.0}, where: 'id = ?', whereArgs: [705]);
    final fixed = await FinancialDeepCheck.runTracked(db);
    expect(fixed.errors, 0, reason: fixed.asText());
    expect(await pending(), 0);
  });

  test('تغيير مبلغ معاملة قديمة مباشرة يُكشف (العميل والفاتورة معاً)', () async {
    await FinancialDeepCheck.runTracked(db);
    await db.update('transactions', {'amount_changed': 90.0}, where: 'invoice_id = ?', whereArgs: [1203]);
    final r = await FinancialDeepCheck.runTracked(db);
    expect(r.full, isFalse);
    final t = r.asText();
    expect(t, contains('F1203'));
    expect(t, contains('عميل 12'), reason: 'رصيد العميل لم يعد = مجموع معاملاته');
  });

  test('تغيير أثناء الفحص لا يضيع: يبقى للفحص التالي', () async {
    await FinancialDeepCheck.runTracked(db);
    final snap = await DeepCheckWatermark.begin(db);
    // يحدث «أثناء» الفحص
    await db.update('invoices', {'total_amount': 999.0}, where: 'id = ?', whereArgs: [301]);
    await DeepCheckWatermark.finish(db, snap: snap, full: false, open: const {});
    expect(await pending(), 1, reason: 'سجل فوق الحدّ يبقى');
    final r = await FinancialDeepCheck.runTracked(db);
    expect(r.asText(), contains('F301'));
  });

  test('مشغّل جديد (جدول ظهر بعد آخر فحص) يجعل الفحص التالي كاملاً', () async {
    await FinancialDeepCheck.runTracked(db);
    await db.execute('CREATE TABLE invoice_adjustments (id INTEGER PRIMARY KEY, invoice_id INTEGER, '
        'amount_delta REAL, settlement_payment_type TEXT)');
    final r = await FinancialDeepCheck.runTracked(db);
    expect(r.full, isTrue);
    final r2 = await FinancialDeepCheck.runTracked(db);
    expect(r2.full, isFalse);
  });
}
