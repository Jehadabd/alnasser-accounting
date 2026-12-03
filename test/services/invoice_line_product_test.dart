// test/services/invoice_line_product_test.dart
//
// 📦 مادة سطر الفاتورة عند الطباعة (invoiceLineProduct) بكود البرنامج نفسه:
// مادة محذوفة تحمل اسم المادة المباعة لا تُطبع وحداتها بدلها.

import 'package:alnaser/models/product.dart';
import 'package:alnaser/services/invoice_line_product.dart';
import 'package:flutter_test/flutter_test.dart';

Product _p(int id, String name, {bool deleted = false}) => Product(
      id: id,
      name: name,
      unit: 'piece',
      unitPrice: 1,
      price1: 1,
      createdAt: DateTime(2026),
      lastModifiedAt: DateTime(2026),
      isDeleted: deleted,
    );

void main() {
  // المحذوفة أولاً في القائمة عمداً (getAllProducts يرتّب بالاسم فقط)
  final all = [_p(9, 'شامبو', deleted: true), _p(1, 'شامبو'), _p(5, 'صابون قديم', deleted: true), _p(7, 'معجون')];

  test('برقم المادة أولاً حتى لو تغيّر اسمها', () {
    expect(invoiceLineProduct(all, 7, 'معجون أسنان')?.id, 7);
  });

  test('بلا رقم: الاسم بين غير المحذوفة لا المحذوفة التي تسبقها', () {
    expect(invoiceLineProduct(all, null, 'شامبو')?.id, 1);
  });

  test('رقم غير موجود ⇒ بالاسم', () {
    expect(invoiceLineProduct(all, 404, 'شامبو')?.id, 1);
  });

  test('سطر قديم لمادة محذوفة فقط ⇒ تبقى هي (لا شيء أفضل منها)', () {
    expect(invoiceLineProduct(all, null, 'صابون قديم')?.id, 5);
  });

  test('لا مطابقة ⇒ null', () {
    expect(invoiceLineProduct(all, null, 'غير موجود'), isNull);
  });
}
