// lib/services/invoice_line_product.dart
//
// 📦 مادة سطر الفاتورة عند الطباعة (وحدات التحويل، الوزن، الرمز): برقم المادة أولاً، ثم
// بالاسم بين غير المحذوفة، ثم أي مادة بالاسم (أسطر قديمة حُفظت بلا رقم).
// نفس قاعدة حفظ الفاتورة — كان البحث بالاسم وحده يأخذ مادة محذوفة تحمل الاسم نفسه
// فتُطبع وحداتها هي لا وحدات المادة المباعة.

import '../models/product.dart';

Product? invoiceLineProduct(List<Product> all, int? productId, String productName) {
  if (productId != null) {
    for (final p in all) {
      if (p.id == productId) return p;
    }
  }
  Product? anyByName;
  for (final p in all) {
    if (p.name != productName) continue;
    if (!p.isDeleted) return p;
    anyByName ??= p;
  }
  return anyByName;
}
