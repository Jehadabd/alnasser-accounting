// lib/guide/guide_coach.dart
//
// 🔴 الشرح الحي لـ«مساعد الناصر»: إطار أحمر حول الزر الحقيقي على الشاشة الحقيقية.
//
//   • «أرني الطريق» (tour): يؤشّر على الزر الأول، وينتظر أن يضغطه المستخدم بيده، ثم التالي…
//     وفي النهاية يؤشّر على الحقل المشروح (focus) ومعه الشرح.
//   • «انتقل الآن» (go): يضغط الأزرار بالترتيب عبر onActivate — الدالة نفسها التي يستدعيها
//     ضغط المستخدم، ففحص الصلاحية ونوع الترخيص كما هو؛ وإن لم يظهر زر (لا صلاحية، ميزة
//     غير مفعّلة) يتوقف ويقول ذلك.
//   • الرجوع إلى الرئيسية قبل البدء: يغلق الشاشات المفتوحة فقط إن كانت تُغلق بلا سؤال؛
//     شاشة تحمي عملاً غير محفوظ (PopScope) لا تُغلق أبداً، بل يطلب من المستخدم إغلاقها.
//   • لا يكتب شيئاً ولا يغيّر بيانات: كل ما يفعله ضغط أزرار تنقّل ظاهرة.

import 'dart:async';

import 'package:flutter/material.dart';

import 'guide_kb.dart';
import 'guide_targets.dart';

enum GuideMode { tour, go }

class GuideCoach extends ChangeNotifier {
  GuideCoach._();
  static final GuideCoach instance = GuideCoach._();

  /// للتجارب: أوقات أقصر.
  @visibleForTesting
  static Duration tick = const Duration(milliseconds: 60);
  @visibleForTesting
  static Duration findTimeout = const Duration(seconds: 4);

  GlobalKey<NavigatorState>? navigatorKey;

  GuideTopic? _topic;
  GuideMode _mode = GuideMode.tour;
  String? _target; // الهدف المؤشَّر عليه الآن
  String _bubble = ''; // نص الفقاعة
  bool _final = false; // الخطوة الأخيرة (شرح الحقل): زر «فهمت»
  Rect? _rect;
  int _run = 0; // يزيد مع كل بدء/إنهاء فتتوقف الحلقات القديمة
  Timer? _tracker;
  Completer<void>? _tap;

  GuideTopic? get topic => _topic;
  GuideMode get mode => _mode;
  bool get active => _topic != null;
  String? get target => _target;
  String get bubble => _bubble;
  bool get isFinal => _final;
  Rect? get rect => _rect;

  /// يبدأ الشرح. يعيد بعد انتهائه أو إلغائه.
  Future<void> start(GuideTopic topic, GuideMode mode) async {
    stop();
    final run = ++_run;
    _topic = topic;
    _mode = mode;
    GuideTargets.onTapped = _onTapped;
    final steps = [for (final p in topic.path) if (p != 'ui:مساعد الناصر') p];
    try {
      if (steps.isNotEmpty && !await _reachStart(steps.first, run)) return;
      for (var i = 0; i < steps.length; i++) {
        if (run != _run) return;
        final last = i == steps.length - 1 && topic.focus == null && topic.steps.isEmpty;
        final ok = mode == GuideMode.go ? await _press(steps[i], run) : await _waitUserTap(steps[i], run, i);
        if (!ok) return;
        if (last) break;
      }
      if (run != _run) return;
      final focus = topic.focus;
      if (focus != null) {
        await _showFocus(focus, run);
      } else if (topic.steps.isNotEmpty) {
        // ما بعد الأزرار المؤشَّرة يضغطه المستخدم بنفسه: نقوله بالكلمات ولا نخمّن مكانه
        _say(run, null, _remaining(topic), finalStep: true);
        await _waitClose(run, const Duration(minutes: 5));
      } else {
        _say(run, null, mode == GuideMode.go ? 'وصلت إلى «${targetLabel(steps.isEmpty ? topic.title : steps.last)}» ✅' : 'أحسنت، وصلت ✅',
            finalStep: true);
        await _waitClose(run, const Duration(seconds: 3));
      }
    } finally {
      if (run == _run) stop();
    }
  }

  /// «من هنا: ① … ② …» ثم الشرح.
  static String _remaining(GuideTopic t) {
    const nums = ['①', '②', '③', '④', '⑤', '⑥'];
    final lines = [for (var i = 0; i < t.steps.length; i++) '${nums[i.clamp(0, nums.length - 1)]} ${t.steps[i]}'];
    return 'من هنا أكمل بنفسك:\n${lines.join('\n')}\n\n«${t.title}»: ${t.text}';
  }

