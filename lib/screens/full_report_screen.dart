// lib/screens/full_report_screen.dart
//
// 📑 «التقرير الشامل المفصّل» — صورة كاملة للمتجر لأي فترة في صفحة واحدة:
// الخلاصة، شهراً بشهر، المواد، الزبائن، الديون والتحصيل، أوقات البيع، الفنيون،
// أخطاء السجلات، وماذا تفعل الآن. زر «مشاركة PDF» يرسل الملف نفسه بالواتساب
// (كالفواتير). للقراءة فقط — لا يغيّر أي رقم.

import 'package:flutter/material.dart';

import '../erp/report_export.dart';
import '../services/reports/full_report.dart';
import '../widgets/range_picker_dialog.dart';
import '../widgets/report_kit.dart';
import 'full_report_pdf.dart';

class FullReportScreen extends StatefulWidget {
  const FullReportScreen({super.key});

  @override
  State<FullReportScreen> createState() => _FullReportScreenState();
}

class _FullReportScreenState extends State<FullReportScreen> {
  late DateTimeRange _range;
  String _preset = '12';
  FullReport? _report;
  Object? _error;
  bool _loading = true;
  bool _pdfBusy = false;
  int _gen = 0;

  static DateTime get _today {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  List<(String, String, DateTime, DateTime)> get _presets {
    final t = _today;
    return [
      ('12', 'آخر 12 شهراً', DateTime(t.year, t.month - 11, 1), t),
      ('year', 'هذه السنة', DateTime(t.year, 1, 1), t),
      ('lastYear', 'السنة الماضية', DateTime(t.year - 1, 1, 1), DateTime(t.year - 1, 12, 31)),
      ('month', 'هذا الشهر', DateTime(t.year, t.month, 1), t),
      ('lastMonth', 'الشهر الماضي', DateTime(t.year, t.month - 1, 1), DateTime(t.year, t.month, 0)),
    ];
  }

  @override
  void initState() {
    super.initState();
    final p = _presets.first;
    _range = DateTimeRange(start: p.$3, end: p.$4);
    _load();
  }

  Future<void> _load() async {
    final gen = ++_gen;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await FullReportData.load(from: _range.start, to: _range.end);
      final r = FullReport.compose(data);
      if (!mounted || gen != _gen) return;
      setState(() {
        _report = r;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  void _pick(String key, DateTime a, DateTime b) {
    setState(() {
      _preset = key;
      _range = DateTimeRange(start: a, end: b);
    });
    _load();
  }

  Future<void> _custom() async {
    final r = await showReportRangePicker(
      context,
      initial: _range,
      first: DateTime(2015),
      last: _today,
      presets: [for (final p in _presets) (p.$2, p.$3, p.$4)],
    );
    if (r != null) _pick('custom', r.start, r.end);
  }

  String get _fileName => 'تقرير المتجر ${frDate(_range.start)} إلى ${frDate(_range.end)}';

  Future<void> _pdf({required bool share}) async {
    final r = _report;
    if (r == null || r.empty || _pdfBusy) return;
    setState(() => _pdfBusy = true);
    try {
      final bytes = await FullReportPdf.build(r);
      if (!mounted) return;
      if (share) {
        await ReportExport.sharePdf(context, bytes, _fileName, text: '${r.title}\n${r.period}', date: _range.end);
      } else {
        await ReportExport.openPdf(context, bytes, _fileName);
      }
    } catch (e) {
      if (mounted) setToast(context, 'تعذّر إنشاء ملف PDF: $e', error: true);
    } finally {
      if (mounted) setState(() => _pdfBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _report;
    final ready = !_loading && r != null && !r.empty;
    return ReportScaffold(
      title: 'التقرير الشامل',
      icon: Icons.summarize_rounded,
      subtitle: 'صورة كاملة من الفواتير — مع مشاركة PDF',
      maxWidth: 980,
      actions: [
        IconButton(
          tooltip: 'فتح / طباعة PDF',
          onPressed: ready && !_pdfBusy ? () => _pdf(share: false) : null,
          icon: const Icon(Icons.picture_as_pdf_rounded),
        ),
        IconButton(
          tooltip: 'إعادة الحساب',
          onPressed: _loading ? null : _load,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      header: _PeriodBar(
        presets: _presets,
        selected: _preset,
        range: _range,
        onPick: _pick,
        onCustom: _custom,
      ),
      floatingActionButton: AnimatedScale(
        scale: ready ? 1 : 0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutBack,
        child: FloatingActionButton.extended(
          heroTag: 'full_report_share',
          onPressed: ready && !_pdfBusy ? () => _pdf(share: true) : null,
          backgroundColor: kSetGreen,
          foregroundColor: Colors.white,
          icon: _pdfBusy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.share_rounded),
          label: const Text('مشاركة PDF', style: TextStyle(fontWeight: FontWeight.w800)),
        ),
      ),
      loading: _loading,
      children: _loading
          ? null
          : _error != null
              ? [_Message(icon: Icons.error_outline_rounded, color: kSetRed, text: 'تعذّر حساب التقرير: $_error')]
              : r == null || r.empty
                  ? [const _Message(icon: Icons.inbox_rounded, color: kSetMuted, text: 'لا توجد فواتير محفوظة في هذه الفترة.')]
                  : [
                      _Hero(report: r),
                      for (var i = 0; i < r.sections.length; i++) _SectionCard(index: i + 1, section: r.sections[i]),
                      const SizedBox(height: 70), // مكان زر المشاركة العائم
                    ],
    );
  }
}

// ═══════════════════════════ شريط الفترة ═══════════════════════════

class _PeriodBar extends StatelessWidget {
  const _PeriodBar({
    required this.presets,
    required this.selected,
    required this.range,
    required this.onPick,
    required this.onCustom,
  });
  final List<(String, String, DateTime, DateTime)> presets;
  final String selected;
  final DateTimeRange range;
  final void Function(String key, DateTime a, DateTime b) onPick;
  final VoidCallback onCustom;

  @override
  Widget build(BuildContext context) {
    Widget chip(String label, bool on, VoidCallback tap, {IconData? icon}) => Padding(
          padding: const EdgeInsetsDirectional.only(end: 8),
          child: ChoiceChip(
            label: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[Icon(icon, size: 16, color: on ? Colors.white : kSetNavy), const SizedBox(width: 4)],
              Text(label),
            ]),
            selected: on,
            onSelected: (_) => tap(),
            showCheckmark: false,
            selectedColor: kSetNavy,
            labelStyle: TextStyle(fontWeight: FontWeight.w700, color: on ? Colors.white : kSetText),
            side: BorderSide(color: on ? kSetNavy : kSetBorder),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final p in presets) chip(p.$2, selected == p.$1, () => onPick(p.$1, p.$3, p.$4)),
            chip('فترة أخرى…', selected == 'custom', onCustom, icon: Icons.date_range_rounded),
          ]),
        ),
        const SizedBox(height: 6),
        Text('من ${frDate(range.start)} إلى ${frDate(range.end)}',
            style: const TextStyle(color: kSetMuted, fontSize: 12.5, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

// ═══════════════════════════ الرأس ═══════════════════════════

class _Hero extends StatelessWidget {
  const _Hero({required this.report});
  final FullReport report;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: const LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [Color(0xFF0F3460), Color(0xFF1B6CA8)],
        ),
        boxShadow: [BoxShadow(color: const Color(0xFF0F3460).withValues(alpha: 0.25), blurRadius: 24, offset: const Offset(0, 10))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(report.title,
            style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900)),
        const SizedBox(height: 3),
        Text(report.period, style: TextStyle(color: Colors.white.withValues(alpha: 0.75), fontSize: 12.5)),
        const SizedBox(height: 12),
        Text(report.headline,
            style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.6, fontWeight: FontWeight.w700)),
        if (report.kpis.isNotEmpty) ...[
          const SizedBox(height: 16),
          LayoutBuilder(builder: (context, c) {
            final cols = c.maxWidth >= 760 ? report.kpis.length : (c.maxWidth >= 460 ? 3 : 2);
            final w = (c.maxWidth - (cols - 1) * 10) / cols;
            return Wrap(spacing: 10, runSpacing: 10, children: [
              for (final (label, value) in report.kpis)
                Container(
                  width: w,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(label, style: TextStyle(color: Colors.white.withValues(alpha: 0.75), fontSize: 11.5)),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(value,
                          style: const TextStyle(color: Colors.white, fontSize: 16.5, fontWeight: FontWeight.w900)),
                    ),
                  ]),
                ),
            ]);
          }),
        ],
      ]),
    );
  }
}

