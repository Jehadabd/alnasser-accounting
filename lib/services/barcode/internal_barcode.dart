// lib/services/barcode/internal_barcode.dart
//
// 🏷️ باركود داخلي للمواد التي لا باركود لها (كما في Odoo/Square/Lightspeed):
//   EAN-13 من نطاق GS1 «للاستخدام داخل المتجر» (البادئات 20–29، gs1.org/prefixes)
//   فلا يصطدم بباركود مصنع حقيقي:
//       '29' + رقم الجهاز (3 خانات) + تسلسل (7 خانات) + خانة التحقق
//   • رقم الجهاز = رقم الجهاز في إعدادات الفواتير (كترقيم الفواتير) — جهازان مختلفا
//     الرقم لا يولّدان الرمز نفسه حتى لو كانا بلا اتصال.
//   • لا نستعمل «04…»: القارئ يرسل الرمز الذي يبدأ بصفر بصيغة UPC-A (12 خانة).
//   • قبل اعتماد أي رمز: لا يكون باركوداً لمادة (ولو محذوفة) ولا باركوداً إضافياً ولا
//     رمز مادة، ولا يقرؤه «باركود الميزان» كمادة موزونة معرّفة.
//   الطباعة تبقى Code128 (تقرأ الرقم نفسه).

import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

class InternalBarcode {
  InternalBarcode._();

  static const String prefix = '29';
  static const int _seqDigits = 7;

  /// خانة التحقق لـ EAN-13 من أول 12 رقماً (المعيار: أوزان 1،3 من اليسار).
  static int checkDigit(String twelve) {
    if (twelve.length != 12 || !RegExp(r'^\d{12}$').hasMatch(twelve)) {
      throw ArgumentError('EAN-13 يحتاج 12 رقماً قبل خانة التحقق');
    }
    var sum = 0;
    for (var i = 0; i < 12; i++) {
      final d = twelve.codeUnitAt(i) - 48;
      sum += i.isEven ? d : d * 3;
    }
    return (10 - sum % 10) % 10;
  }

  static bool isValidEan13(String code) {
    final c = code.trim();
    if (!RegExp(r'^\d{13}$').hasMatch(c)) return false;
    return checkDigit(c.substring(0, 12)) == c.codeUnitAt(12) - 48;
  }

  /// خانة الجهاز (0..999) من رقم الجهاز.
  static int slotOf(int deviceId) => deviceId.abs() % 1000;

  /// الرمز الكامل لجهاز [slot] وتسلسل [seq].
  static String compose(int slot, int seq) {
    if (slot < 0 || slot > 999) throw ArgumentError('رقم الجهاز 0..999');
    if (seq < 1 || seq > 9999999) throw ArgumentError('التسلسل 1..9999999');
    final twelve = '$prefix${slot.toString().padLeft(3, '0')}${seq.toString().padLeft(_seqDigits, '0')}';
    return '$twelve${checkDigit(twelve)}';
  }

  /// هل هذا رمز داخلي صادر عن هذا النظام؟
  static bool isInternal(String code) => isValidEan13(code) && code.trim().startsWith(prefix);

  /// هل يقرأ «باركود الميزان» هذا الرمز كقيمة موجبة لكود ميزان [scaleCodes]؟
  /// (الإعدادات: البادئة، طول كود المادة، طول القيمة)
  static bool collidesWithScale(String code,
      {required String scalePrefix, required int pluLength, required int valueLength, required Set<int> scaleCodes}) {
    if (scalePrefix.isEmpty || !code.startsWith(scalePrefix) || scaleCodes.isEmpty) return false;
    final need = scalePrefix.length + pluLength + valueLength;
    if (pluLength <= 0 || code.length < need) return false;
    final plu = int.tryParse(code.substring(scalePrefix.length, scalePrefix.length + pluLength));
    final value = int.tryParse(code.substring(scalePrefix.length + pluLength, need));
    if (plu == null || value == null || value <= 0) return false;
    return scaleCodes.contains(plu);
  }

  /// هل الرمز مستعمل في أي مكان (باركود مادة ولو محذوفة، باركود إضافي، رمز مادة)؟
  static Future<bool> isTaken(DatabaseExecutor db, String code) async {
    final r = await db.rawQuery('''
      SELECT 1 FROM products WHERE TRIM(barcode) = ?
      UNION ALL SELECT 1 FROM product_barcodes WHERE TRIM(barcode) = ?
      UNION ALL SELECT 1 FROM product_details WHERE TRIM(item_code) = ? COLLATE NOCASE
      LIMIT 1''', [code, code, code]);
    return r.isNotEmpty;
  }

  /// الرمز التالي الحر لجهاز [slot]. [scale*]: إعدادات باركود الميزان الحالية.
  static Future<String> next(
    DatabaseExecutor db, {
    required int slot,
    String scalePrefix = '2',
    int pluLength = 5,
    int valueLength = 5,
  }) async {
    final head = '$prefix${slot.toString().padLeft(3, '0')}';
    // أعلى تسلسل مستعمل لهذا الجهاز (في الباركود الأساسي والإضافي)
    final r = await db.rawQuery('''
      SELECT MAX(s) AS m FROM (
        SELECT CAST(SUBSTR(TRIM(barcode), 6, 7) AS INTEGER) AS s FROM products
          WHERE LENGTH(TRIM(barcode)) = 13 AND SUBSTR(TRIM(barcode), 1, 5) = ?
        UNION ALL
        SELECT CAST(SUBSTR(TRIM(barcode), 6, 7) AS INTEGER) FROM product_barcodes
          WHERE LENGTH(TRIM(barcode)) = 13 AND SUBSTR(TRIM(barcode), 1, 5) = ?
      )''', [head, head]);
    var seq = ((r.first['m'] as num?) ?? 0).toInt() + 1;
    final scaleRows = await db.rawQuery('''
      SELECT d.scale_code FROM product_details d JOIN products p ON p.id = d.product_id
      WHERE COALESCE(d.is_scale_item, 0) = 1 AND COALESCE(p.is_deleted, 0) = 0
        AND d.scale_code IS NOT NULL AND TRIM(d.scale_code) != ''
    ''');
    final scaleCodes = <int>{
      for (final s in scaleRows)
        if (int.tryParse('${s['scale_code']}'.trim()) != null) int.parse('${s['scale_code']}'.trim()),
    };
    // تخطّي رموز الميزان فحص حسابي سريع (قد يتجاوز مدى كاملاً)، أما المستعمل فبحدّ.
    var taken = 0;
    for (; seq <= 9999999; seq++) {
      final code = compose(slot, seq);
      if (collidesWithScale(code,
          scalePrefix: scalePrefix, pluLength: pluLength, valueLength: valueLength, scaleCodes: scaleCodes)) {
        continue;
      }
      if (await isTaken(db, code)) {
        if (++taken > 100000) break;
        continue;
      }
      return code;
    }
    throw StateError('نفدت أرقام الباركود الداخلي لهذا الجهاز');
  }
}
