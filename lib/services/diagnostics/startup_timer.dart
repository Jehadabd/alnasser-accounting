// lib/services/diagnostics/startup_timer.dart
//
// ⏱️ قياس زمن التشغيل: كل خطوة من فتح القاعدة حتى ظهور الشاشة، وأول مهام الرئيسية.
// قياس فقط — لا يغيّر أي سلوك. يطبع سطراً لكل خطوة أبطأ من 50 ملّي ثانية، وملخصاً
// واحداً «⏱️ التشغيل» بأبطأ الخطوات، ويكتب الملخص في سجل الأخطاء (ErrorLog) كي
// يُقرأ من الملف حتى في نسخة الإصدار.

import 'dart:async';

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
    _lastStarted = label;
    final w = Stopwatch()..start();
    try {
      return await task();
    } finally {
      _record(label, w.elapsedMilliseconds);
    }
  }

  // 🧊 كاشف تجمّد الواجهة: مؤقّت كل 50ms؛ إن تأخر عن موعده فالخيط الرئيسي كان محجوزاً
  // (حساب ثقيل، فك نتائج استعلام كبير...). يسجّل كل توقف ≥ 250ms مع آخر خطوة بدأت قبله،
  // في الدقيقتين الأوليين فقط ثم يتوقف — كلفته لا تُذكر.
  static Timer? _stallTimer;
  static String _lastStarted = 'البدء';
  static int _stallTotal = 0;

  static void watchStalls({Duration window = const Duration(minutes: 2)}) {
    if (_stallTimer != null) return;
    const tick = 50;
    var last = _app.elapsedMilliseconds;
    final until = last + window.inMilliseconds;
    _stallTimer = Timer.periodic(const Duration(milliseconds: tick), (t) {
      final now = _app.elapsedMilliseconds;
      final late = now - last - tick;
      last = now;
      if (late >= 250) {
        _stallTotal += late;
        final line = '🧊 تجمّدت الواجهة ${late}ms عند ${(now / 1000).toStringAsFixed(1)}s — آخر خطوة بدأت: $_lastStarted';
        debugPrint(line);
        try {
          ErrorLog.note(line);
        } catch (_) {}
      }
      if (now > until) {
        t.cancel();
        try {
          ErrorLog.note('🧊 مجموع تجمّد الواجهة في أول ${window.inSeconds}s: ${_stallTotal}ms');
        } catch (_) {}
      }
    });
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
