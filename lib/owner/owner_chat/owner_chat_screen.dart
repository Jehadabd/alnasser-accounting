// lib/owner/owner_chat/owner_chat_screen.dart
//
// 👑💬 شاشة «رسائل المالك» (حساب المالك فقط): ثلاث خطوات بالترتيب
//   ١) الاستضافة والرفع: Hostless أو Suga من GitHub (مجاناً بلا بطاقة)، Netlify/Vercel/Firebase للواجهة، أو حزمة لأي استضافة.
//   ٢) عنوان الخادم وفحصه (يمتلئ وحده بعد الرفع التلقائي).   ٣) فتح رابط الآيفون بمسح الرمز.
// بعد الرفع يعمل الخادم والحاسبة مطفأة.
// لا تفتح المحادثات هنا (التطبيق على الآيفون)، ولا تلمس أي بيانات محاسبية.


import 'package:barcode/barcode.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../widgets/settings_kit.dart';
import '../owner_access.dart';
import 'owner_chat_hosting.dart';
import 'owner_chat_service.dart';

const _green = Color(0xFF0B6E5F);

class OwnerChatScreen extends StatefulWidget {
  const OwnerChatScreen({super.key});
  @override
  State<OwnerChatScreen> createState() => _OwnerChatScreenState();
}

class _OwnerChatScreenState extends State<OwnerChatScreen> {
  final _url = TextEditingController();
  String _key = '';
  String _okUrl = '';
  String _iphoneBase = ''; // الواجهة المستقلة إن وُجدت، وإلا المحرك
  String _invite = ''; // دعوة لجهاز واحد (30 دقيقة) — تتجدد بزر «رمز جديد»
  DateTime? _inviteAt;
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
    final base = await OwnerChatService.iphoneBase();
    if (!mounted) return;
    setState(() {
      _key = k;
      _url.text = u;
      _okUrl = ok;
      _iphoneBase = base;
    });
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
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
    final base = await OwnerChatService.iphoneBase();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _result = r;
      _okUrl = ok;
      _url.text = u;
      _iphoneBase = base;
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
      _iphoneBase = '';
      _result = null;
    });
    setToast(context, 'أُنشئ مفتاح جديد — احفظ الحزمة وارفعها من جديد');
  }

  @override
  Widget build(BuildContext context) {
    if (!OwnerAccess.enabled) {
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('هذه الميزة لحساب المالك فقط')));
    }
    if (_key.isNotEmpty && (_invite.isEmpty || DateTime.now().difference(_inviteAt!) > const Duration(minutes: 25))) {
      _invite = OwnerChatService.invite(_key);
      _inviteAt = DateTime.now();
    }
    final link = _okUrl.isEmpty || _iphoneBase.isEmpty ? '' : OwnerChatService.inviteLink(_iphoneBase, _invite);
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
              OwnerChatHosting(engineUrl: _okUrl, onChanged: _load, stepBadge: _stepBadge(1, _okUrl.isNotEmpty)),
              _step2(),
              _step3(link),
              if (_okUrl.isNotEmpty) _AccountsCard(key: ValueKey(_okUrl)),
              _keyCard(),
              const SetBanner(
                'حدود يجب معرفتها: الاستلام لجهاز واحد (لا تفتحه على آيفونين) — لا مكالمات — '
                'إن بقي الهاتف الأساسي مطفأً قرابة 14 يوماً يفك واتساب الربط — للمحادثات العادية فقط لا للإرسال الجماعي — '
                'رمز GitHub يُحفظ في التخزين الآمن، ويوضع في الاستضافة (GH_TOKEN) ليحفظ الخادم حالته في مستودعك الخاص — '
                'لا تُدخل بطاقة بنكية في أي منصة: كل المنصات المعروضة هنا مجانية بلا بطاقة.',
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

  Widget _step2() {
    final r = _result;
    return SetCard(
      title: 'عنوان الخادم',
      subtitle: 'يمتلئ من الخطوة 5 في البطاقة أعلاه، أو الصق عنوان استضافتك هنا',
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
        title: 'جهاز جديد',
        subtitle: 'رمز لجهاز واحد، صالح 30 دقيقة — يفتح التطبيق فارغاً ليربط صاحبه رقمه',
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
                  const _Li(1, 'امسح الرمز بكاميرا الجهاز (أو أرسل له الرابط) ← يفتح في Safari.'),
                  const _Li(2, 'زر المشاركة ← «إضافة إلى الشاشة الرئيسية»، وافتحه من أيقونته.'),
                  const _Li(3, 'يفتح على صفحة «اربط رقمك» والباركود ظاهر فيها.'),
                  const _Li(4, 'صاحب الرقم يمسحه من هاتفه: واتساب ← الأجهزة المرتبطة ← ربط جهاز. كل رقم يرى محادثاته فقط، وإن رُبط رقم مفتوح من قبل تظهر محادثاته.'),
                  const _Li(5, 'في التطبيق: الإعدادات ← تفعيل الإشعارات.'),
                  const SizedBox(height: 8),
                  Wrap(spacing: 4, children: [
                    TextButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: link));
                        if (context.mounted) setToast(context, 'نُسخ رابط الدعوة — لجهاز واحد، صالح 30 دقيقة');
                      },
                      icon: const Icon(Icons.copy_rounded),
                      label: const Text('نسخ رابط الدعوة'),
                    ),
                    TextButton.icon(
                      onPressed: () => setState(() => _invite = ''),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('رمز جديد'),
                    ),
                    TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: kSetMuted),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: OwnerChatService.iphoneLink(_iphoneBase, _key)));
                        if (context.mounted) setToast(context, 'نُسخ رابط الحساب الرئيسي — فيه مفتاح المالك، لأجهزتك فقط');
                      },
                      icon: const Icon(Icons.key_rounded),
                      label: const Text('رابط حسابي الرئيسي'),
                    ),
                  ]),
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

