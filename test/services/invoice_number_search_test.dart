// test/services/invoice_number_search_test.dart
//
// 🔎 البحث برقم الفاتورة في «تعديل الفواتير»: كتابة «12026128» كانت تُظهر أولاً كل
// الفواتير الأحدث التي يبدأ رقمها بها (1202612898، 1202612897…) — أكثر من 100 فاتورة —
// والفاتورة 12026128 نفسها في آخر القائمة. الآن: المطابق تماماً أولاً، ثم ما يبدأ
// بالرقم، ثم ما يحتويه، والأرقام العربية «١٢٠» = «120».
// التشغيل: flutter test test/services/invoice_number_search_test.dart

import 'package:alnaser/services/database/dao/invoice_dao.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Database db;
  late InvoiceDao dao;

  setUp(() async {
    db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    await db.execute('''CREATE TABLE invoices (
        id INTEGER PRIMARY KEY AUTOINCREMENT, customer_name TEXT, customer_phone TEXT,
        customer_address TEXT, installer_name TEXT, invoice_date TEXT, payment_type TEXT,
        total_amount REAL, total_amount_cents INTEGER, discount REAL, discount_cents INTEGER,
        amount_paid_on_invoice REAL, amount_paid_cents INTEGER, loading_fee REAL,
        created_at TEXT, last_modified_at TEXT, customer_id INTEGER, status TEXT,
        return_amount REAL, is_locked INTEGER, points_rate REAL, created_by_user_id INTEGER,
        created_by_username TEXT, notes TEXT, invoice_uuid TEXT, creator_device_id TEXT,
        version INTEGER, monthly_sequence_number INTEGER, invoice_number TEXT,
        invoice_year INTEGER, invoice_month INTEGER, is_created_by_me INTEGER,
        is_synced INTEGER, restored_mark INTEGER, is_deleted INTEGER DEFAULT 0)''');
    dao = InvoiceDao(getDatabase: () async => db);
    Future<void> add(String no, String date) => db.insert('invoices', {
          'customer_name': 'عميل $no',
          'invoice_date': date,
          'payment_type': 'نقد',
          'total_amount': 1000.0,
          'discount': 0.0,
          'amount_paid_on_invoice': 1000.0,
          'loading_fee': 0.0,
          'created_at': date,
          'status': 'محفوظة',
          'invoice_number': no,
          'is_created_by_me': 1,
          'version': 1,
        });
    await add('12026128', '2026-12-05T00:27:46'); // الأقدم
    for (var k = 10; k < 140; k++) {
      await add('12026128$k', '2026-12-06T${(k % 24).toString().padLeft(2, '0')}:00:00'); // أحدث، يبدأ بالرقم
    }
    await add('9912026128', '2026-12-07T10:00:00'); // يحتوي الرقم في وسطه، الأحدث
  });
  tearDown(() => db.close());

  test('المطابق تماماً أول نتيجة رغم أنه الأقدم', () async {
    final r = await dao.getInvoicesPaginated(limit: 50, offset: 0, searchId: '12026128');
    expect(r.first.invoiceNumber, '12026128');
  });

  test('ثم ما يبدأ بالرقم، وما يحتويه في وسطه آخراً', () async {
    final all = <String>[];
    for (var page = 0; page < 4; page++) {
      final r = await dao.getInvoicesPaginated(limit: 50, offset: page * 50, searchId: '12026128');
      all.addAll(r.map((i) => i.invoiceNumber ?? ''));
    }
    expect(all.length, 132, reason: 'كل المطابقات تظهر عبر الصفحات بلا تكرار ولا نقص');
    expect(all.toSet().length, 132);
    expect(all.last, '9912026128');
    expect(all.sublist(1, 131).every((n) => n.startsWith('12026128')), isTrue);
  });

  test('الأرقام العربية والمسافات', () async {
    final r = await dao.getInvoicesPaginated(limit: 5, offset: 0, searchId: ' ١٢٠٢٦١٢٨ ');
    expect(r.first.invoiceNumber, '12026128');
    expect(InvoiceDao.normalizeInvoiceNo('۱۲ ٣'), '123');
  });

  test('بلا رقم: الترتيب بالأحدث كما كان', () async {
    final r = await dao.getInvoicesPaginated(limit: 1, offset: 0);
    expect(r.first.invoiceNumber, '9912026128');
  });
}
