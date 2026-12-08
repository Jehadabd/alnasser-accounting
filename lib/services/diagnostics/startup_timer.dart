// lib/services/diagnostics/startup_timer.dart
//
// ⏱️ قياس زمن التشغيل: كل خطوة من فتح القاعدة حتى ظهور الشاشة، وأول مهام الرئيسية.
// قياس فقط — لا يغيّر أي سلوك. يطبع سطراً لكل خطوة أبطأ من 50 ملّي ثانية، وملخصاً
// واحداً «⏱️ التشغيل» بأبطأ الخطوات، ويكتب الملخص في سجل الأخطاء (ErrorLog) كي
// يُقرأ من الملف حتى في نسخة الإصدار.

import 'package:flutter/foundation.dart';

import '../error_log.dart';

class StartupTimer {
  StartupTimer._();

  static final Stopwatch _app = Stopwatch()..start();
  static final List<(String, int)> _steps = [];
  static Stopwatch? _lapWatch;

  /// أول سطر في main(): يبدأ عدّاد «منذ البدء» من هنا (كان يبدأ عند أول استعمال).
  static void start() => _app.elapsedMicroseconds;

  /// زمن منذ بدء البرنامج (ملّي ثانية).
  static int get sinceStart => _app.elapsedMilliseconds;

  static void _record(String label, int ms) {
    _steps.add((label, ms));
    if (ms >= 50) debugPrint('⏱️ $label: $ms ms');
  }

  /// بداية سلسلة خطوات متتالية (فتح القاعدة).
  static void beginLaps() => _lapWatch = Stopwatch()..start();

  /// يسجّل زمن ما مضى منذ آخر lap باسم الخطوة التي انتهت للتو.
  static void lap(String label) {
    final w = _lapWatch;
    if (w == null) return;
    _record(label, w.elapsedMilliseconds);
    w
      ..reset()
      ..start();
  }

  static int _mainLast = 0;

  /// نقطة على خط التشغيل الرئيسي (main): زمن ما بينها وبين النقطة السابقة.
  static void checkpoint(String label) {
    final now = _app.elapsedMilliseconds;
    _record(label, now - _mainLast);
    _mainLast = now;
  }

  /// يقيس مهمة واحدة.
  static Future<T> time<T>(String label, Future<T> Function() task) async {
    final w = Stopwatch()..start();
    try {
      return await task();
    } finally {
      _record(label, w.elapsedMilliseconds);
    }
  }

  /// ملخص: الزمن الكلي وأبطأ 8 خطوات.
  static void report(String title) {
    final slow = [..._steps]..sort((a, b) => b.$2.compareTo(a.$2));
    final top = slow.take(8).map((s) => '${s.$1} ${s.$2}ms').join(' • ');
    final line = '⏱️ $title — منذ البدء ${_app.elapsedMilliseconds}ms — الأبطأ: $top';
    debugPrint(line);
    try {
      ErrorLog.note(line);
    } catch (_) {}
  }
}
