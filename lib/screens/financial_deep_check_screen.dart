// lib/screens/financial_deep_check_screen.dart
//
// 🔬 شاشة الفحص العميق — يعمل فقط حين يضغط المستخدم «ابدأ الفحص».
// الفحص قراءة فقط. ملاحظات الفواتير لها زر «معالجة» (deep_check_repair_dialog.dart):
// لا يتغير شيء إلا بقرار المدير وتأكيده، فاتورة فاتورة. النتيجة تُنسخ أو تُشارك كنص.
// الشكل من settings_kit (نفس باقي الإعدادات)، والقطع في deep_check/deep_check_widgets.dart.
// 🔖 سريع افتراضياً: ما تغيّر منذ آخر فحص (أي فاتورة/معاملة عُدّلت ولو كانت قديمة) +
// الملاحظات المفتوحة. «فحص كامل» متاح دائماً، ويُقترح إن مرّ شهر بلا فحص كامل.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../services/database/business/deep_check_watermark.dart';
import '../services/database/business/financial_deep_check.dart';
import '../services/database_service.dart';
import '../widgets/settings_kit.dart';
import 'deep_check/deep_check_widgets.dart';
import 'deep_check_repair_dialog.dart';

class FinancialDeepCheckScreen extends StatefulWidget {
  const FinancialDeepCheckScreen({super.key});

  @override
  State<FinancialDeepCheckScreen> createState() => _FinancialDeepCheckScreenState();
}

class _FinancialDeepCheckScreenState extends State<FinancialDeepCheckScreen> {
  DeepCheckReport? _report;
  String? _step;
  bool _running = false;
  String? _error;
  DeepCheckMarkInfo? _mark;

  @override
  void initState() {
    super.initState();
    _loadMark();
  }

  Future<void> _loadMark() async {
    try {
      final m = await DeepCheckWatermark.info(await DatabaseService().database);
      if (mounted) setState(() => _mark = m);
    } catch (_) {}
  }

