// lib/services/printing/printer_watch.dart
//
// 👀 مراقبة الطابعات (p283): قائمة طابعات النظام مع حالتها (متصلة/متوقفة، الافتراضية)
// وتحديثها كل بضع ثوانٍ ما دام هناك من يستمع — فطابعة تُوصَل الآن (ويُعرّفها ويندوز)
// تظهر فوراً ويُعلَن عنها في [added] لتُعيَّن بضغطة.
// يعمل على ويندوز/ماك/لينكس (Printing.listPrinters). على أندرويد/الويب القائمة فارغة.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:printing/printing.dart';

class PrinterWatch {
  PrinterWatch._();

  static bool get supported => !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  /// آخر قائمة معروفة.
  static final ValueNotifier<List<Printer>> printers = ValueNotifier(const []);

  /// طابعات ظهرت للتو (بعد أول قراءة) — للإعلان عنها.
  static final StreamController<Printer> _added = StreamController<Printer>.broadcast();
  static Stream<Printer> get added => _added.stream;

  static Timer? _timer;
  static Duration _every = const Duration(seconds: 4);
  static int _users = 0;
  static bool _primed = false;
  static bool _busy = false;

  /// يبدأ المراقبة (عدّاد مستخدمين: كل start يقابله stop).
  static void start({Duration every = const Duration(seconds: 4)}) {
    if (!supported) return;
    _users++;
    if (_timer != null) return;
    _every = every;
    unawaited(refresh());
    _timer = Timer.periodic(every, (_) => refresh());
  }

  /// قراءة القائمة تتم على خيط الواجهة في ويندوز؛ إن بطؤت (طابعات شبكة بعيدة) تُبطَّأ
  /// المراقبة إلى دقيقة حتى لا تتقطع الواجهة، وتعود لسرعتها حين تسرع القراءة.
  static void _adapt(Duration took) {
    final slow = took > const Duration(milliseconds: 700);
    final want = slow ? const Duration(minutes: 1) : _every;
    if (_timer == null) return;
    final cur = _slow ? const Duration(minutes: 1) : _every;
    if (want == cur) return;
    _slow = slow;
    _timer!.cancel();
    _timer = Timer.periodic(want, (_) => refresh());
  }

  static bool _slow = false;

  static void stop() {
    if (_users > 0) _users--;
    if (_users == 0) {
      _timer?.cancel();
      _timer = null;
    }
  }

  /// قراءة فورية للقائمة.
  static Future<List<Printer>> refresh() async {
    if (!supported || _busy) return printers.value;
    _busy = true;
    final sw = Stopwatch()..start();
    try {
      final list = await Printing.listPrinters();
      _adapt(sw.elapsed);
      final before = {for (final p in printers.value) p.url};
      if (_primed) {
        for (final p in list) {
          if (!before.contains(p.url)) _added.add(p);
        }
      }
      _primed = true;
      if (!_sameList(printers.value, list)) printers.value = List.unmodifiable(list);
      return list;
    } catch (e) {
      debugPrint('🖨️ [PrinterWatch] $e');
      return printers.value;
    } finally {
      _busy = false;
    }
  }

  static bool _sameList(List<Printer> a, List<Printer> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].url != b[i].url || a[i].isAvailable != b[i].isAvailable || a[i].isDefault != b[i].isDefault) return false;
    }
    return true;
  }

  /// حالة طابعة نظام بالاسم/العنوان: true متصلة، false متوقفة/غير متاحة، null غير موجودة.
  static bool? statusOf(String nameOrUrl) {
    for (final p in printers.value) {
      if (p.url == nameOrUrl || p.name == nameOrUrl) return p.isAvailable;
    }
    return null;
  }
}
