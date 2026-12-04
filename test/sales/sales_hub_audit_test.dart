// test/sales/sales_hub_audit_test.dart
//
// 🧾 فحص «زر المبيعات» (p277) — بكود التطبيق نفسه:
//   • سعر المرتجع بعد خصم الفاتورة الكلي (discountShare).
//   • الفواتير غير المسددة: التخفيض المربوط بفاتورة يُطبَّق عليها لا على الأقدم.
//   • قاعدة عمولة المندوب = صافي الفاتورة بعد مرتجعاتها.
//   • باركود الميزان بالوحدة الأساسية (الغرام).
//   • تعديل طلب التوصيل لا يغيّر حالته.
//   • «الدين السابق» على الفاتورة المطبوعة (p279).
// التشغيل: flutter test test/sales/sales_hub_audit_test.dart

import 'package:alnaser/erp/debts/debt_analytics.dart';
import 'package:alnaser/erp/delivery/delivery_models.dart';
import 'package:alnaser/erp/delivery/delivery_store.dart';
import 'package:alnaser/erp/pos/scale_barcode.dart';
import 'package:alnaser/erp/sales/invoice_extras.dart';
import 'package:alnaser/erp/sales/sales_return_service.dart';
import 'package:alnaser/marketing/marketing_store.dart';
import 'package:alnaser/services/invoice_print_debt.dart';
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

  group('🧾 «الدين السابق» على الفاتورة المطبوعة', () {
    test('محفوظة آجلة: السابق = الحالي − متبقيها، فالسابق + المتبقي = الحالي', () {
      final prev = InvoicePrintDebt.previous(customerDebtNow: 1000, invoiceEffect: 100, saved: true);
      expect(prev, 900);
      expect(prev + 100, 1000);
    });
    test('محفوظة نقدية (أثرها صفر): السابق = الحالي', () {
      expect(InvoicePrintDebt.previous(customerDebtNow: 1000, invoiceEffect: 0, saved: true), 1000);
    });
    test('غير محفوظة: دين العميل لا يشملها بعد ⇒ السابق كما هو', () {
      expect(InvoicePrintDebt.previous(customerDebtNow: 1000, invoiceEffect: 100, saved: false), 1000);
    });
    test('عميل له رصيد دائن: لا يُقصّ إلى صفر', () {
      expect(InvoicePrintDebt.previous(customerDebtNow: 50, invoiceEffect: 100, saved: true), -50);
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

  test('🚚 أجور التسوية: تظهر «غير مسجّلة» حتى تُسجَّل، ومعرّفها المحجوز ثابت', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    addTearDown(db.close);
    await DeliveryStore.ensureSchema(db);
    await db.execute(
        'CREATE TABLE transactions (id INTEGER PRIMARY KEY, transaction_uuid TEXT, is_deleted INTEGER DEFAULT 0)');
    final s = DeliveryStore(db: () async => db);
    final cid = await s.saveCompany(DeliveryCompany(name: 'شركة'));
    final id = await s.saveOrder(
        DeliveryOrder(companyId: cid, customerName: 'زبون', codFils: 1000000, feeFils: 50000, createdAt: DateTime(2026, 11, 1)));
    var o = (await s.orders(companyId: cid)).single;
    await s.setStatus(o, DeliveryStatus.out);
    o = (await s.orders(companyId: cid)).single;
    await s.setStatus(o, DeliveryStatus.delivered);
    final st = await s.settle(cid);
    expect(st.id, isPositive);
    expect(id, isPositive);

    var pend = await s.unpostedFees(cid);
    expect(pend.single.feeFils, 50000);
    final u1 = await s.feeTxUuid(pend.single.id, () => 'uuid-1');
    final u2 = await s.feeTxUuid(pend.single.id, () => 'uuid-2');
    expect(u1, 'uuid-1');
    expect(u2, 'uuid-1'); // إعادة المحاولة بالمعرّف نفسه ⇒ لا أجرة مكررة

    await db.insert('transactions', {'transaction_uuid': 'uuid-1'});
    pend = await s.unpostedFees(cid);
    expect(pend, isEmpty);

    // حُذفت معاملة الأجور ⇒ تعود غير مسجّلة وبمعرّف جديد
    await db.update('transactions', {'is_deleted': 1}, where: 'transaction_uuid = ?', whereArgs: ['uuid-1']);
    pend = await s.unpostedFees(cid);
    expect(pend.length, 1);
    expect(await s.feeTxUuid(pend.single.id, () => 'uuid-3'), 'uuid-3');
  });

  test('📣 منشور بقي «يُنشر» بعد انقطاع ⇒ «فشل» ظاهر، والحديث لا يُمس', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    addTearDown(db.close);
    await MarketingStore.ensureSchema(db);
    final s = MarketingStore(db: () async => db);
    final now = DateTime(2026, 12, 4, 12);
    final a = await s.savePost(MkPost(text: 'قديم', at: now.subtract(const Duration(hours: 1))));
    final b = await s.savePost(MkPost(text: 'حديث', at: now));
    expect(await s.claim(a), isTrue);
    expect(await s.claim(b), isTrue);
    // حجز «a» قبل 30 دقيقة، و«b» الآن
    await db.update('mk_posts', {'claimed_at': now.subtract(const Duration(minutes: 30)).toIso8601String()},
        where: 'id = ?', whereArgs: [a]);
    await db.update('mk_posts', {'claimed_at': now.toIso8601String()}, where: 'id = ?', whereArgs: [b]);
    expect(await s.recoverStale(now), 1);
    final posts = {for (final p in await s.posts()) p.id: p};
    expect(posts[a]!.status, MkStatus.failed);
    expect(posts[a]!.error, isNotNull);
    expect(posts[b]!.status, MkStatus.publishing);
    // منشور يُنشر الآن لا يُعدَّل ولا يُحذف
    expect(await s.deletePost(b), isFalse);
    await expectLater(s.savePost(MkPost(id: b, text: 'x', at: now)), throwsA(anything));
  });
}
