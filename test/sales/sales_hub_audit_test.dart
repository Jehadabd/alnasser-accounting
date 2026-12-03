// test/sales/sales_hub_audit_test.dart
//
// 🧾 فحص «زر المبيعات» (p277) — بكود التطبيق نفسه:
//   • سعر المرتجع بعد خصم الفاتورة الكلي (discountShare).
//   • الفواتير غير المسددة: التخفيض المربوط بفاتورة يُطبَّق عليها لا على الأقدم.
//   • قاعدة عمولة المندوب = صافي الفاتورة بعد مرتجعاتها.
//   • باركود الميزان بالوحدة الأساسية (الغرام).
//   • تعديل طلب التوصيل لا يغيّر حالته.
// التشغيل: flutter test test/sales/sales_hub_audit_test.dart

import 'package:alnaser/erp/debts/debt_analytics.dart';
import 'package:alnaser/erp/delivery/delivery_models.dart';
import 'package:alnaser/erp/delivery/delivery_store.dart';
import 'package:alnaser/erp/pos/scale_barcode.dart';
import 'package:alnaser/erp/sales/invoice_extras.dart';
import 'package:alnaser/erp/sales/sales_return_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('🧾 سعر المرتجع بعد خصم الفاتورة', () {
    test('خصم 10,000 على مواد بـ 100,000 ⇒ 0.9', () {
      expect(SalesReturnService.discountShare(discount: 10000, itemsTotal: 100000), closeTo(0.9, 1e-12));
    });
    test('بلا خصم أو بلا مواد ⇒ 1', () {
      expect(SalesReturnService.discountShare(discount: 0, itemsTotal: 100000), 1);
      expect(SalesReturnService.discountShare(discount: 5000, itemsTotal: 0), 1);
      expect(SalesReturnService.discountShare(discount: -5, itemsTotal: 100), 1);
    });
    test('خصم أكبر من المواد ⇒ 0 (لا سعر سالب)', () {
      expect(SalesReturnService.discountShare(discount: 150, itemsTotal: 100), 0);
    });
  });

  group('📄 الفواتير غير المسددة', () {
    Map<String, Object?> tx(String d, double amt, [int? inv]) =>
        {'transaction_date': d, 'amount_changed': amt, 'invoice_id': inv};

    test('تخفيض فاتورة (تعديل بالنقص) يُطبَّق عليها لا على الأقدم', () {
      final open = DebtAnalytics.openByInvoiceForTest([
        tx('2026-11-01', 100000, 1),
        tx('2026-11-05', 50000, 2),
        tx('2026-11-06', -20000, 2), // تعديل الفاتورة 2 بالنقص
      ]);
      expect(open[1], closeTo(100000, 1e-9));
      expect(open[2], closeTo(30000, 1e-9));
    });

    test('تسديد بلا فاتورة ⇒ الأقدم أولاً، والمجموع يطابق الحركات', () {
      final txs = [
        tx('2026-11-01', 100000, 1),
        tx('2026-11-05', 50000, 2),
        tx('2026-11-07', -120000),
      ];
      final open = DebtAnalytics.openByInvoiceForTest(txs);
      expect(open.containsKey(1), isFalse);
      expect(open[2], closeTo(30000, 1e-9));
      final sum = txs.fold<double>(0, (s, t) => s + (t['amount_changed'] as double));
      expect(open.values.fold<double>(0, (s, v) => s + v), closeTo(sum, 1e-9));
    });

    test('تخفيض أكبر من الفاتورة: الزائد يذهب للأقدم', () {
      final open = DebtAnalytics.openByInvoiceForTest([
        tx('2026-11-01', 100000, 1),
        tx('2026-11-05', 50000, 2),
        tx('2026-11-06', -70000, 2),
      ]);
      expect(open.containsKey(2), isFalse);
      expect(open[1], closeTo(80000, 1e-9));
    });
  });

  group('🏷️ عمولة المندوب', () {
    test('على الصافي بعد المرتجعات، ولا تقل عن صفر', () {
      expect(InvoiceExtrasService.commissionBase(total: 200000, returns: 50000), 150000);
      expect(InvoiceExtrasService.commissionBase(total: 200000, returns: 250000), 0);
      expect(InvoiceExtrasService.commissionBase(total: 200000, returns: 0), 200000);
    });
  });

  group('⚖️ باركود الميزان', () {
    test('مادة بالغرام: الكيلو × 1000؛ وبالكيلو كما هو', () {
      expect(ScaleBarcode.baseQty(ScaleHit(1, 1250, 1.25, 'غرام')), closeTo(1250, 1e-9));
      expect(ScaleBarcode.baseQty(ScaleHit(1, 1250, 1.25, 'كيلو')), closeTo(1.25, 1e-12));
    });
  });

  test('🚚 تعديل طلب التوصيل لا يغيّر حالته (الحالة لها انتقالاتها)', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    addTearDown(db.close);
    await DeliveryStore.ensureSchema(db);
    final s = DeliveryStore(db: () async => db);
    final cid = await s.saveCompany(DeliveryCompany(name: 'شركة'));
    final created = DateTime(2026, 11, 1);
    final id = await s.saveOrder(DeliveryOrder(companyId: cid, customerName: 'زبون', codFils: 100, feeFils: 10, createdAt: created));
    // نموذج تعديل يحمل حالة «سُلّم» — لا يقفز الطلب إليها
    await s.saveOrder(DeliveryOrder(
        id: id, companyId: cid, customerName: 'زبون', codFils: 200, feeFils: 10, createdAt: created, status: DeliveryStatus.delivered));
    final o = (await s.orders(companyId: cid)).single;
    expect(o.status, DeliveryStatus.pending);
    expect(o.codFils, 200);
  });
}
