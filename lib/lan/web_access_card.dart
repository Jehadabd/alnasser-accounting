// lib/lan/web_access_card.dart
//
// 📱 إعداد الشبكة ← «الآيفون والمتصفح» (حاسبة السيرفر): رابط الفتح، ربط جهاز برمز QR،
// والأجهزة المربوطة مع إلغاء ربطها. المنطق والأمان في lan_web_access.dart.

import 'dart:async';

import 'package:barcode/barcode.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' as intl;

import '../widgets/settings_kit.dart';
import 'lan_bootstrap.dart';
import 'lan_web_access.dart';

const _violet = Color(0xFF6D28D9);

class WebAccessCard extends StatefulWidget {
  const WebAccessCard({super.key, required this.ips, required this.port});

  /// عناوين هذه الحاسبة على الشبكة (أولها الأرجح).
  final List<String> ips;
  final int port;

  @override
  State<WebAccessCard> createState() => _WebAccessCardState();
}

class _WebAccessCardState extends State<WebAccessCard> {
  LanWebAccess? get _w => LanRuntime.webAccess;
  List<LanWebDevice> _devices = const [];
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = _w?.changes.listen((_) => _reload());
    _reload();
    // 🧮 فتح البطاقة: تسجيل المتصفحات القديمة وحدات، وتجديد تراخيصها (في الخلفية)
    unawaited(_w?.syncUnits().then((_) => _reload()));
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _reload() async {
    final w = _w;
    if (w == null) return;
    final d = await w.devices();
    if (mounted) setState(() => _devices = d);
  }

  String get _ip => widget.ips.isEmpty ? '' : widget.ips.first.split(' ').first;
  String _url([String code = '']) => 'http://$_ip:${widget.port}/${code.isEmpty ? '' : '?pair=$code'}';

  Future<void> _pairDialog() async {
    final w = _w;
    if (w == null || _ip.isEmpty) return;
    final code = w.newPairCode();
    await showDialog<void>(
      context: context,
      builder: (ctx) => _PairDialog(url: _url(code.code), code: code, onDone: _reload),
    );
    w.cancelPairCode(); // أُغلقت النافذة: الرمز لا يبقى صالحاً
    _reload();
  }

  Future<void> _revoke(LanWebDevice d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('إلغاء ربط «${d.name}»؟'),
        content: const Text('يُقطع الجهاز فوراً وتتحرر وحدته في الترخيص، ولا يتصل مرة أخرى حتى يُربط من جديد برمز جديد.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('تراجع')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kSetRed),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('إلغاء الربط'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _w?.revoke(d.id);
    if (mounted) setToast(context, 'أُلغي ربط «${d.name}» وتحررت وحدته');
  }

  @override
  Widget build(BuildContext context) {
    final w = _w;
    final running = LanRuntime.server?.isRunning == true;
    return SetCard(
      title: 'الآيفون والمتصفح',
      subtitle: 'افتح البرنامج من متصفح أي جهاز على شبكة المحل — بلا تثبيت',
      icon: Icons.phone_iphone_rounded,
      color: _violet,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!running || w == null)
          const SetBanner('يعمل بعد حفظ وضع «سيرفر» وإعادة تشغيل البرنامج.', kind: SetBannerKind.warn)
        else if (!w.webInstalled)
          _NotBuilt(path: w.webRoot, onRecheck: () => setState(() {}))
        else ...[
          if (_ip.isNotEmpty)
            _UrlRow(url: _url())
          else
            const SetBanner('لم يُعثر على شبكة — تأكد أن الحاسبة متصلة بالراوتر.', kind: SetBannerKind.warn),
          const SizedBox(height: 12),
          SizedBox(
            height: 48,
            child: FilledButton.icon(
              onPressed: _ip.isEmpty ? null : _pairDialog,
              style: FilledButton.styleFrom(
                backgroundColor: _violet,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              icon: const Icon(Icons.qr_code_2_rounded),
              label: const Text('ربط جهاز جديد', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ),
          const SizedBox(height: 14),
          Text('الأجهزة المربوطة (${_devices.length})',
              style: const TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
          const SizedBox(height: 6),
          if (_devices.isEmpty)
            const Text('لا يوجد جهاز مربوط بعد.', style: TextStyle(color: kSetMuted))
          else
            for (final d in _devices)
              _DeviceRow(device: d, unitError: w.unitErrors[d.id], licensed: w.unitsOn, onRevoke: () => _revoke(d)),
          const SizedBox(height: 10),
          const Text(
            'كل آيفون/متصفح وحدة في ترخيصك، مثل أي حاسبة أو شاشة. الربط يحتاج إنترنت على هذه الحاسبة لحظتها فقط، '
            'ثم يسجّل الجهاز الدخول بحساب موظف وصلاحياته. يعمل على شبكة المحل وما دامت هذه الحاسبة مفتوحة. '
            'الطباعة الحرارية ومسح الباركود بالكاميرا غير متاحين في المتصفح — استعمل قارئ باركود بلوتوث.',
            style: TextStyle(color: kSetMuted, fontSize: 12, height: 1.6),
          ),
        ],
      ]),
    );
  }
}

class _UrlRow extends StatelessWidget {
  const _UrlRow({required this.url});
  final String url;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: kSetBg, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          const Icon(Icons.link_rounded, color: _violet, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: SelectableText(url,
                textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
          ),
          IconButton(
            tooltip: 'نسخ',
            icon: const Icon(Icons.copy_rounded, size: 18),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: url));
              setToast(context, 'نُسخ الرابط');
            },
          ),
        ]),
      );
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({required this.device, required this.onRevoke, this.unitError, this.licensed = true});
  final LanWebDevice device;
  final VoidCallback onRevoke;

  /// متصفح قديم لم يُسجَّل وحدةً: السبب (لا رصيد / لا إنترنت)
  final String? unitError;

  /// الحاسبة مرخّصة (الوحدات تعمل)
  final bool licensed;

  @override
  Widget build(BuildContext context) {
    final f = intl.DateFormat('yyyy/MM/dd HH:mm', 'en');
    final seen = device.lastSeen == null ? 'لم يتصل بعد' : 'آخر اتصال ${f.format(device.lastSeen!)}';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: kSetBorder),
      ),
      child: Row(children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(color: _violet.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(10)),
          child: const Icon(Icons.phone_iphone_rounded, color: _violet, size: 20),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(device.name, style: const TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
            Text('رُبط ${f.format(device.createdAt)} • $seen', style: const TextStyle(fontSize: 11.5, color: kSetMuted)),
            if (licensed && !device.hasUnit)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  unitError == null ? 'لا يدخل حتى يُسجَّل وحدةً في الترخيص…' : 'لا يدخل: ${unitError!.split('\n').first}',
                  style: const TextStyle(fontSize: 11.5, color: kSetRed, fontWeight: FontWeight.w700),
                ),
              ),
          ]),
        ),
        TextButton.icon(
          onPressed: onRevoke,
          style: TextButton.styleFrom(foregroundColor: kSetRed),
          icon: const Icon(Icons.link_off_rounded, size: 18),
          label: const Text('إلغاء الربط'),
        ),
      ]),
    );
  }
}