/// الحسابات على الخادم: من رُبط به أي رقم، وحذف ما لا يُحتاج (يحرّر مكاناً لدعوة جديدة).
class _AccountsCard extends StatefulWidget {
  const _AccountsCard({super.key});
  @override
  State<_AccountsCard> createState() => _AccountsCardState();
}

class _AccountsCardState extends State<_AccountsCard> {
  OwnerChatAccounts? _data;
  String? _error;
  bool _loading = true;
  bool _old = false;
  String? _deleting;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await OwnerChatService.accounts();
      if (!mounted) return;
      setState(() {
        _data = d;
        _old = d == null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is OwnerChatDeployException ? e.message : 'تعذّر الاتصال بالخادم';
        _loading = false;
      });
    }
  }

  static String _phone(String? me) => me == null || me.isEmpty ? '' : '+$me';

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'الآن';
    if (d.inMinutes < 60) return 'منذ ${d.inMinutes} دقيقة';
    if (d.inHours < 24) return 'منذ ${d.inHours} ساعة';
    return 'منذ ${d.inDays} يوم';
  }

  Future<void> _delete(OwnerChatAccount a) async {
    final linked = a.me != null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('حذف الحساب من الخادم؟'),
        content: Text(linked
            ? 'يُفك ربط الرقم ${_phone(a.me)} من «الأجهزة المرتبطة» في هاتفه، وتُحذف محادثات هذا الحساب من الخادم، '
                'ويخرج من أجهزته (${a.devices}). المحادثات تبقى في واتساب على هاتفه. لا يمكن التراجع.'
            : 'حساب لم يُربط به رقم بعد — لا محادثات فيه. يُحذف ويتحرر مكانه لدعوة جديدة.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kSetRed),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _deleting = a.id);
    try {
      await OwnerChatService.deleteAccount(a.id);
      if (mounted) setToast(context, 'حُذف الحساب — يمكنك إرسال دعوة جديدة');
    } catch (e) {
      if (mounted) setToast(context, e is OwnerChatDeployException ? e.message : 'تعذّر الحذف');
    }
    if (!mounted) return;
    setState(() => _deleting = null);
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    return SetCard(
      title: 'الحسابات على الخادم',
      subtitle: d == null ? 'كل حساب رقم واتساب مستقل بمحادثاته' : '${d.used} من ${d.max} — حسابك الرئيسي محسوب منها',
      icon: Icons.groups_rounded,
      color: _green,
      trailing: IconButton(
        tooltip: 'تحديث',
        onPressed: _loading ? null : _refresh,
        icon: _loading
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.refresh_rounded),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: _error != null
            ? Text(_error!, style: const TextStyle(color: kSetRed))
            : _old
                ? const Text('الخادم نسخة قديمة — اضغط «رفع مرة أخرى» لتظهر الحسابات هنا.', style: TextStyle(color: kSetMuted))
                : d == null
                    ? const SizedBox(height: 8)
                    : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        _row(
                          title: 'حسابك الرئيسي',
                          sub: d.mainMe == null ? 'غير مربوط' : _phone(d.mainMe),
                          icon: Icons.verified_user_rounded,
                        ),
                        for (final a in d.list)
                          _row(
                            title: a.me != null ? _phone(a.me) : 'لم يُربط به رقم بعد',
                            sub: [
                              'أُنشئ ${_ago(a.at)}',
                              if (a.devices > 0) 'الأجهزة: ${a.devices}',
                              if (a.me == null) 'يُحذف وحده بعد ${d.unlinkedHours} ساعة إن لم يُربط',
                            ].join(' · '),
                            icon: a.me != null ? Icons.chat_rounded : Icons.hourglass_empty_rounded,
                            action: _deleting == a.id
                                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                                : TextButton.icon(
                                    style: TextButton.styleFrom(foregroundColor: kSetRed),
                                    onPressed: _deleting == null ? () => _delete(a) : null,
                                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                                    label: const Text('حذف'),
                                  ),
                          ),
                        if (d.used >= d.max)
                          const Padding(
                            padding: EdgeInsets.only(top: 6),
                            child: Text('الخادم ممتلئ: لا تعمل دعوة جديدة حتى تحذف حساباً.', style: TextStyle(color: kSetRed, fontWeight: FontWeight.w600)),
                          ),
                      ]),
      ),
    );
  }

  Widget _row({required String title, required String sub, required IconData icon, Widget? action}) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: kSetBorder),
        ),
        child: Row(children: [
          Icon(icon, color: _green, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, textDirection: title.startsWith('+') ? TextDirection.ltr : null, style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(sub, style: const TextStyle(fontSize: 12.5, color: kSetMuted)),
            ]),
          ),
          if (action != null) action,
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
