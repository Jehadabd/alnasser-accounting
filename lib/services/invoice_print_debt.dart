// lib/services/invoice_print_debt.dart
//
// 🧾 «الدين السابق» على الفاتورة المطبوعة (تصاميم «مصمم الفاتورة»).
// الفاتورة المحفوظة: دين العميل الحالي يشمل ما تركته هي عليه، فالسابق = الحالي − أثرها،
// ليطابق المطبوعُ: الدين السابق + أثر الفاتورة = المطلوب الحالي.
// الفاتورة غير المحفوظة: دين العميل الحالي لا يشملها بعد، فهو السابق نفسه.
// طباعة فقط: لا يُكتب شيء ولا يمسّ دين العميل.

class InvoicePrintDebt {
  InvoicePrintDebt._();

  /// [customerDebtNow] دين العميل في السجل الآن؛ [invoiceEffect] ما تتركه الفاتورة على العميل
  /// (المتبقي منها، أو صفر للنقدية)؛ [saved] الفاتورة «محفوظة».
  static double previous({required double customerDebtNow, required double invoiceEffect, required bool saved}) =>
      saved ? customerDebtNow - invoiceEffect : customerDebtNow;
}
