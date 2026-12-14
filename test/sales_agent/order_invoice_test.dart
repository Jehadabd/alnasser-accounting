// test/sales_agent/order_invoice_test.dart
//
// 🧾 طلب الموظف الذكي ← فاتورة جاهزة: مطابقة الزبون بالهاتف والاسم المطبَّع، والمواد بالسعر الذي
// قيل للزبون، والحروف المتبادلة (گ/ك، چ/ج…)، وربط الطلب برقم الفاتورة بعد الحفظ.
// التشغيل: flutter test test/sales_agent/order_invoice_test.dart

import 'dart:convert';

import 'package:alnaser/controllers/invoice_controller.dart';
import 'package:alnaser/models/invoice_input_data.dart';
import 'package:alnaser/models/invoice_item.dart';
import 'package:alnaser/sales_agent/order_invoice.dart';
import 'package:alnaser/sales_agent/sales_agent_store.dart';
import 'package:alnaser/services/database/core/database_helpers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _db() async {
  final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false));
  await db.execute('''CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT, unit TEXT, unit_price REAL, cost_price REAL,
      price1 REAL, created_at TEXT, last_modified_at TEXT, stock_quantity REAL, is_deleted INTEGER DEFAULT 0)''');
  await db.execute('''CREATE TABLE customers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, phone TEXT, address TEXT,
      is_deleted INTEGER DEFAULT 0, merged_into_id INTEGER)''');
  const t = '2026-01-01T00:00:00.000';
  await db.insert('products', {'id': 1, 'name': 'مادة البيع 1', 'unit': 'piece', 'unit_price': 1200, 'cost_price': 700, 'price1': 1200, 'created_at': t, 'last_modified_at': t});
  await db.insert('products', {'id': 2, 'name': 'سلك', 'unit': 'meter', 'unit_price': 750, 'cost_price': 500, 'price1': 750, 'created_at': t, 'last_modified_at': t});
  await db.insert('products', {'id': 3, 'name': 'محذوفة', 'unit': 'piece', 'unit_price': 1, 'price1': 1, 'created_at': t, 'last_modified_at': t, 'is_deleted': 1});
  return db;
}

