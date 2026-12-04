// lib/widgets/printer_settings_card.dart
//
// 🖨️ بطاقة «إعدادات الطابعات» (p283) — تحل محل القسم القديم في الإعدادات:
//   • طابعتان: الكاشير (إيصال حراري 80/58) والفواتير (A4)، لكل منها حالتها الحية
//     (متصلة / متوقفة / غير موجودة / شبكية تستجيب أو لا)، وتجربة طباعة، وإلغاء التعيين.
//   • اكتشاف تلقائي: القائمة تتحدث كل 4 ثوانٍ، والطابعة التي تُوصَل الآن تظهر في شريط
//     «طابعة جديدة» مع زرّي تعيين فوريين — وإن لم تكن هناك طابعة معيّنة تُقترح تلقائياً.
//   • طابعات Wi‑Fi/شبكة: عنوان مُتحقَّق منه ومنفذ، وفحص اتصال قبل الحفظ، وحذف.
//   • أندرويد: البحث عن طابعات USB (OTG) والبلوتوث.
// لا تمس أي بيانات مالية؛ الحفظ فوري في إعدادات هذا الجهاز.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle, FilteringTextInputFormatter;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../models/printer_device.dart';
import '../services/printing/printer_route.dart';
import '../services/printing/printer_watch.dart';
import '../services/printing_service_factory.dart';
import '../services/receipt_paper.dart';
import '../services/settings_manager.dart';
import '../services/thermal_receipt_service.dart';

class _P {
  static const ink = Color(0xFF0F172A);
  static const muted = Color(0xFF64748B);
  static const line = Color(0xFFE2E8F0);
  static const surface = Color(0xFFF8FAFC);
  static const receipt = Color(0xFF0F766E);
  static const a4 = Color(0xFF4338CA);
  static const ok = Color(0xFF15803D);
  static const warn = Color(0xFFB45309);
  static const bad = Color(0xFFB91C1C);
}

enum _Role { receipt, invoice }

/// عنصر «إلغاء التعيين» في القائمة (PopupMenuButton يعامل القيمة null كإلغاء للقائمة).
final PrinterDevice _unassign = PrinterDevice(name: '', address: '', connectionType: PrinterConnectionType.system);

class PrinterSettingsCard extends StatefulWidget {
  const PrinterSettingsCard({super.key});

  @override
  State<PrinterSettingsCard> createState() => _PrinterSettingsCardState();
}

class _PrinterSettingsCardState extends State<PrinterSettingsCard> {
  PrinterDevice? _receipt;
  PrinterDevice? _invoice;
  List<PrinterDevice> _manual = [];
  List<PrinterDevice> _found = []; // USB/بلوتوث (أندرويد)
  final Map<String, bool> _netReach = {}; // عنوان ⇒ يستجيب؟
  Printer? _justAdded; // طابعة وُصلت للتو
  StreamSubscription<Printer>? _addedSub;
  bool _loading = true;
  bool _scanning = false;
  _Role? _testing;

  bool get _android => !kIsWeb && Platform.isAndroid;

  @override
  void initState() {
    super.initState();
    PrinterWatch.start();
    PrinterWatch.printers.addListener(_onList);
    _addedSub = PrinterWatch.added.listen(_onAdded);
    _load();
  }

  @override
  void dispose() {
    _addedSub?.cancel();
    PrinterWatch.printers.removeListener(_onList);
    PrinterWatch.stop();
    super.dispose();
  }

  void _onList() {
    if (mounted) setState(() {});
  }

  Future<void> _onAdded(Printer p) async {
    if (!mounted) return;
    setState(() => _justAdded = p);
    // لا طابعة معيّنة لهذا الدور بعد ⇒ تُعيَّن تلقائياً (يمكن تغييرها)
    if (_receipt == null && _invoice != null) {
      await _assign(_Role.receipt, _fromSystem(p), quiet: true);
    } else if (_invoice == null && _receipt != null) {
      await _assign(_Role.invoice, _fromSystem(p), quiet: true);
    }
  }

