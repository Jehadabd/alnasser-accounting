// lib/owner/owner_chat/owner_chat_screen.dart
//
// 👑💬 شاشة «رسائل المالك» (حساب المالك فقط): ثلاث خطوات بالترتيب
//   ١) الاستضافة والرفع: Hugging Face بضغطة (موصى به) أو حزمة يدوية لأي استضافة.
//   ٢) عنوان الخادم وفحصه (يمتلئ وحده بعد الرفع التلقائي).   ٣) فتح رابط الآيفون بمسح الرمز.
// بعد الرفع يعمل الخادم والحاسبة مطفأة.
// لا تفتح المحادثات هنا (التطبيق على الآيفون)، ولا تلمس أي بيانات محاسبية.

import 'dart:io';

import 'package:barcode/barcode.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../widgets/settings_kit.dart';
import '../owner_access.dart';
import 'owner_chat_service.dart';

const _green = Color(0xFF0B6E5F);

class OwnerChatScreen extends StatefulWidget {
  const OwnerChatScreen({super.key});
  @override
  State<OwnerChatScreen> createState() => _OwnerChatScreenState();
}

class _OwnerChatScreenState extends State<OwnerChatScreen> {
  final _url = TextEditingController();
  final _hfToken = TextEditingController();
  int _host = 0; // 0: Hugging Face تلقائي، 1: حزمة يدوية
  bool _deploying = false;
  bool _showToken = false;
  final _deployLog = <String>[];
  String? _deployError;
  String _hfSpace = '';
  String _key = '';
  String _okUrl = '';
  String? _savedPath;
  bool _saving = false;
  bool _checking = false;
  OwnerChatCheckResult? _result;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final k = await OwnerChatService.key();
    final u = await OwnerChatService.url();
    final ok = await OwnerChatService.verifiedUrl();
    final t = await OwnerChatService.hfToken();
    final sp = await OwnerChatService.hfSpace();
    if (!mounted) return;
    setState(() {
      _key = k;
      _url.text = u;
      _okUrl = ok;
      _hfToken.text = t;
      _hfSpace = sp;
    });
  }

  @override
  void dispose() {
    _url.dispose();
    _hfToken.dispose();
    super.dispose();
  }

  Future<void> _deploy() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _deploying = true;
      _deployError = null;
      _deployLog.clear();
    });
    try {
      final host = await OwnerChatService.deployHf(_hfToken.text, (m) {
        if (mounted) setState(() => _deployLog.add(m));
      });
      final ok = await OwnerChatService.verifiedUrl();
      final sp = await OwnerChatService.hfSpace();
      if (!mounted) return;
      setState(() {
        _url.text = host;
        _okUrl = ok;
        _hfSpace = sp;
        _result = const OwnerChatCheckResult(OwnerChatCheck.ok, 'الخادم يعمل على Hugging Face والمفتاح صحيح');
        _deployLog.add('✓ تم — امسح رمز الآيفون في الخطوة ٣');
      });
    } catch (e) {
      if (mounted) setState(() => _deployError = '$e');
    } finally {
      if (mounted) setState(() => _deploying = false);
    }
  }

  Future<void> _open(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) setToast(context, 'افتح: $url');
    }
  }

  Future<void> _saveZip() async {
    setState(() => _saving = true);
    try {
      final f = await OwnerChatService.saveZip();
      if (!mounted) return;
      setState(() => _savedPath = f.path);
      if (!kIsWeb && Platform.isWindows) {
        await Process.run('explorer', ['/select,', f.path]);
      } else {
        await Share.shareXFiles([XFile(f.path)], text: 'حزمة خادم «رسائل المالك»');
      }
    } catch (e) {
      if (mounted) setToast(context, 'هنا وقع خطأ في حفظ الحزمة: $e', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _check() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _checking = true;
      _result = null;
    });
    final r = await OwnerChatService.check(_url.text);
    final ok = await OwnerChatService.verifiedUrl();
    final u = await OwnerChatService.url();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _result = r;
      _okUrl = ok;
      _url.text = u;
    });
  }

  Future<void> _rotate() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('مفتاح جديد؟'),
        content: const Text(
          'يتوقف الخادم الحالي ورابط الآيفون حتى تحفظ الحزمة من جديد وترفعها، ثم تمسح الرمز الجديد من الآيفون.\n'
          'استخدمه فقط إن وصل الرابط أو المفتاح إلى شخص آخر.',
          style: TextStyle(height: 1.6),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kSetRed),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('إنشاء مفتاح جديد'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    final k = await OwnerChatService.rotateKey();
    if (!mounted) return;
    setState(() {
      _key = k;
      _okUrl = '';
      _result = null;
      _savedPath = null;
    });
    setToast(context, 'أُنشئ مفتاح جديد — احفظ الحزمة وارفعها من جديد');
  }

  @override
  Widget build(BuildContext context) {
    if (!OwnerAccess.enabled) {
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('هذه الميزة لحساب المالك فقط')));
    }
    final link = _okUrl.isEmpty ? '' : OwnerChatService.iphoneLink(_okUrl, _key);
    return Scaffold(
      backgroundColor: const Color(0xFFF4F6FA),
      appBar: AppBar(
        title: const Text('رسائل المالك', style: TextStyle(fontWeight: FontWeight.w800)),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              const _Hero(),
              const SizedBox(height: 14),
              _step1(),
              _step2(),
              _step3(link),
              _keyCard(),
              const SetBanner(
                'حدود يجب معرفتها: الاستلام لجهاز واحد (لا تفتحه على آيفونين) — لا مكالمات — '
                'إن بقي الهاتف الأساسي مطفأً قرابة 14 يوماً يفك واتساب الربط — للمحادثات العادية فقط لا للإرسال الجماعي — '
                'رمز Hugging Face يُحفظ في التخزين الآمن ويوضع سرّاً في المساحة ليحفظ الخادم حالته.',
                kind: SetBannerKind.warn,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stepBadge(int n, bool done) => Container(
        width: 30,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: done ? kSetGreen : _green.withValues(alpha: 0.12), shape: BoxShape.circle),
        child: done
            ? const Icon(Icons.check_rounded, size: 18, color: Colors.white)
            : Text('$n', style: const TextStyle(fontWeight: FontWeight.w800, color: _green)),
      );

  Widget _step1() => SetCard(
        title: 'الاستضافة والرفع',
        subtitle: 'يعمل الخادم هناك دائماً — حتى والحاسبة مطفأة',
        icon: Icons.cloud_upload_rounded,
        color: _green,
        trailing: _stepBadge(1, _okUrl.isNotEmpty),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(height: 10),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, icon: Icon(Icons.bolt_rounded), label: Text('Hugging Face — تلقائي')),
              ButtonSegment(value: 1, icon: Icon(Icons.inventory_2_rounded), label: Text('استضافة أخرى — حزمة')),
            ],
            selected: {_host},
            onSelectionChanged: _deploying ? null : (v) => setState(() => _host = v.first),
            style: SegmentedButton.styleFrom(selectedBackgroundColor: _green.withValues(alpha: 0.12), selectedForegroundColor: _green),
          ),
          const SizedBox(height: 14),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: _host == 0 ? _hfPane() : _zipPane(),
          ),
        ]),
      );

  Widget _hfPane() => Column(key: const ValueKey('hf'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text(
          'مجاني بلا بطاقة: حاوية بمعالجين وذاكرة 16GB. يرفع البرنامج الخادم ويشغّله ويملأ العنوان وحده. '
          'الحالة (الربط والرسائل المنتظرة) تُحفظ مشفّرة في مستودع خاص على حسابك، فإعادة تشغيل الاستضافة لا تفك الربط.',
          style: TextStyle(color: kSetMuted, height: 1.6),
        ),
        const SizedBox(height: 10),
        const _Li(1, 'أنشئ حساباً مجانياً على huggingface.co (بريد فقط).'),
        Row(children: [
          const Expanded(child: _Li(2, 'Settings ← Access Tokens ← Create new token ← نوع Write ← انسخه.')),
          TextButton.icon(
            onPressed: () => _open('https://huggingface.co/settings/tokens'),
            icon: const Icon(Icons.open_in_new_rounded, size: 16),
            label: const Text('فتح الصفحة'),
          ),
        ]),
        const _Li(3, 'الصقه هنا واضغط «رفع وتشغيل». لتحديث الخادم لاحقاً اضغط الزر نفسه.'),
        const SizedBox(height: 8),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: TextField(
              controller: _hfToken,
              obscureText: !_showToken,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                hintText: 'hf_…',
                hintTextDirection: TextDirection.ltr,
                prefixIcon: const Icon(Icons.vpn_key_rounded),
                suffixIcon: IconButton(
                  tooltip: _showToken ? 'إخفاء' : 'إظهار',
                  icon: Icon(_showToken ? Icons.visibility_off_rounded : Icons.visibility_rounded),
                  onPressed: () => setState(() => _showToken = !_showToken),
                ),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: _green, padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14)),
              onPressed: _deploying ? null : _deploy,
              icon: _deploying
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.rocket_launch_rounded),
              label: Text(_okUrl.contains('.hf.space') ? 'تحديث الخادم' : 'رفع وتشغيل'),
            ),
          ),
        ]),
        if (_deployLog.isNotEmpty || _deployError != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: const Color(0xFFF8FAFC), borderRadius: BorderRadius.circular(12), border: Border.all(color: kSetBorder)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (var i = 0; i < _deployLog.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(
                      i == _deployLog.length - 1 && _deploying ? Icons.more_horiz_rounded : Icons.check_circle_rounded,
                      size: 18,
                      color: i == _deployLog.length - 1 && _deploying ? kSetMuted : kSetGreen,
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_deployLog[i], style: const TextStyle(height: 1.4))),
                  ]),
                ),
              if (_deployError != null) ...[
                const SizedBox(height: 6),
                SetBanner('هنا وقع خطأ: $_deployError', kind: SetBannerKind.error),
              ],
            ]),
          ),
        ],
        if (_hfSpace.isNotEmpty) ...[
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => _open('https://huggingface.co/spaces/$_hfSpace?logs=container'),
              icon: const Icon(Icons.terminal_rounded, size: 18),
              label: Text('سجلات الخادم ($_hfSpace)'),
            ),
          ),
        ],
      ]);

  Widget _zipPane() => Column(key: const ValueKey('zip'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text(
          'لأي استضافة تشغّل Node.js 20+ أو Docker دائماً مع https و WebSocket. '
          'الحزمة فيها الخادم وتطبيق الآيفون ومفتاحك (ملف ‎.env) وملف README بخطوات الرفع.',
          style: TextStyle(color: kSetMuted, height: 1.6),
        ),
        const SizedBox(height: 6),
        const SetBanner('Netlify و Vercel و Firebase Hosting لا تصلح للمحرك: تشغّل ملفات ثابتة أو دوال تنتهي بعد ثوانٍ، '
            'واتصال واتساب يجب أن يبقى مفتوحاً طوال الوقت.', kind: SetBannerKind.warn),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: _green, padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14)),
            onPressed: _saving ? null : _saveZip,
            icon: _saving
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.download_rounded),
            label: const Text('حفظ حزمة الخادم'),
          ),
        ),
        if (_savedPath != null) ...[
          const SizedBox(height: 10),
          SetBanner('حُفظت في: $_savedPath\nلا ترسل هذا الملف لأحد — فيه مفتاحك.', kind: SetBannerKind.ok),
        ],
      ]);

  Widget _step2() {
    final r = _result;
    return SetCard(
      title: 'عنوان الخادم',
      subtitle: 'يمتلئ وحده بعد Hugging Face، أو الصق عنوان استضافتك',
      icon: Icons.dns_rounded,
      color: _green,
      trailing: _stepBadge(2, _okUrl.isNotEmpty),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 10),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: TextField(
              controller: _url,
              textDirection: TextDirection.ltr,
              keyboardType: TextInputType.url,
              autocorrect: false,
              onSubmitted: (_) => _check(),
              decoration: InputDecoration(
                hintText: 'https://my-chat.example.com',
                hintTextDirection: TextDirection.ltr,
                prefixIcon: const Icon(Icons.link_rounded),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: _green, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14)),
              onPressed: _checking ? null : _check,
              icon: _checking
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.wifi_tethering_rounded),
              label: const Text('فحص'),
            ),
          ),
        ]),
        if (r != null) ...[
          const SizedBox(height: 10),
          SetBanner(
            r.ok ? '${r.message}${r.version?.isNotEmpty == true ? ' — الإصدار ${r.version}' : ''}' : r.message,
            kind: r.ok ? SetBannerKind.ok : SetBannerKind.error,
          ),
        ] else if (_okUrl.isNotEmpty) ...[
          const SizedBox(height: 10),
          SetBanner('آخر فحص ناجح: $_okUrl', kind: SetBannerKind.ok),
        ],
      ]),
    );
  }

  Widget _step3(String link) => SetCard(
        title: 'الآيفون',
        subtitle: 'افتح كاميرا الآيفون ووجّهها نحو الرمز',
        icon: Icons.phone_iphone_rounded,
        color: _green,
        trailing: _stepBadge(3, false),
        child: link.isEmpty
            ? const Padding(
                padding: EdgeInsets.only(top: 10),
                child: Text('يظهر الرمز بعد نجاح الفحص في الخطوة ٢.', style: TextStyle(color: kSetMuted)),
              )
            : LayoutBuilder(builder: (context, c) {
                final wide = c.maxWidth > 520;
                final qr = Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: kSetBorder),
                  ),
                  child: SizedBox(
                    width: 220,
                    height: 220,
                    child: Semantics(label: 'رمز رابط الآيفون', child: CustomPaint(painter: _QrPainter(link))),
                  ),
                );
                final steps = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const _Li(1, 'يفتح الرابط في Safari.'),
                  const _Li(2, 'زر المشاركة ← «إضافة إلى الشاشة الرئيسية».'),
                  const _Li(3, 'افتح «رسائل المالك» من أيقونتها ← الإعدادات ← إظهار رمز الربط.'),
                  const _Li(4, 'على هاتف الرقم: واتساب للأعمال ← الأجهزة المرتبطة ← ربط جهاز ← امسح الرمز الظاهر في الآيفون.'),
                  const _Li(5, 'في الآيفون: الإعدادات ← تفعيل الإشعارات.'),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: link));
                      if (context.mounted) setToast(context, 'نُسخ الرابط — فيه المفتاح، لا ترسله لأحد');
                    },
                    icon: const Icon(Icons.copy_rounded),
                    label: const Text('نسخ الرابط'),
                  ),
                ]);
                return Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: wide
                      ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [qr, const SizedBox(width: 18), Expanded(child: steps)])
                      : Column(children: [qr, const SizedBox(height: 12), steps]),
                );
              }),
      );

  Widget _keyCard() => SetCard(
        title: 'مفتاح الدخول',
        subtitle: 'يحمي الخادم: كل طلب بدونه يُرفض',
        icon: Icons.key_rounded,
        color: const Color(0xFF92400E),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: Text(
                _key.isEmpty ? '…' : '${_key.substring(0, 4)}••••••••••••${_key.substring(_key.length - 4)}',
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 15, letterSpacing: 1),
              ),
            ),
            OutlinedButton.icon(
              onPressed: _key.isEmpty
                  ? null
                  : () async {
                      await Clipboard.setData(ClipboardData(text: _key));
                      if (mounted) setToast(context, 'نُسخ المفتاح (لمتغير ACCESS_KEY في الاستضافة)');
                    },
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('نسخ'),
            ),
            const SizedBox(width: 8),
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: kSetRed),
              onPressed: _rotate,
              icon: const Icon(Icons.autorenew_rounded, size: 18),
              label: const Text('مفتاح جديد'),
            ),
          ]),
        ]),
      );
}

