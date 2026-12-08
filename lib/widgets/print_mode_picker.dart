// lib/widgets/print_mode_picker.dart
//
// 🖨️ «ماذا يحدث بعد الحفظ؟» — اختيار طباعة السند: اسألني / اطبع تلقائياً / لا تطبع.
// بطاقات اختيار واضحة بدل أزرار مقسّمة مضغوطة: لكل خيار أيقونة ولون وجملة تشرح أثره،
// والمختار له إطار ملوّن وعلامة صح. نسخة مدمجة (compact) لبطاقات مصمم السندات.
// القيم المحفوظة كما هي: 'ask' / 'always' / 'never'.

import 'package:flutter/material.dart';

class PrintModePicker extends StatelessWidget {
  const PrintModePicker({super.key, required this.value, required this.onChanged, this.compact = false});

  /// 'ask' | 'always' | 'never' (أي قيمة أخرى تُعامل 'ask')
  final String value;
  final ValueChanged<String> onChanged;
  final bool compact;

  static const options = <_PrintOption>[
    _PrintOption('ask', 'اسألني', 'نافذة بعد الحفظ: اطبع أو لا', Icons.forum_rounded, Color(0xFF4F46E5)),
    _PrintOption('always', 'اطبع تلقائياً', 'يُطبع فور الحفظ بلا سؤال', Icons.print_rounded, Color(0xFF0F766E)),
    _PrintOption('never', 'لا تطبع', 'يُحفظ فقط، بلا نافذة ولا طباعة', Icons.print_disabled_rounded, Color(0xFF64748B)),
  ];

  String get _v => value == 'always' || value == 'never' ? value : 'ask';

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final narrow = c.maxWidth < (compact ? 420 : 560);
      final tiles = [
        for (final o in options)
          _PrintTile(
            option: o,
            selected: o.value == _v,
            compact: compact,
            onTap: () => onChanged(o.value),
          ),
      ];
      if (narrow) {
        return Column(children: [
          for (var i = 0; i < tiles.length; i++) ...[
            if (i > 0) SizedBox(height: compact ? 6 : 8),
            tiles[i],
          ],
        ]);
      }
      return IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (var i = 0; i < tiles.length; i++) ...[
            if (i > 0) SizedBox(width: compact ? 8 : 10),
            Expanded(child: tiles[i]),
          ],
        ]),
      );
    });
  }
}

class _PrintOption {
  const _PrintOption(this.value, this.title, this.hint, this.icon, this.color);
  final String value;
  final String title;
  final String hint;
  final IconData icon;
  final Color color;
}

class _PrintTile extends StatefulWidget {
  const _PrintTile({required this.option, required this.selected, required this.compact, required this.onTap});
  final _PrintOption option;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  @override
  State<_PrintTile> createState() => _PrintTileState();
}

class _PrintTileState extends State<_PrintTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final o = widget.option;
    final sel = widget.selected;
    final compact = widget.compact;
    final r = BorderRadius.circular(compact ? 12 : 14);
    return Semantics(
      button: true,
      selected: sel,
      label: '${o.title}: ${o.hint}',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            color: sel ? o.color.withValues(alpha: 0.07) : (_hover ? const Color(0xFFF8FAFC) : Colors.white),
            borderRadius: r,
            border: Border.all(
              color: sel ? o.color : (_hover ? const Color(0xFFCBD5E1) : const Color(0xFFE2E8F0)),
              width: sel ? 1.6 : 1,
            ),
            boxShadow: sel
                ? [BoxShadow(color: o.color.withValues(alpha: 0.14), blurRadius: 14, offset: const Offset(0, 4))]
                : const [],
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: r,
              onTap: sel ? null : widget.onTap,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 12, vertical: compact ? 8 : 12),
                child: Row(children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    width: compact ? 30 : 38,
                    height: compact ? 30 : 38,
                    decoration: BoxDecoration(
                      color: sel ? o.color : o.color.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(compact ? 9 : 11),
                    ),
                    child: Icon(o.icon, size: compact ? 17 : 20, color: sel ? Colors.white : o.color),
                  ),
                  SizedBox(width: compact ? 8 : 10),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text(o.title,
                          style: TextStyle(
                            fontSize: compact ? 13 : 14,
                            fontWeight: FontWeight.w800,
                            color: sel ? o.color : const Color(0xFF1E293B),
                          )),
                      if (!compact || sel) ...[
                        const SizedBox(height: 2),
                        Text(o.hint,
                            style: TextStyle(fontSize: compact ? 11.5 : 12, color: const Color(0xFF64748B), height: 1.35)),
                      ],
                    ]),
                  ),
                  AnimatedScale(
                    duration: const Duration(milliseconds: 180),
                    scale: sel ? 1 : 0,
                    child: Icon(Icons.check_circle_rounded, size: compact ? 18 : 20, color: o.color),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