  /// إنهاء فوري (زر «إنهاء» أو بدء شرح آخر).
  void stop() {
    _run++;
    _topic = null;
    _target = null;
    _rect = null;
    _bubble = '';
    _final = false;
    _tracker?.cancel();
    _tracker = null;
    if (!(_tap?.isCompleted ?? true)) _tap!.complete();
    _tap = null;
    if (GuideTargets.onTapped == _onTapped) GuideTargets.onTapped = null;
    notifyListeners();
  }

  /// زر «فهمت» في الخطوة الأخيرة.
  void done() => stop();

  // ───────────────────────── الخطوات

  /// قبل البدء: إن لم يظهر الزر الأول، نرجع شاشة شاشة ما دامت تُغلق بلا سؤال.
  Future<bool> _reachStart(String first, int run) async {
    for (var i = 0; i < 12; i++) {
      if (run != _run) return false;
      if (GuideTargets.find(first) != null) return true;
      final nav = navigatorKey?.currentState;
      if (nav == null || !nav.canPop()) break;
      Route<dynamic>? top;
      nav.popUntil((r) {
        top = r;
        return true; // لا يغلق شيئاً: فقط يقرأ الشاشة العليا
      });
      final t = top;
      if (t is! ModalRoute || t.popDisposition != RoutePopDisposition.pop) {
        _say(run, null, 'أغلق الشاشة المفتوحة أولاً (قد يكون فيها عمل غير محفوظ)، ثم اطلب الشرح مرة أخرى.', finalStep: true);
        await _waitClose(run, const Duration(seconds: 6));
        return false;
      }
      nav.pop();
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
    final found = await _find(first, run);
    if (found == null) {
      _notFound(run, first);
      await _waitClose(run, const Duration(seconds: 6));
      return false;
    }
    return true;
  }

  Future<bool> _waitUserTap(String target, int run, int i) async {
    final s = await _find(target, run, wait: const Duration(seconds: 8));
    if (run != _run) return false;
    if (s == null) {
      _notFound(run, target);
      await _waitClose(run, const Duration(seconds: 6));
      return false;
    }
    await s.reveal();
    _tap = Completer<void>();
    _highlight(run, target, '${i + 1}) اضغط «${targetLabel(target)}»');
    await _tap!.future;
    if (run != _run) return false;
    _unhighlight();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return true;
  }

  Future<bool> _press(String target, int run) async {
    final s = await _find(target, run);
    if (run != _run) return false;
    if (s == null) {
      _notFound(run, target);
      await _waitClose(run, const Duration(seconds: 6));
      return false;
    }
    final act = s.onActivate;
    if (act == null) return _waitUserTap(target, run, 0);
    await s.reveal();
    _highlight(run, target, 'فتح «${targetLabel(target)}»…');
    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (run != _run) return false;
    act();
    _unhighlight();
    await Future<void>.delayed(const Duration(milliseconds: 350));
    return true;
  }

  Future<void> _showFocus(String focus, int run) async {
    final t = _topic!;
    final s = await _find(focus, run, wait: const Duration(seconds: 3));
    if (run != _run) return;
    if (s == null) {
      _say(run, null, '${t.title}\n${t.text}\n\n(«${targetLabel(focus)}» لا يظهر الآن على الشاشة: قد يكون تحت زر «المزيد» أو يظهر للمادة الجديدة فقط.)',
          finalStep: true);
    } else {
      await s.reveal();
      _highlight(run, focus, '${t.title}\n${t.text}', finalStep: true);
    }
    await _waitClose(run, const Duration(minutes: 5));
  }

  /// عدد الخطوات (tick) في مدة: لا نعتمد على ساعة الجهاز (تتغيّر، ولا تتحرك في التجارب).
  static int _ticks(Duration d) => (d.inMicroseconds / tick.inMicroseconds).ceil().clamp(1, 1 << 30);

  Future<GuideTargetState?> _find(String id, int run, {Duration? wait}) async {
    for (var i = _ticks(wait ?? findTimeout); run == _run; i--) {
      final s = GuideTargets.find(id);
      if (s != null) return s;
      if (i <= 0) return null;
      await Future<void>.delayed(tick);
    }
    return null;
  }

  void _notFound(int run, String target) => _say(
      run,
      null,
      'لم أجد «${targetLabel(target)}» على الشاشة. قد لا تملك صلاحيته، أو أن الميزة غير مفعّلة في نسختك.',
      finalStep: true);

  Future<void> _waitClose(int run, Duration max) async {
    for (var i = _ticks(max); run == _run && i > 0; i--) {
      await Future<void>.delayed(tick);
    }
  }

  // ───────────────────────── الرسم

  void _highlight(int run, String target, String text, {bool finalStep = false}) {
    if (run != _run) return;
    _target = target;
    _bubble = text;
    _final = finalStep;
    _rect = GuideTargets.find(target)?.globalRect;
    _tracker?.cancel();
    _tracker = Timer.periodic(tick, (_) {
      final r = GuideTargets.find(target)?.globalRect;
      if (r != _rect) {
        _rect = r;
        notifyListeners();
      }
    });
    notifyListeners();
  }

  void _unhighlight() {
    _tracker?.cancel();
    _tracker = null;
    _target = null;
    _rect = null;
    notifyListeners();
  }

  void _say(int run, String? target, String text, {bool finalStep = false}) {
    if (run != _run) return;
    _unhighlight();
    _bubble = text;
    _final = finalStep;
    notifyListeners();
  }

  void _onTapped(String id) {
    if (id == _target && !(_tap?.isCompleted ?? true)) _tap!.complete();
  }
}

/// يُوضع مرة واحدة فوق كل الشاشات (MaterialApp.builder).
class GuideCoachHost extends StatelessWidget {
  const GuideCoachHost({super.key, required this.navigatorKey, required this.child});

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final coach = GuideCoach.instance..navigatorKey = navigatorKey;
    return Stack(children: [
      child,
      Positioned.fill(
        child: ListenableBuilder(
          listenable: coach,
          builder: (context, _) {
            if (!coach.active || coach.bubble.isEmpty && coach.rect == null) return const SizedBox.shrink();
            return LayoutBuilder(builder: (context, box) {
              final origin = (context.findRenderObject() as RenderBox?)?.localToGlobal(Offset.zero) ?? Offset.zero;
              final r = coach.rect?.shift(-origin).inflate(6);
              return Stack(children: [
                if (r != null)
                  Positioned.fill(
                    child: IgnorePointer(child: CustomPaint(painter: _HolePainter(r))),
                  ),
                _Bubble(coach: coach, hole: r, size: box.biggest),
              ]);
            });
          },
        ),
      ),
    ]);
  }
}

