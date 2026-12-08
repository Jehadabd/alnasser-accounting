// lib/owner/owner_chat/owner_chat_hosting.dart
//
// 👑💬 «الاستضافة والرفع» في رسائل المالك — مثل «استضافة ورفع نسخة متصفح» في النسخ الاحتياطي:
// لكل منصة شرح كامل + زر يجهّز الملفات المطلوبة في «التنزيلات» ويفتح الموقع لتكمل هناك.
//
//   • Hostless (موصى به) أو Suga: المحرك + الواجهة — مجاناً بلا بطاقة ويعملان دائماً، ويبنيان من
//     مستودع GitHub الذي يرفع إليه البرنامج.
//   • فُحصت واستُبعدت (ديسمبر 2026): Render و Northflank (طلبا بطاقة فعلاً على حساب المستخدم)،
//     Hugging Face (Docker صار مدفوعاً)، Koyeb (بطاقة + ينام)، Railway (المجاني ينام / دولار واحد)،
//     Back4app (الحاوية المجانية تتوقف بعد نحو ساعة)، Oracle (بطاقة).
//   • Netlify / Vercel / Firebase: واجهة الآيفون فقط (ملفات ثابتة). المحرك يبقى على Hostless / Suga:
//     هذه المنصات لا تُبقي اتصال واتساب مفتوحاً (ملفات ثابتة أو دوال تنتهي بعد ثوانٍ).
//   • استضافة أخرى (Docker / Node): الحزمة الكاملة مع المفتاح.

import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../widgets/settings_kit.dart';
import 'owner_chat_service.dart';

const _green = Color(0xFF0B6E5F);

class _Guide {
  const _Guide({
    required this.name,
    required this.icon,
    required this.color,
    required this.tagline,
    required this.what,
    this.site,
    this.siteLabel,
    this.terminal = false,
    required this.steps,
    required this.files,
    this.commands = const [],
    this.warn,
    this.fields = const [],
  });
  final String name;
  final IconData icon;
  final Color color;
  final String tagline;
  final String what;
  final String? site;
  final String? siteLabel;
  final bool terminal; // يفتح موجه الأوامر داخل المجلد (Vercel / Firebase)
  final List<String> steps;
  final List<String> files;
  final List<(String, String)> commands;
  final String? warn;

  /// شرح حقول نموذج المنصة: (القسم، اسم الحقل كما يظهر، القيمة، لماذا).
  final List<(String, String, String, String)> fields;
}

const _uiFiles = [
  'index.html — الصفحة',
  'config.js — عنوان المحرك (يكتبه البرنامج)',
  'app.js · app.css — التطبيق',
  'sw.js — الإشعارات والعمل دون إنترنت',
  'manifest.webmanifest + icon-*.png — الاسم والأيقونة على الشاشة الرئيسية',
];

