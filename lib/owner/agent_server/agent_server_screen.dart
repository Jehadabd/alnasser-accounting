// lib/owner/agent_server/agent_server_screen.dart
//
// 👑🛰️ شاشة «خادم الموظف الذكي» (حساب المالك فقط): كل ما يحتاجه المالك ليشغّل ربط فيسبوك وإنستغرام مجاناً.
//   ١) الاستضافة: الخادم يعمل الآن على Cloudflare Workers مجاناً، وحدوده اليومية بالأرقام.
//   ٢) الصق في ميتا: رابط الويب هوك ورمز التحقق وروابط تسجيل الدخول (نسخ بضغطة).
//   ٣) مفاتيح تطبيق ميتا: App ID و App Secret و Configuration ID — تتحقق منها ميتا ثم تُحفظ مشفّرة على الخادم.
//   ٤) الاستهلاك: طلبات اليوم من الحد المجاني، واستدعاءات الذكاء، وآخر 7 أيام.
//   ٥) المشتركون: كل محل وحالة اشتراكه وحجم بياناته، وحذف بيانات من انتهى اشتراكه منذ 30 يوماً لتفريغ المساحة.
//   ٦) الأخطاء: أخطاء الموظف الذكي في كل المحلات (فشل النموذج، بصمة لم تُسمع، رد لم يُرسل...).
//      تظهر هنا فقط: لا تذهب إلى تيليغرام ولا إلى برنامج المحل، وبلا كلام الزبائن.
//
// الأمان: الخادم نفسه يرفض هذه المسارات لأي ترخيص ليس فيه own=1 (ولا يكفي إخفاء الزر هنا).
// App Secret يُرسل مرة واحدة عند الحفظ ولا يعود من الخادم أبداً، ولا يُحفظ في هذا الجهاز.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../sales_agent/sales_agent_client.dart';
import '../../sales_agent/sales_agent_service.dart';
import '../../widgets/settings_kit.dart';
import '../owner_access.dart';

const _accent = Color(0xFF1877F2); // أزرق ميتا
const _cf = Color(0xFFF38020); // برتقالي Cloudflare