// ═══════════════════════════ الأقسام ═══════════════════════════

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.index, required this.section});
  final int index;
  final FrSection section;

  @override
  Widget build(BuildContext context) {
    final s = section;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: kSetBorder),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 14, offset: const Offset(0, 4))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: kSetNavy.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
            child: Text('$index', style: const TextStyle(color: kSetNavy, fontWeight: FontWeight.w900)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(s.title, style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w900, color: kSetText)),
          ),
        ]),
        if (s.lead != null) ...[
          const SizedBox(height: 10),
          Text(s.lead!, style: const TextStyle(fontSize: 14.5, height: 1.6, fontWeight: FontWeight.w800, color: kSetText)),
        ],
        const SizedBox(height: 8),
        for (final b in s.blocks) frBlockView(b),
      ]),
    );
  }
}

/// كتلة واحدة من التقرير (فقرة، نقاط، جدول، قائمة مهام) — للشاشة وللبطاقة داخل «التقارير».
Widget frBlockView(FrBlock b) => switch (b) {
        FrText(:final text, :final muted) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: SelectableText(text,
                style: TextStyle(
                    fontSize: muted ? 12.5 : 14, height: 1.65, color: muted ? kSetMuted : kSetText)),
          ),
        FrBullets(:final items) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final i in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 7),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Container(
                      width: 7,
                      height: 7,
                      margin: const EdgeInsetsDirectional.only(top: 9, end: 10),
                      decoration: const BoxDecoration(color: kSetBlue, shape: BoxShape.circle),
                    ),
                    Expanded(child: SelectableText(i, style: const TextStyle(fontSize: 14, height: 1.65, color: kSetText))),
                  ]),
                ),
            ]),
          ),
        FrTable t => _TableView(table: t),
        FrChecklist(:final items) => _Checklist(items: items),
      };

