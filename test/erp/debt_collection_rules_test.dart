// test/erp/debt_collection_rules_test.dart
//
// 📊 قواعد «سجل الديون» بكود البرنامج نفسه:
//   • نسبة التحصيل: المحصّل = تسديد نقد/شيك أو تحويل آجل إلى نقد فقط؛ الخصم والمرتجع
//     والتسوية ليست تحصيلاً، والشيك الراجع يُنقص المحصّل.
//   • أساس النسبة = رصيد أول المدة المدين + المستحق − التخفيضات غير النقدية، ولا نسبة بلا أساس.
//   • تواريخ الأقساط: يوم 31 لا يقفز إلى الشهر التالي.

import 'package:alnaser/erp/debts/debt_analytics.dart';
import 'package:alnaser/erp/debts/due_items_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  CollectionMove c(String? type, String? kind, double amt, {bool ret = false}) =>
      DebtAnalytics.classify(type: type, kind: kind, amount: amt, isReturn: ret);

  group('تصنيف حركات التحصيل', () {
    test('تسديد نقدي وشيك وتسديد قديم بلا وصف = تحصيل', () {
      expect(c('manual_payment', 'cash', -100), CollectionMove.collect);
      expect(c('manual_payment', 'cheque', -100), CollectionMove.collect);
      expect(c('manual_payment', null, -100), CollectionMove.collect);
      expect(c('Debt_Paid', null, -100), CollectionMove.collect);
      expect(c('invoice_payment_type_change', null, -100), CollectionMove.collect);
    });

    test('خصم ومرتجع وتسوية وتعديل فاتورة ليست تحصيلاً', () {
      expect(c('manual_payment', 'discount', -100), CollectionMove.other);
      expect(c('manual_payment', 'sales_return', -100), CollectionMove.other);
      expect(c('manual_payment', 'reconcile', -100), CollectionMove.other);
      expect(c('manual_payment', 'cash', -100, ret: true), CollectionMove.other);
      expect(c('return_payment', null, -100), CollectionMove.other);
      expect(c('invoice_update', null, -100), CollectionMove.other);
    });

    test('الزيادة مستحق، والشيك الراجع يُنقص المحصّل', () {
      expect(c('invoice_debt', null, 250), CollectionMove.charge);
      expect(c('manual_debt', 'cheque_bounce', 300), CollectionMove.bounce);
      expect(DebtAnalytics.collectedEffect(CollectionMove.collect, -300), 300);
      expect(DebtAnalytics.collectedEffect(CollectionMove.bounce, 300), -300);
      expect(DebtAnalytics.collectedEffect(CollectionMove.other, -50), 0);
    });
  });

  group('نسبة التحصيل', () {
    CollectionRow row({double opening = 0, double charged = 0, double collected = 0, double other = 0}) =>
        CollectionRow(
            customerId: 1,
            name: 'x',
            opening: opening,
            charged: charged,
            collected: collected,
            other: other,
            closing: opening + charged - collected - other);

    test('المرتجع يُطرح من الأساس ولا يُحسب محصّلاً', () {
      // أول المدة 1000، فواتير 1000، مرتجع 500، قبض نقدي 750 ⇒ 750 ÷ 1500 = 50%
      final r = row(opening: 1000, charged: 1000, collected: 750, other: 500);
      expect(r.base, 1500);
      expect(r.ratio, closeTo(50, 1e-9));
    });

    test('رصيد دائن أول المدة لا يدخل الأساس', () {
      final r = row(opening: -200, charged: 400, collected: 200);
      expect(r.base, 400);
      expect(r.ratio, closeTo(50, 1e-9));
    });

    test('لا مستحق ⇒ لا نسبة (لا 0% مضللة)', () {
      expect(row().ratio, isNull);
      expect(row(charged: 100, other: 100).ratio, isNull);
    });
  });

  group('تواريخ الأقساط', () {
    test('31 يناير + شهر = آخر فبراير', () {
      expect(installmentDate(DateTime(2027, 1, 31), 1), DateTime(2027, 2, 28));
      expect(installmentDate(DateTime(2028, 1, 31), 1), DateTime(2028, 2, 29));
      expect(installmentDate(DateTime(2027, 1, 31), 2), DateTime(2027, 3, 31));
      expect(installmentDate(DateTime(2027, 8, 31), 1), DateTime(2027, 9, 30));
    });

    test('عبور السنة', () {
      expect(installmentDate(DateTime(2026, 11, 15), 3), DateTime(2027, 2, 15));
      expect(installmentDate(DateTime(2026, 12, 31), 2), DateTime(2027, 2, 28));
      expect(installmentDate(DateTime(2026, 5, 10), 0), DateTime(2026, 5, 10));
    });
  });
}