  Future<void> _load() async {
    final r = await SettingsManager.getPosThermalPrinter();
    final i = await SettingsManager.getInvoicePrinter();
    final m = await SettingsManager.getManualPrinters();
    await ReceiptPaper.get();
    await PrinterWatch.refresh();
    if (!mounted) return;
    setState(() {
      _receipt = r;
      _invoice = i;
      _manual = m;
      _loading = false;
    });
    _checkNetwork();
  }

  Future<void> _checkNetwork() async {
    final targets = <PrinterDevice>[
      ..._manual,
      if (_receipt != null) _receipt!,
      if (_invoice != null) _invoice!,
    ].where(_isNet);
    for (final p in targets) {
      final ok = await RawSocketPrinter.reachable(p.address, p.port ?? 9100);
      if (!mounted) return;
      setState(() => _netReach['${p.address}:${p.port ?? 9100}'] = ok);
    }
  }

  static bool _isNet(PrinterDevice p) =>
      p.connectionType == PrinterConnectionType.wifi || p.connectionType == PrinterConnectionType.network;

  static PrinterDevice _fromSystem(Printer p) =>
      PrinterDevice(name: p.name, address: p.url, connectionType: PrinterConnectionType.system);

  /// كل الطابعات القابلة للاختيار: النظام + اليدوية + المكتشفة (أندرويد).
  List<PrinterDevice> get _choices => [
        for (final p in PrinterWatch.printers.value) _fromSystem(p),
        ..._manual,
        ..._found,
      ];

  // ── الحالة ──
  ({String label, Color color, IconData icon}) _status(PrinterDevice? p) {
    if (p == null) return (label: 'غير معيّنة', color: _P.muted, icon: Icons.remove_circle_outline);
    if (_isNet(p)) {
      final r = _netReach['${p.address}:${p.port ?? 9100}'];
      if (r == null) return (label: 'جارٍ الفحص…', color: _P.muted, icon: Icons.sync);
      return r
          ? (label: 'تستجيب على الشبكة', color: _P.ok, icon: Icons.wifi_rounded)
          : (label: 'لا تستجيب — تحقق من الشبكة', color: _P.bad, icon: Icons.wifi_off_rounded);
    }
    if (p.connectionType == PrinterConnectionType.system || (!_android && p.connectionType == PrinterConnectionType.usb)) {
      if (!PrinterWatch.supported) return (label: 'طابعة النظام', color: _P.muted, icon: Icons.print_outlined);
      final s = PrinterWatch.statusOf(p.address) ?? PrinterWatch.statusOf(p.name);
      if (s == null) return (label: 'غير موجودة في النظام — وصّلها أو أعد تعريفها', color: _P.bad, icon: Icons.link_off_rounded);
      return s
          ? (label: 'متصلة وجاهزة', color: _P.ok, icon: Icons.check_circle_rounded)
          : (label: 'متوقفة أو غير متصلة', color: _P.warn, icon: Icons.error_outline_rounded);
    }
    if (p.connectionType == PrinterConnectionType.bluetooth) {
      return (label: 'بلوتوث', color: _P.muted, icon: Icons.bluetooth_rounded);
    }
    return (label: 'USB', color: _P.muted, icon: Icons.usb_rounded);
  }

  // ── الإجراءات ──
  Future<void> _assign(_Role role, PrinterDevice p, {bool quiet = false}) async {
    if (role == _Role.receipt) {
      await SettingsManager.savePosThermalPrinter(p);
    } else {
      await SettingsManager.saveInvoicePrinter(p);
    }
    if (!mounted) return;
    setState(() {
      if (role == _Role.receipt) {
        _receipt = p;
      } else {
        _invoice = p;
      }
      if (_justAdded != null && (_justAdded!.url == p.address || _justAdded!.name == p.name)) _justAdded = null;
    });
    _snack('${role == _Role.receipt ? 'طابعة الكاشير' : 'طابعة الفواتير'}: ${p.name}${quiet ? ' (عُيّنت تلقائياً)' : ''}',
        color: _P.ok);
    if (_isNet(p)) _checkNetwork();
  }