class _TableView extends StatelessWidget {
  const _TableView({required this.table});
  final FrTable table;

  @override
  Widget build(BuildContext context) {
    final cols = table.headers.length;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: LayoutBuilder(builder: (context, c) {
        // على الشاشة الضيقة يتمرّر الجدول أفقياً بدل أن تنضغط أعمدته
        final minW = 170.0 + (cols - 1) * 104.0;
        final w = c.maxWidth < minW ? minW : c.maxWidth;
        Widget cell(String s, int i, {bool head = false}) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: Text(
                s,
                textAlign: i == 0 ? TextAlign.start : TextAlign.center,
                style: TextStyle(
                  fontSize: head ? 12 : 13,
                  fontWeight: head ? FontWeight.w800 : (i == 0 ? FontWeight.w700 : FontWeight.w500),
                  color: head ? Colors.white : kSetText,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            );
        return ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: w,
              child: Table(
                columnWidths: {0: const FlexColumnWidth(2.4), for (var i = 1; i < cols; i++) i: const FlexColumnWidth(1)},
                defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                border: const TableBorder(horizontalInside: BorderSide(color: kSetBorder, width: 0.6)),
                children: [
                  TableRow(
                    decoration: const BoxDecoration(color: kSetNavy),
                    children: [for (var i = 0; i < cols; i++) cell(table.headers[i], i, head: true)],
                  ),
                  for (var r = 0; r < table.rows.length; r++)
                    TableRow(
                      decoration: BoxDecoration(color: r.isOdd ? const Color(0xFFF5F8FC) : Colors.white),
                      children: [for (var i = 0; i < cols; i++) cell(i < table.rows[r].length ? table.rows[r][i] : '', i)],
                    ),
                ],
              ),
            ),
          ),
        );
      }),
    );
  }
}

/// «ماذا أفعل الآن»: تأشير محلي للمتابعة أثناء القراءة (لا يُحفظ ولا يغيّر شيئاً).
class _Checklist extends StatefulWidget {
  const _Checklist({required this.items});
  final List<String> items;

  @override
  State<_Checklist> createState() => _ChecklistState();
}

class _ChecklistState extends State<_Checklist> {
  final Set<int> _done = {};

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < widget.items.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => setState(() => _done.contains(i) ? _done.remove(i) : _done.add(i)),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: _done.contains(i) ? kSetGreen.withValues(alpha: 0.07) : const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _done.contains(i) ? kSetGreen.withValues(alpha: 0.4) : kSetBorder),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
                  child: Icon(
                    _done.contains(i) ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                    key: ValueKey(_done.contains(i)),
                    color: _done.contains(i) ? kSetGreen : kSetMuted,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.items[i],
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.55,
                      color: _done.contains(i) ? kSetMuted : kSetText,
                      decoration: _done.contains(i) ? TextDecoration.lineThrough : null,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ]),
            ),
          ),
        ),
    ]);
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.color, required this.text});
  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 30),
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: kSetBorder),
        ),
        child: Column(children: [
          Icon(icon, size: 42, color: color),
          const SizedBox(height: 10),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(fontSize: 14.5, color: kSetText, height: 1.6)),
        ]),
      );
}

// ═══════════════════════════ داخل «التقارير» لأي فترة ═══════════════════════════

/// 📑 التقرير الشامل للفترة نفسها المختارة في «التقارير» — أقسام تُفتح بضغطة، ومشاركة PDF.
class FullReportPeriodCard extends StatefulWidget {
  const FullReportPeriodCard({super.key, required this.from, required this.to, this.source});
  final DateTime from;
  final DateTime to;
  final String? source;

