// lib/widgets/items_context_menu.dart
//
// 🖱️ قائمة الزر الأيمن على جدول مواد الفاتورة — بتصميم بقية الشاشات (بطاقة بيضاء
// بإطار وظل ناعم وزوايا 16، رأس يذكر ما تعمل عليه، أيقونة ملوّنة لكل إجراء مع سطر
// يشرحه). بدل قائمة Material الافتراضية التي تأخذ صبغة بنفسجية ويظهر فيها «لصق»
// رمادياً معطَّلاً في الفاتورة المعروضة للقراءة.
//
// • تفتح عند المؤشر، ولليمين-لليسار تمتد يسار المؤشر كقوائم ويندوز العربية،
//   وتنقلب تلقائياً إن لم تتسع الشاشة.
// • Esc أو النقر خارجها يغلقها، والأسهم + Enter تعمل من لوحة المفاتيح.

import 'dart:math' as math;

import 'package:flutter/material.dart';

/// إجراء في القائمة. [hint] سطر صغير يشرح ما يفعله.
class ItemsMenuAction {
  const ItemsMenuAction({
    required this.value,
    required this.icon,
    required this.label,
    this.hint,
    this.color = ItemsContextMenu.navy,
    this.enabled = true,
  });

  final String value;
  final IconData icon;
  final String label;
  final String? hint;
  final Color color;
  final bool enabled;
}

class ItemsContextMenu {
  ItemsContextMenu._();

  static const navy = Color(0xFF0F3460);
  static const teal = Color(0xFF0F766E);
  static const orange = Color(0xFFC2410C);
  static const _border = Color(0xFFE3E9F1);
  static const _text = Color(0xFF1E293B);
  static const _muted = Color(0xFF64748B);

  /// يعرض القائمة عند [globalPosition] ويعيد [ItemsMenuAction.value] للمختار (null = أُغلقت).
  /// عنصر null في [actions] = فاصل.
  static Future<String?> show(
    BuildContext context, {
    required Offset globalPosition,
    required String title,
    String? subtitle,
    required List<ItemsMenuAction?> actions,
    String? footer,
  }) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'إغلاق القائمة',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 150),
      pageBuilder: (ctx, animation, _) => CustomSingleChildLayout(
        delegate: _MenuPosition(globalPosition, rtl),
        child: _MenuCard(
          animation: animation,
          rtl: rtl,
          title: title,
          subtitle: subtitle,
          actions: actions,
          footer: footer,
        ),
      ),
      transitionBuilder: (_, __, ___, child) => child, // الحركة داخل البطاقة نفسها
    );
  }
}

/// 📍 مكان البطاقة: عند المؤشر، تنقلب أفقياً/عمودياً إن لم تتسع، ولا تخرج عن الشاشة.
class _MenuPosition extends SingleChildLayoutDelegate {
  _MenuPosition(this.anchor, this.rtl);
  final Offset anchor;
  final bool rtl;
  static const _m = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints.loose(Size(
        math.max(0, constraints.maxWidth - _m * 2),
        math.max(0, constraints.maxHeight - _m * 2),
      ));

  @override
  Offset getPositionForChild(Size size, Size child) {
    final before = anchor.dx - child.width; // يسار المؤشر
    final after = anchor.dx; // يمين المؤشر
    double x;
    if (rtl) {
      x = before >= _m ? before : after;
    } else {
      x = after + child.width <= size.width - _m ? after : before;
    }
    x = x.clamp(_m, math.max(_m, size.width - child.width - _m)).toDouble();
    double y = anchor.dy + child.height <= size.height - _m ? anchor.dy : anchor.dy - child.height;
    y = y.clamp(_m, math.max(_m, size.height - child.height - _m)).toDouble();
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(_MenuPosition old) => old.anchor != anchor || old.rtl != rtl;
}

class _MenuCard extends StatelessWidget {
  const _MenuCard({
    required this.animation,
    required this.rtl,
    required this.title,
    required this.subtitle,
    required this.actions,
    required this.footer,
  });

  final Animation<double> animation;
  final bool rtl;
  final String title;
  final String? subtitle;
  final List<ItemsMenuAction?> actions;
  final String? footer;

  @override
  Widget build(BuildContext context) {
    final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    final firstEnabled = actions.indexWhere((a) => a != null && a.enabled);
    return FadeTransition(
      opacity: curved,
      child: ScaleTransition(
        scale: Tween<double>(begin: 0.94, end: 1).animate(curved),
        alignment: rtl ? Alignment.topRight : Alignment.topLeft,
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          label: 'قائمة $title',
          child: Container(
            width: 312,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: ItemsContextMenu._border),
              boxShadow: const [
                BoxShadow(color: Color(0x1F0F172A), blurRadius: 28, offset: Offset(0, 12)),
                BoxShadow(color: Color(0x0A0F172A), blurRadius: 4, offset: Offset(0, 1)),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(17),
              child: Material(
                type: MaterialType.transparency,
                child: FocusScope(
                  autofocus: true,
                  child: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      _header(),
                      const Divider(height: 1, color: ItemsContextMenu._border),
                      Padding(
                        padding: const EdgeInsets.all(6),
                        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          for (var i = 0; i < actions.length; i++)
                            if (actions[i] == null)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                                child: Divider(height: 1, color: ItemsContextMenu._border),
                              )
                            else
                              _MenuTile(action: actions[i]!, autofocus: i == firstEnabled),
                        ]),
                      ),
                      if (footer != null) _footer(footer!),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header() => Container(
        color: const Color(0xFFF8FAFC),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 11),
        child: Row(children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: ItemsContextMenu.navy.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.receipt_long_rounded, size: 18, color: ItemsContextMenu.navy),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: ItemsContextMenu.navy)),
              if (subtitle != null)
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Text(subtitle!, style: const TextStyle(fontSize: 11.5, color: ItemsContextMenu._muted)),
                ),
            ]),
          ),
        ]),
      );

  Widget _footer(String text) => Container(
        margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(color: const Color(0xFFFFFBEB), borderRadius: BorderRadius.circular(12)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.lock_outline_rounded, size: 15, color: Color(0xFFB45309)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text, style: const TextStyle(fontSize: 11.5, height: 1.4, color: Color(0xFF92400E))),
          ),
        ]),
      );
}

class _MenuTile extends StatelessWidget {
  const _MenuTile({required this.action, required this.autofocus});
  final ItemsMenuAction action;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final a = action;
    // الاسم والشرح من نصّي السطر، والضغط من InkWell — قارئ الشاشة يقرأ ويفعّل
    return MergeSemantics(
      child: Semantics(
      button: true,
      enabled: a.enabled,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 120),
        opacity: a.enabled ? 1 : 0.45,
        child: InkWell(
          autofocus: autofocus && a.enabled,
          borderRadius: BorderRadius.circular(12),
          hoverColor: const Color(0xFFF5F8FF),
          focusColor: const Color(0xFFEFF4FF),
          splashColor: a.color.withValues(alpha: 0.10),
          highlightColor: a.color.withValues(alpha: 0.06),
          mouseCursor: a.enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          onTap: a.enabled ? () => Navigator.of(context).pop(a.value) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            child: Row(children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: a.color.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(a.icon, size: 18, color: a.color),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(a.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: ItemsContextMenu._text)),
                  if (a.hint != null)
                    Text(a.hint!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, color: ItemsContextMenu._muted)),
                ]),
              ),
            ]),
          ),
        ),
      ),
      ),
    );
  }
}
