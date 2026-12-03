// test/erp/discount_limit_test.dart
//
// 🏷️ أقصى خصم كلي على الفاتورة بكود البرنامج نفسه (InvoiceDiscountLimit.maxDiscount).

import 'package:alnaser/erp/control/discount_limit.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('الموظف: النسبة من قيمة البضاعة مقرّبة للأسفل', () {
    expect(InvoiceDiscountLimit.maxDiscount(goodsTotal: 100000, pct: 50, isAdmin: false), 50000);
    expect(InvoiceDiscountLimit.maxDiscount(goodsTotal: 100000, pct: 10, isAdmin: false), 10000);
    expect(InvoiceDiscountLimit.maxDiscount(goodsTotal: 3333, pct: 10, isAdmin: false), 333);
    expect(InvoiceDiscountLimit.maxDiscount(goodsTotal: 100000, pct: 0, isAdmin: false), 0);
  });

  test('المدير: بلا حد نسبي لكن الخصم لا يبلغ قيمة البضاعة', () {
    expect(InvoiceDiscountLimit.maxDiscount(goodsTotal: 100000, pct: 10, isAdmin: true), 99999);
  });

  test('النسبة خارج المدى تُصحَّح، ولا خصم على فاتورة فارغة', () {
    expect(InvoiceDiscountLimit.normalize(150), 99);
    expect(InvoiceDiscountLimit.normalize(-5), 0);
    expect(InvoiceDiscountLimit.normalize(double.nan), InvoiceDiscountLimit.defaultPct);
    expect(InvoiceDiscountLimit.maxDiscount(goodsTotal: 100000, pct: 150, isAdmin: false), 99000);
    expect(InvoiceDiscountLimit.maxDiscount(goodsTotal: 0, pct: 50, isAdmin: false), 0);
    expect(InvoiceDiscountLimit.maxDiscount(goodsTotal: 0, pct: 50, isAdmin: true), 0);
  });
}
