// test/settings/printing_and_fx_test.dart
//
// 🖨️💱 p283 — بكود التطبيق نفسه:
//   • ترميز ESC/POS النقطي (GS v 0): الرأس، عرض السطر، تحويل الأسود/الأبيض، الشرائح ≤ 255 سطراً.
//   • التحقق من عنوان طابعة الشبكة.
//   • إعادة تقييم العملة: إشارة الربح/الخسارة للأصل (صندوق) والالتزام (مورد).
// التشغيل: flutter test test/settings/printing_and_fx_test.dart

import 'dart:typed_data';

import 'package:alnaser/erp/accounting_plus/accounting_plus_service.dart';
import 'package:alnaser/services/printing/printer_route.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ESC/POS نقطي', () {
    Uint8List rgba(int w, int h, bool Function(int x, int y) black) {
      final b = Uint8List(w * h * 4);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final i = (y * w + x) * 4;
          final v = black(x, y) ? 0 : 255;
          b[i] = v;
          b[i + 1] = v;
          b[i + 2] = v;
          b[i + 3] = 255;
        }
      }
      return b;
    }

    test('العرض بالنقاط حسب الورق', () {
      expect(EscPosRaster.dotsFor(80), 576);
      expect(EscPosRaster.dotsFor(58), 384);
    });

    test('رأس GS v 0 وبايتات السطر والبكسل الأسود', () {
      // صورة 16×2: البكسل الأول في السطر الأول أسود فقط
      final out = EscPosRaster.encodeRgba(rgba(16, 2, (x, y) => x == 0 && y == 0), 16, 2, 16);
      expect(out.sublist(0, 8), [0x1D, 0x76, 0x30, 0x00, 2, 0, 2, 0]); // 2 بايت للسطر، سطران
      expect(out.length, 8 + 2 * 2);
      expect(out[8], 0x80); // أول نقطة يساراً = أعلى بت
      expect(out.sublist(9), [0, 0, 0]);
    });

    test('الصورة الأعرض من الورق تُقص، والشفاف أبيض', () {
      final img = rgba(20, 1, (x, y) => true); // كلها سوداء
      img[3] = 0; // البكسل الأول شفاف
      final out = EscPosRaster.encodeRgba(img, 20, 1, 8);
      expect(out.sublist(0, 8), [0x1D, 0x76, 0x30, 0x00, 1, 0, 1, 0]);
      expect(out[8], 0x7F); // الأول أبيض (شفاف)، والسبعة الباقية سوداء
    });

    test('الصفحة الطويلة على شرائح ≤ 255 سطراً', () {
      final out = EscPosRaster.encodeRgba(rgba(8, 300, (x, y) => false), 8, 300, 8);
      // شريحة 255 + شريحة 45: رأسان
      expect(out.sublist(0, 8), [0x1D, 0x76, 0x30, 0x00, 1, 0, 255, 0]);
      expect(out.sublist(8 + 255, 8 + 255 + 8), [0x1D, 0x76, 0x30, 0x00, 1, 0, 45, 0]);
      expect(out.length, 8 + 255 + 8 + 45);
    });
  });

  group('عنوان طابعة الشبكة', () {
    test('IPv4 صحيح وخاطئ', () {
      expect(RawSocketPrinter.isValidHost('192.168.1.100'), isTrue);
      expect(RawSocketPrinter.isValidHost(' 10.0.0.5 '), isTrue);
      expect(RawSocketPrinter.isValidHost('192.168.1.300'), isFalse);
      expect(RawSocketPrinter.isValidHost('192.168.1'), isFalse);
      expect(RawSocketPrinter.isValidHost(''), isFalse);
      expect(RawSocketPrinter.isValidHost('printer-1.local'), isTrue);
    });
  });

  group('إعادة تقييم العملة: إشارة الربح والخسارة', () {
    test('مورد (التزام): زيادة قيمته بالدينار خسارة', () {
      final r = FxRevalRow(1, 'مورد', 100, 130000, 135000);
      expect(r.diff, 5000);
      expect(r.loss, 5000);
    });

    test('صندوق دولار (أصل): زيادة قيمته بالدينار ربح', () {
      final r = FxRevalRow(null, 'صندوق الدولار', 100, 130000, 135000, accountId: 7, isAsset: true);
      expect(r.diff, 5000);
      expect(r.loss, -5000);
    });

    test('صندوق دولار: نقص قيمته خسارة', () {
      final r = FxRevalRow(null, 'صندوق الدولار', 100, 135000, 130000, accountId: 7, isAsset: true);
      expect(r.loss, 5000);
    });
  });
}
