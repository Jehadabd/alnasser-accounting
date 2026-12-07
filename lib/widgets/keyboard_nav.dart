// lib/widgets/keyboard_nav.dart
//
// ⌨️ التحكم بالبرنامج كله من لوحة المفاتيح، كما في برامج ERP المعروفة:
//   • الأسهم / Tab / Shift+Tab: التنقل بين الأزرار والخانات في كل شاشة.
//   • Enter أو Space: ضغط الزر الحالي.
//   • Esc: داخل خانة كتابة يخرج من الخانة أولاً؛ وإلا يرجع **خطوة واحدة** في النافذة
//     التي أنت فيها (نافذة منبثقة لها رجوعها الخاص) — يحترم «تغييرات غير محفوظة».
//     Alt+← وزر «رجوع» الجانبي في الفأرة مثل Esc.
//   • في الخانة ذات السطر الواحد (البحث مثلاً): ↑/↓ تنقل إلى ما فوقها/تحتها — فتخرج من
//     خانة البحث إلى القائمة بالسهم. هذا يمنع أيضاً خطأ Flutter
//     «VerticalCaretMovementRun … isValid» (سهم داخل خانة تغيّر نصها).
//     وفي الخانة متعددة الأسطر (الملاحظات): ↓ والمؤشر في آخر النص تخرج إلى ما تحتها
//     (زر الحفظ)، و↑ والمؤشر في أوله تخرج إلى ما فوقها — وإلا يتحرك المؤشر بين الأسطر.
//   • العنصر الحالي يبدو كأن الفأرة فوقه: البطاقات التي لها شكل «مرور فأرة» تأخذه هو
//     نفسه، والبقية إطار رفيع بلون الزر (أحمر لزر الدين، أخضر للتسديد…).
//   • تحريك الفأرة يخفي علامة لوحة المفاتيح، وأي سهم أو Tab يعيدها.
//
// يُركَّب مرة واحدة في builder التطبيق حول كل الشاشات. الاختصارات الأقرب (داخل شاشة أو
// قائمة منسدلة أو اقتراحات بحث) تبقى أسبق منه.

import 'package:flutter/gestures.dart' show kBackMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

class KeyboardNav extends StatefulWidget {
  const KeyboardNav({super.key, required this.navigatorKey, required this.child});

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  /// true = آخر ما استُعمل لوحة المفاتيح (تظهر علامة العنصر الحالي)، false = الفأرة.
  static final ValueNotifier<bool> keyboardActive = ValueNotifier(false);

  @override
  State<KeyboardNav> createState() => _KeyboardNavState();
}

class _KeyboardNavState extends State<KeyboardNav> {
  static final _navKeys = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.tab,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.home,
    LogicalKeyboardKey.end,
    LogicalKeyboardKey.pageUp,
    LogicalKeyboardKey.pageDown,
  };

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  /// يراقب فقط (لا يستهلك أي مفتاح).
  bool _onKey(KeyEvent e) {
    if (e is KeyDownEvent && _navKeys.contains(e.logicalKey)) KeyboardNav.keyboardActive.value = true;
    return false;
  }

  void _mouse() {
    if (KeyboardNav.keyboardActive.value) KeyboardNav.keyboardActive.value = false;
  }

  /// رجوع خطوة واحدة: أقرب «ملاح» للعنصر الحالي (نافذة منبثقة لها ملاحها)، وإن لم يكن
  /// فيه ما يُرجع إليه فالأعلى منه.
  void _back() {
    final ctx = primaryFocus?.context;
    NavigatorState? nav = ctx == null || !ctx.mounted ? null : Navigator.maybeOf(ctx);
    nav ??= widget.navigatorKey.currentState;
    while (nav != null) {
      if (nav.canPop()) {
        nav.maybePop();
        return;
      }
      nav = nav.context.findAncestorStateOfType<NavigatorState>();
    }
  }

  /// Esc: داخل خانة كتابة ⇒ يخرج من الخانة أولاً (لا يضيع ما كُتب)، وإلا ⇒ رجوع.
  void _escape() {
    final f = primaryFocus;
    if (f != null && f.context != null && f.context!.mounted && f.context!.findAncestorWidgetOfExactType<EditableText>() != null) {
      f.unfocus();
      return;
    }
    _back();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        _mouse();
        if (e.buttons & kBackMouseButton != 0) _back(); // 🖱️ زر «رجوع» الجانبي
      },
      onPointerHover: (_) => _mouse(),
      onPointerSignal: (_) => _mouse(),
      child: Shortcuts(
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.arrowUp): _FieldVerticalIntent(forward: false),
          SingleActivator(LogicalKeyboardKey.arrowDown): _FieldVerticalIntent(forward: true),
        },
        child: Actions(
          actions: <Type, Action<Intent>>{_FieldVerticalIntent: _FieldVerticalAction()},
          child: CallbackShortcuts(
            bindings: <ShortcutActivator, VoidCallback>{
              const SingleActivator(LogicalKeyboardKey.escape): _escape,
              const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): _back,
              const SingleActivator(LogicalKeyboardKey.browserBack): _back,
            },
            child: FocusRingOverlay(child: widget.child),
          ),
        ),
      ),
    );
  }
}