String _n(num v) {
  final s = v.round().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

class AgentServerScreen extends StatefulWidget {
  const AgentServerScreen({super.key});
  @override
  State<AgentServerScreen> createState() => _AgentServerScreenState();
}

class _AgentServerScreenState extends State<AgentServerScreen> {
  final _url = TextEditingController();
  final _appId = TextEditingController();
  final _appSecret = TextEditingController();
  final _configId = TextEditingController();
  Map<String, dynamic>? _s; // رد GET /owner/server
  Map<String, dynamic>? _shops; // رد GET /owner/shops
  String? _shopsError;
  Map<String, dynamic>? _errors; // رد GET /owner/errors
  String? _errorsError;
  int _errorDays = 7;
  bool _showAllErrors = false;
  String? _error;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    for (final c in [_url, _appId, _appSecret, _configId]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _init() async {
    _url.text = await SalesAgentService.serverUrl();
    await _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final c = await SalesAgentService.client();
      try {
        _apply(await c.ownerServer());
        try {
          _shops = await c.ownerShops();
          _shopsError = null;
        } catch (e) {
          _shopsError = '$e';
        }
        await _loadErrors(c);
      } finally {
        c.close();
      }
    } catch (e) {
      _s = null;
      _error = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  /// سجل الأخطاء (لا يُفشل تحميل باقي الشاشة إن تعذّر).
  Future<void> _loadErrors([SalesAgentClient? given]) async {
    final c = given ?? await SalesAgentService.client();
    try {
      _errors = await c.ownerErrors(days: _errorDays);
      _errorsError = null;
    } catch (e) {
      _errorsError = '$e';
    } finally {
      if (given == null) c.close();
    }
    if (given == null && mounted) setState(() {});
  }

  Future<void> _clearErrors() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('مسح سجل الأخطاء؟'),
        content: const Text('يُمسح السجل كله من الخادم. الأخطاء الجديدة تُسجَّل من جديد.', style: TextStyle(height: 1.6)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: kSetRed), onPressed: () => Navigator.pop(c, true), child: const Text('مسح')),
        ],
      ),
    );
    if (yes != true) return;
    try {
      final c = await SalesAgentService.client();
      try {
        await c.ownerClearErrors();
      } finally {
        c.close();
      }
      await _loadErrors();
      if (mounted) setToast(context, 'مُسح سجل الأخطاء');
    } catch (e) {
      if (mounted) setToast(context, '$e', error: true);
    }
  }

  Future<void> _purge(Map<String, dynamic> shop) async {
    final name = '${shop['name'] ?? ''}'.trim().isEmpty ? 'الحساب ${shop['id']}' : '${shop['name']}';
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('حذف بيانات «$name»؟'),
        content: Text(
          'تُحذف من الخادم نهائياً: المواد، المحادثات، الطلبات، التعليقات، وربط الصفحات (${_size(shop['bytes'])} تقريباً).\n'
          'بيانات برنامجه على حاسوبه لا تتأثر. إن جدّد اشتراكه لاحقاً يعيد ربط صفحاته وتُرفع مواده من جديد.',
          style: const TextStyle(height: 1.6),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kSetRed),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('حذف نهائي'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    try {
      final c = await SalesAgentService.client();
      try {
        await c.ownerPurgeShop('${shop['id']}');
      } finally {
        c.close();
      }
      await _load();
      if (mounted) setToast(context, 'حُذفت بيانات «$name» من الخادم');
    } catch (e) {
      if (mounted) setToast(context, '$e', error: true);
    }
  }

  static String _size(Object? bytes) {
    final b = (bytes as num?)?.toDouble() ?? 0;
    if (b >= 1e9) return '${(b / 1e9).toStringAsFixed(2)} غيغابايت';
    if (b >= 1e6) return '${(b / 1e6).toStringAsFixed(1)} ميغابايت';
    return '${(b / 1e3).toStringAsFixed(0)} كيلوبايت';
  }

  static String _date(Object? ms) {
    if (ms is! num || ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms.toInt());
    return '${d.year}/${d.month}/${d.day}';
  }

  void _apply(Map<String, dynamic> j) {
    _s = j;
    final meta = _map(j['meta']);
    if (_appId.text.isEmpty && meta['appId'] != null) _appId.text = '${meta['appId']}';
    if (_configId.text.isEmpty && meta['configId'] != null) _configId.text = '${meta['configId']}';
  }

  static Map<String, dynamic> _map(Object? v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  Future<void> _saveUrl() async {
    final u = _url.text.trim();
    if (!u.startsWith('https://')) return setToast(context, 'الرابط يبدأ بـ https://', error: true);
    await SalesAgentService.setServerUrl(u);
    await _load();
  }

  Future<void> _saveMeta() async {
    FocusScope.of(context).unfocus();
    final appId = _appId.text.trim();
    if (!RegExp(r'^\d{5,20}$').hasMatch(appId)) return setToast(context, 'App ID أرقام فقط', error: true);
    setState(() => _saving = true);
    try {
      final c = await SalesAgentService.client();
      try {
        _apply(await c.ownerPutMetaApp(appId: appId, appSecret: _appSecret.text.trim(), configId: _configId.text.trim()));
      } finally {
        c.close();
      }
      _appSecret.clear();
      if (mounted) setToast(context, 'تحققت ميتا من المفاتيح وحُفظت مشفّرة على الخادم');
    } catch (e) {
      if (mounted) setToast(context, '$e', error: true);
    }
    if (mounted) setState(() => _saving = false);
  }

  Future<void> _rotate() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('رمز تحقق جديد؟'),
        content: const Text(
          'الرمز الحالي يتوقف فوراً، ويجب أن تلصق الجديد في ميتا (Webhooks ← تعديل) ثم تضغط «تحقق وحفظ» هناك.\n'
          'استخدمه فقط إن وصل الرمز إلى شخص آخر.',
          style: TextStyle(height: 1.6),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kSetRed),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('إنشاء رمز جديد'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    try {
      final c = await SalesAgentService.client();
      try {
        await c.ownerRotateVerifyToken();
      } finally {
        c.close();
      }
      await _load();
      if (mounted) setToast(context, 'أُنشئ رمز جديد: الصقه في ميتا الآن');
    } catch (e) {
      if (mounted) setToast(context, '$e', error: true);
    }
  }

  // ───────────────────────── البناء ─────────────────────────

  @override
  Widget build(BuildContext context) {
    if (!OwnerAccess.enabled) {
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('هذه الشاشة لحساب المالك فقط')));
    }
    final s = _s;
    return SettingsScaffold(
      title: 'خادم الموظف الذكي',
      icon: Icons.dns_rounded,
      subtitle: 'ربط فيسبوك وإنستغرام مجاناً',
      actions: [IconButton(tooltip: 'تحديث', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded))],
      loading: _loading && s == null && _error == null,
      children: [
        _hero(s),
        if (s == null) _connectCard() else ...[
          _hostingCard(s),
          _pasteCard(s),
          _keysCard(s),
          _usageCard(s),
          _shopsCard(),
          _errorsCard(),
          const SetBanner(
            'قبل أن يستعمل زر الربط محلٌّ ليس له دور في تطبيقك: ميتا تطلب مراجعة الصلاحيات (App Review) '
            'وتوثيق النشاط التجاري (Business Verification)، ويجب أن يكون التطبيق «منشوراً» (Live) لتصل رسائل إنستغرام. '
            'حتى ذلك الحين يعمل الربط فقط لمن أضفته مديراً أو مطوّراً أو مختبِراً في التطبيق.',
            kind: SetBannerKind.warn,
          ),
        ],
      ],
    );
  }

  Widget _hero(Map<String, dynamic>? s) {
    final meta = _map(s?['meta']);
    final ok = s != null;
    final ready = meta['ready'] == true;
    return SetHero(
      icon: Icons.hub_rounded,
      color: _accent,
      title: !ok ? 'الخادم غير متصل' : ready ? 'كل شيء جاهز لزر «اربط بفيسبوك»' : 'بقيت خطوة: مفاتيح تطبيق ميتا',
      text: 'هذه الشاشة تظهر لحساب المالك فقط. أصحاب المحلات لا يرون شيئاً منها: هم يضغطون زراً واحداً في «الموظف الذكي ← القنوات».',
      status: Wrap(spacing: 8, runSpacing: 6, children: [
        SetStatusPill(ok ? 'الخادم يعمل' : 'الخادم لا يرد', ok: ok),
        SetStatusPill(ready ? 'مفاتيح ميتا مضبوطة' : 'مفاتيح ميتا ناقصة', ok: ready),
        SetStatusPill(ready ? 'زر الربط مفعّل للمحلات' : 'زر الربط مخفي عن المحلات', ok: ready),
      ]),
    );
  }

  Widget _connectCard() => SetCard(
        title: 'رابط الخادم',
        subtitle: 'الخادم منشور على Cloudflare، والصق رابطه هنا مرة واحدة',
        icon: Icons.link_rounded,
        color: _accent,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(height: 10),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: TextField(
                controller: _url,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.url,
                autocorrect: false,
                onSubmitted: (_) => _saveUrl(),
                decoration: InputDecoration(
                  hintText: 'https://alnasser-sales-agent.<حسابك>.workers.dev',
                  hintTextDirection: TextDirection.ltr,
                  prefixIcon: const Icon(Icons.cloud_rounded),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: _accent, padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14)),
                onPressed: _loading ? null : _saveUrl,
                icon: const Icon(Icons.wifi_tethering_rounded, size: 18),
                label: const Text('افحص'),
              ),
            ),
          ]),
          if (_error != null) ...[
            const SizedBox(height: 10),
            SetBanner(_error!, kind: SetBannerKind.error),
          ],
        ]),
      );

  // ١) الاستضافة والحدود
  Widget _hostingCard(Map<String, dynamic> s) {
    final lim = _map(s['limits']);
    final w = _map(lim['workers']);
    final d1 = _map(lim['d1']);
    final perDay = (w['requestsPerDay'] as num?) ?? 100000;
    return SetCard(
      title: '١) الاستضافة: مجانية ومنشورة الآن',
      subtitle: 'Cloudflare Workers + قاعدة D1، بلا بطاقة بنكية',
      icon: Icons.cloud_done_rounded,
      color: _cf,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 8),
        _copyRow('عنوان الخادم', '${s['origin']}'),
        const SizedBox(height: 6),
        const Text('كم يتحمّل مجاناً كل يوم؟', style: TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
        const SizedBox(height: 6),
        _fact(Icons.bolt_rounded, '${_n(perDay)} طلب في اليوم',
            'كل رسالة زبون ≈ طلبان (الرسالة + إشعار ردّنا)، أي قرابة ${_n(perDay / 2)} رسالة من جهة الخادم.'),
        _fact(Icons.timer_outlined, '${w['cpuMsPerRequest'] ?? 10} ملّي ثانية معالجة لكل طلب',
            'انتظار ميتا والذكاء الاصطناعي لا يُحسب منها، فهي تكفي ردودنا.'),
        _fact(Icons.storage_rounded, 'قاعدة البيانات: ${_n((d1['rowsReadPerDay'] as num?) ?? 5000000)} قراءة و${_n((d1['rowsWrittenPerDay'] as num?) ?? 100000)} كتابة يومياً',
            'ومساحة ${d1['perDatabaseMb'] ?? 500} ميغابايت لقاعدتنا (الـ${d1['storageGb'] ?? 5} غيغابايت مجموع 10 قواعد). كل رسالة تكتب عدة صفوف، فالسقف الفعلي تقديراً 10 إلى 20 ألف رسالة زبون يومياً، وهو أقل من حد الطلبات.'),
        _fact(Icons.restart_alt_rounded, 'العدّاد يبدأ من الصفر يومياً الساعة 3 فجراً بتوقيت بغداد',
            'عند تجاوز الحد تتوقف الطلبات حتى ذلك الوقت، ولا تُدفع أي أموال.'),
        if (s['dailyLlmCap'] != null)
          _fact(Icons.psychology_rounded, 'حد الذكاء الاصطناعي: ${_n(s['dailyLlmCap'] as num)} رد لكل محل يومياً',
              'حد وضعناه نحن لحماية مفاتيح الذكاء المجانية.'),
        const SizedBox(height: 8),
        const _HostingCompare(),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          for (final src in (lim['sources'] as List? ?? const []))
            TextButton.icon(
              onPressed: () => launchUrl(Uri.parse('$src'), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: Text('$src'.contains('/d1/') ? 'مصدر حدود القاعدة' : 'مصدر حدود Workers'),
            ),
        ]),
        Text('الأرقام من صفحات Cloudflare الرسمية، قُرئت بتاريخ ${lim['checkedAt'] ?? ''}.',
            style: const TextStyle(fontSize: 12, color: kSetMuted)),
      ]),
    );
  }

  Widget _fact(IconData icon, String title, String sub) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 20, color: _cf),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w700, color: kSetText)),
              Text(sub, style: const TextStyle(fontSize: 12.5, color: kSetMuted, height: 1.5)),
            ]),
          ),
        ]),
      );

  // ٢) الصق في ميتا
  Widget _pasteCard(Map<String, dynamic> s) {
    final p = _map(s['paste']);
    final f = _map(p['fields']);
    final pageFields = [for (final x in (f['page'] as List? ?? const [])) '$x'];
    final igFields = [for (final x in (f['instagram'] as List? ?? const [])) '$x'];
    return SetCard(
      title: '٢) الصق هذا في تطبيق ميتا',
      subtitle: 'developers.facebook.com ← تطبيقك',
      icon: Icons.content_paste_go_rounded,
      color: _accent,
      trailing: p['verifyTokenSource'] == 'owner'
          ? IconButton(tooltip: 'رمز تحقق جديد', onPressed: _rotate, icon: const Icon(Icons.autorenew_rounded))
          : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 8),
        const Text('Webhooks (لصفحة فيسبوك ولإنستغرام):', style: TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
        _copyRow('Callback URL', '${p['callbackUrl']}'),
        _copyRow('Verify token', '${p['verifyToken']}'),
        const SizedBox(height: 4),
        SetSteps([
          'لوحة التطبيق ← Webhooks ← اختر Page ← «Subscribe to this object»، والصق الرابط والرمز ثم «Verify and save».',
          'فعّل الحقول: ${pageFields.join('، ')}.',
          'كرر مع Instagram بالرابط والرمز نفسيهما، وفعّل: ${igFields.join('، ')}.',
        ], color: _accent),
        const Divider(height: 24),
        const Text('Facebook Login for Business ← الإعدادات:', style: TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
        _copyRow('Valid OAuth Redirect URIs', '${p['oauthRedirectUri']}'),
        const Divider(height: 24),
        const Text('الإعدادات ← أساسي (مطلوبة لمراجعة ميتا):', style: TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
        _copyRow('Data deletion callback URL', '${p['dataDeletionUrl']}'),
        _copyRow('Deauthorize callback URL', '${p['deauthorizeUrl']}'),
        const SizedBox(height: 6),
        const SetBanner('هذه القيم لك وحدك. لا تعطِ «Verify token» لأصحاب المحلات، فهم لا يحتاجونه أبداً.'),
      ]),
    );
  }

  // ٣) مفاتيح تطبيق ميتا
  Widget _keysCard(Map<String, dynamic> s) {
    final meta = _map(s['meta']);
    final fromEnv = meta['source'] == 'env';
    final saved = meta['hasSecret'] == true;
    return SetCard(
      title: '٣) مفاتيح تطبيق ميتا',
      subtitle: 'تُرسل مرة واحدة، تتحقق منها ميتا، وتُحفظ مشفّرة على الخادم',
      icon: Icons.key_rounded,
      color: kSetNavy,
      trailing: saved ? const SetStatusPill('محفوظة', ok: true) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 10),
        if (fromEnv)
          const SetBanner(
            'المفاتيح مضبوطة من لوحة Cloudflare (أسرار الخادم)، وهي التي تعمل الآن. لإدارتها من هنا احذفها من هناك أولاً.',
            kind: SetBannerKind.ok,
          )
        else ...[
          _field(_appId, 'App ID', 'الإعدادات ← أساسي، أرقام فقط', Icons.apps_rounded, number: true),
          _field(_appSecret, 'App Secret', saved ? 'محفوظ. اتركه فارغاً كي لا يتغيّر' : 'الإعدادات ← أساسي ← إظهار', Icons.lock_rounded, secret: true),
          _field(_configId, 'Configuration ID (اختياري)', 'Facebook Login for Business ← Configurations', Icons.tune_rounded, number: true),
          const SizedBox(height: 4),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: kSetNavy),
              onPressed: _saving ? null : _saveMeta,
              icon: _saving
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.verified_rounded, size: 18),
              label: const Text('تحقق واحفظ'),
            ),
          ),
          const SizedBox(height: 10),
          const SetBanner(
            'بعد الحفظ يظهر زر «اربط بفيسبوك» لكل المحلات خلال دقيقة. السرّ لا يُعرض هنا مرة أخرى، ولا يُحفظ في هذا الجهاز.',
          ),
        ],
      ]),
    );
  }

  Widget _field(TextEditingController c, String label, String helper, IconData icon, {bool secret = false, bool number = false}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextField(
          controller: c,
          obscureText: secret,
          autocorrect: false,
          enableSuggestions: !secret,
          textDirection: TextDirection.ltr,
          keyboardType: number ? TextInputType.number : TextInputType.text,
          inputFormatters: number ? [FilteringTextInputFormatter.digitsOnly] : null,
          decoration: InputDecoration(
            labelText: label,
            helperText: helper,
            prefixIcon: Icon(icon),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );

  // ٤) الاستهلاك
  Widget _usageCard(Map<String, dynamic> s) {
    final u = _map(s['usage']);
    final perDay = (_map(_map(s['limits'])['workers'])['requestsPerDay'] as num?) ?? 100000;
    final today = (u['requestsToday'] as num?) ?? 0;
    final ratio = (today / perDay).clamp(0.0, 1.0).toDouble();
    final days = [for (final d in (u['days'] as List? ?? const [])) _map(d)];
    final color = ratio > 0.8 ? kSetRed : ratio > 0.5 ? kSetOrange : kSetGreen;
    return SetCard(
      title: '٤) الاستهلاك',
      subtitle: 'يُحسب بتوقيت UTC مثل حدود Cloudflare',
      icon: Icons.insights_rounded,
      color: kSetGreen,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 10),
        Text('اليوم: ${_n(today)} طلب من ${_n(perDay)}', style: const TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: LinearProgressIndicator(value: ratio, minHeight: 10, color: color, backgroundColor: color.withValues(alpha: 0.12)),
        ),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          _chip(Icons.psychology_rounded, 'ردود الذكاء اليوم', _n((u['llmCallsToday'] as num?) ?? 0)),
          _chip(Icons.storefront_rounded, 'المحلات', _n((u['shops'] as num?) ?? 0)),
          _chip(Icons.link_rounded, 'القنوات المربوطة', _n((u['channels'] as num?) ?? 0)),
        ]),
        if (days.isNotEmpty) ...[
          const SizedBox(height: 12),
          for (final d in days)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(children: [
                SizedBox(width: 96, child: Text('${d['day']}', textDirection: TextDirection.ltr, style: const TextStyle(color: kSetMuted))),
                Expanded(
                  child: Text(
                    '${_n((d['total'] as num?) ?? 0)} طلب  (ميتا ${_n((d['webhook'] as num?) ?? 0)}، البرنامج ${_n((d['api'] as num?) ?? 0)}، الربط ${_n((d['oauth'] as num?) ?? 0)})',
                    style: const TextStyle(fontSize: 12.5, color: kSetText),
                  ),
                ),
              ]),
            ),
        ],
        const SizedBox(height: 6),
        const Text('العدّاد يشمل طلبات ميتا والبرنامج وصفحات الربط فقط، فالرقم الحقيقي عند Cloudflare قد يزيد قليلاً.',
            style: TextStyle(fontSize: 12, color: kSetMuted)),
      ]),
    );
  }

  // ٥) المشتركون
  Widget _shopsCard() {
    final j = _shops;
    final list = [for (final x in (j?['shops'] as List? ?? const [])) _map(x)];
    final db = (j?['dbBytes'] as num?)?.toDouble();
    final cap = (j?['dbLimitBytes'] as num?)?.toDouble() ?? 500e6;
    final ratio = db == null ? null : (db / cap).clamp(0.0, 1.0).toDouble();
    final color = (ratio ?? 0) > 0.8 ? kSetRed : (ratio ?? 0) > 0.5 ? kSetOrange : kSetGreen;
    return SetCard(
      title: '٥) المشتركون',
      subtitle: 'من انتهى اشتراكه يتوقف موظفه عن الرد فوراً، وتُحذف بياناته بعد ${j?['graceDays'] ?? 30} يوماً',
      icon: Icons.groups_rounded,
      color: kSetNavy,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 10),
        if (_shopsError != null)
          Text(_shopsError!, style: const TextStyle(color: kSetRed))
        else ...[
          if (ratio != null) ...[
            Text('حجم القاعدة: ${_size(db)} من ${_size(cap)} المجانية', style: const TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(value: ratio, minHeight: 10, color: color, backgroundColor: color.withValues(alpha: 0.12)),
            ),
            const SizedBox(height: 8),
          ],
          if (list.isEmpty) const Text('لا يوجد مشتركون بعد', style: TextStyle(color: kSetMuted)),
          for (final x in list) _shopRow(x),
          const SizedBox(height: 6),
          const Text('الحجم لكل محل تقديري (النصوص + تقدير لكل صف). أغلب المساحة تأخذها المحادثات لا المواد.',
              style: TextStyle(fontSize: 12, color: kSetMuted)),
        ],
      ]),
    );
  }

  Widget _shopRow(Map<String, dynamic> x) {
    final name = '${x['name'] ?? ''}'.trim().isEmpty ? 'بلا اسم' : '${x['name']}';
    final counts = _map(x['counts']);
    final lic = '${x['license']}';
    final (String label, Color c) = switch (lic) {
      'active' => ('فعّال حتى ${_date(x['licenseUntil'])}', kSetGreen),
      'forever' => ('اشتراك دائم', kSetGreen),
      'expired' => ('انتهى في ${_date(x['licenseUntil'])}', kSetRed),
      _ => ('غير معروف بعد', kSetMuted),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: kSetBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: kSetBorder)),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(x['self'] == true ? '$name (حسابك)' : name, style: const TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
            const SizedBox(height: 2),
            Text('الحساب ${x['id']}', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12, color: kSetMuted)),
            const SizedBox(height: 4),
            Text(label, style: TextStyle(fontWeight: FontWeight.w700, color: c)),
            const SizedBox(height: 2),
            Text(
              '${_size(x['bytes'])} • ${_n((counts['products'] as num?) ?? 0)} مادة • ${_n((counts['messages'] as num?) ?? 0)} رسالة • ${_n((counts['orders'] as num?) ?? 0)} طلب',
              style: const TextStyle(fontSize: 12.5, color: kSetText),
            ),
            if (x['purgeable'] != true && lic == 'expired' && '${x['why'] ?? ''}'.isNotEmpty)
              Text('${x['why']}', style: const TextStyle(fontSize: 12, color: kSetMuted)),
          ]),
        ),
        if (x['purgeable'] == true)
          TextButton.icon(
            onPressed: () => _purge(x),
            icon: const Icon(Icons.delete_forever_rounded, color: kSetRed),
            label: const Text('حذف بياناته', style: TextStyle(color: kSetRed)),
          ),
      ]),
    );
  }

  // ───────────────────────── ٦) الأخطاء ─────────────────────────

  static const _platformAr = {'facebook': 'ماسنجر', 'instagram': 'إنستغرام', 'whatsapp': 'واتساب', 'test': 'تجربة'};

  static String _time(Object? ms) {
    if (ms is! num || ms <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ms.toInt());
    String two(int x) => x.toString().padLeft(2, '0');
    return '${d.year}/${d.month}/${d.day} ${two(d.hour)}:${two(d.minute)}';
  }

  Widget _errorsCard() {
    final j = _errors;
    final total = (j?['total'] as num?)?.toInt() ?? 0;
    final kinds = [for (final x in (j?['byKind'] as List? ?? const [])) _map(x)];
    final shops = [for (final x in (j?['byShop'] as List? ?? const [])) _map(x)];
    final recent = [for (final x in (j?['recent'] as List? ?? const [])) _map(x)];
    final shown = _showAllErrors ? recent : recent.take(15).toList();
    return SetCard(
      title: '٦) الأخطاء',
      subtitle: 'أخطاء الموظف الذكي في كل المحلات. تظهر هنا فقط، لا في تيليغرام ولا في برنامج المحل، وبلا كلام الزبائن.',
      icon: Icons.report_gmailerrorred_rounded,
      color: total > 0 ? kSetRed : kSetGreen,
      trailing: total > 0 ? IconButton(tooltip: 'مسح السجل', onPressed: _clearErrors, icon: const Icon(Icons.delete_sweep_outlined)) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final d in const [1, 7, 30])
            ChoiceChip(
              label: Text(d == 1 ? 'اليوم' : 'آخر $d يوماً'),
              selected: _errorDays == d,
              onSelected: (_) {
                setState(() => _errorDays = d);
                _loadErrors();
              },
            ),
        ]),
        const SizedBox(height: 10),
        if (_errorsError != null)
          Text(_errorsError!, style: const TextStyle(color: kSetRed))
        else if (total == 0)
          const SetBanner('لا أخطاء في هذه المدة.', kind: SetBannerKind.ok)
        else ...[
          Text('${_n(total)} خطأ', style: const TextStyle(fontWeight: FontWeight.w800, color: kSetText, fontSize: 15)),
          const SizedBox(height: 8),
          for (final k in kinds)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(color: kSetRed.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(10)),
                  child: Text(_n((k['count'] as num?) ?? 0), style: const TextStyle(color: kSetRed, fontWeight: FontWeight.w800)),
                ),
                const SizedBox(width: 8),
                Expanded(child: Text('${k['label']}', style: const TextStyle(color: kSetText))),
                Text('آخرها ${_time(k['lastAt'])}', style: const TextStyle(fontSize: 12, color: kSetMuted)),
              ]),
            ),
          if (shops.length > 1) ...[
            const SizedBox(height: 8),
            Text(
              'حسب المحل: ${shops.map((x) => '${'${x['name'] ?? ''}'.trim().isEmpty ? x['shopId'] : x['name']} (${x['count']})').join('، ')}',
              style: const TextStyle(fontSize: 12.5, color: kSetMuted),
            ),
          ],
          const Divider(height: 22),
          for (final e in shown)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: kSetBg, borderRadius: BorderRadius.circular(10), border: Border.all(color: kSetBorder)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${e['label']}', style: const TextStyle(fontWeight: FontWeight.w700, color: kSetText)),
                const SizedBox(height: 2),
                Text(
                  [
                    '${e['shopName'] ?? ''}'.trim().isEmpty ? 'الحساب ${e['shopId']}' : '${e['shopName']}',
                    if (e['platform'] != null) _platformAr['${e['platform']}'] ?? '${e['platform']}',
                    _time(e['at']),
                  ].join(' • '),
                  style: const TextStyle(fontSize: 12, color: kSetMuted),
                ),
                if ('${e['detail'] ?? ''}'.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  SelectableText('${e['detail']}', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12.5, color: kSetText)),
                ],
              ]),
            ),
          if (recent.length > shown.length)
            TextButton(onPressed: () => setState(() => _showAllErrors = true), child: Text('عرض الكل (${recent.length})')),
        ],
      ]),
    );
  }

  Widget _chip(IconData icon, String label, String value) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: kSetBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: kSetBorder)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 18, color: kSetNavy),
          const SizedBox(width: 6),
          Text('$label: ', style: const TextStyle(color: kSetMuted)),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
        ]),
      );

  Widget _copyRow(String label, String value) => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 4, 6),
        decoration: BoxDecoration(color: kSetBg, borderRadius: BorderRadius.circular(12), border: Border.all(color: kSetBorder)),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: const TextStyle(fontSize: 12, color: kSetMuted, fontWeight: FontWeight.w600)),
              SelectableText(value, textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.w700, color: kSetText)),
            ]),
          ),
          IconButton(
            tooltip: 'نسخ',
            icon: const Icon(Icons.copy_rounded, size: 20),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: value));
              if (mounted) setToast(context, 'نُسخ: $label');
            },
          ),
        ]),
      );
}