  Future<void> _clear(_Role role) async {
    if (role == _Role.receipt) {
      await SettingsManager.clearPosThermalPrinter();
    } else {
      await SettingsManager.clearInvoicePrinter();
    }
    if (!mounted) return;
    setState(() {
      if (role == _Role.receipt) {
        _receipt = null;
      } else {
        _invoice = null;
      }
    });
  }

  Future<void> _test(_Role role) async {
    final p = role == _Role.receipt ? _receipt : _invoice;
    if (p == null) {
      _snack('اختر الطابعة أولاً', color: _P.warn);
      return;
    }
    setState(() => _testing = role);
    bool ok;
    try {
      if (role == _Role.receipt) {
        ok = await ThermalReceiptService().printTestReceipt();
      } else {
        ok = await PrinterRoute.sendPdf(p, await _a4TestPage(p.name), name: 'صفحة تجربة');
      }
    } catch (e) {
      ok = false;
      PrinterRoute.lastError ??= '$e';
    }
    if (!mounted) return;
    setState(() => _testing = null);
    _snack(ok ? 'أُرسلت صفحة التجربة إلى «${p.name}»' : 'لم تُطبع: ${PrinterRoute.lastError ?? 'سبب غير معروف'}',
        color: ok ? _P.ok : _P.bad);
  }

