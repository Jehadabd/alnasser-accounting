// lib/services/invoice_clipboard.dart
//
// 📋 نسخ عناصر فاتورة ولصقها في فاتورة أخرى (بلا اسم العميل).
//
// الحافظة العامة تحمل نصاً مقروءاً (يصلح للصقه في واتساب)، والبيانات الدقيقة
// تُحفظ معه في الذاكرة وفي ملف صغير (لتعمل بين نوافذ الفواتير المنفصلة).
// اللصق يقبل البيانات فقط إن كان نص الحافظة الحالي هو نفسه الذي نسخناه —
// فإن نسخ المستخدم شيئاً آخر بعدها لا تُلصق فاتورة قديمة بالخطأ.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart' as pp;

import '../models/invoice_item.dart';

/// سطر منسوخ: ما كُتب في الفاتورة فقط (لا كلفة ولا ضمان ولا عميل).
class ClipLine {
  const ClipLine({
    required this.productName,
    this.productId,
    required this.saleType,
    required this.quantity,
    required this.price,
    this.listPrice,
    this.discountType,
    this.discountValue,
  });

  final String productName;
  final int? productId;
  final String saleType;
  final double quantity;

  /// السعر الصافي للوحدة (بعد خصم السطر).
  final double price;

  /// سعر القائمة قبل الخصم (للأسطر المخصومة فقط).
  final double? listPrice;
  final String? discountType;
  final double? discountValue;

  bool get isGift => discountType == 'gift';

  Map<String, Object?> toJson() => {
        'n': productName,
        'id': productId,
        'u': saleType,
        'q': quantity,
        'p': price,
        if (listPrice != null) 'lp': listPrice,
        if (discountType != null) 'dt': discountType,
        if (discountValue != null) 'dv': discountValue,
      };

  static ClipLine? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = '${j['n'] ?? ''}'.trim();
    final unit = '${j['u'] ?? ''}'.trim();
    final q = (j['q'] as num?)?.toDouble() ?? 0;
    final pr = (j['p'] as num?)?.toDouble() ?? -1;
    if (name.isEmpty || unit.isEmpty || q <= 0 || pr < 0) return null;
    return ClipLine(
      productName: name,
      productId: (j['id'] as num?)?.toInt(),
      saleType: unit,
      quantity: q,
      price: pr,
      listPrice: (j['lp'] as num?)?.toDouble(),
      discountType: j['dt'] as String?,
      discountValue: (j['dv'] as num?)?.toDouble(),
    );
  }

  static ClipLine fromItem(InvoiceItem it) {
    final disc = it.discountType == 'percent' || it.discountType == 'amount' || it.isGift;
    return ClipLine(
      productName: it.productName.trim(),
      productId: it.productId,
      saleType: (it.saleType ?? '').trim(),
      quantity: it.soldQuantity,
      price: it.appliedPrice,
      listPrice: disc ? it.priceBeforeDiscount : null,
      discountType: disc ? it.discountType : null,
      discountValue: disc ? it.discountValue : null,
    );
  }
}

class InvoiceClipboard {
  InvoiceClipboard._();

  static const _fileName = 'invoice_clipboard.json';
  static ({String text, List<ClipLine> lines})? _last;

  static final _n = NumberFormat('#,##0.##', 'en_US');

  /// النص المقروء الذي يوضع في الحافظة.
  static String readableText(List<ClipLine> lines, {String? title}) {
    final b = StringBuffer('📋 ${title ?? 'عناصر فاتورة'} — ${lines.length} مادة\n');
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      b.write('${i + 1}) ${l.productName} × ${_n.format(l.quantity)} ${l.saleType}');
      b.write(l.isGift ? ' — هدية' : ' @ ${_n.format(l.price)}');
      if (i < lines.length - 1) b.write('\n');
    }
    return b.toString();
  }

  static Future<File?> _file() async {
    if (kIsWeb) return null;
    try {
      final dir = await pp.getApplicationSupportDirectory();
      return File(p.join(dir.path, _fileName));
    } catch (_) {
      return null;
    }
  }

  /// ينسخ الأسطر المكتملة. يعيد عدد ما نُسخ.
  static Future<int> copy(Iterable<InvoiceItem> items, {String? title}) async {
    final lines = [
      for (final it in items)
        if (it.productName.trim().isNotEmpty && it.soldQuantity > 0 && (it.saleType ?? '').trim().isNotEmpty)
          ClipLine.fromItem(it),
    ];
    if (lines.isEmpty) return 0;
    final text = readableText(lines, title: title);
    _last = (text: text, lines: lines);
    await Clipboard.setData(ClipboardData(text: text));
    final f = await _file();
    if (f != null) {
      try {
        await f.writeAsString(jsonEncode({
          'v': 1,
          'text': text,
          'lines': [for (final l in lines) l.toJson()],
        }), flush: true);
      } catch (_) {}
    }
    return lines.length;
  }

  /// الأسطر المنسوخة إن كانت الحافظة ما تزال تحمل نسختنا، وإلا قائمة فارغة.
  static Future<List<ClipLine>> read() async {
    String? clip;
    try {
      clip = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (_) {}
    if (clip == null || clip.isEmpty) return const [];
    final mem = _last;
    if (mem != null && _same(mem.text, clip)) return mem.lines;
    final f = await _file();
    if (f == null) return const [];
    try {
      if (!await f.exists()) return const [];
      final j = jsonDecode(await f.readAsString());
      if (j is! Map || !_same('${j['text'] ?? ''}', clip)) return const [];
      final raw = j['lines'];
      if (raw is! List) return const [];
      final out = <ClipLine>[];
      for (final r in raw) {
        final l = ClipLine.fromJson(r);
        if (l != null) out.add(l);
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  // Windows قد يحوّل نهايات الأسطر إلى \r\n
  static bool _same(String a, String b) => a.replaceAll('\r\n', '\n').trim() == b.replaceAll('\r\n', '\n').trim();
}