void main() {
  sqfliteFfiInit();

  test('توحيد الحروف المتبادلة والأسماء والهواتف', () {
    expect(DatabaseHelpers.foldLetters('گلاص چاي پيپسي ڤيتامين کیک ٠٧٧'), 'كلاص جاي بيبسي فيتامين كيك 077');
    expect(OrderInvoice.nameKey('مُصطفى  أحمد'), OrderInvoice.nameKey('مصطفي احمد'));
    expect(OrderInvoice.nameKey('علي گاطع'), OrderInvoice.nameKey('علي كاطع'));
    expect(OrderInvoice.nameKey('فاطمة'), OrderInvoice.nameKey('فاطمه'));
    expect(OrderInvoice.phoneKey('07701234567'), '7701234567');
    expect(OrderInvoice.phoneKey('+964 770 123 4567'), '7701234567');
    expect(OrderInvoice.phoneKey('9647701234567'), '7701234567');
    expect(OrderInvoice.phoneKey('٠٧٧٠١٢٣٤٥٦٧'), '7701234567');
    expect(OrderInvoice.phoneKey('12'), '');
  });

  test('مطابقة الزبون: الهاتف أولاً، ثم الاسم المطبَّع، ولا تخمين عند الغموض', () async {
    final db = await _db();
    await db.insert('customers', {'name': 'علي كاطع', 'phone': '9647701234567'});
    await db.insert('customers', {'name': 'حيدر', 'phone': '9647809999999'});
    await db.insert('customers', {'name': 'سجاد', 'phone': null});
    await db.insert('customers', {'name': 'زينب', 'phone': '9647501111111', 'merged_into_id': 1});

    expect((await OrderInvoice.matchCustomer(db, 'ابو حسين', '0770 123 4567'))?['name'], 'علي كاطع', reason: 'الهاتف يكفي');
    expect((await OrderInvoice.matchCustomer(db, 'علي گاطع', null))?['name'], 'علي كاطع', reason: 'گ = ك');
    expect((await OrderInvoice.matchCustomer(db, 'سجّاد', '07700000000'))?['name'], 'سجاد', reason: 'حسابه بلا هاتف');
    expect(await OrderInvoice.matchCustomer(db, 'حيدر', '07701112222'), isNull, reason: 'الاسم نفسه برقم آخر = شخص آخر');
    expect(await OrderInvoice.matchCustomer(db, 'زينب', '07501111111'), isNull, reason: 'المدموج لا يُستعمل');
    await db.close();
  });

  test('مسودة الفاتورة من الطلب: السعر الذي قيل للزبون، والكلفة، والوحدة، والمحذوف يُنبَّه عليه', () async {
    final db = await _db();
    await db.insert('customers', {'name': 'علي كاطع', 'phone': '9647701234567', 'address': 'الكرادة'});
    await SalesAgentStore.saveOrders(db, [
      {
        'id': 9,
        'platform': 'messenger',
        'customer_name': 'علي',
        'phone': '07701234567',
        'address': 'الكرادة داخل',
        'items': [
          {'id': 1, 'name': 'مادة البيع 1', 'qty': 10, 'unit_price': 1000, 'price_kind': 'retail'},
          {'id': 2, 'name': 'سلك', 'qty': 2.5, 'unit_price': 750},
          {'id': 3, 'name': 'محذوفة', 'qty': 1, 'unit_price': 1},
        ],
      },
    ]);
    final o = await SalesAgentStore.order(db, 9);
    final b = await OrderInvoice.buildDraft(db, o!);
    expect(b.knownCustomer, isTrue);
    expect(b.missing, ['محذوفة']);
    final d = b.draft;
    expect(d['customerName'], 'علي كاطع', reason: 'اسم الحساب الموجود حتى لا يُنشأ زبون مكرر');
    expect(d['customerAddress'], 'الكرادة داخل');
    final items = (d['invoiceItems'] as List).cast<Map>();
    expect(items.length, 2);
    expect(items[0]['appliedPrice'], 1000, reason: 'سعر المحادثة لا سعر البطاقة');
    expect(items[0]['unitPrice'], 1200);
    expect(items[0]['itemTotal'], 10000);
    expect(items[0]['costPrice'], 7000);
    expect(items[0]['actualCostPrice'], 700);
    expect(items[0]['saleType'], 'قطعة');
    expect(items[0]['quantityIndividual'], 10);
    expect(items[1]['saleType'], 'متر');
    expect(items[1]['itemTotal'], 1875);
    expect(jsonEncode(d), isNotEmpty, reason: 'قابلة للحفظ كمسودة');

    await SalesAgentStore.setOrderStatus(db, 9, 'done', invoiceId: 321);
    final after = await SalesAgentStore.order(db, 9);
    expect([after!['status'], after['invoice_id']], ['done', 321]);
    await db.close();
  });

  test('زبون جديد: الاسم كما جاء في الطلب', () async {
    final db = await _db();
    final b = await OrderInvoice.buildDraft(db, {
      'id': 1,
      'customer_name': 'مصطفى',
      'phone': '07812345678',
      'items_json': jsonEncode([{'id': 1, 'qty': 1, 'unit_price': 1200}]),
    });
    expect(b.knownCustomer, isFalse);
    expect([b.draft['customerName'], b.draft['customerPhone']], ['مصطفى', '07812345678']);
    await db.close();
  });

  test('فاتورة الطلب نقداً تُحفظ مباشرة: المسدد = الصافي المعروض، بلا تبديل نوع الدفع', () async {
    final db = await _db();
    // طلب ثبّته الموظف الذكي: 10 أمتار سلك بـ 400 = 4,000
    final b = await OrderInvoice.buildDraft(db, {
      'id': 7,
      'customer_name': 'جهاد',
      'phone': '07705252906',
      'items_json': jsonEncode([{'id': 2, 'qty': 10, 'unit_price': 400}]),
    });
    final d = b.draft;
    expect(d['paymentType'], 'نقد');
    // كما تقرأ شاشة الفاتورة الأسطر من المسودة
    final items = [
      for (final m in (d['invoiceItems'] as List).cast<Map>())
        InvoiceItem(
          invoiceId: 0,
          productId: (m['productId'] as num?)?.toInt(),
          productName: m['productName'] as String,
          unit: m['unit'] as String,
          unitPrice: (m['unitPrice'] as num).toDouble(),
          appliedPrice: (m['appliedPrice'] as num).toDouble(),
          itemTotal: (m['itemTotal'] as num).toDouble(),
          quantityIndividual: (m['quantityIndividual'] as num?)?.toDouble(),
          saleType: m['saleType'] as String?,
          uniqueId: m['uniqueId'] as String?,
        ),
    ];
    InvoiceInputData input(double paid, {double loading = 0, double discount = 0}) => InvoiceInputData(
          customerName: d['customerName'] as String,
          customerPhone: d['customerPhone'] as String,
          customerAddress: d['customerAddress'] as String,
          paidAmount: paid,
          loadingFee: loading,
          discount: discount,
          paymentType: d['paymentType'] as String,
          selectedDate: DateTime(2026, 12, 14),
          invoiceItems: items,
        );
    final c = InvoiceController();

    // الخطأ القديم: الحفظ قرأ حقل «الواصل» المخفي، وهو فارغ في فاتورة الطلب ⇒ 0
    final old = c.validateInvoiceData(input(double.tryParse('${d['paidAmount']}'.replaceAll(',', '')) ?? 0.0));
    expect(old.isValid, isFalse);
    expect(old.errorMessage, contains('في حالة الدفع النقدي'));

    // الآن: المسدد في النقد هو الصافي نفسه الذي تعرضه الشاشة
    final due = InvoiceController.cashDue(items);
    expect(due, 4000);
    expect(c.validateInvoiceData(input(due)).isValid, isTrue);

    // ومع أجور نقل وخصم
    final due2 = InvoiceController.cashDue(items, loadingFee: 1000, discount: 500);
    expect(due2, 4500);
    expect(c.validateInvoiceData(input(due2, loading: 1000, discount: 500)).isValid, isTrue);
    expect(InvoiceController.cashDue(const [], discount: 10), 0, reason: 'لا مبلغ سالب');
    await db.close();
  });
}