class _PairDialog extends StatefulWidget {
  const _PairDialog({required this.url, required this.code, required this.onDone});
  final String url;
  final LanWebPairCode code;
  final VoidCallback onDone;

  @override
  State<_PairDialog> createState() => _PairDialogState();
}

class _PairDialogState extends State<_PairDialog> {
  Timer? _t;
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (DateTime.now().isAfter(widget.code.expiresAt)) {
        Navigator.pop(context);
        return;
      }
      setState(() {});
    });
    // رُبط جهاز ⇒ تُغلق النافذة وحدها
    _sub = LanRuntime.webAccess?.changes.listen((_) {
      if (mounted) {
        widget.onDone();
        setToast(context, 'رُبط الجهاز ✓');
        Navigator.pop(context);
      }
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = widget.code.expiresAt.difference(DateTime.now());
    final mm = left.inMinutes, ss = left.inSeconds % 60;
    final c = widget.code.code;
    final shown = '${c.substring(0, 4)}-${c.substring(4)}';
    return AlertDialog(
      title: const Text('ربط آيفون أو متصفح'),
      content: SizedBox(
        width: 360,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('امسح الرمز بكاميرا الآيفون — يفتح البرنامج في Safari ويُربط وحده.',
              textAlign: TextAlign.center, style: TextStyle(color: kSetMuted)),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: kSetBorder),
            ),
            child: SizedBox(width: 220, height: 220, child: CustomPaint(painter: _QrPainter(widget.url))),
          ),
          const SizedBox(height: 14),
          const Text('أو افتح الرابط واكتب الرمز:', style: TextStyle(color: kSetMuted, fontSize: 12.5)),
          SelectableText(widget.url.split('?').first,
              textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.w700, color: kSetText)),
          const SizedBox(height: 6),
          SelectableText(shown,
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900, letterSpacing: 4, color: _violet)),
          const SizedBox(height: 6),
          Text('صالح ${mm > 0 ? '$mm د ' : ''}$ss ث • لمرة واحدة',
              style: const TextStyle(fontSize: 12, color: kSetMuted)),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('إغلاق'))],
    );
  }
}

/// رمز QR مرسوم بمكتبة barcode (كما في شبكة المتجر).
class _QrPainter extends CustomPainter {
  _QrPainter(this.data);
  final String data;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = Colors.black;
    final els = Barcode.qrCode(errorCorrectLevel: BarcodeQRCorrectionLevel.medium).make(data, width: size.width, height: size.height);
    for (final e in els) {
      if (e is BarcodeBar && e.black) {
        canvas.drawRect(Rect.fromLTWH(e.left, e.top, e.width + 0.5, e.height + 0.5), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.data != data;
}

/// نسخة المتصفح لم تُبنَ على هذه الحاسبة: ما السبب وما العمل بالضبط.
class _NotBuilt extends StatelessWidget {
  const _NotBuilt({required this.path, required this.onRecheck});
  final String path;
  final VoidCallback onRecheck;

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SetBanner(
        'نسخة المتصفح لم تُبنَ بعد على هذه الحاسبة — هي ملفات منفصلة عن برنامج ويندوز، '
        'و«flutter run» لا يبنيها وحده.',
        kind: SetBannerKind.warn,
      ),
      const SizedBox(height: 10),
      const SetSteps([
        'من مجلد المشروع شغّل مرة واحدة: claude_build_web_terminal.bat (دقيقتان تقريباً).',
        'ارجع إلى هنا واضغط «تحقّق مجدداً» — لا حاجة لإعادة تشغيل البرنامج.',
        'أعد تشغيل الملف نفسه بعد كل تحديث للبرنامج، حتى تبقى نسخة الآيفون مطابقة له.',
      ]),
      const SizedBox(height: 8),
      Text('المكان المتوقع: $path',
          textDirection: TextDirection.ltr,
          style: const TextStyle(color: kSetMuted, fontSize: 11.5, height: 1.4)),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          onPressed: onRecheck,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('تحقّق مجدداً'),
        ),
      ),
    ]);
  }
}