final _guides = <OcPlatform, _Guide>{
  OcPlatform.hostless: const _Guide(
    name: 'Hostless',
    icon: Icons.bolt_rounded,
    color: Color(0xFF2563EB),
    tagline: 'المحرك + الواجهة — موصى به',
    what: 'مجاني بلا بطاقة ولا ينام (الحجم المجاني Small: 0.1 معالج، 256MB). يبني الخادم من مستودعك على GitHub ويعيد البناء مع كل رفع. '
        'منصة جديدة (خططها تبدأ 10 ديسمبر 2026): إن طلبت بطاقة فلا تُدخلها واختر Suga.',
    site: 'https://hostless.cloud',
    siteLabel: 'hostless.cloud',
    steps: [
      'Sign up بحساب GitHub (واسمح له بمستودع alnaser-owner-chat). إن كان عندك تطبيق قديم فاشل فاحذفه أولاً: تطبيقان على رقم واحد يتصارعان.',
      'New app ← املأ النموذج حقلاً حقلاً كما في الجدول أدناه (أسماء الحقول هناك قد تختلف قليلاً؛ المعنى واحد).',
      'Review & create ← راجع البنود الخمسة في آخر الجدول ← Create.',
      'انتظر حتى يعمل (أول بناء 3–8 دقائق) ← انسخ رابط https الخاص بالتطبيق ← الخطوة 5 هنا.',
    ],
    fields: [
      ('1 · Source', 'Git provider', 'GitHub', 'حسابك على GitHub (اسمح لـ Hostless بالمستودع alnaser-owner-chat إن طُلب).'),
      ('1 · Source', 'Repository', 'alnaser-owner-chat', 'المستودع العام الذي رفعه البرنامج في الخطوة 3: كود فقط بلا أسرار.'),
      ('1 · Source', 'Deploy Branch', 'main', 'الفرع الوحيد.'),
      ('1 · Source', 'App Name', '(اتركه فارغاً)', 'Hostless يعطي اسماً تلقائياً (مثل app52) ومنه الرابط ‎https://app52.hostless.app.'),
      ('1 · Source', 'Working Directory', '/', 'اتركه كما هو: الملفات في جذر المستودع.'),
      ('2 · Build', 'Runtime / Framework', '(اتركهما فارغين)', 'اختياريان، للعرض فقط ولا يغيّران البناء.'),
      ('2 · Build', 'Build System', 'Detect automatically (الافتراضي)', 'اتركه: الملف hostless.yaml في المستودع يفرض Docker وحده.'),
      ('2 · Build', 'Build Command', '(فارغ)', 'Dockerfile يحدد كل شيء.'),
      ('2 · More build options', 'Build Context Directory', '(فارغ)', '⚠️ لا تكتب 8080 هنا ولا في أي خانة مسار: لو كتبته يبحث عن ‎8080/Dockerfile فيفشل البناء.'),
      ('2 · More build options', 'Pre-build / Post Build Command', '(فارغان)', 'لا حاجة لهما.'),
      ('2 · More build options', 'Hostless File Path', 'hostless.yaml', 'اتركه كما هو: الملف موجود في المستودع ويضبط البناء والفحص تلقائياً.'),
      ('2 · Build resources', 'Build Resources', '(الافتراضي)', 'موارد البناء فقط (مؤقتة)، ليست حجم الخادم.'),
      ('2 · Runtime', 'Start Command', '(فارغ)', 'Dockerfile يشغّل ‎node server.js.'),
      ('2 · Runtime', 'Size', 'Small (0.1 vCPU, 256 MB)', 'المجاني. يكفي للرسائل والبصمات والصور؛ الفيديو الكبير أبطأ.'),
      ('2 · Instances', 'Instances / Scale up to', '1 · 1', '⚠️ نسخة واحدة فقط: اتصال واتساب واحد لكل رقم.'),
      ('2 · Instances', 'Requests per instance', '(فارغ)', 'لا توسّع: نسخة واحدة دائماً.'),
      ('2 · Storage', 'Disk', 'No disk', 'الجلسة محفوظة مشفّرة في مستودع الحالة على GitHub، لا على قرص.'),
      ('2 · Advanced', 'Environment variables', 'Import .env ← الصق', 'زر «نسخ .env» أدناه ينسخ المتغيرات الثلاثة معاً (ACCESS_KEY و GH_TOKEN و STATE_REPO). أو Add variable ثلاث مرات.'),
      ('2 · Advanced', 'Tracing', '(تخطَّ)', 'اختياري لمراقبة الطلبات؛ لا حاجة له.'),
      ('2 · Advanced', 'Review apps', 'مطفأ (Enable review apps: Off)', '⚠️ يشغّل نسخة ثانية على الرقم نفسه فيطردهما واتساب بالتناوب.'),
      ('2 · Advanced', 'Health checks', 'TCP · 10', 'الافتراضي صحيح: يتأكد أن المنفذ مفتوح ويعيد التشغيل إن توقف.'),
      ('2 · Advanced', 'Custom domains', '(تخطَّ)', 'الرابط المجاني ‎…hostless.app يكفي.'),
      ('3 · Review & create', 'قبل Create تأكد من', 'المستودع · main · 3 متغيرات', 'كل ما عداها على الافتراضي. ثم Create app & deploy. أول بناء 3–8 دقائق؛ «Preparing your app» = لم ينتهِ، «Deployment needs attention» = افتح Deployments ← Logs.'),
    ],
    files: ['لا ترفع شيئاً يدوياً: الخطوة 3 ترفع الكود إلى github.com/حسابك/alnaser-owner-chat'],
  ),
  OcPlatform.suga: const _Guide(
    name: 'Suga',
    icon: Icons.layers_rounded,
    color: Color(0xFF7C3AED),
    tagline: 'المحرك + الواجهة — احتياطي',
    what: 'مجاني بلا بطاقة ويعمل دائماً، لكن موارده أصغر (0.1 معالج، 256MB للحساب كله): يكفي للرسائل والبصمات والصور، '
        'وقد يبطؤ مع الفيديو الكبير.',
    site: 'https://dashboard.suga.app/signup',
    siteLabel: 'dashboard.suga.app',
    steps: [
      'Sign up بحساب GitHub.',
      'New project ← اختر المستودع alnaser-owner-chat (ثبّت تطبيق Suga على GitHub إن طُلب) ← Create project.',
      'في اللوحة (Canvas) اضغط الخدمة ← اضبط الحقول كما في الجدول أدناه.',
      'Apply ← انتظر حتى تعمل ← انسخ الرابط من لوحة الخصائص ← الخطوة 5 هنا.',
    ],
    fields: [
      ('Source', 'Repository / Branch', 'alnaser-owner-chat · main', 'المستودع الذي رفعه البرنامج.'),
      ('Build', 'Build', 'Dockerfile', 'يُبنى من Dockerfile (Node 22 و Git).'),
      ('Networking', 'Port', '8080', 'منفذ الخادم.'),
      ('Environment', 'Environment variables', 'ACCESS_KEY · GH_TOKEN · STATE_REPO', 'بأزرار النسخ أدناه.'),
      ('Scaling', 'Replicas', '1', 'نسخة واحدة فقط: اتصال واتساب واحد لكل رقم.'),
      ('Domain', 'Domain', 'الرابط المولَّد', 'الرابط المجاني يكفي (النطاق الخاص غير متاح في المجاني).'),
    ],
    files: ['لا ترفع شيئاً يدوياً: الخطوة 3 ترفع الكود إلى github.com/حسابك/alnaser-owner-chat'],
  ),
  OcPlatform.netlify: const _Guide(
    name: 'Netlify Drop',
    icon: Icons.cloud_upload_rounded,
    color: Color(0xFF0E9F9A),
    tagline: 'الواجهة فقط — السحب والإفلات',
    what: 'يستضيف واجهة الآيفون على شبكة سريعة مجاناً بلا بطاقة. المحرك يبقى على Hostless أو Suga (يجب أن يعمل أولاً).',
    site: 'https://app.netlify.com/drop',
    siteLabel: 'app.netlify.com/drop',
    steps: [
      'تأكد أن الخطوة ٢ ناجحة (المحرك يعمل): العنوان يُكتب داخل config.js.',
      'اضغط «تجهيز الملفات وفتح الموقع»: يُفتح مجلد owner_chat_netlify وصفحة Netlify Drop.',
      'سجّل الدخول (مجاني).',
      'اسحب المجلد owner_chat_netlify نفسه بالماوس وأفلته داخل الدائرة الكبيرة.',
      'بعد ثوانٍ يظهر رابط مثل https://xxxx.netlify.app. لتغيير الاسم: Site configuration ← Change site name.',
      'الصق الرابط في «رابط الواجهة» أسفل هذه البطاقة ← حفظ وفحص. رمز الآيفون يتحدث وحده.',
      'عند تحديث البرنامج: جهّز المجلد من جديد ← في موقعك على Netlify: Deploys ← اسحب المجلد في المربع.',
    ],
    files: [..._uiFiles, '_headers — منع حفظ sw.js و config.js مؤقتاً'],
  ),
  OcPlatform.vercel: const _Guide(
    name: 'Vercel',
    icon: Icons.change_history_rounded,
    color: Color(0xFF111827),
    tagline: 'الواجهة فقط — بأداة Vercel',
    what: 'شبكة حافة سريعة ومجانية (خطة Hobby للاستخدام الشخصي غير التجاري). الرفع بأمر واحد من موجه الأوامر.',
    site: 'https://vercel.com/signup',
    siteLabel: 'vercel.com',
    terminal: true,
    steps: [
      'Node.js مثبّت مرة واحدة (nodejs.org) — هو نفسه الذي يستخدمه رفع متجر الويب.',
      'تأكد أن الخطوة ٢ ناجحة (المحرك يعمل).',
      'اضغط «تجهيز الملفات وفتح الموقع»: يُفتح المجلد owner_chat_vercel وموجه الأوامر داخله وصفحة Vercel للتسجيل.',
      'نفّذ الأوامر بالترتيب (زر النسخ بجانب كل أمر).',
      'عند vercel --prod أجب: Set up and deploy? ‎Y ← اختر حسابك ← Link to existing project? ‎N ← الاسم alnaser-owner-ui ← المجلد ./ ← Modify settings? ‎N.',
      'انسخ رابط Production (‎…vercel.app) والصقه في «رابط الواجهة» ← حفظ وفحص.',
      'عند التحديث: جهّز المجلد من جديد ونفّذ vercel --prod فقط.',
    ],
    commands: [
      ('① تثبيت أداة Vercel (مرة واحدة)', 'npm install -g vercel'),
      ('② تسجيل الدخول', 'vercel login'),
      ('③ الرفع', 'vercel --prod'),
    ],
    files: [..._uiFiles, 'vercel.json — منع حفظ sw.js و config.js مؤقتاً'],
  ),
  OcPlatform.firebase: const _Guide(
    name: 'Firebase Hosting',
    icon: Icons.local_fire_department_rounded,
    color: Color(0xFFF57C00),
    tagline: 'الواجهة فقط — بأداة Firebase',
    what: 'استضافة Google المجانية للملفات الثابتة، برابط ‎.web.app. الرفع بأمر من موجه الأوامر.',
    site: 'https://console.firebase.google.com',
    siteLabel: 'console.firebase.google.com',
    terminal: true,
    warn: 'لا تستخدم مشروع متجر الويب: الرفع إليه يستبدل موقع المتجر. أنشئ مشروعاً جديداً مثل alnaser-owner-ui.',
    steps: [
      'Node.js مثبّت مرة واحدة (nodejs.org).',
      'في console.firebase.google.com: Add project ← الاسم alnaser-owner-ui ← أكمل (Analytics غير لازم).',
      'تأكد أن الخطوة ٢ ناجحة (المحرك يعمل).',
      'اضغط «تجهيز الملفات وفتح الموقع»: يُفتح المجلد owner_chat_firebase وموجه الأوامر داخله.',
      'نفّذ الأوامر بالترتيب. عند firebase use --add اختر المشروع الجديد واكتب أي اسم مستعار (مثل owner).',
      'الرابط يظهر بعد الرفع: https://اسم-المشروع.web.app ← الصقه في «رابط الواجهة» ← حفظ وفحص.',
      'عند التحديث: جهّز المجلد من جديد ونفّذ firebase deploy --only hosting.',
    ],
    commands: [
      ('① تثبيت أداة Firebase (مرة واحدة)', 'npm install -g firebase-tools'),
      ('② تسجيل الدخول', 'firebase login'),
      ('③ اختيار المشروع', 'firebase use --add'),
      ('④ الرفع', 'firebase deploy --only hosting'),
    ],
    files: [..._uiFiles, 'firebase.json — إعداد الاستضافة (المجلد نفسه هو الموقع)'],
  ),
  OcPlatform.docker: const _Guide(
    name: 'استضافة أخرى',
    icon: Icons.dns_rounded,
    color: Color(0xFF475569),
    tagline: 'المحرك + الواجهة — Docker أو Node.js',
    what: 'لأي خادم يعمل دائماً بـ Node.js 20+ أو Docker، مع https و WebSocket (خادمك الخاص أو أي منصة حاويات).',
    steps: [
      'اضغط «تجهيز الملفات»: يُفتح مجلد owner_chat_docker، وفيه ‎.env بالمفتاح.',
      'ارفع محتوى المجلد إلى الخادم.',
      'Docker: ‎docker build -t owner-chat . ثم ‎docker run -d --restart=always -p 8080:8080 -v owner-chat-data:/app/data owner-chat',
      'أو Node.js مباشرة: ‎npm install --omit=dev ثم ‎node server.js (يحتاج Git وقت التثبيت).',
      'ضع أمامه https (نطاق + شهادة) ثم الصق العنوان في الخطوة ٢ ← فحص.',
    ],
    files: [
      'Dockerfile · package.json · server.js',
      '.env — المفتاح (لا ترسله لأحد)',
      'README.md — الشرح الكامل',
      'public/ — واجهة الآيفون',
    ],
  ),
};