class _FieldVerticalIntent extends Intent {
  const _FieldVerticalIntent({required this.forward});
  final bool forward;
}

/// ↑/↓ داخل خانة كتابة ⇒ الخروج إلى ما فوقها/تحتها حين لا مكان للمؤشر ليذهب إليه:
/// خانة سطر واحد دائماً، ومتعددة الأسطر عند آخر النص (↓) أو أوله (↑). غير ذلك غير مفعّل،
/// فيكمل المفتاح طريقه إلى سلوك Flutter العادي (المؤشر بين الأسطر، والتنقل بين الأزرار).
class _FieldVerticalAction extends Action<_FieldVerticalIntent> {
  static bool _canLeave(bool forward) {
    final ctx = primaryFocus?.context;
    if (ctx == null || !ctx.mounted) return false;
    final e = ctx.findAncestorWidgetOfExactType<EditableText>();
    if (e == null) return false;
    if (e.maxLines == 1) return true;
    final sel = e.controller.selection;
    if (!sel.isValid || !sel.isCollapsed) return false;
    return forward ? sel.baseOffset >= e.controller.text.length : sel.baseOffset <= 0;
  }

  @override
  bool isEnabled(_FieldVerticalIntent intent) => _canLeave(intent.forward);

  @override
  Object? invoke(_FieldVerticalIntent intent) {
    final node = primaryFocus;
    if (node == null) return null;
    final moved = node.focusInDirection(intent.forward ? TraversalDirection.down : TraversalDirection.up);
    if (!moved) intent.forward ? node.nextFocus() : node.previousFocus();
    return null;
  }
}

/// علامة: هذا العنصر يرسم شكل «التركيز» بنفسه (نفس شكل مرور الفأرة) ⇒ لا إطار فوقه.
class KeyboardFocusLook extends StatelessWidget {
  const KeyboardFocusLook({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => child;

  /// هل يجب أن يبدو العنصر «مُركَّزاً» الآن؟ (لوحة المفاتيح هي آخر ما استُعمل)
  static bool get show =>
      KeyboardNav.keyboardActive.value && FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
}

/// 🔵 إطار رفيع حول العنصر الحالي عند التنقل بلوحة المفاتيح (فوق كل الشاشات والنوافذ).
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
  Color _ring = const Color(0xFF1A73E8);
  double _radius = 12;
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
    KeyboardNav.keyboardActive.addListener(_burst);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_burst);
    FocusManager.instance.removeHighlightModeListener(_onMode);
    KeyboardNav.keyboardActive.removeListener(_burst);
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() => _burst();

  void _onMode(FocusHighlightMode _) => _burst();

  void _burst() {
    if (!mounted) return;
    if (_ticker.isActive) _ticker.stop();
    if (KeyboardFocusLook.show && primaryFocus != null && primaryFocus is! FocusScopeNode) {
      _ticker.start();
    } else if (_rect != null) {
      setState(() => _rect = null);
    }
  }

  /// لون الإطار: لون الزر نفسه إن كان زراً ملوّناً (أحمر «إضافة دين»، أخضر «تسديد»…)،
  /// وإلا أزرق هادئ.
  static Color? _buttonColor(BuildContext ctx) {
    final m = ctx.findAncestorWidgetOfExactType<Material>();
    final c = m?.color;
    if (c == null || c.a < 0.6) return null;
    final hsl = HSLColor.fromColor(c);
    if (hsl.saturation < 0.3 || hsl.lightness > 0.85 || hsl.lightness < 0.12) return null;
    return c;
  }

  /// داخل قائمة منسدلة (DropdownButton) أو قائمة زر (PopupMenuButton)؟ صنفاهما خاصّان في
  /// Flutter، فيُعرفان باسم النوع. النوافذ المنبثقة العادية (الحوارات) يبقى لها الإطار.
  static bool _inMenu(BuildContext ctx) {
    final t = ModalRoute.of(ctx)?.runtimeType.toString() ?? '';
    return t.startsWith('_DropdownRoute') || t.startsWith('_PopupMenuRoute');
  }