  Future<void> _run({bool full = false}) async {
    setState(() {
      _running = true;
      _error = null;
      _report = null;
    });
    try {
      final db = await DatabaseService().database;
      final r = await FinancialDeepCheck.runTracked(db, forceFull: full, onStep: (s) {
        if (mounted) setState(() => _step = s);
      });
      if (!mounted) return;
      setState(() => _report = r);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _running = false);
      await _loadMark();
    }
  }

  static String _ago(DateTime? d) {
    if (d == null) return 'لم يُجرَ بعد';
    final diff = DateTime.now().difference(d);
    final when = '${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')} '
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    if (diff.inMinutes < 1) return 'الآن — $when';
    if (diff.inHours < 1) return 'قبل ${diff.inMinutes} دقيقة — $when';
    if (diff.inDays < 1) return 'قبل ${diff.inHours} ساعة — $when';
    return 'قبل ${diff.inDays} يوم — $when';
  }

  Widget _markCard() {
    final m = _mark;
    if (m == null) return const SizedBox.shrink();
    final quick = m.complete;
    final changed = m.pendingInvoices;
    return SetCard(
      title: 'آخر فحص',
      icon: Icons.bookmark_added_rounded,
      color: kSetBlue,
      subtitle: quick
          ? 'الفحص السريع يفحص ما تغيّر بعده فقط — ولو كان تعديلاً على فاتورة قديمة'
          : 'الفحص القادم كامل: يبني علامة «آخر فحص» لأول مرة',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _markLine(Icons.bolt_rounded, 'آخر فحص', _ago(m.lastRun)),
        _markLine(Icons.all_inclusive_rounded, 'آخر فحص كامل', _ago(m.lastFull)),
        if (quick)
          _markLine(Icons.edit_note_rounded, 'تغيّر منذ آخر فحص',
              changed == 0 && m.pendingTotal == 0 ? 'لا شيء' : '$changed فاتورة • ${m.pending['cust'] ?? 0} عميل • '
                  '${m.pending['prod'] ?? 0} مادة • ${m.pending['sup'] ?? 0} مورد'),
        if (quick && m.fullDue) ...[
          const SizedBox(height: 8),
          const SetBanner('مرّ شهر أو أكثر بلا فحص كامل. الفحص السريع موثوق، لكن فحصاً كاملاً شهرياً عادة جيدة.',
              kind: SetBannerKind.warn),
        ],
      ]),
    );
  }

  Widget _markLine(IconData icon, String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          Icon(icon, size: 18, color: kSetMuted),
          const SizedBox(width: 10),
          SizedBox(width: 130, child: Text(k, style: const TextStyle(fontSize: 13, color: kSetMuted))),
          Expanded(
              child: Text(v, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: kSetText))),
        ]),
      );

  Future<void> _repair(int invoiceId) async {
    if (await showDeepCheckRepair(context, invoiceId) && mounted) await _run();
  }

  @override
  Widget build(BuildContext context) {
    final r = _report;
    final status = r == null
        ? null
        : SetStatusPill(
            r.errors == 0 && r.warnings == 0
                ? 'كل شيء مطابق'
                : 'أخطاء ${r.errors} • تنبيهات ${r.warnings}',
            ok: r.errors == 0 && r.warnings == 0,
          );
    return SettingsScaffold(
      title: 'الفحص العميق',
      icon: Icons.manage_search_rounded,
      subtitle: 'يعيد حساب كل دين من مصدره',
      actions: [
        if (r != null) ...[
          IconButton(
            tooltip: 'نسخ التقرير',
            icon: const Icon(Icons.copy_rounded),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: r.asText()));
              if (context.mounted) setToast(context, 'نُسخ التقرير');
            },
          ),
          IconButton(
            tooltip: 'مشاركة التقرير',
            icon: const Icon(Icons.share_rounded),
            onPressed: () => Share.share(r.asText()),
          ),
        ],
      ],
      children: [
        SetHero(
          icon: Icons.manage_search_rounded,
          title: 'كل دين من فاتورته ومعاملاته',
          text: 'يقارن ما يجب أن يكون بما هو محفوظ: الفواتير والعملاء والموردين والمخزون والدفتر. '
              'الفحص لا يغيّر أي رقم. ملاحظات الفواتير لها «معالجة»: تختار أنت أيهما الصحيح، '
              'ولا يتغير شيء قبل تأكيدك.',
          status: status,
        ),
        _markCard(),
        SetPrimaryButton(
          label: _running
              ? 'يفحص…'
              : (_mark?.complete ?? false)
                  ? 'فحص سريع — ما تغيّر منذ آخر فحص'
                  : 'ابدأ الفحص الكامل',
          icon: (_mark?.complete ?? false) ? Icons.bolt_rounded : Icons.play_arrow_rounded,
          busy: _running,
          onPressed: () => _run(),
        ),
        if (_mark?.complete ?? false) ...[
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 46),
                foregroundColor: kSetNavy,
                side: const BorderSide(color: kSetBorder),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              onPressed: _running ? null : () => _run(full: true),
              icon: const Icon(Icons.all_inclusive_rounded),
              label: const Text('فحص كامل — كل الفواتير منذ البداية'),
            ),
          ),
        ],
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          child: _running
              ? Padding(
                  key: ValueKey(_step),
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(children: [
                    const LinearProgressIndicator(minHeight: 4, borderRadius: BorderRadius.all(Radius.circular(4))),
                    const SizedBox(height: 6),
                    Text(_step ?? '', style: const TextStyle(fontSize: 12.5, color: kSetMuted)),
                  ]),
                )
              : const SizedBox(height: 14),
        ),
        if (_error != null)
          SetBanner('هنا وقع خطأ: $_error', kind: SetBannerKind.error),
        if (r != null) ...[
          SetBanner(
            r.full
                ? 'فحص كامل: كل الفواتير والعملاء والموردين والمواد والقيود.'
                : 'فحص سريع: ${r.scope['inv'] ?? 0} فاتورة و${r.scope['cust'] ?? 0} عميل و${r.scope['prod'] ?? 0} مادة '
                    'تغيّرت منذ آخر فحص، مع كل ملاحظة لم تُحل بعد. الباقي فُحص سابقاً ولم يتغيّر.',
            kind: SetBannerKind.info,
            icon: r.full ? Icons.all_inclusive_rounded : Icons.bolt_rounded,
          ),
          const SizedBox(height: 10),
          DeepSummary(r),
          for (final f in r.findings) DeepFindingCard(f: f, onRepair: _repair, busy: _running),
          if (r.passed.isNotEmpty) DeepPassedCard(r.passed),
          const SizedBox(height: 4),
          const Text(
            'إن كان أحد يبيع على جهاز آخر أثناء الفحص فقد يظهر فرق مؤقت — أعد الفحص للتأكد.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: kSetMuted),
          ),
        ],
      ],
    );
  }
}