class OwnerChatHosting extends StatefulWidget {
  const OwnerChatHosting({super.key, required this.engineUrl, required this.onChanged, required this.stepBadge});

  /// عنوان المحرك المفحوص (فارغ إن لم يُفحص بعد).
  final String engineUrl;

  /// يُستدعى حين يتغير العنوان أو رابط الواجهة (لتحديث الخطوتين ٢ و ٣).
  final VoidCallback onChanged;
  final Widget stepBadge;

  @override
  State<OwnerChatHosting> createState() => _OwnerChatHostingState();
}

class _OwnerChatHostingState extends State<OwnerChatHosting> {
  OcPlatform _pf = OcPlatform.hostless;
  bool _pushed = false; // رُفع الكود إلى GitHub (يُحفظ)
  final _engine = TextEditingController(); // الخطوة 5: رابط الخادم من الاستضافة
  bool _checking = false;
  String? _checkMsg;
  bool? _checkOk;
  final _ghToken = TextEditingController();
  final _ui = TextEditingController();
  bool _showToken = false;
  bool _deploying = false;
  bool _preparing = false;
  bool _savingUi = false;
  final _log = <String>[];
  String? _error;
  String? _prepared;
  String _login = '';

  @override
  void initState() {
    super.initState();
    OwnerChatService.deleteEnvFile(); // بقايا ملف ‎.env من مرة سابقة
    () async {
      final t = await OwnerChatService.ghToken();
      final lg = await OwnerChatService.ghLogin();
      final ui = await OwnerChatService.uiUrl();
      final pushed = (await SharedPreferences.getInstance()).getBool('owner_chat_gh_pushed') ?? false;
      if (!mounted) return;
      setState(() {
        _pushed = pushed;
        _ghToken.text = t;
        _login = lg;
        _engine.text = widget.engineUrl;
        _ui.text = ui;
      });
    }();
  }