  @override
  State<FullReportPeriodCard> createState() => _FullReportPeriodCardState();
}

class _FullReportPeriodCardState extends State<FullReportPeriodCard> {
  FullReport? _r;
  Object? _error;
  bool _loading = true;
  bool _pdfBusy = false;
  int _gen = 0;
  final Set<int> _open = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant FullReportPeriodCard old) {
    super.didUpdateWidget(old);
    if (old.from != widget.from || old.to != widget.to || old.source != widget.source) _load();
  }

  Future<void> _load() async {
    final gen = ++_gen;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = widget.source == null
          ? await FullReportData.load(from: widget.from, to: widget.to)
          : await FullReportData.load(from: widget.from, to: widget.to, source: widget.source!);
      final r = FullReport.compose(data);
      if (!mounted || gen != _gen) return;
      setState(() {
        _r = r;
        _loading = false;
        // الخلاصة و«ماذا أفعل الآن» مفتوحتان، والبقية بضغطة
        _open
          ..clear()
          ..addAll([0, r.sections.length - 1]);
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _share() async {
    final r = _r;
    if (r == null || r.empty || _pdfBusy) return;
    setState(() => _pdfBusy = true);
    try {
      final bytes = await FullReportPdf.build(r);
      if (!mounted) return;
      await ReportExport.sharePdf(context, bytes, 'تقرير المتجر ${frDate(widget.from)} إلى ${frDate(widget.to)}',
          text: '${r.title}\n${r.period}', date: widget.to);
    } catch (e) {
      if (mounted) setToast(context, 'تعذّر إنشاء ملف PDF: $e', error: true);
    } finally {
      if (mounted) setState(() => _pdfBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: kSetBorder),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 14, offset: const Offset(0, 4))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 10, 14),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFF0F3460), Color(0xFF0F766E)],
              begin: AlignmentDirectional.centerStart,
              end: AlignmentDirectional.centerEnd,
            ),
          ),
          child: Row(children: [
            const Icon(Icons.summarize_rounded, color: Colors.white),
            const SizedBox(width: 10),
            const Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('التقرير الشامل لهذه الفترة',
                    style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900)),
                SizedBox(height: 2),
                Text('الخلاصة بالكلام، ما يبيع وما يربح، الزبائن، الديون والتحصيل، الأخطاء، وماذا تفعل الآن',
                    style: TextStyle(color: Colors.white70, fontSize: 12.3)),
              ]),
            ),
            IconButton(
              tooltip: 'مشاركة PDF (واتساب…)',
              onPressed: r != null && !r.empty && !_pdfBusy ? _share : null,
              icon: _pdfBusy
                  ? const SizedBox(
                      width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.share_rounded, color: Colors.white),
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
          child: AnimatedSize(
            duration: const Duration(milliseconds: 220),
            alignment: Alignment.topCenter,
            child: _loading
                ? const Padding(padding: EdgeInsets.symmetric(vertical: 18), child: LinearProgressIndicator(minHeight: 3))
                : _error != null
                    ? Text('تعذّر حساب التقرير الشامل: $_error', style: const TextStyle(color: kSetRed))
                    : r == null || r.empty
                        ? const Text('لا فواتير محفوظة في هذه الفترة.', style: TextStyle(color: kSetMuted))
                        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            SelectableText(r.headline,
                                style: const TextStyle(
                                    fontSize: 14.5, height: 1.6, fontWeight: FontWeight.w800, color: kSetText)),
                            const SizedBox(height: 10),
                            for (var i = 0; i < r.sections.length; i++) _fold(i, r.sections[i]),
                          ]),
          ),
        ),
      ]),
    );
  }

  Widget _fold(int i, FrSection s) {
    final open = _open.contains(i);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: open ? const Color(0xFFF8FAFC) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: kSetBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => setState(() => open ? _open.remove(i) : _open.add(i)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(children: [
              Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: kSetNavy.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(8)),
                child: Text('${i + 1}', style: const TextStyle(color: kSetNavy, fontWeight: FontWeight.w900, fontSize: 12.5)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(s.title, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14.5, color: kSetText)),
              ),
              AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: const Duration(milliseconds: 180),
                child: const Icon(Icons.expand_more_rounded, color: kSetMuted),
              ),
            ]),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          alignment: Alignment.topCenter,
          child: open
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    if (s.lead != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(s.lead!,
                            style: const TextStyle(fontSize: 14, height: 1.6, fontWeight: FontWeight.w800, color: kSetText)),
                      ),
                    for (final b in s.blocks) frBlockView(b),
                  ]),
                )
              : const SizedBox(width: double.infinity),
        ),
      ]),
    );
  }
}
