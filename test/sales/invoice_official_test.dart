// test/sales/invoice_official_test.dart
//
// 🧾 «بيانات رسمية» في «المزيد»: الرقم الضريبي، المرجع، الملاحظة المطبوعة، الاستحقاق.
//   • ما يُطبع: سطر لكل حقل مملوء فقط، والنص يُقص ويُنظّف.
//   • الحفظ لا يمسح المندوب، وحفظ المندوب لا يمسح البيانات الرسمية (كان INSERT OR REPLACE).
//   • الرقم الضريبي يُتذكر للعميل.
//   • الفواتير التي تجاوزت استحقاقها: دين فقط، محفوظة، والعميل ما زال عليه دين.
//   • مربع ما تحت الجدول في التصاميم: البيانات الرسمية ثم شروط الضمان.
// على قاعدة في الذاكرة بكود التطبيق نفسه.

import 'package:alnaser/erp/sales/invoice_extras.dart';
import 'package:alnaser/erp/sales/invoice_official.dart';
import 'package:alnaser/invoice_designer/invoice_print_data.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _db() async {
  final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false));
  await db.execute('''CREATE TABLE invoices (id INTEGER PRIMARY KEY, invoice_number TEXT, customer_id INTEGER,
      customer_name TEXT, total_amount REAL, invoice_date TEXT, payment_type TEXT, status TEXT, is_deleted INTEGER DEFAULT 0)''');
  await db.execute('CREATE TABLE customers (id INTEGER PRIMARY KEY, name TEXT, current_total_debt REAL, is_deleted INTEGER DEFAULT 0)');
  await db.execute('''CREATE TABLE invoice_extras (invoice_id INTEGER PRIMARY KEY, seller_id INTEGER, seller_name TEXT,
      commission_percent REAL, commission_amount REAL, delivery_method TEXT, shipping_company TEXT, shipping_no TEXT,
      order_ref TEXT, quote_ref TEXT, notes2 TEXT, updated_at TEXT, customer_tax TEXT, due_date TEXT)''');
  await db.execute('CREATE TABLE customer_tax_ids (customer_id INTEGER PRIMARY KEY, tax_no TEXT NOT NULL, updated_at TEXT NOT NULL)');
  await db.execute('''CREATE TABLE sellers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE,
      commission_percent REAL NOT NULL DEFAULT 0, phone TEXT, is_active INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL)''');
  return db;
}