  @override
  void dispose() {
    _ghToken.dispose();
    _engine.dispose();
    _ui.dispose();
    super.dispose();
  }

  Future<void> _open(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) setToast(context, 'افتح: $url');
    }
  }

  /// الخطوة 3: رفع الكود إلى GitHub (المستودعان).
  Future<void> _push() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _deploying = true;
      _error = null;
      _log.clear();
    });
    try {
      await OwnerChatService.deployGithub(_ghToken.text, (m) {
        if (mounted) setState(() => _log.add(m));
      });
      final lg = await OwnerChatService.ghLogin();
      (await SharedPreferences.getInstance()).setBool('owner_chat_gh_pushed', true);
      if (!mounted) return;
      setState(() {
        _login = lg;
        _pushed = true;
        _log.add(widget.engineUrl.isNotEmpty
            ? 'الاستضافة تعيد البناء وحدها خلال دقائق مع هذا التحديث.'
            : 'التالي: الخطوة 4.');
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _deploying = false);
    }
  }

  Future<void> _checkEngine() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _checking = true;
      _checkMsg = null;
    });
    final r = await OwnerChatService.check(_engine.text);
    if (!mounted) return;
    setState(() {
      _checking = false;
      _checkOk = r.ok;
      _checkMsg = r.message;
    });
    widget.onChanged();
  }

  /// معالج الاستضافة من GitHub: لكل خطوة زر يفتح صفحتها، والقيم بأزرار نسخ.
  Widget _gitWizard(_Guide g) {
    final ghDone = _login.isNotEmpty || _ghToken.text.trim().isNotEmpty;
    final ghTokDone = _ghToken.text.trim().startsWith('ghp_') || _ghToken.text.trim().startsWith('github_pat_');
    final live = widget.engineUrl.isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _WizStep(
        n: 1,
        done: ghDone,
        title: 'حساب GitHub',
        text: 'سجّل الدخول (أو أنشئ حساباً مجانياً).',
        link: 'https://github.com/login',
        linkLabel: 'فتح GitHub',
        onLink: _open,
      ),
      _WizStep(
        n: 2,
        done: ghTokDone,
        title: 'رمز GitHub',
        text: 'الصفحة تفتح جاهزة بصلاحية repo ← Expiration: ‎No expiration ← Generate token ← انسخه والصقه هنا.',
        link: 'https://github.com/settings/tokens/new?scopes=repo&description=alnaser-owner-chat',
        linkLabel: 'إنشاء الرمز',
        onLink: _open,
        field: _tokenField(_ghToken, 'ghp_…', _showToken, () => setState(() => _showToken = !_showToken)),
      ),
      _WizStep(
        n: 3,
        done: _pushed,
        title: 'رفع الكود إلى GitHub',
        text: 'ينشئ github.com/حسابك/alnaser-owner-chat (عام، كود فقط) و alnaser-owner-chat-state (خاص، لحالة الخادم) ويرفع الملفات.',
        action: FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: _green),
          onPressed: ghTokDone && !_deploying ? _push : null,
          icon: _deploying
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.cloud_upload_rounded),
          label: Text(_pushed ? 'رفع مرة أخرى (تحديث)' : 'رفع الآن'),
        ),
      ),
      if (_log.isNotEmpty || _error != null) Padding(padding: const EdgeInsetsDirectional.only(start: 42, bottom: 14), child: _logBox()),
      _WizStep(
        n: 4,
        done: live,
        title: 'إنشاء الخادم على ${g.name}',
        text: 'افتح الموقع واتبع الخطوات، والقيم تنسخها من هنا (اسم الزر هناك قد يختلف قليلاً):',
        link: g.site,
        linkLabel: 'فتح ${g.name}',
        onLink: _open,
        action: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (var i = 0; i < g.steps.length; i++) _Num(i + 1, g.steps[i]),
          if (g.fields.isNotEmpty) ...[
            const SizedBox(height: 8),
            _FieldTable(g.fields),
          ],
          const SizedBox(height: 10),
          const Text('القيم للنسخ:', style: TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          _copyRow('REPO', 'رابط المستودع', _login.isEmpty ? '' : OwnerChatService.repoUrl(_login)),
          FutureBuilder<String>(
            future: OwnerChatService.key(),
            builder: (_, s) => _copyRow('ACCESS_KEY', 'مفتاح الدخول', s.data ?? ''),
          ),
          _copyRow('GH_TOKEN', 'رمز GitHub نفسه (لحفظ حالة الخادم)', _ghToken.text.trim()),
          _copyRow('STATE_REPO', 'مستودع الحالة الخاص', _login.isEmpty ? '' : '$_login/${OwnerChatService.stateRepo}'),
          _copyRow('PORT', 'المنفذ', '8080'),
          FutureBuilder<String>(
            future: OwnerChatService.key(),
            builder: (_, s) {
              final env = (s.data ?? '').isEmpty || _ghToken.text.trim().isEmpty || _login.isEmpty
                  ? ''
                  : OwnerChatService.engineEnv(s.data!, _ghToken.text.trim(), _login);
              return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _copyRow('.env', 'المتغيرات الثلاثة نصاً (إن قبلت المنصة اللصق)', env),
                const SizedBox(height: 4),
                FilledButton.icon(
                  onPressed: env.isEmpty ? null : () => _envFile(env),
                  icon: const Icon(Icons.insert_drive_file_rounded),
                  label: const Text('إنشاء ملف .env لزر Import .env'),
                ),
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    'يُنشأ الملف وينسخ مساره. في Hostless اضغط Import .env ← في نافذة اختيار الملف الصق المسار (Ctrl+V) '
                    'في خانة File name ← Open. يُحذف الملف وحده بعد 15 دقيقة (فيه رمز GitHub).',
                    style: TextStyle(color: kSetMuted, fontSize: 12.5),
                  ),
                ),
              ]);
            },
          ),
        ]),
      ),
      _WizStep(
        n: 5,
        done: live,
        title: 'لصق رابط الخادم وفحصه',
        text: live ? 'يعمل: ${widget.engineUrl} — امسح رمز الآيفون في الخطوة ٣ أسفل الشاشة.' : 'الصق رابط https الذي أعطتك إياه ${g.name} ← فحص.',
        last: true,
        field: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: TextField(
                controller: _engine,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.url,
                onSubmitted: (_) => _checkEngine(),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'https://…',
                  hintTextDirection: TextDirection.ltr,
                  prefixIcon: const Icon(Icons.link_rounded, size: 20),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: _green),
              onPressed: _checking ? null : _checkEngine,
              child: _checking
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('فحص'),
            ),
          ]),
          if (_checkMsg != null) ...[
            const SizedBox(height: 8),
            SetBanner(_checkMsg!, kind: _checkOk == true ? SetBannerKind.ok : SetBannerKind.error),
          ],
        ]),
      ),
    ]);
  }

  Widget _tokenField(TextEditingController c, String hint, bool show, VoidCallback toggle) => TextField(
        controller: c,
        obscureText: !show,
        onChanged: (_) => setState(() {}),
        textDirection: TextDirection.ltr,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          isDense: true,
          hintText: hint,
          hintTextDirection: TextDirection.ltr,
          prefixIcon: const Icon(Icons.vpn_key_rounded, size: 20),
          suffixIcon: IconButton(
            tooltip: show ? 'إخفاء' : 'إظهار',
            icon: Icon(show ? Icons.visibility_off_rounded : Icons.visibility_rounded, size: 20),
            onPressed: toggle,
          ),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        ),
      );

  Widget _logBox() => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFFF8FAFC), borderRadius: BorderRadius.circular(12), border: Border.all(color: kSetBorder)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (var i = 0; i < _log.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(
                  i == _log.length - 1 && _deploying ? Icons.more_horiz_rounded : Icons.check_circle_rounded,
                  size: 18,
                  color: i == _log.length - 1 && _deploying ? kSetMuted : kSetGreen,
                ),
                const SizedBox(width: 8),
                Expanded(child: SelectableText(_log[i], style: const TextStyle(height: 1.4))),
              ]),
            ),
          if (_error != null) ...[const SizedBox(height: 6), SetBanner('هنا وقع خطأ: $_error', kind: SetBannerKind.error)],
        ]),
      );

  Future<void> _prepare(_Guide g) async {
    setState(() {
      _preparing = true;
      _error = null;
    });
    try {
      final dir = await OwnerChatService.prepareFolder(_pf);
      if (!mounted) return;
      setState(() => _prepared = dir.path);
      if (!kIsWeb && Platform.isWindows) {
        await Process.run('explorer', [dir.path]);
        if (g.terminal) {
          // نافذة أوامر جديدة داخل المجلد (start يرث مجلد العمل)
          await Process.run('cmd', ['/c', 'start', '', 'cmd', '/k'], workingDirectory: dir.path);
        }
      } else if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        setToast(context, 'جُهّزت الملفات في: ${dir.path} — الرفع أسهل من الحاسبة');
      }
      if (g.site != null) await _open(g.site!);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  Future<void> _saveUi() async {
    FocusScope.of(context).unfocus();
    setState(() => _savingUi = true);
    final err = await OwnerChatService.setUiUrl(_ui.text);
    final ui = await OwnerChatService.uiUrl();
    if (!mounted) return;
    setState(() {
      _savingUi = false;
      _ui.text = ui;
    });
    if (err != null) {
      setToast(context, err, error: true);
    } else {
      setToast(context, ui.isEmpty ? 'الواجهة من المحرك نفسه' : 'حُفظ — رمز الآيفون يشير الآن إلى $ui');
      widget.onChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    final g = _guides[_pf]!;
    return SetCard(
      title: 'الاستضافة والرفع',
      subtitle: 'المحرك يعمل هناك دائماً — حتى والحاسبة مطفأة',
      icon: Icons.cloud_upload_rounded,
      color: _green,
      trailing: widget.stepBadge,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 12),
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (final pf in OcPlatform.values) _platformChip(pf, _guides[pf]!),
        ]),
        const SizedBox(height: 14),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          child: KeyedSubtree(key: ValueKey(_pf), child: _guidePane(g)),
        ),
        const SizedBox(height: 14),
        const _Excluded(),
      ]),
    );
  }

  Widget _platformChip(OcPlatform pf, _Guide g) {
    final on = pf == _pf;
    return Semantics(
      selected: on,
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: _deploying || _preparing ? null : () => setState(() {
              _pf = pf;
              _error = null;
              _prepared = null;
            }),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 172,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: on ? g.color.withValues(alpha: 0.08) : Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: on ? g.color : kSetBorder, width: on ? 1.6 : 1),
          ),
          child: Row(children: [
            Icon(g.icon, color: g.color, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(g.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                Text(pf.runsEngine ? 'المحرك + الواجهة' : 'الواجهة فقط',
                    style: TextStyle(fontSize: 11.5, color: pf.runsEngine ? kSetGreen : kSetMuted, fontWeight: FontWeight.w600)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _guidePane(_Guide g) {
    final needsEngine = !_pf.runsEngine && widget.engineUrl.isEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Text(g.name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(color: g.color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
          child: Text(g.tagline, style: TextStyle(fontSize: 12, color: g.color, fontWeight: FontWeight.w700)),
        ),
      ]),
      const SizedBox(height: 6),
      Text(g.what, style: const TextStyle(color: kSetMuted, height: 1.6)),
      if (!_pf.runsEngine) ...[
        const SizedBox(height: 8),
        const SetBanner(
          'هذه المنصة تستضيف واجهة الآيفون فقط. محرك واتساب لا يعمل عليها لأنها لا تُبقي اتصالاً مفتوحاً، '
          'فيبقى المحرك على Hostless أو Suga والواجهة هنا تتصل به.',
          kind: SetBannerKind.warn,
        ),
      ],
      if (g.warn != null) ...[const SizedBox(height: 8), SetBanner(g.warn!, kind: SetBannerKind.warn)],
      const SizedBox(height: 12),
      if (_pf.fromGithub) _gitWizard(g) else ...[
        _Section('الخطوات', [for (var i = 0; i < g.steps.length; i++) _Num(i + 1, g.steps[i])]),
        if (g.commands.isNotEmpty) ...[
          const SizedBox(height: 10),
          _Section('الأوامر (في موجه الأوامر داخل المجلد)', [for (final c in g.commands) _Cmd(c.$1, c.$2)]),
        ],
        const SizedBox(height: 10),
        _Section('الملفات التي تُرفع (يجهّزها الزر)', [for (final f in g.files) _Bullet(f)]),
        const SizedBox(height: 12),
        Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: _green, padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14)),
            onPressed: _preparing || needsEngine ? null : () => _prepare(g),
            icon: _preparing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.folder_zip_rounded),
            label: Text(g.site == null ? 'تجهيز الملفات' : 'تجهيز الملفات وفتح الموقع'),
          ),
          if (_pf == OcPlatform.docker)
            OutlinedButton.icon(
              onPressed: _preparing ? null : _saveZip,
              icon: const Icon(Icons.archive_rounded),
              label: const Text('أو ملف ZIP واحد'),
            ),
          if (g.siteLabel != null)
            TextButton.icon(
              onPressed: () => _open(g.site!),
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              label: Text(g.siteLabel!),
            ),
        ]),
        if (needsEngine) ...[
          const SizedBox(height: 8),
          const SetBanner('شغّل المحرك أولاً (Hostless أو Suga) حتى تنجح الخطوة ٢ — الواجهة تحتاج عنوانه.', kind: SetBannerKind.info),
        ],
        if (_prepared != null) ...[
          const SizedBox(height: 10),
          SetBanner('جُهّز المجلد: $_prepared', kind: SetBannerKind.ok),
        ],
        if (_error != null) ...[const SizedBox(height: 10), SetBanner('هنا وقع خطأ: $_error', kind: SetBannerKind.error)],
        if (!_pf.runsEngine) ...[const SizedBox(height: 14), _uiUrlField(g)],
      ],
    ]);
  }

  Future<void> _envFile(String env) async {
    try {
      final f = await OwnerChatService.writeEnvFile(env);
      await Clipboard.setData(ClipboardData(text: f.path));
      if (!kIsWeb && Platform.isWindows) await Process.run('explorer', ['/select,', f.path]);
      if (mounted) setToast(context, 'أُنشئ الملف ونُسخ مساره — الصقه في نافذة Import .env');
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذّر إنشاء ملف .env: $e');
    }
  }

  Future<void> _saveZip() async {
    setState(() => _preparing = true);
    try {
      final f = await OwnerChatService.saveZip();
      if (!mounted) return;
      setState(() => _prepared = f.path);
      if (!kIsWeb && Platform.isWindows) {
        await Process.run('explorer', ['/select,', f.path]);
      } else {
        await Share.shareXFiles([XFile(f.path)], text: 'حزمة خادم «رسائل المالك»');
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  Widget _uiUrlField(_Guide g) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFFF8FAFC), borderRadius: BorderRadius.circular(12), border: Border.all(color: kSetBorder)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('رابط الواجهة على ${g.name}', style: const TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          const Text('بعد الرفع الصق رابط موقعك هنا: رمز الآيفون يفتح الواجهة منه، وهي تتصل بالمحرك. اتركه فارغاً لفتحها من المحرك نفسه.',
              style: TextStyle(color: kSetMuted, fontSize: 12.5, height: 1.5)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _ui,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.url,
                onSubmitted: (_) => _saveUi(),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'https://my-owner.netlify.app',
                  hintTextDirection: TextDirection.ltr,
                  prefixIcon: const Icon(Icons.public_rounded),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: _green),
              onPressed: _savingUi ? null : _saveUi,
              child: _savingUi
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('حفظ وفحص'),
            ),
          ]),
        ]),
      );

  Widget _copyRow(String label, String hint, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(children: [
          SizedBox(width: 110, child: Text(label, textDirection: TextDirection.ltr, style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700))),
          Expanded(child: Text(hint, style: const TextStyle(color: kSetMuted, fontSize: 12.5))),
          OutlinedButton.icon(
            onPressed: value.isEmpty
                ? null
                : () async {
                    await Clipboard.setData(ClipboardData(text: value));
                    if (mounted) setToast(context, 'نُسخ $label');
                  },
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: const Text('نسخ'),
          ),
        ]),
      );
}

