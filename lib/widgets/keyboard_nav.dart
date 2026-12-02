// lib/widgets/keyboard_nav.dart
//
// ⌨️ التحكم بالبرنامج كله من لوحة المفاتيح، كما في برامج ERP المعروفة:
//   • الأسهم / Tab / Shift+Tab: التنقل بين الأزرار والخانات في كل شاشة.
//   • Enter أو Space: ضغط الزر الحالي.
//   • Esc أو Alt+← أو زر «رجوع» الجانبي في الفأرة: الرجوع للشاشة السابقة (يحترم «تغييرات غير محفوظة»).
//     Esc داخل خانة كتابة يخرج من الخانة أولاً، والضغطة الثانية ترجع.
//   • إطار أزرق متحرك حول العنصر الحالي ويرتفع كأن الفأرة فوقه — يظهر فقط عند استعمال
//     لوحة المفاتيح، ويختفي عند العودة للفأرة.
//   • في الخانة ذات السطر الواحد: ↑/↓ تنقل إلى الخانة السابقة/التالية (لا مكان للمؤشر
//     ليصعد إليه). هذا يزيل أيضاً خطأ Flutter «VerticalCaretMovementRun … isValid» الذي
//     يظهر عند ضغط ↑ في خانة تغيّر نصها.
//
// يُركَّب مرة واحدة في builder التطبيق حول كل الشاشات. الاختصارات الأقرب (داخل شاشة أو
// قائمة منسدلة أو اقتراحات بحث) تبقى أسبق منه.

import 'package:flutter/gestures.dart' show kBackMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

class KeyboardNav extends StatelessWidget {
  const KeyboardNav({super.key, required this.navigatorKey, required this.child});

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  void _back() => navigatorKey.currentState?.maybePop();

  /// Esc: داخل خانة كتابة ⇒ يخرج من الخانة أولاً (لا يضيع ما كُتب)، وإلا ⇒ رجوع.
  void _escape() {
    final f = primaryFocus;
    if (f != null && f.context?.findAncestorWidgetOfExactType<EditableText>() != null) {
      f.unfocus();
      return;
    }
    _back();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      // 🖱️ زر «رجوع» الجانبي في الفأرة
      onPointerDown: (e) {
        if (e.buttons & kBackMouseButton != 0) _back();
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          ExtendSelectionVerticallyToAdjacentLineIntent: _SingleLineVerticalAction(),
        },
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.escape): _escape,
            const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): _back,
            const SingleActivator(LogicalKeyboardKey.browserBack): _back,
          },
          child: FocusRingOverlay(child: child),
        ),
      ),
    );
  }
}

/// ↑/↓ في خانة ذات سطر واحد ⇒ الخانة/الزر السابق أو التالي. غير ذلك ⇒ سلوك الخانة العادي.
class _SingleLineVerticalAction extends ContextAction<ExtendSelectionVerticallyToAdjacentLineIntent> {
  static bool _singleLine() {
    final ctx = primaryFocus?.context;
    if (ctx == null) return false;
    final e = ctx.findAncestorWidgetOfExactType<EditableText>();
    return e != null && e.maxLines == 1;
  }

  @override
  bool isEnabled(ExtendSelectionVerticallyToAdjacentLineIntent intent, [BuildContext? context]) {
    if (intent.collapseSelection && _singleLine()) return true;
    final a = callingAction;
    if (a is ContextAction<ExtendSelectionVerticallyToAdjacentLineIntent>) return a.isEnabled(intent, context);
    return a?.isEnabled(intent) ?? false;
  }

  @override
  bool consumesKey(ExtendSelectionVerticallyToAdjacentLineIntent intent) =>
      (intent.collapseSelection && _singleLine()) || (callingAction?.consumesKey(intent) ?? true);

  @override
  Object? invoke(ExtendSelectionVerticallyToAdjacentLineIntent intent, [BuildContext? context]) {
    if (intent.collapseSelection && _singleLine()) {
      final node = primaryFocus;
      if (node == null) return null;
      final moved = node.focusInDirection(intent.forward ? TraversalDirection.down : TraversalDirection.up);
      if (!moved) intent.forward ? node.nextFocus() : node.previousFocus();
      return null;
    }
    // السلوك الأصلي للخانة (متعددة الأسطر أو مع Shift): callingAction من نوع Action
    // (معاملها واحد)؛ إن كان ContextAction نمرّر له السياق أيضاً.
    final a = callingAction;
    if (a is ContextAction<ExtendSelectionVerticallyToAdjacentLineIntent>) return a.invoke(intent, context);
    return a?.invoke(intent);
  }
}