class _HolePainter extends CustomPainter {
  _HolePainter(this.hole);
  final Rect hole;

  @override
  void paint(Canvas canvas, Size size) {
    final rr = RRect.fromRectAndRadius(hole, const Radius.circular(14));
    final dim = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(rr);
    canvas.drawPath(dim, Paint()..color = const Color(0x660F172A));
    canvas.drawRRect(
        rr,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.5
          ..color = const Color(0xFFDC2626));
  }

  @override
  bool shouldRepaint(_HolePainter old) => old.hole != hole;
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.coach, required this.hole, required this.size});
  final GuideCoach coach;
  final Rect? hole;
  final Size size;

  @override
  Widget build(BuildContext context) {
    const w = 340.0;
    final width = w.clamp(0.0, size.width - 24).toDouble();
    double left;
    double? top, bottom;
    final h = hole;
    if (h == null) {
      left = (size.width - width) / 2;
      bottom = 28;
    } else {
      left = (h.center.dx - width / 2).clamp(12.0, (size.width - width - 12).clamp(12.0, double.infinity)).toDouble();
      final below = size.height - h.bottom;
      if (below > 170 || below >= h.top) {
        top = h.bottom + 10;
      } else {
        bottom = size.height - h.top + 10;
      }
    }
    return Positioned(
      left: left,
      top: top,
      bottom: bottom,
      width: width,
      child: Material(
        key: const ValueKey('guideBubble'),
        color: Colors.white,
        elevation: 10,
        shadowColor: const Color(0x550F172A),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFFDC2626), width: 1.5),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 6),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: (size.height * 0.4).clamp(80.0, 320.0).toDouble()),
              child: SingleChildScrollView(
                child: Text(coach.bubble, style: const TextStyle(fontSize: 14, height: 1.55, color: Color(0xFF0F172A))),
              ),
            ),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              if (coach.isFinal)
                TextButton(onPressed: coach.done, child: const Text('فهمت'))
              else
                TextButton(onPressed: coach.stop, child: const Text('إنهاء الشرح')),
            ]),
          ]),
        ),
      ),
    );
  }
}
