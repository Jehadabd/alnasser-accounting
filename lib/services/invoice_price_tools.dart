// lib/services/invoice_price_tools.dart
//
// 🧮 أدوات أسعار فاتورة البيع — دوال صافية بلا قاعدة بيانات ولا واجهة:
//   • سعر المادة في «نوع الفاتورة» (مفرد/جملة/…) ومعامل وحدة البيع (من UnitCostMath).
//   • رفع أسعار أسطر الفاتورة بنسبة أو بمبلغ مع التقريب.
//   • إعادة تسعير سطر مع الحفاظ على خصمه (نسبة/مبلغ) والهدية كما هي.
// مختبَرة في test/services/invoice_price_tools_test.dart.

import '../models/invoice_item.dart';
import '../models/product.dart';
import '../widgets/line_discount_dialog.dart' show lineNetPrice;
import 'unit_cost_math.dart';

enum PriceRaiseMode { percent, amount }

class InvoicePriceTools {
  InvoicePriceTools._();

  /// مستوى السعر الافتراضي: يبقى فيه «التسعير الذكي» كما هو.
  static const defaultLevel = 'مفرد';

  /// سعر وحدة الأساس للمادة في [level]، أو null إن لم يُسجَّل لها سعر موجب.
  static double? levelPrice(Product p, String level) {
    final double? v;
    switch (level) {
      case 'مفرد 2':
        v = p.price2;
        break;
      case 'منزل':
        v = p.price3;
        break;
      case 'جملة':
        v = p.price4;
        break;
      case 'جملة 2':
        v = p.price5;
        break;
      case 'أخرى':
        v = p.price6;
        break;
      default:
        v = p.price1;
    }
    return (v != null && v > 0) ? v : null;
  }

  /// كم وحدة أساس في [saleType] لهذه المادة (تراكمياً: كرتون = علب × قطع)،
  /// أو null لوحدة لم تعد في هرم المادة.
  static double? unitFactor(Product p, String? saleType) {
    final u = (saleType ?? '').trim();
    if (u.isEmpty) return 1;
    return UnitCostMath.factorOf(
      baseUnit: p.unit,
      unit: u,
      hierarchy: p.unitHierarchy,
      lengthPerUnit: p.lengthPerUnit,
    );
  }

  /// السعر بعد الرفع. [roundUpTo] > 1 ⇒ يُقرَّب للأعلى لأقرب مضاعف (250، 500، 1000)؛
  /// وإلا لأقرب دينار. لا يقلّ الناتج أبداً عن السعر الأصلي.
  static double raisedPrice(double price, PriceRaiseMode mode, double value, {double roundUpTo = 1}) {
    if (price <= 0 || value <= 0) return price;
    final raw = mode == PriceRaiseMode.percent ? price * (1 + value / 100) : price + value;
    double out;
    if (roundUpTo > 1) {
      out = ((raw - 1e-6) / roundUpTo).ceil() * roundUpTo;
    } else {
      out = raw.roundToDouble();
    }
    return out < price ? price : out;
  }

  /// السطر بسعر قائمة جديد [newListPrice] (سعر الوحدة قبل أي خصم):
  /// خصم النسبة/المبلغ يُعاد تطبيقه على السعر الجديد، والهدية تبقى هدية.
  static InvoiceItem repriced(InvoiceItem it, double newListPrice) {
    if (it.isGift) return it;
    final q = it.soldQuantity;
    final t = it.discountType;
    if ((t == 'percent' || t == 'amount') && it.priceBeforeDiscount != null) {
      final net = lineNetPrice(newListPrice, t, it.discountValue ?? 0);
      return it.copyWith(priceBeforeDiscount: newListPrice, appliedPrice: net, itemTotal: q * net);
    }
    return it.copyWith(appliedPrice: newListPrice, itemTotal: q * newListPrice);
  }

  /// سعر القائمة الحالي للسطر (قبل خصمه).
  static double listPriceOf(InvoiceItem it) =>
      (it.discountType == 'percent' || it.discountType == 'amount') && it.priceBeforeDiscount != null
          ? it.priceBeforeDiscount!
          : it.appliedPrice;

  /// رفع أسعار أسطر: يعيد الأسطر المتغيّرة فقط (بمفتاح السطر). الهدايا والأسطر
  /// بلا سعر لا تتغيّر.
  static Map<String, InvoiceItem> raiseAll(
    Iterable<InvoiceItem> items,
    PriceRaiseMode mode,
    double value, {
    double roundUpTo = 1,
  }) {
    final out = <String, InvoiceItem>{};
    for (final it in items) {
      if (it.productName.trim().isEmpty || it.isGift || it.soldQuantity <= 0) continue;
      final list = listPriceOf(it);
      if (list <= 0) continue;
      final np = raisedPrice(list, mode, value, roundUpTo: roundUpTo);
      if ((np - list).abs() < 0.005) continue;
      out[it.uniqueId] = repriced(it, np);
    }
    return out;
  }
}