/// 🔵 إطار حول العنصر الحالي عند التنقل بلوحة المفاتيح (فوق كل الشاشات والنوافذ).
class FocusRingOverlay extends StatefulWidget {
  const FocusRingOverlay({super.key, required this.child, this.color = const Color(0xFF1A73E8)});
  final Widget child;
  final Color color;

  @override
  State<FocusRingOverlay> createState() => _FocusRingOverlayState();
}

class _FocusRingOverlayState extends State<FocusRingOverlay>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  Rect? _rect;
  late final Ticker _ticker;

  @override
  void initState() {
    super.initState();
    // يتتبع الموضع لفترة قصيرة بعد كل تغيير (حركة الشاشات والتمرير) ثم يتوقف — لا رسم مستمر
    _ticker = createTicker((elapsed) {
      _sync();
      if (elapsed > const Duration(milliseconds: 700)) _ticker.stop();
    });
    FocusManager.instance.addListener(_burst);
    FocusManager.instance.addHighlightModeListener(_onMode);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_burst);
    FocusManager.instance.removeHighlightModeListener(_onMode);
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() => _burst();

  bool get _keyboard => FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  void _onMode(FocusHighlightMode _) => _burst();

  void _burst() {
    if (!mounted) return;
    if (_ticker.isActive) _ticker.stop();
    if (_keyboard && primaryFocus != null && primaryFocus is! FocusScopeNode) {
      _ticker.start();
    } else if (_rect != null) {
      setState(() => _rect = null);
    }
  }

  /// كل إطار: موضع العنصر (يتغير مع التمرير وفتح النوافذ). لا setState إلا إذا تغيّر.
  void _sync() {
    Rect? r;
    final node = primaryFocus;
    if (_keyboard && node != null && node is! FocusScopeNode && node.context != null && node.context!.mounted) {
      try {
        final box = node.context!.findRenderObject();
        if (box is RenderBox && box.attached && box.hasSize) {
          final me = context.findRenderObject() as RenderBox?;
          final origin = me != null && me.attached ? me.localToGlobal(Offset.zero) : Offset.zero;
          r = (box.localToGlobal(Offset.zero) - origin) & box.size;
          final screen = me?.size ?? MediaQuery.sizeOf(context);
          // عنصر يغطي معظم الشاشة (شاشة كاملة تستقبل المفاتيح) ⇒ لا إطار
          if (r.width * r.height > screen.width * screen.height * 0.45 || r.isEmpty) r = null;
        }
      } catch (_) {
        r = null;
      }
    }
    if (r != _rect && mounted) setState(() => _rect = r);
  }

  @override
  Widget build(BuildContext context) {
    final r = _rect;
    return NotificationListener<ScrollNotification>(
      onNotification: (_) {
        if (_rect != null) _burst();
        return false;
      },
      child: Stack(children: [
      widget.child,
      if (r != null)
        AnimatedPositioned(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          left: r.left - 4,
          top: r.top - 4,
          width: r.width + 8,
          height: r.height + 8,
          child: IgnorePointer(
            child: TweenAnimationBuilder<double>(
              key: ValueKey(primaryFocus),
              tween: Tween(begin: 0.6, end: 1),
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutBack,
              builder: (_, t, child) => Opacity(opacity: t.clamp(0, 1), child: child),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: widget.color, width: 2.4),
                  boxShadow: [
                    BoxShadow(color: widget.color.withValues(alpha: 0.28), blurRadius: 14, spreadRadius: 1),
                  ],
                ),
              ),
            ),
          ),
        ),
    ]),
    );
  }
}

/// ⬆️ يرفع البطاقة/الزر قليلاً مع ظل أوضح عند مرور الفأرة **أو** عند الوصول إليه بلوحة المفاتيح —
/// الإحساس نفسه في الحالتين.
class HoverLift extends StatefulWidget {
  const HoverLift({super.key, required this.child, this.lift = 4, this.radius = 16, this.color = const Color(0xFF1A73E8)});
  final Widget child;
  final double lift;
  final double radius;
  final Color color;

  @override
  State<HoverLift> createState() => _HoverLiftState();
}

class _HoverLiftState extends State<HoverLift> {
  bool _hover = false;
  bool _focus = false;

  @override
  Widget build(BuildContext context) {
    final on = _hover || _focus;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (f) => setState(() => _focus = f),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          transform: Matrix4.translationValues(0, on ? -widget.lift : 0, 0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.radius),
            boxShadow: on
                ? [BoxShadow(color: widget.color.withValues(alpha: 0.18), blurRadius: 18, offset: const Offset(0, 8))]
                : const [],
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
