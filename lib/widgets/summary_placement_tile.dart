// lib/widgets/summary_placement_tile.dart
//
// 📌 الإعدادات ← الفاتورة والطباعة: مكان ملخص الفاتورة (SummaryPlacementPref).
// يُحفظ فوراً، ويسري على كل فاتورة تُطبع بعده (الجديدة والمحفوظة سابقاً).

import 'package:flutter/material.dart';

import '../invoice_designer/summary_placement.dart';

class SummaryPlacementTile extends StatefulWidget {
  const SummaryPlacementTile({super.key});

  @override
  State<SummaryPlacementTile> createState() => _SummaryPlacementTileState();
}

class _SummaryPlacementTileState extends State<SummaryPlacementTile> {
  SummaryPlacement _p = SummaryPlacement.design;

  @override
  void initState() {
    super.initState();
    SummaryPlacementPref.get().then((p) {
      if (mounted) setState(() => _p = p);
    });
  }

  Future<void> _set(SummaryPlacement p) async {
    await SummaryPlacementPref.set(p);
    if (mounted) setState(() => _p = p);
  }

  @override
  Widget build(BuildContext context) {
    final hint = switch (_p) {
      SummaryPlacement.design =>
        'كل تصميم بمكانه الذي اخترته في «مصمم الفاتورة». التصميم الأصلي: تحت آخر بند.',
      SummaryPlacement.flow => 'المجاميع ودين العميل تلي آخر بند مباشرة في كل الفواتير والتصاميم.',
      SummaryPlacement.bottom => 'المجاميع ودين العميل في أسفل الورقة دائماً، مهما قلّت البنود.',
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text(
        'مربع المجاميع (الإجمالي، المدفوع، المتبقي، المطلوب الحالي) — يسري على كل فاتورة تُطبع، '
        'الجديدة والمحفوظة سابقاً.',
        style: TextStyle(fontSize: 12.5, height: 1.5, color: Color(0xFF475569)),
      ),
      const SizedBox(height: 12),
      // 🖼️ ثلاث بطاقات بمعاينة مصغّرة للورقة: أين يقع المربع فعلاً
      LayoutBuilder(builder: (context, c) {
        final narrow = c.maxWidth < 420;
        final cards = [
          for (final o in const [
            (SummaryPlacement.design, 'كما في التصميم', Icons.design_services_rounded),
            (SummaryPlacement.flow, 'تحت آخر بند', Icons.vertical_align_top_rounded),
            (SummaryPlacement.bottom, 'أسفل الورقة', Icons.vertical_align_bottom_rounded),
          ])
            _OptionCard(
              label: o.$2,
              icon: o.$3,
              placement: o.$1,
              selected: _p == o.$1,
              onTap: () => _set(o.$1),
            ),
        ];
        return narrow
            ? Column(children: [for (final w in cards) Padding(padding: const EdgeInsets.only(bottom: 8), child: w)])
            : Row(children: [
                for (var i = 0; i < cards.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(child: cards[i]),
                ],
              ]);
      }),
      const SizedBox(height: 10),
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        child: Row(key: ValueKey(_p), children: [
          const Icon(Icons.info_outline_rounded, size: 16, color: Color(0xFF64748B)),
          const SizedBox(width: 6),
          Expanded(child: Text(hint, style: const TextStyle(fontSize: 12, color: Color(0xFF64748B), height: 1.5))),
        ]),
      ),
    ]);
  }
}

class _OptionCard extends StatelessWidget {
  const _OptionCard({
    required this.label,
    required this.icon,
    required this.placement,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final SummaryPlacement placement;
  final bool selected;
  final VoidCallback onTap;

  static const _accent = Color(0xFF4338CA);

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: 'مكان المجاميع: $label',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: selected ? _accent.withValues(alpha: 0.06) : Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: selected ? _accent : const Color(0xFFE2E8F0), width: selected ? 1.8 : 1),
            ),
            child: Row(children: [
              _MiniPage(placement: placement, active: selected),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(icon, size: 18, color: selected ? _accent : const Color(0xFF64748B)),
                  const SizedBox(height: 4),
                  Text(label,
                      style: TextStyle(
                          fontWeight: FontWeight.w800, color: selected ? _accent : const Color(0xFF0F172A), fontSize: 13)),
                ]),
              ),
              AnimatedOpacity(
                duration: const Duration(milliseconds: 180),
                opacity: selected ? 1 : 0,
                child: const Icon(Icons.check_circle_rounded, color: _accent, size: 20),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// ورقة مصغّرة: أسطر البنود رمادية، ومربع المجاميع ملوّن في مكانه.
class _MiniPage extends StatelessWidget {
  const _MiniPage({required this.placement, required this.active});
  final SummaryPlacement placement;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final box = Container(
      height: 11,
      width: 26,
      decoration: BoxDecoration(
        color: active ? const Color(0xFF4338CA) : const Color(0xFF94A3B8),
        borderRadius: BorderRadius.circular(2),
      ),
    );
    Widget row() => Container(
          height: 3,
          margin: const EdgeInsets.only(bottom: 3),
          decoration: BoxDecoration(color: const Color(0xFFE2E8F0), borderRadius: BorderRadius.circular(2)),
        );
    return Container(
      width: 44,
      height: 60,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: const Color(0xFFCBD5E1)),
        boxShadow: const [BoxShadow(color: Color(0x140F172A), blurRadius: 4, offset: Offset(0, 2))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(height: 6, margin: const EdgeInsets.only(bottom: 4), color: const Color(0xFFCBD5E1)),
        row(),
        row(),
        row(),
        if (placement == SummaryPlacement.bottom) const Spacer(),
        if (placement == SummaryPlacement.design)
          Align(alignment: Alignment.centerLeft, child: Opacity(opacity: 0.55, child: box))
        else
          Align(alignment: Alignment.centerLeft, child: box),
        if (placement != SummaryPlacement.bottom) const Spacer(),
      ]),
    );
  }
}