/// جدول حقول نموذج المنصة: الحقل كما يظهر هناك، وما تضعه فيه، ولماذا.
class _FieldTable extends StatelessWidget {
  const _FieldTable(this.rows);
  final List<(String, String, String, String)> rows;

  @override
  Widget build(BuildContext context) {
    final out = <Widget>[];
    String? section;
    for (final r in rows) {
      if (r.$1 != section) {
        section = r.$1;
        out.add(Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 4),
          child: Text(section, textDirection: TextDirection.ltr, textAlign: TextAlign.right,
              style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF2563EB), fontSize: 13)),
        ));
      }
      out.add(Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: const Color(0xFFF8FAFC), borderRadius: BorderRadius.circular(10), border: Border.all(color: kSetBorder)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(r.$2, textDirection: TextDirection.ltr, style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700, fontSize: 13)),
            const Icon(Icons.arrow_forward_rounded, size: 14, color: kSetMuted), // في RTL تشير يساراً: الحقل ← القيمة
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(color: kSetGreen.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
              child: SelectableText(r.$3, style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF065F46), fontSize: 13)),
            ),
          ]),
          const SizedBox(height: 4),
          Text(r.$4, style: const TextStyle(color: kSetMuted, fontSize: 12.5, height: 1.45)),
        ]),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: out);
  }
}

