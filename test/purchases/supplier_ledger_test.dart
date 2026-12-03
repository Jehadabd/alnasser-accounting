// test/purchases/supplier_ledger_test.dart
//
// 🏭 الموردون بكود البرنامج نفسه:
//   • SupplierDebtReconciler: صف دين فاتورة الشراء بتاريخ الفاتورة (لا يوم إدخالها)،
//     والإلغاء يُسقط الدين، والتكرار لا يضاعفه.
//   • CostMethodPolicy.averageWithout: إخراج شراء من المتوسط المرجّح (تعديل/إلغاء فاتورة).

import 'package:alnaser/owner/ai_invoice/ai_invoice_engine.dart';
import 'package:alnaser/services/cost_method_policy.dart';
import 'package:alnaser/services/database/business/supplier_debt_reconciler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  group('دفتر المورد', () {
    late Database db;

    setUp(() async {
      db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
          options: OpenDatabaseOptions(singleInstance: false));
      await db.execute('CREATE TABLE suppliers (id INTEGER PRIMARY KEY, name TEXT, total_debt_iqd REAL, total_debt_usd REAL, '
          'current_balance REAL, total_invoices INTEGER, total_payments INTEGER, updated_at TEXT)');
      await db.execute('CREATE TABLE purchase_invoices (id INTEGER PRIMARY KEY, supplier_id INTEGER, invoice_number TEXT, '
          'total_amount REAL, paid_amount REAL, currency TEXT, status TEXT, date TEXT)');
      await db.execute('CREATE TABLE supplier_payments (id INTEGER PRIMARY KEY, supplier_id INTEGER, is_void INTEGER)');
      await db.execute('CREATE TABLE supplier_transactions (id INTEGER PRIMARY KEY AUTOINCREMENT, supplier_id INTEGER, '
          'transaction_date TEXT, amount_changed REAL, currency TEXT, balance_before REAL, balance_after REAL, '
          'transaction_type TEXT, description TEXT, invoice_id INTEGER, payment_id INTEGER, transaction_uuid TEXT, '
          'is_deleted INTEGER, created_at TEXT)');
      await db.insert('suppliers', {'id': 1, 'name': 'الفرات'});
      await db.insert('purchase_invoices', {
        'id': 10,
        'supplier_id': 1,
        'invoice_number': 'P-10',
        'total_amount': 150000,
        'paid_amount': 50000,
        'currency': 'IQD',
        'status': 'confirmed',
        'date': DateTime(2026, 11, 5).toIso8601String(),
      });
    });
    tearDown(() => db.close());

    Future<List<Map<String, Object?>>> rows() =>
        db.query('supplier_transactions', where: 'COALESCE(is_deleted, 0) = 0');
    Future<double> debt() async =>
        ((await db.query('suppliers', where: 'id = 1')).first['total_debt_iqd'] as num).toDouble();

    test('فاتورة مؤكدة: الباقي ديناً بتاريخ الفاتورة نفسه', () async {
      await SupplierDebtReconciler.reconcileInvoice(db, 10, reason: 'حفظ');
      final r = await rows();
      expect(r, hasLength(1));
      expect((r.first['amount_changed'] as num).toDouble(), 100000);
      expect(DateTime.parse('${r.first['transaction_date']}'), DateTime(2026, 11, 5));
      expect(await debt(), 100000);
    });

    test('التوفيق مرتين لا يضاعف الدين', () async {
      await SupplierDebtReconciler.reconcileInvoice(db, 10);
      await SupplierDebtReconciler.reconcileInvoice(db, 10);
      expect(await debt(), 100000);
    });

    test('إلغاء الفاتورة يُسقط دينها', () async {
      await SupplierDebtReconciler.reconcileInvoice(db, 10);
      await db.update('purchase_invoices', {'status': 'cancelled'}, where: 'id = 10');
      await SupplierDebtReconciler.reconcileInvoice(db, 10, reason: 'إلغاء');
      expect(await debt(), 0);
    });
  });

  group('عكس المتوسط المرجّح', () {
    test('10 بـ80 ثم شراء 10 بـ100 (متوسط 90): إخراج الشراء يعيد 80', () {
      final avg = CostMethodPolicy.average(stock: 10, cost: 80, qty: 10, newCost: 100);
      expect(avg, 90);
      expect(CostMethodPolicy.averageWithout(stock: 20, cost: avg, qty: 10, unitCost: 100), closeTo(80, 1e-9));
    });

    test('تعديل بلا تغيير بعد بيع 5: العكس ثم إعادة التأكيد يعيد الكلفة كما كانت', () {
      // بعد بيع 5 من 20 بكلفة 90
      final back = CostMethodPolicy.averageWithout(stock: 15, cost: 90, qty: 10, unitCost: 100)!;
      final again = CostMethodPolicy.average(stock: 5, cost: back, qty: 10, newCost: 100);
      expect(again, closeTo(90, 1e-9));
    });

    test('لا يبقى رصيد بعد الإخراج ⇒ لا عكس', () {
      expect(CostMethodPolicy.averageWithout(stock: 10, cost: 100, qty: 10, unitCost: 100), isNull);
      expect(CostMethodPolicy.averageWithout(stock: 6, cost: 100, qty: 10, unitCost: 100), isNull);
    });

    test('نتيجة صفرية أو سالبة ⇒ تبقى الكلفة الحالية', () {
      expect(CostMethodPolicy.averageWithout(stock: 12, cost: 50, qty: 10, unitCost: 100), isNull);
    });
  });

  group('مرتجع مشتريات بالمتوسط', () {
    test('إرجاع بسعر الشراء نفسه ثم إلغاء المرتجع يعيد الكلفة', () {
      // 20 قطعة بمتوسط 90؛ إرجاع 10 بسعر 100 ⇒ 10 بكلفة 80
      final out = CostMethodPolicy.averageWithout(stock: 20, cost: 90, qty: 10, unitCost: 100)!;
      expect(out, closeTo(80, 1e-9));
      // قيمة الباقي = القيمة الكلية − قيمة المُرجع (ما يُنقَص من حساب المخزون)
      expect(10 * out, closeTo(20 * 90 - 10 * 100, 1e-6));
      // إلغاء المرتجع: تعود 10 بكلفة 100
      expect(CostMethodPolicy.average(stock: 10, cost: out, qty: 10, newCost: 100), closeTo(90, 1e-9));
    });
  });

  group('قراءة فاتورة المورد على دفعات', () {
    test('الخصم في صفحة والإجمالي في أخرى: لا يضيع أيّهما', () {
      final m = AiInvoiceEngine.mergeChunks([
        {
          'line_items': [
            {'name': 'a'}
          ],
          'totals': {'discount': 5000},
        },
        {
          'line_items': [
            {'name': 'b'}
          ],
          'totals': {'grand_total': 95000, 'shipping': 0},
        },
      ]);
      final t = m['totals'] as Map;
      expect(t['discount'], 5000);
      expect(t['grand_total'], 95000);
    });
  });
}