/// مقارنة سريعة بخيارات الاستضافة المجانية، ولماذا بقينا على Cloudflare.
class _HostingCompare extends StatelessWidget {
  const _HostingCompare();

  @override
  Widget build(BuildContext context) => Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 8),
          leading: const Icon(Icons.compare_arrows_rounded, color: _cf),
          title: const Text('خيارات أخرى للاستضافة المجانية', style: TextStyle(fontWeight: FontWeight.w700)),
          children: const [
            _Option(
              name: 'Cloudflare Workers (المستعمل الآن)',
              ok: true,
              text: 'لا ينام أبداً ويرد فوراً، 100 ألف طلب يومياً، بلا بطاقة. مناسب تماماً لويب هوك ميتا.',
            ),
            _Option(
              name: 'Render (الخطة المجانية)',
              ok: false,
              text: 'ينام بعد 15 دقيقة بلا طلبات، ويحتاج قرابة دقيقة ليستيقظ، و750 ساعة شهرياً. '
                  'أول رسالة بعد النوم تتأخر، وميتا قد تعيد إرسالها. لا ننصح به للرسائل.',
            ),
            _Option(
              name: 'خادم خاص (VPS)',
              ok: false,
              text: 'يعمل دائماً لكنه ليس مجانياً غالباً، ويحتاج صيانة وشهادة HTTPS. لا داعي له الآن.',
            ),
          ],
        ),
      );
}

class _Option extends StatelessWidget {
  const _Option({required this.name, required this.ok, required this.text});
  final String name;
  final bool ok;
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(ok ? Icons.check_circle_rounded : Icons.remove_circle_outline_rounded, size: 20, color: ok ? kSetGreen : kSetMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, style: const TextStyle(fontWeight: FontWeight.w700, color: kSetText)),
              Text(text, style: const TextStyle(fontSize: 12.5, color: kSetMuted, height: 1.5)),
            ]),
          ),
        ]),
      );
}
