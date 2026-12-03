// test/services/invoice_price_tools_test.dart
//
// 🧮 أدوات أسعار فاتورة البيع بكود البرنامج نفسه:
//   • رفع الأسعار بنسبة/بمبلغ مع التقريب للأعلى، والخصم يبقى والهدية تبقى.
//   • سعر «نوع الفاتورة» ومعامل الوحدة التراكمي (كرتون = علب × قطع).
//   • نسخ سطر للحافظة ثم قراءته (ClipLine).

import 'package:alnaser/models/invoice_item.dart';
import 'package:alnaser/models/product.dart';
import 'package:alnaser/services/invoice_clipboard.dart';
import 'package:alnaser/services/invoice_price_tools.dart';
import 'package:flutter_test/flutter_test.dart';

Product _product({double? price4, String? hierarchy}) => Product(
      id: 7,
      name: 'شامبو',
      unit: 'piece',
      unitPrice: 1000,
      price1: 1000,
      price4: price4,
      unitHierarchy: hierarchy,
      createdAt: DateTime(2026),
      lastModifiedAt: DateTime(2026),
    );

InvoiceItem _line({
  double price = 1000,
  double qty = 3,
  String uid = 'a',
  String? discType,
  double? discValue,
  double? listPrice,
}) =>
    InvoiceItem(
      invoiceId: 0,
      productId: 7,
      productName: 'شامبو',
      unit: 'piece',
      quantityIndividual: qty,
      appliedPrice: price,
      itemTotal: price * qty,
      saleType: 'قطعة',
      uniqueId: uid,
      priceBeforeDiscount: listPrice,
      discountType: discType,
      discountValue: discValue,
    );

void main() {
  group('رفع الأسعار', () {
    test('بنسبة 10% وبمبلغ 1,000', () {
      expect(InvoicePriceTools.raisedPrice(1750, PriceRaiseMode.percent, 10), 1925);
      expect(InvoicePriceTools.raisedPrice(1750, PriceRaiseMode.amount, 1000), 2750);
    });

    test('التقريب للأعلى لأقرب 250 ولا ينقص عن السعر', () {
      expect(InvoicePriceTools.raisedPrice(1750, PriceRaiseMode.percent, 10, roundUpTo: 250), 2000);
      expect(InvoicePriceTools.raisedPrice(1000, PriceRaiseMode.percent, 5, roundUpTo: 250), 1250);
      expect(InvoicePriceTools.raisedPrice(2000, PriceRaiseMode.amount, 250, roundUpTo: 250), 2250);
      expect(InvoicePriceTools.raisedPrice(333, PriceRaiseMode.percent, 10), 366);
    });

    test('قيمة صفر أو سالبة لا تغيّر شيئاً', () {
      expect(InvoicePriceTools.raisedPrice(1000, PriceRaiseMode.percent, 0), 1000);
      expect(InvoicePriceTools.raisedPrice(1000, PriceRaiseMode.amount, -50), 1000);
    });

    test('على الفاتورة: مبلغ السطر يتبع السعر، والهدية لا تتغيّر', () {
      final gift = _line(price: 0, uid: 'g', discType: 'gift', listPrice: 1000);
      final r = InvoicePriceTools.raiseAll([_line(), gift], PriceRaiseMode.percent, 10);
      expect(r.keys, ['a']);
      expect(r['a']!.appliedPrice, 1100);
      expect(r['a']!.itemTotal, 3300);
    });

    test('خصم النسبة يُعاد تطبيقه على السعر الجديد', () {
      // 1,000 بخصم 10% = 900 ⇒ بعد الرفع 10%: قائمة 1,100 والصافي 990
      final it = _line(price: 900, listPrice: 1000, discType: 'percent', discValue: 10);
      final r = InvoicePriceTools.raiseAll([it], PriceRaiseMode.percent, 10)['a']!;
      expect(r.priceBeforeDiscount, 1100);
      expect(r.appliedPrice, 990);
      expect(r.itemTotal, 2970);
      expect(r.discountType, 'percent');
    });

    test('خصم المبلغ يبقى مبلغاً', () {
      final it = _line(price: 800, listPrice: 1000, discType: 'amount', discValue: 200);
      final r = InvoicePriceTools.raiseAll([it], PriceRaiseMode.amount, 500)['a']!;
      expect(r.priceBeforeDiscount, 1500);
      expect(r.appliedPrice, 1300);
    });
  });

  group('نوع الفاتورة ووحدة البيع', () {
    test('سعر الجملة، ولا سعر ⇒ null', () {
      expect(InvoicePriceTools.levelPrice(_product(price4: 800), 'جملة'), 800);
      expect(InvoicePriceTools.levelPrice(_product(), 'جملة'), isNull);
      expect(InvoicePriceTools.levelPrice(_product(price4: 0), 'جملة'), isNull);
      expect(InvoicePriceTools.levelPrice(_product(), 'مفرد'), 1000);
    });

    test('معامل الكرتون تراكمي: 10 علب × 12 قطعة = 120', () {
      final p = _product(hierarchy: '[{"unit_name":"علبة","quantity":12},{"unit_name":"كرتون","quantity":10}]');
      expect(InvoicePriceTools.unitFactor(p, 'قطعة'), 1);
      expect(InvoicePriceTools.unitFactor(p, 'علبة'), 12);
      expect(InvoicePriceTools.unitFactor(p, 'كرتون'), 120);
      expect(InvoicePriceTools.unitFactor(p, 'باكيت'), isNull);
    });
  });

  group('نسخ عناصر الفاتورة', () {
    test('السطر يُنسخ ويُقرأ كما هو بلا كلفة ولا عميل', () {
      final it = _line(price: 900, listPrice: 1000, discType: 'percent', discValue: 10);
      final back = ClipLine.fromJson(ClipLine.fromItem(it).toJson())!;
      expect(back.productName, 'شامبو');
      expect(back.productId, 7);
      expect(back.saleType, 'قطعة');
      expect(back.quantity, 3);
      expect(back.price, 900);
      expect(back.listPrice, 1000);
      expect(back.discountType, 'percent');
      expect(back.discountValue, 10);
    });

    test('سطر ناقص لا يُقرأ', () {
      expect(ClipLine.fromJson({'n': '', 'u': 'قطعة', 'q': 1, 'p': 5}), isNull);
      expect(ClipLine.fromJson({'n': 'x', 'u': 'قطعة', 'q': 0, 'p': 5}), isNull);
      expect(ClipLine.fromJson('junk'), isNull);
    });

    test('النص المقروء', () {
      final t = InvoiceClipboard.readableText([ClipLine.fromItem(_line())], title: 'عناصر الفاتورة #5');
      expect(t, '📋 عناصر الفاتورة #5 — 1 مادة\n1) شامبو × 3 قطعة @ 1,000');
    });
  });
}
