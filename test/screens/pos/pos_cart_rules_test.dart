// test/screens/pos/pos_cart_rules_test.dart
//
// 🧾 قواعد سلة الكاشير بكود البرنامج نفسه (POSProvider + posInvoiceLines + invoiceViolations):
//   • المادة نفسها بالوحدة والسعر نفسهما ⇒ تزيد الكمية؛ بسعر آخر (باركود بسعر خاص أو سعر
//     معدَّل) ⇒ سطر منفصل بمعرّف فريد — الحذف يحذف سطره فقط.
//   • تعديل سعر سطر يدمجه في سطر آخر بالسعر الجديد نفسه فقط.
//   • سطور «موافقة المدير» هي سطور الحفظ نفسها: الكرتون بعدده وسعره، والكلفة من القاعدة —
//     فالبيع تحت الكلفة والخصم الزائد يُكتشفان في الكاشير كما في الفاتورة.
//   • الأرقام العربية في خانة الكمية.

import 'package:alnaser/erp/control/approval_gate.dart';
import 'package:alnaser/models/product.dart';
import 'package:alnaser/providers/pos_invoice_lines.dart';
import 'package:alnaser/providers/pos_provider.dart';
import 'package:alnaser/widgets/formatters.dart';
import 'package:flutter_test/flutter_test.dart';

Product _p(int id, {double price = 1000, double stock = 100}) => Product(
      id: id,
      name: 'مادة $id',
      unit: 'piece',
      unitPrice: 0,
      price1: price,
      costPrice: 600,
      stockQuantity: stock,
      createdAt: DateTime(2026),
      lastModifiedAt: DateTime(2026),
    );

void main() {
  group('سطور السلة', () {
    test('السعر نفسه يزيد الكمية، وسعر الباركود الخاص سطر منفصل', () {
      final pos = POSProvider();
      final p = _p(1);
      expect(pos.addToCart(p), isTrue);
      expect(pos.addToCart(p), isTrue);
      expect(pos.cartItems.length, 1);
      expect(pos.cartItems.single.quantity, 2);
      expect(pos.addToCart(p, price: 1500), isTrue); // باركود بسعر خاص
      expect(pos.cartItems.length, 2);
      expect(pos.cartItems.map((e) => e.id).toSet().length, 2, reason: 'معرّف فريد لكل سطر');
      expect(pos.subtotal, 2 * 1000 + 1500);
      pos.removeFromCart(pos.cartItems.last.id);
      expect(pos.cartItems.length, 1, reason: 'الحذف يحذف سطره فقط');
      expect(pos.cartItems.single.quantity, 2);
    });

    test('كمية بالجملة (الميزان) تُضاف مرة واحدة ضمن الرصيد', () {
      final pos = POSProvider();
      final p = _p(2, stock: 5);
      expect(pos.addToCart(p, quantity: 4), isTrue);
      expect(pos.cartItems.single.quantity, 4);
      expect(pos.addToCart(p, quantity: 2), isFalse, reason: 'تتجاوز الرصيد والبيع بالسالب ممنوع');
      expect(pos.cartItems.single.quantity, 4);
    });

    test('تعديل السعر: يبقى السطر نفسه، ويُدمج فقط في سطر بالسعر الجديد نفسه', () {
      final pos = POSProvider();
      final p = _p(3);
      pos.addToCart(p);
      pos.addToCart(p, price: 1500);
      final first = pos.cartItems.first;
      expect(pos.updateCartItemUnit(first.id, first.selectedUnit, 1200, 1), isTrue);
      expect(pos.cartItems.length, 2);
      expect(pos.cartItems.first.id, first.id, reason: 'المعرّف لا يتغير');
      expect(pos.cartItems.first.price, 1200);
      final a = pos.cartItems.first;
      expect(pos.updateCartItemUnit(a.id, a.selectedUnit, 1500, 1), isTrue);
      expect(pos.cartItems.length, 1, reason: 'صار بسعر السطر الآخر ⇒ دمج');
      expect(pos.cartItems.single.quantity, 2);
      expect(pos.cartItems.single.price, 1500);
    });
  });

  group('سطور موافقة المدير = سطور الحفظ', () {
    test('الكرتون بعدده وسعره، والكلفة من القاعدة', () {
      final lines = posInvoiceLines([
        {
          'product_id': 7,
          'product_name': 'شاي',
          'quantity': 48, // كرتونان × 24 بالوحدة الأساسية
          'price': 24000,
          'unit': 'كرتون',
          'cost_price': 500,
          'sale_type': 'كرتون',
          'units_in_large_unit': 24,
        }
      ], {7: 800});
      final it = lines.single;
      expect(it.quantityLargeUnit, 2);
      expect(it.quantityIndividual, isNull);
      expect(it.itemTotal, 48000);
      expect(it.actualCostPrice, 800 * 24, reason: 'كلفة الكرتون من كلفة القاعدة الآن');
      expect(it.costPrice, 800 * 48);
    });

    test('بيع تحت الكلفة وخصم أعلى من المسموح يُكتشفان', () {
      final lines = posInvoiceLines([
        {
          'product_id': 1,
          'product_name': 'مادة',
          'quantity': 2,
          'price': 500,
          'unit': 'قطعة',
          'cost_price': 600,
          'sale_type': 'قطعة',
          'units_in_large_unit': 1,
        }
      ], const {});
      final v = invoiceViolations(
        settings: ApprovalSettings(pastDate: true, belowCost: true, discountPct: 10),
        items: lines,
        invoiceDiscount: 300,
        selectedDate: DateTime(2026, 12, 2),
        today: DateTime(2026, 12, 2),
      );
      expect(v.map((x) => x.rule).toSet(), {ApprovalRule.belowCost, ApprovalRule.discount});
    });
  });

  test('الأرقام العربية والفارسية', () {
    expect(latinDigits('١٢٣'), '123');
    expect(latinDigits('۴۵'), '45');
    expect(latinDigits('٢٫٥'), '2.5');
  });
}
