// lib/services/printing/printer_route.dart
//
// 🖨️ مسار واحد لإرسال PDF إلى أي طابعة محفوظة في الإعدادات (p283):
//   • طابعة النظام (ويندوز/ماك/لينكس، ومنها USB المعرّفة في ويندوز) ⇒ Printing.directPrintPdf
//     ونتيجته الحقيقية (كانت النتيجة تُهمل فيُقال «طُبع» وهو لم يُطبع).
//   • طابعة Wi‑Fi/شبكة (حرارية ESC/POS على المنفذ 9100) ⇒ تحويل الإيصال إلى صورة نقطية
//     بدقة 203 نقطة/إنش وإرسالها بأمر GS v 0 عبر TCP — يعمل مع الخط العربي لأن النص يُطبع
//     كصورة، وعلى كل أنظمة التشغيل (كان غير مدعوم على ويندوز إطلاقاً).
//   • بلوتوث (أندرويد) ⇒ الأوامر النقطية نفسها عبر خدمة المنصة.
//   • USB OTG (أندرويد) ⇒ خدمة المنصة كما كانت.
// كل دالة تعيد true فقط عند نجاح فعلي، مع سبب الفشل في [lastError].

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:printing/printing.dart';

import '../../models/printer_device.dart';
import '../printing_service_factory.dart';

class PrinterRoute {
  PrinterRoute._();

  /// سبب آخر فشل (للرسالة في الواجهة).
  static String? lastError;

  static bool get _desktop => !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  /// يرسل [pdf] إلى [printer]. [paperMm] عرض ورق الطابعة الحرارية (80/58) للطابعات الشبكية/البلوتوث.
  static Future<bool> sendPdf(PrinterDevice printer, Uint8List pdf, {required String name, int paperMm = 80}) async {
    lastError = null;
    try {
      switch (printer.connectionType) {
        case PrinterConnectionType.system:
          return await _system(printer, pdf, name);
        case PrinterConnectionType.usb:
          if (_desktop) return await _system(printer, pdf, name);
          final id = printer.usbDeviceId ?? int.tryParse(printer.address);
          if (id == null) {
            lastError = 'معرّف طابعة USB غير معروف — ابحث عنها من جديد';
            return false;
          }
          final ok = await getPlatformPrintingService().printWithUsbPrinter(id, pdf);
          if (!ok) lastError = 'لم تستجب طابعة USB — تحقق من الكابل والإذن';
          return ok;
        case PrinterConnectionType.wifi:
        case PrinterConnectionType.network:
          final bytes = await EscPosRaster.fromPdf(pdf, paperMm: paperMm);
          return await RawSocketPrinter.send(printer.address, printer.port ?? 9100, bytes);
        case PrinterConnectionType.bluetooth:
          if (kIsWeb || !Platform.isAndroid) {
            lastError = 'طابعة البلوتوث تعمل من أندرويد فقط';
            return false;
          }
          final bytes = await EscPosRaster.fromPdf(pdf, paperMm: paperMm);
          await getPlatformPrintingService().printWithBluetoothPrinter(printer.address, bytes);
          return true;
      }
    } catch (e) {
      lastError = '$e';
      debugPrint('🖨️ [PrinterRoute] ${printer.name}: $e');
      return false;
    }
    // ignore: dead_code
    return false;
  }

  static Future<bool> _system(PrinterDevice p, Uint8List pdf, String name) async {
    if (kIsWeb) {
      lastError = 'الطباعة المباشرة غير مدعومة في المتصفح';
      return false;
    }
    final url = p.address.trim().isNotEmpty ? p.address : p.name;
    final ok = await Printing.directPrintPdf(printer: Printer(url: url, name: p.name), onLayout: (_) async => pdf, name: name);
    if (!ok) lastError = 'رفض نظام التشغيل الطباعة على «${p.name}» — تحقق أنها متصلة وغير متوقفة';
    return ok;
  }
}

/// 🔌 إرسال بايتات خام إلى طابعة شبكية (المنفذ 9100 «RAW/JetDirect»).
class RawSocketPrinter {
  RawSocketPrinter._();

  static final RegExp _ipv4 = RegExp(r'^(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}$');