  /// كل إطار: موضع العنصر (يتغير مع التمرير وفتح النوافذ). لا setState إلا إذا تغيّر.
  void _sync() {
    Rect? r;
    var color = widget.color;
    var radius = 12.0;
    final node = primaryFocus;
    final ctx = node?.context;
    if (KeyboardFocusLook.show && node != null && node is! FocusScopeNode && ctx != null && ctx.mounted) {
      try {
        // البطاقات التي ترسم «التركيز» بنفسها (مثل مرور الفأرة) لا تحتاج إطاراً، ولا خانة
        // الكتابة (لها إطار تركيزها الخاص ومؤشرها) ولا عناصر القائمة المنسدلة (لها تظليلها):
        // كان الإطار يُرسم فوق إطار الخانة فيظهر إطاران (خانة الكمية والوحدة في الفاتورة).
        if (ctx.findAncestorWidgetOfExactType<KeyboardFocusLook>() == null &&
            ctx.findAncestorWidgetOfExactType<EditableText>() == null &&
            !_inMenu(ctx)) {
          final box = ctx.findRenderObject();
          if (box is RenderBox && box.attached && box.hasSize) {
            final me = context.findRenderObject() as RenderBox?;
            final origin = me != null && me.attached ? me.localToGlobal(Offset.zero) : Offset.zero;
            r = (box.localToGlobal(Offset.zero) - origin) & box.size;
            final screen = me?.size ?? MediaQuery.sizeOf(context);
            // عنصر يغطي معظم الشاشة (شاشة كاملة تستقبل المفاتيح) ⇒ لا إطار
            if (r.width * r.height > screen.width * screen.height * 0.45 || r.isEmpty) r = null;
            final bc = _buttonColor(ctx);
            if (bc != null) color = bc;
            radius = (r != null && r.height < 56) ? r.height / 2.4 : 14;
          }
        }
      } catch (_) {
        r = null;
      }
    }
    if ((r != _rect || color != _ring || radius != _radius) && mounted) {
      setState(() {
        _rect = r;
        _ring = color;
        _radius = radius;
      });
    }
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
            left: r.left - 3,
            top: r.top - 3,
            width: r.width + 6,
            height: r.height + 6,
            child: IgnorePointer(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(_radius + 3),
                  border: Border.all(color: _ring.withValues(alpha: 0.85), width: 1.8),
                  boxShadow: [BoxShadow(color: _ring.withValues(alpha: 0.18), blurRadius: 10)],
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

/// ⬆️ يرفع البطاقة/الزر قليلاً مع ظل أوضح عند مرور الفأرة **أو** عند الوصول إليه بلوحة المفاتيح —
/// الإحساس نفسه في الحالتين (ولا إطار فوقه).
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
  void initState() {
    super.initState();
    KeyboardNav.keyboardActive.addListener(_rebuild);
  }

  @override
  void dispose() {
    KeyboardNav.keyboardActive.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted && _focus) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final on = _hover || (_focus && KeyboardFocusLook.show);
    return KeyboardFocusLook(
      child: MouseRegion(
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
              border: Border.all(color: on ? widget.color.withValues(alpha: 0.55) : Colors.transparent, width: 1.4),
              boxShadow: on
                  ? [BoxShadow(color: widget.color.withValues(alpha: 0.18), blurRadius: 18, offset: const Offset(0, 8))]
                  : const [],
            ),
            child: Theme(
              // لا تعبئة زرقاء من InkWell عند التركيز — الشكل نفسه شكل المرور
              data: Theme.of(context).copyWith(focusColor: Colors.transparent),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

/// حالة «مُركَّز بلوحة المفاتيح» لبطاقة ترسم مرور الفأرة بنفسها: استعمل
/// `KeyboardFocusLook.show && _focus` مع `_hover` الفأرة، وأعد البناء عند تغيّر [KeyboardNav.keyboardActive].
mixin KeyboardFocusState<T extends StatefulWidget> on State<T> {
  bool _kbFocus = false;
  bool _mouseOver = false;

  /// مرور الفأرة أو تركيز لوحة المفاتيح ⇒ نفس الشكل.
  bool get lifted => _mouseOver || (_kbFocus && KeyboardFocusLook.show);

  void setMouseOver(bool v) => setState(() => _mouseOver = v);
  void setKeyboardFocus(bool v) => setState(() => _kbFocus = v);

  @override
  void initState() {
    super.initState();
    KeyboardNav.keyboardActive.addListener(_kbChanged);
  }

  @override
  void dispose() {
    KeyboardNav.keyboardActive.removeListener(_kbChanged);
    super.dispose();
  }

  void _kbChanged() {
    if (mounted && _kbFocus) setState(() {});
  }
}