  Future<Uint8List> _a4TestPage(String printerName) async {
    final font = pw.Font.ttf(await rootBundle.load('assets/fonts/Cairo-Regular.ttf'));
    final doc = pw.Document();
    doc.addPage(pw.Page(
      pageFormat: PdfPageFormat.a4,
      textDirection: pw.TextDirection.rtl,
      theme: pw.ThemeData.withFont(base: font, bold: font),
      build: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Text('صفحة تجربة الطابعة', style: const pw.TextStyle(fontSize: 22)),
        pw.SizedBox(height: 8),
        pw.Text('الطابعة: $printerName'),
        pw.Text('التاريخ: ${DateTime.now().toString().substring(0, 16)}'),
        pw.SizedBox(height: 16),
        pw.Container(height: 1, color: PdfColors.grey600),
        pw.SizedBox(height: 16),
        pw.Text('إن ظهرت هذه الصفحة واضحة وبهوامش سليمة فطابعة الفواتير جاهزة.'),
        pw.SizedBox(height: 12),
        pw.Row(children: [
          for (final c in [PdfColors.black, PdfColors.grey700, PdfColors.grey400, PdfColors.grey200])
            pw.Expanded(child: pw.Container(height: 24, color: c)),
        ]),
      ]),
    ));
    return doc.save();
  }

  Future<void> _scanAndroid() async {
    setState(() => _scanning = true);
    final svc = getPlatformPrintingService();
    final found = <PrinterDevice>[];
    try {
      found.addAll(await svc.findUsbPrinters());
    } catch (_) {}
    try {
      found.addAll(await svc.findBluetoothPrinters());
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _found = found;
      _scanning = false;
    });
    _snack(found.isEmpty ? 'لم تُكتشف طابعة — وصّل كابل OTG أو شغّل البلوتوث واقرن الطابعة' : 'اكتُشفت ${found.length} طابعة',
        color: found.isEmpty ? _P.warn : _P.ok);
  }

  Future<void> _addNetworkPrinter() async {
    final name = TextEditingController();
    final host = TextEditingController();
    final port = TextEditingController(text: '9100');
    String? err;
    var checking = false;
    final saved = await showDialog<PrinterDevice>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text('طابعة حرارية على الشبكة (Wi‑Fi / LAN)'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'اسم الطابعة', hintText: 'كاشير 1')),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: host,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(labelText: 'عنوان IP', hintText: '192.168.1.100'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: port,
                    textDirection: TextDirection.ltr,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(labelText: 'المنفذ'),
                  ),
                ),
              ]),
              const SizedBox(height: 10),
              const Text('العنوان من ورقة إعدادات الطابعة (اضغط زر FEED عند التشغيل). المنفذ عادة 9100.',
                  style: TextStyle(fontSize: 12, color: _P.muted, height: 1.5)),
              if (err != null) ...[
                const SizedBox(height: 10),
                Text(err!, style: const TextStyle(color: _P.bad, fontSize: 12.5)),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
            FilledButton.icon(
              icon: checking
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.wifi_find_rounded, size: 18),
              label: const Text('فحص وحفظ'),
              onPressed: checking
                  ? null
                  : () async {
                      final h = host.text.trim();
                      final pt = int.tryParse(port.text) ?? 0;
                      if (name.text.trim().isEmpty) {
                        set(() => err = 'اكتب اسماً للطابعة');
                        return;
                      }
                      if (!RawSocketPrinter.isValidHost(h)) {
                        set(() => err = 'عنوان IP غير صحيح');
                        return;
                      }
                      if (pt < 1 || pt > 65535) {
                        set(() => err = 'المنفذ بين 1 و65535');
                        return;
                      }
                      set(() {
                        err = null;
                        checking = true;
                      });
                      final ok = await RawSocketPrinter.reachable(h, pt);
                      if (!ctx.mounted) return;
                      set(() => checking = false);
                      if (!ok) {
                        set(() => err = 'لا تستجيب على $h:$pt — تأكد أنها مشغّلة وعلى الشبكة نفسها');
                        return;
                      }
                      Navigator.pop(
                          ctx,
                          PrinterDevice(
                              name: name.text.trim(), address: h, port: pt, connectionType: PrinterConnectionType.wifi));
                    },
            ),
          ],
        ),
      ),
    );
    name.dispose();
    host.dispose();
    port.dispose();
    if (saved == null) return;
    await SettingsManager.addManualPrinter(saved);
    await _load();
    _snack('أُضيفت «${saved.name}» — اخترها لطابعة الكاشير', color: _P.ok);
  }

  Future<void> _removeManual(PrinterDevice p) async {
    await SettingsManager.removeManualPrinter(p.address);
    if (_receipt?.address == p.address && _isNet(_receipt!)) await SettingsManager.clearPosThermalPrinter();
    if (_invoice?.address == p.address && _isNet(_invoice!)) await SettingsManager.clearInvoicePrinter();
    await _load();
  }

  void _snack(String m, {Color? color}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m), backgroundColor: color, behavior: SnackBarBehavior.floating));
  }

  // ── الواجهة ──
  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
    }
    if (kIsWeb) {
      return const _Note(
          icon: Icons.public, text: 'الطباعة المباشرة غير متاحة في المتصفح — تُطبع الفاتورة من نافذة PDF.', color: _P.warn);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AnimatedSwitcher(
        duration: const Duration(milliseconds: 250),
        child: _justAdded == null ? const SizedBox.shrink() : _newPrinterBanner(_justAdded!),
      ),
      _roleCard(_Role.receipt),
      const SizedBox(height: 12),
      _paperWidth(),
      const SizedBox(height: 12),
      _roleCard(_Role.invoice),
      const SizedBox(height: 16),
      _sectionTitle('طابعات الشبكة (Wi‑Fi / LAN)', Icons.wifi_rounded),
      if (_manual.isEmpty)
        const Padding(
          padding: EdgeInsets.only(bottom: 6),
          child: Text('لا توجد طابعات شبكة مضافة.', style: TextStyle(color: _P.muted, fontSize: 12.5)),
        ),
      for (final p in _manual) _manualTile(p),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          onPressed: _addNetworkPrinter,
          icon: const Icon(Icons.add_rounded),
          label: const Text('إضافة طابعة شبكة'),
        ),
      ),
      if (_android) ...[
        const SizedBox(height: 8),
        _sectionTitle('USB (OTG) والبلوتوث', Icons.usb_rounded),
        SizedBox(
          height: 44,
          child: FilledButton.tonalIcon(
            onPressed: _scanning ? null : _scanAndroid,
            icon: _scanning
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.search_rounded),
            label: Text(_scanning ? 'جارٍ البحث…' : 'بحث عن طابعة USB أو بلوتوث'),
          ),
        ),
        for (final p in _found) _foundTile(p),
      ],
      if (PrinterWatch.supported) ...[
        const SizedBox(height: 10),
        Row(children: [
          const Icon(Icons.sensors_rounded, size: 16, color: _P.muted),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'اكتشاف تلقائي: ${PrinterWatch.printers.value.length} طابعة في النظام — وصّل طابعة جديدة وستظهر هنا خلال ثوانٍ.',
              style: const TextStyle(fontSize: 12, color: _P.muted),
            ),
          ),
          IconButton(
            tooltip: 'تحديث الآن',
            onPressed: () async {
              await PrinterWatch.refresh();
              _checkNetwork();
            },
            icon: const Icon(Icons.refresh_rounded, size: 20),
          ),
        ]),
      ],
    ]);
  }

  Widget _newPrinterBanner(Printer p) {
    final d = _fromSystem(p);
    return Container(
      key: ValueKey(p.url),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: _P.ok.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _P.ok.withValues(alpha: 0.35)),
      ),
      child: Row(children: [
        const Icon(Icons.power_rounded, color: _P.ok),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('طابعة جديدة متصلة', style: TextStyle(fontWeight: FontWeight.w800, color: _P.ok)),
            Text(p.name, style: const TextStyle(color: _P.ink)),
          ]),
        ),
        TextButton(onPressed: () => _assign(_Role.receipt, d), child: const Text('للكاشير')),
        TextButton(onPressed: () => _assign(_Role.invoice, d), child: const Text('للفواتير')),
        IconButton(
            tooltip: 'إخفاء', onPressed: () => setState(() => _justAdded = null), icon: const Icon(Icons.close, size: 18)),
      ]),
    );
  }

  Widget _roleCard(_Role role) {
    final p = role == _Role.receipt ? _receipt : _invoice;
    final color = role == _Role.receipt ? _P.receipt : _P.a4;
    final st = _status(p);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p == null ? _P.line : color.withValues(alpha: 0.45), width: p == null ? 1 : 1.5),
        boxShadow: [BoxShadow(color: color.withValues(alpha: 0.06), blurRadius: 14, offset: const Offset(0, 4))],
      ),
      child: Row(children: [
        Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(color: color.withValues(alpha: p == null ? 0.08 : 0.14), borderRadius: BorderRadius.circular(14)),
          child: Icon(role == _Role.receipt ? Icons.receipt_long_rounded : Icons.description_rounded, color: color),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(role == _Role.receipt ? 'طابعة الكاشير (إيصال حراري)' : 'طابعة الفواتير (A4)',
                style: const TextStyle(fontWeight: FontWeight.w800, color: _P.ink)),
            const SizedBox(height: 2),
            Text(p?.name ?? 'لم تُحدَّد طابعة',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p == null ? _P.muted : _P.ink)),
            const SizedBox(height: 6),
            Semantics(
              label: 'حالة الطابعة: ${st.label}',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: st.color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(20)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(st.icon, size: 14, color: st.color),
                  const SizedBox(width: 4),
                  Flexible(child: Text(st.label, style: TextStyle(fontSize: 11.5, color: st.color, fontWeight: FontWeight.w700))),
                ]),
              ),
            ),
          ]),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: (p == null || _testing != null) ? null : () => _test(role),
          icon: _testing == role
              ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.print_rounded, size: 18),
          label: const Text('تجربة'),
        ),
        const SizedBox(width: 6),
        PopupMenuButton<PrinterDevice>(
          tooltip: 'اختيار الطابعة',
          onSelected: (v) => identical(v, _unassign) ? _clear(role) : _assign(role, v),
          itemBuilder: (_) => [
            for (final c in _choices)
              PopupMenuItem<PrinterDevice>(
                value: c,
                child: Row(children: [
                  Icon(_iconFor(c), size: 18, color: _P.muted),
                  const SizedBox(width: 8),
                  Expanded(child: Text(c.name, overflow: TextOverflow.ellipsis)),
                  if (p != null && p.name == c.name && p.address == c.address) Icon(Icons.check_rounded, color: color, size: 18),
                ]),
              ),
            if (_choices.isEmpty)
              const PopupMenuItem<PrinterDevice>(enabled: false, child: Text('لا توجد طابعات — وصّل طابعة أو أضف طابعة شبكة')),
            if (p != null) ...[
              const PopupMenuDivider(),
              PopupMenuItem<PrinterDevice>(
                  value: _unassign, child: const Text('إلغاء التعيين', style: TextStyle(color: _P.bad))),
            ],
          ],
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(12)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(p == null ? 'اختيار' : 'تغيير', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
              const Icon(Icons.expand_more_rounded, color: Colors.white, size: 18),
            ]),
          ),
        ),
      ]),
    );
  }

  IconData _iconFor(PrinterDevice p) => switch (p.connectionType) {
        PrinterConnectionType.wifi || PrinterConnectionType.network => Icons.wifi_rounded,
        PrinterConnectionType.bluetooth => Icons.bluetooth_rounded,
        PrinterConnectionType.usb => Icons.usb_rounded,
        PrinterConnectionType.system => Icons.print_outlined,
      };

  Widget _paperWidth() => ValueListenableBuilder<int>(
        valueListenable: ReceiptPaper.current,
        builder: (_, mm, __) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(color: _P.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: _P.line)),
          child: Row(children: [
            const Icon(Icons.straighten_rounded, color: _P.receipt, size: 20),
            const SizedBox(width: 8),
            const Expanded(child: Text('عرض ورق الإيصال', style: TextStyle(fontWeight: FontWeight.w700, color: _P.ink))),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 80, label: Text('80 ملم')),
                ButtonSegment(value: 58, label: Text('58 ملم')),
              ],
              selected: {mm},
              onSelectionChanged: (v) => ReceiptPaper.set(v.first),
            ),
          ]),
        ),
      );

  Widget _sectionTitle(String t, IconData i) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(children: [
          Icon(i, size: 18, color: _P.muted),
          const SizedBox(width: 6),
          Text(t, style: const TextStyle(fontWeight: FontWeight.w800, color: _P.ink)),
        ]),
      );

  Widget _manualTile(PrinterDevice p) {
    final st = _status(p);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(color: _P.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: _P.line)),
      child: Row(children: [
        Icon(st.icon, color: st.color, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700, color: _P.ink)),
            Text('${p.address}:${p.port ?? 9100} — ${st.label}', style: TextStyle(fontSize: 12, color: st.color)),
          ]),
        ),
        TextButton(onPressed: () => _assign(_Role.receipt, p), child: const Text('للكاشير')),
        IconButton(
          tooltip: 'حذف',
          onPressed: () => _removeManual(p),
          icon: const Icon(Icons.delete_outline_rounded, color: _P.bad, size: 20),
        ),
      ]),
    );
  }

  Widget _foundTile(PrinterDevice p) => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: _P.line)),
        child: Row(children: [
          Icon(_iconFor(p), color: _P.a4, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700, color: _P.ink)),
              if ((p.manufacturerName ?? '').isNotEmpty) Text(p.manufacturerName!, style: const TextStyle(fontSize: 11.5, color: _P.muted)),
            ]),
          ),
          TextButton(onPressed: () => _assign(_Role.receipt, p), child: const Text('للكاشير')),
          TextButton(onPressed: () => _assign(_Role.invoice, p), child: const Text('للفواتير')),
        ]),
      );
}

class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text, required this.color});
  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          Icon(icon, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(color: color))),
        ]),
      );
}
