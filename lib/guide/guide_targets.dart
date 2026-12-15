// lib/guide/guide_targets.dart
//
// 🎯 أهداف «مساعد الناصر»: كل زر أو حقل يُغلَّف بـ GuideTarget(id: 'نوع:الاسم الظاهر').
//    المساعد لا يعرف الشاشات إلا من هذه الأهداف:
//      • «أرني الطريق»: يرسم إطاراً أحمر حول الهدف الظاهر الآن، وينتظر أن يضغطه المستخدم بنفسه.
//      • «انتقل الآن»: يستدعي onActivate — نفس ما يفعله ضغط الزر (فحص الصلاحية ثم الفتح)،
//        فلا يفتح المساعد شيئاً لا يستطيع المستخدم فتحه بيده.
//    الأسماء: home: tile: setsec: set: setcard: field: ui: — انظر tool/guide/build_guide_kb.mjs.

import 'package:flutter/widgets.dart';

class GuideTarget extends StatefulWidget {
  const GuideTarget({super.key, required this.id, required this.child, this.onActivate});

  final String id;
  final Widget child;

  /// ما يحدث عند ضغط الهدف (null: حقل أو بطاقة يُؤشَّر عليها فقط).
  final VoidCallback? onActivate;

  @override
  State<GuideTarget> createState() => GuideTargetState();
}

class GuideTargetState extends State<GuideTarget> {
  String get id => widget.id;
  VoidCallback? get onActivate => widget.onActivate;

  @override
  void initState() {
    super.initState();
    GuideTargets._add(this);
  }

  @override
  void didUpdateWidget(GuideTarget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      GuideTargets._remove(this, oldWidget.id);
      GuideTargets._add(this);
    }
  }

  @override
  void dispose() {
    GuideTargets._remove(this, widget.id);
    super.dispose();
  }

  /// ظاهر الآن للمستخدم: في الشاشة العليا (لا تحت شاشة أو نافذة أخرى)، ومرسوم بحجم.
  bool get visible {
    if (!mounted) return false;
    if (!TickerMode.valuesOf(context).enabled) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final box = context.findRenderObject();
    return box is RenderBox && box.attached && box.hasSize && box.size.width > 0 && box.size.height > 0;
  }

  /// المستطيل على الشاشة (إحداثيات عامة)، أو null.
  Rect? get globalRect {
    if (!visible) return null;
    final box = context.findRenderObject() as RenderBox;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Future<void> reveal() async {
    if (!mounted) return;
    try {
      await Scrollable.ensureVisible(context, alignment: 0.3, duration: const Duration(milliseconds: 250));
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerUp: (_) => GuideTargets.onTapped?.call(widget.id),
        child: widget.child,
      );
}

/// سجل الأهداف المرسومة الآن.
class GuideTargets {
  GuideTargets._();

  static final Map<String, List<GuideTargetState>> _byId = {};

  /// يُستدعى عند ضغط أي هدف (يستعمله الشرح الحي للانتقال إلى الخطوة التالية).
  static void Function(String id)? onTapped;

  static void _add(GuideTargetState s) => (_byId[s.id] ??= []).add(s);

  static void _remove(GuideTargetState s, String id) {
    final l = _byId[id];
    l?.remove(s);
    if (l != null && l.isEmpty) _byId.remove(id);
  }

  /// الهدف الظاهر الآن بهذا الاسم (الأحدث إن تكرر)، أو null.
  static GuideTargetState? find(String id) {
    final l = _byId[id];
    if (l == null) return null;
    for (final s in l.reversed) {
      if (s.visible) return s;
    }
    return null;
  }

  /// كل الأسماء المسجّلة (ظاهرة أو لا) — للتجارب.
  @visibleForTesting
  static Set<String> get registered => _byId.keys.toSet();
}
