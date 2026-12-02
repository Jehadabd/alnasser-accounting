// lib/providers/pos_invoice_lines.dart
//
// 🧾 سطور فاتورة الكاشير كما ستُحفظ — نفس اصطلاح DatabaseService.createPosInvoice حرفياً:
//   الوحدة الكبيرة (كرتون/باكيت) تُحفظ بعدد الوحدات الكبيرة وسعرها، والكلفة من القاعدة.
// تُستعمل قبل الحفظ لفحص «موافقة المدير» (بيع تحت الكلفة، خصم أعلى من المسموح، تغيير
// السعر) على السطور نفسها التي ستُحفظ — دالة صافية بلا قاعدة (مختبرة وحدها).

import '../models/invoice_item.dart';

/// [rows]: سطور السلة بصيغة createPosInvoice (الكمية بالوحدة الأساسية).
/// [freshCost]: كلفة الوحدة الأساسية من القاعدة لحظة البيع (حسب رقم المادة).
List<InvoiceItem> posInvoiceLines(List<Map<String, dynamic>> rows, Map<int, double> freshCost) => [
      for (final i in rows) _line(i, freshCost),
    ];

InvoiceItem _line(Map<String, dynamic> i, Map<int, double> freshCost) {
  final baseQty = (i['quantity'] as num).toDouble();
  final price = (i['price'] as num).toDouble();
  final units = (i['units_in_large_unit'] as num?)?.toDouble() ?? 1.0;
  final isLarge = units > 1;
  final soldQty = isLarge ? baseQty / units : baseQty;
  final baseCost = freshCost[i['product_id'] as int?] ?? (i['cost_price'] as num?)?.toDouble();
  return InvoiceItem(
    invoiceId: 0,
    productId: i['product_id'] as int?,
    productName: '${i['product_name']}',
    quantityIndividual: isLarge ? null : soldQty,
    quantityLargeUnit: isLarge ? soldQty : null,
    unit: (i['unit'] as String?) ?? 'piece',
    unitPrice: price,
    appliedPrice: price,
    costPrice: baseCost == null ? null : baseCost * baseQty,
    actualCostPrice: baseCost == null ? null : (isLarge ? baseCost * units : baseCost),
    saleType: i['sale_type'] as String?,
    unitsInLargeUnit: isLarge ? units : null,
    itemTotal: soldQty * price,
  );
}