/// خطوة في المعالج: رقم (✓ عند اكتمالها) + شرح + زر يفتح صفحتها + حقل أو زر تنفيذ.
class _WizStep extends StatelessWidget {
  const _WizStep({
    required this.n,
    required this.done,
    required this.title,
    required this.text,
    this.link,
    this.linkLabel,
    this.onLink,
    this.field,
    this.action,
    this.last = false,
  });
  final int n;
  final bool done;
  final String title;
  final String text;
  final String? link;
  final String? linkLabel;
  final Future<void> Function(String)? onLink;
  final Widget? field;
  final Widget? action;
  final bool last;

  @override
  Widget build(BuildContext context) => IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Column(children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: done ? kSetGreen : _green.withValues(alpha: 0.12), shape: BoxShape.circle),
              child: done
                  ? const Icon(Icons.check_rounded, size: 18, color: Colors.white)
                  : Text('$n', style: const TextStyle(fontWeight: FontWeight.w800, color: _green)),
            ),
            if (!last) Expanded(child: Container(width: 2, margin: const EdgeInsets.symmetric(vertical: 4), color: kSetBorder)),
          ]),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
                  if (link != null)
                    TextButton.icon(
                      onPressed: () => onLink?.call(link!),
                      icon: const Icon(Icons.open_in_new_rounded, size: 16),
                      label: Text(linkLabel ?? 'فتح'),
                    ),
                ]),
                Text(text, style: const TextStyle(color: kSetMuted, height: 1.55, fontSize: 13.5)),
                if (field != null) ...[const SizedBox(height: 8), field!],
                if (action != null) ...[const SizedBox(height: 10), Align(alignment: AlignmentDirectional.centerStart, child: action!)],
              ]),
            ),
          ),
        ]),
      );
}

