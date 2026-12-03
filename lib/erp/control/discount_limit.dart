// lib/erp/control/discount_limit.dart
//
// 🏷️ أقصى خصم كلي على فاتورة البيع يضعه الموظف (المحاسب/الكاشير).
//
// يحدده المدير (صاحب البرنامج) من «موافقات المدير»، ويُحفظ في إعدادات الرقابة
// المشتركة لكل الأجهزة على القاعدة نفسها. المدير نفسه بلا حد نسبي — فقط لا يبلغ
// الخصم قيمة البضاعة. الحد نسبة من قيمة البضاعة (لا من أجور النقل).
//
// يُفرض مرتين: في الشاشة (يُقصّ الخصم ويُنبَّه) وعند الحفظ (حارس أخير لا يمرّ منه).
// الدالة الحسابية صافية — مختبرة في test/erp/discount_limit_test.dart.

import 'control_common.dart';

class InvoiceDiscountLimit {
  InvoiceDiscountLimit._();

  static const key = 'invoice_max_discount_pct';

  /// القيمة الافتراضية = السلوك السابق للبرنامج (نصف قيمة الفاتورة).
  static const defaultPct = 50.0;

  static double _cached = defaultPct;

  /// آخر نسبة قُرئت (للفحص المتزامن في الشاشة).
  static double get cachedPct => _cached;

  static double normalize(double v) {
    if (v.isNaN || v.isInfinite) return defaultPct;
    if (v < 0) return 0;
    if (v > 99) return 99;
    return v;
  }

  static Future<double> load() async {
    _cached = normalize(await ControlSettings.getNum(key, defaultPct));
    return _cached;
  }

  static Future<void> save(double pct) async {
    final v = normalize(pct);
    await ControlSettings.setNum(key, v);
    _cached = v;
  }

  /// أقصى خصم بالمبلغ (دينار صحيح) على بضاعة قيمتها [goodsTotal].
  /// الموظف: [pct]% منها (مقرّباً للأسفل). المدير: أقل من قيمة البضاعة بدينار.
  /// وفي الحالتين لا يبلغ الخصم قيمة البضاعة (شرط الحفظ).
  static double maxDiscount({required double goodsTotal, required double pct, required bool isAdmin}) {
    if (goodsTotal <= 1) return 0;
    final hardCap = goodsTotal - 1;
    if (isAdmin) return hardCap;
    final staff = (goodsTotal * normalize(pct) / 100).floorToDouble();
    return staff < hardCap ? staff : hardCap;
  }
}