  /// عنوان مقبول: IPv4 أو اسم مضيف بسيط.
  static bool isValidHost(String h) {
    final t = h.trim();
    if (t.isEmpty) return false;
    if (RegExp(r'^[\d.]+$').hasMatch(t)) return _ipv4.hasMatch(t);
    return RegExp(r'^[A-Za-z0-9]([A-Za-z0-9\-.]{0,252})$').hasMatch(t);
  }

  static Future<bool> send(String host, int port, List<int> bytes, {Duration timeout = const Duration(seconds: 5)}) async {
    if (kIsWeb) {
      PrinterRoute.lastError = 'الطباعة الشبكية غير مدعومة في المتصفح';
      return false;
    }
    Socket? s;
    try {
      s = await Socket.connect(host.trim(), port, timeout: timeout);
      s.add(bytes);
      await s.flush().timeout(const Duration(seconds: 20));
      return true;
    } on SocketException catch (e) {
      PrinterRoute.lastError = 'تعذّر الاتصال بالطابعة $host:$port — ${e.osError?.message ?? e.message}';
      return false;
    } on TimeoutException {
      PrinterRoute.lastError = 'انتهت مهلة الاتصال بالطابعة $host:$port';
      return false;
    } finally {
      try {
        await s?.close();
      } catch (_) {}
      s?.destroy();
    }
  }

  /// هل الطابعة الشبكية تستجيب الآن؟ (اتصال سريع بلا طباعة)
  static Future<bool> reachable(String host, int port) async {
    if (kIsWeb) return false;
    try {
      final s = await Socket.connect(host.trim(), port, timeout: const Duration(seconds: 2));
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// 🧾 تحويل PDF إلى أوامر ESC/POS نقطية (GS v 0) — الطريقة القياسية للطابعات الحرارية.
class EscPosRaster {
  EscPosRaster._();

  /// عدد النقاط في سطر الطباعة: 80 ملم ⇒ 576، 58 ملم ⇒ 384 (203 نقطة/إنش).
  static int dotsFor(int paperMm) => paperMm == 58 ? 384 : 576;

  static Future<List<int>> fromPdf(Uint8List pdf, {required int paperMm}) async {
    final width = dotsFor(paperMm);
    final out = BytesBuilder(copy: false)..add(const [0x1B, 0x40]); // ESC @ تهيئة
    await for (final page in Printing.raster(pdf, dpi: 203)) {
      if (page.width <= 0 || page.height <= 0) continue;
      out.add(encodeRgba(page.pixels, page.width, page.height, width));
    }
    out.add(const [0x1B, 0x64, 0x04]); // ESC d 4 تغذية
    out.add(const [0x1D, 0x56, 0x42, 0x00]); // GS V B 0 قص جزئي
    return out.takeBytes();
  }

  /// صورة RGBA ⇒ أوامر GS v 0 بعرض [dots] نقطة (قص/تعبئة بالأبيض)، على شرائح ≤ 255 سطراً
  /// حتى لا يمتلئ مخزن الطابعات الصغيرة.
  static Uint8List encodeRgba(Uint8List rgba, int w, int h, int dots) {
    final rowBytes = (dots + 7) >> 3;
    final b = BytesBuilder(copy: false);
    for (var y0 = 0; y0 < h; y0 += 255) {
      final band = (h - y0) < 255 ? (h - y0) : 255;
      b.add([0x1D, 0x76, 0x30, 0x00, rowBytes & 0xFF, (rowBytes >> 8) & 0xFF, band & 0xFF, (band >> 8) & 0xFF]);
      final data = Uint8List(rowBytes * band);
      for (var y = 0; y < band; y++) {
        final sy = y0 + y;
        for (var x = 0; x < dots && x < w; x++) {
          final i = (sy * w + x) * 4;
          final a = rgba[i + 3];
          // الشفاف أبيض؛ السطوع < 128 أسود
          final lum = a < 128 ? 255 : (rgba[i] * 299 + rgba[i + 1] * 587 + rgba[i + 2] * 114) ~/ 1000;
          if (lum < 128) data[y * rowBytes + (x >> 3)] |= 0x80 >> (x & 7);
        }
      }
      b.add(data);
    }
    return b.takeBytes();
  }
}