class _Hero extends StatelessWidget {
  const _Hero();
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [Color(0xFF0B6E5F), Color(0xFF16A882)]),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Image.asset('assets/owner_chat/public/icon-192.png', width: 58, height: 58),
          ),
          const SizedBox(width: 14),
          const Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('رقم واتساب الأعمال على الآيفون',
                  style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800)),
              SizedBox(height: 4),
              Text(
                'تطبيق مستقل على الشاشة الرئيسية: رسائل وصور وفيديو وبصمات وإشعارات. '
                'المحادثات تُحفظ على الآيفون نفسه، والهاتف يبقى الجهاز الأساسي للرقم.',
                style: TextStyle(color: Color(0xFFE6FFF7), height: 1.55, fontSize: 13),
              ),
            ]),
          ),
        ]),
      );
}

class _Li extends StatelessWidget {
  const _Li(this.n, this.text);
  final int n;
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 22,
            height: 22,
            margin: const EdgeInsetsDirectional.only(end: 8, top: 1),
            alignment: Alignment.center,
            decoration: BoxDecoration(color: _green.withValues(alpha: 0.1), shape: BoxShape.circle),
            child: Text('$n', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _green)),
          ),
          Expanded(child: Text(text, style: const TextStyle(height: 1.5))),
        ]),
      );
}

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