/// منصات فُحصت (ديسمبر 2026) ولا تناسب: لماذا، حتى لا يُعاد تجريبها.
class _Excluded extends StatelessWidget {
  const _Excluded();
  @override
  Widget build(BuildContext context) => const ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.only(bottom: 8),
        title: Text('منصات فُحصت ولا تناسب', style: TextStyle(fontWeight: FontWeight.w700, color: kSetMuted, fontSize: 14)),
        children: [
          _Bullet('Hugging Face — منذ يوليو 2026 تشغيل Docker يحتاج اشتراك PRO مدفوعاً.'),
          _Bullet('Northflank — يطلب بطاقة دفع لإنشاء رمز API وحتى للمشروع المجاني.'),
          _Bullet('Render — طلب بطاقة عند النشر (رغم أن خطته المجانية تُعلن بلا بطاقة).'),
          _Bullet('Back4app — بلا بطاقة، لكن الحاوية المجانية تتوقف بعد نحو ساعة: للتجربة فقط.'),
          _Bullet('Koyeb — يطلب بطاقة، والخادم المجاني ينام بعد ساعة بلا زيارات ولا يمكن تعطيل ذلك.'),
          _Bullet('Railway — بلا بطاقة، لكن المجاني دولار واحد شهرياً وخدماته تنام؛ التشغيل الدائم بخطة 5\$ شهرياً (التجربة الأولى 30 يوماً فقط).'),
          _Bullet('Oracle Cloud — يطلب بطاقة.'),
          _Bullet('Netlify / Vercel / Firebase — للواجهة فقط: لا تُبقي اتصال واتساب مفتوحاً.'),
        ],
      );
}