void main() {
  sqfliteFfiInit();

  group('🧾 ما يُطبع', () {
    test('فارغ ⇒ لا أسطر ولا شيء تحت الجدول', () {
      expect(InvoiceOfficial.empty.lines(), isEmpty);
      expect(InvoiceOfficial.empty.isEmpty, isTrue);
      expect(InvoiceOfficial.empty.printFields['officialInfo'], '');
    });

    test('سطر لكل حقل مملوء فقط، والنص منظّف ومقصوص', () {
      final o = InvoiceOfficial(customerTax: '  123456  ', printNote: 'x' * 900, dueDate: DateTime(2027, 1, 15, 13, 40));
      final l = o.lines();
      expect(l[0], 'الرقم الضريبي للعميل: 123456');
      expect(l[1], 'تاريخ الاستحقاق: 2027/01/15');
      expect(l[2].length, InvoiceOfficial.maxNote);
      expect(l.length, 3); // المرجع فارغ: لا سطر له
      expect(o.filledCount, 3);
      expect(o.normalized().dueDate, DateTime(2027, 1, 15)); // يوم بلا وقت
    });

    test('مربع ما تحت الجدول: البيانات الرسمية ثم شروط الضمان، وعنوانه يتغيّر', () {
      InvoicePrintData data(Map<String, String> f) =>
          InvoicePrintData(company: const _Co(), fields: f, rows: const [], totals: const {});
      final both = data({'officialInfo': 'الرقم الضريبي للعميل: 9', 'warrantyTerms': 'لا يشمل الكسر'});
      expect(both.noteUnderTable, 'الرقم الضريبي للعميل: 9\nشروط الضمان: لا يشمل الكسر');
      expect(both.noteUnderTableTitle, 'بيانات الفاتورة');
      final terms = data({'warrantyTerms': 'لا يشمل الكسر'});
      expect(terms.noteUnderTable, 'لا يشمل الكسر');
      expect(terms.noteUnderTableTitle, 'شروط الضمان');
      expect(data(const {}).noteUnderTable, '');
    });
  });

  group('🗄️ الحفظ', () {
    test('حفظ البيانات الرسمية لا يمسح المندوب، وحفظ المندوب لا يمسحها', () async {
      final db = await _db();
      addTearDown(db.close);
      await db.insert('invoices', {'id': 1, 'total_amount': 100000.0, 'invoice_date': '2026-12-01', 'payment_type': 'دين', 'status': 'محفوظة'});
      final sid = await db.insert('sellers', {'name': 'علي', 'commission_percent': 5.0, 'created_at': '2026-01-01'});
      final extras = InvoiceExtrasService(db: () async => db);
      final store = InvoiceOfficialStore(db: () async => db);

      await extras.setSeller(1, sid);
      final official = InvoiceOfficial(customerTax: 'T-77', customerRef: 'PO-5', printNote: 'شكراً', dueDate: DateTime(2027, 1, 1));
      await store.save(1, official, customerId: 9);

      var row = (await extras.get(1))!;
      expect(row['seller_id'], sid);
      expect(row['commission_amount'], closeTo(5000, 1e-9));
      expect(await store.load(1), official);

      // تغيير المندوب بعدها (الطريق الذي كان يمسح الصف كله)
      final sid2 = await db.insert('sellers', {'name': 'حسن', 'commission_percent': 2.0, 'created_at': '2026-01-01'});
      await extras.setSeller(1, sid2);
      row = (await extras.get(1))!;
      expect(row['seller_id'], sid2);
      expect(await store.load(1), official, reason: 'البيانات الرسمية بقيت بعد تغيير المندوب');

      // إفراغ الحقول يحفظ فراغاً (لا تبقى القيمة القديمة)
      await store.save(1, InvoiceOfficial.empty);
      expect(await store.load(1), InvoiceOfficial.empty);
      expect((await extras.get(1))!['seller_id'], sid2);
    });

    test('الرقم الضريبي يُتذكر للعميل ويتحدّث', () async {
      final db = await _db();
      addTearDown(db.close);
      final store = InvoiceOfficialStore(db: () async => db);
      expect(await store.taxOf(3), '');
      await store.save(10, const InvoiceOfficial(customerTax: ' 111 '), customerId: 3);
      expect(await store.taxOf(3), '111');
      await store.save(11, const InvoiceOfficial(customerTax: '222'), customerId: 3);
      expect(await store.taxOf(3), '222');
      // فاتورة بلا رقم ضريبي لا تمسح المحفوظ
      await store.save(12, const InvoiceOfficial(customerRef: 'R'), customerId: 3);
      expect(await store.taxOf(3), '222');
    });
  });

  test('📅 تجاوزت الاستحقاق: دين محفوظ غير محذوف، وعميله ما زال عليه دين', () async {
    final db = await _db();
    addTearDown(db.close);
    await db.insert('customers', {'id': 1, 'name': 'أحمد', 'current_total_debt': 50000.0});
    await db.insert('customers', {'id': 2, 'name': 'سدّد', 'current_total_debt': 0.0});
    Future<void> inv(int id, int cust, String due, {String pay = 'دين', String status = 'محفوظة', int deleted = 0}) async {
      await db.insert('invoices', {
        'id': id, 'invoice_number': 'N$id', 'customer_id': cust, 'customer_name': cust == 1 ? 'أحمد' : 'سدّد',
        'total_amount': 70000.0, 'invoice_date': '2026-11-01', 'payment_type': pay, 'status': status, 'is_deleted': deleted,
      });
      await db.insert('invoice_extras', {'invoice_id': id, 'due_date': due});
    }

    await inv(1, 1, '2026-12-01'); // ✅ متأخرة 15 يوماً
    await inv(2, 1, '2026-12-20'); // لم يحن موعدها
    await inv(3, 2, '2026-11-01'); // عميلها سدّد كل شيء
    await inv(4, 1, '2026-11-01', pay: 'نقد'); // نقد
    await inv(5, 1, '2026-11-01', status: 'معلقة'); // معلّقة
    await inv(6, 1, '2026-11-01', deleted: 1); // محذوفة
    await inv(7, 1, '2026-12-16'); // يوم الاستحقاق نفسه: ليست متأخرة بعد

    final today = DateTime(2026, 12, 16);
    final list = await InvoiceOfficialStore(db: () async => db).pastDue(today: today);
    expect(list.map((p) => p.invoiceId), [1]);
    expect(list.single.daysLate(today), 15);
    expect(list.single.customerDebt, 50000);
  });
}

class _Co implements PrintCompany {
  const _Co();
  @override
  dynamic noSuchMethod(Invocation i) => i.memberName == #footerNote || i.memberName == #branch || i.memberName == #name ? '' : null;
}