class _Section extends StatelessWidget {
  const _Section(this.title, this.children);
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
        const SizedBox(height: 6),
        ...children,
      ]);
}

class _Num extends StatelessWidget {
  const _Num(this.n, this.text);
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
          Expanded(child: SelectableText(text, style: const TextStyle(height: 1.55))),
        ]),
      );
}

class _Bullet extends StatelessWidget {
  const _Bullet(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Padding(padding: EdgeInsetsDirectional.only(end: 8, top: 2), child: Icon(Icons.description_outlined, size: 16, color: kSetMuted)),
          Expanded(child: Text(text, style: const TextStyle(height: 1.45, fontSize: 13.5))),
        ]),
      );
}

class _Cmd extends StatelessWidget {
  const _Cmd(this.label, this.cmd);
  final String label;
  final String cmd;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(label, style: const TextStyle(fontSize: 12.5, color: kSetMuted)),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 4, 4),
            decoration: BoxDecoration(color: const Color(0xFF0F172A), borderRadius: BorderRadius.circular(10)),
            child: Row(children: [
              Expanded(
                child: Text(cmd,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontFamily: 'monospace', color: Color(0xFFE2E8F0), fontSize: 13.5)),
              ),
              IconButton(
                tooltip: 'نسخ',
                icon: const Icon(Icons.copy_rounded, color: Color(0xFF94A3B8), size: 18),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: cmd));
                  if (context.mounted) setToast(context, 'نُسخ: $cmd');
                },
              ),
            ]),
          ),
        ]),
      );
}
