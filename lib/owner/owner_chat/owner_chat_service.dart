// lib/owner/owner_chat/owner_chat_service.dart
//
// 👑💬 «رسائل المالك»: رقم واتساب للأعمال على الآيفون كتطبيق ثالث (ميزة حساب المالك فقط).
// المحرك على Hostless أو Suga (مجاناً بلا بطاقة، من مستودع GitHub)، والواجهة عليه أو على Netlify / Vercel / Firebase.
//
// برنامج الناصر هنا «ناشر» فقط:
//   • يولّد مفتاح الدخول (عشوائي، في التخزين الآمن — لا يُشحن مع البرنامج ولا يُكتب في الملاحظات).
//   • يحفظ حزمة الخادم (assets/owner_chat + ‎.env فيه المفتاح) لرفعها إلى استضافة مجانية.
//   • يفحص عنوان الخادم ويعرض رابط الآيفون ورمزه.
// المحادثات نفسها لا تمر بالبرنامج ولا تُحفظ فيه، ولا علاقة لها بأي دين أو معاملة.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum OwnerChatCheck { ok, badKey, notOurServer, unreachable, notHttps }

class OwnerChatCheckResult {
  const OwnerChatCheckResult(this.state, this.message, {this.version});
  final OwnerChatCheck state;
  final String message;
  final String? version;
  bool get ok => state == OwnerChatCheck.ok;
}

/// حساب على الخادم كما تراه إدارة المالك.
class OwnerChatAccount {
  const OwnerChatAccount({required this.id, this.me, required this.at, this.linked, this.devices = 0});
  final String id;
  final String? me; // رقم واتساب المربوط (null = لم يُربط)
  final DateTime at;
  final bool? linked; // null = عمليته لم ترد الآن
  final int devices;

  factory OwnerChatAccount.fromJson(Map<String, dynamic> j) => OwnerChatAccount(
        id: '${j['id']}',
        me: (j['me'] as String?)?.isEmpty ?? true ? null : j['me'] as String,
        at: DateTime.fromMillisecondsSinceEpoch((j['at'] as num?)?.toInt() ?? 0),
        linked: j['linked'] as bool?,
        devices: (j['devices'] as num?)?.toInt() ?? 0,
      );
}

class OwnerChatAccounts {
  const OwnerChatAccounts({required this.max, this.mainMe, required this.list, this.unlinkedHours = 1});
  final int max;
  final String? mainMe;
  final List<OwnerChatAccount> list;
  final num unlinkedHours;

  /// الحسابات المستعملة من الحد، والرئيسي منها.
  int get used => list.length + 1;

  factory OwnerChatAccounts.fromJson(Map<String, dynamic> j) => OwnerChatAccounts(
        max: (j['max'] as num?)?.toInt() ?? 3,
        mainMe: (j['main'] as Map?)?['me'] as String?,
        unlinkedHours: (j['unlinkedHours'] as num?) ?? 1,
        list: [for (final a in (j['accounts'] as List? ?? const [])) OwnerChatAccount.fromJson((a as Map).cast<String, dynamic>())],
      );
}

class OwnerChatService {
  OwnerChatService._();

  static const _secure = FlutterSecureStorage();
  static const _kKey = 'owner_chat_key';
  static const _kUrl = 'owner_chat_url';
  static const _kOkUrl = 'owner_chat_ok_url';
  static const _kUiUrl = 'owner_chat_ui_url';

  /// ملفات الخادم وتطبيق الويب كما في assets/owner_chat (يجب أن تطابق pubspec.yaml).
  static const files = [
    'gateway.js', // البوابة: حساب مستقل لكل رقم واتساب، يُنشأ بدعوة من هذه الشاشة
    'server.js',
    'package.json',
    'Dockerfile',
    'hostless.yaml', // إعداد بناء Hostless: يطبَّق وحده عند كل رفع (Docker + فحص TCP)
    'README.md',
    'public/index.html',
    'public/app.js',
    'public/app.css',
    'public/sw.js',
    'public/manifest.webmanifest',
    'public/config.js', // عنوان المحرك (فارغ = الخادم نفسه)
    'public/icons.json', // الأيقونات نصاً: يقدّمها الخادم كصور (بعض الاستضافات ترفض الملفات الثنائية)
  ];

  /// ملفات واجهة الآيفون وحدها (للاستضافات الثابتة: Netlify / Vercel / Firebase).
  static const uiFiles = [
    'index.html',
    'app.js',
    'app.css',
    'sw.js',
    'manifest.webmanifest',
  ];

  // ───────────── المفتاح ─────────────

  static String _newKey() {
    const abc = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789';
    final r = Random.secure();
    return List.generate(32, (_) => abc[r.nextInt(abc.length)]).join();
  }

  static Future<String> key() async {
    var k = await _secure.read(key: _kKey);
    if (k == null || k.length < 24) {
      k = _newKey();
      await _secure.write(key: _kKey, value: k);
    }
    return k;
  }

  /// مفتاح جديد: الخادم القديم والرابط القديم يتوقفان حتى تُرفع الحزمة الجديدة.
  static Future<String> rotateKey() async {
    final k = _newKey();
    await _secure.write(key: _kKey, value: k);
    await (await SharedPreferences.getInstance()).remove(_kOkUrl);
    return k;
  }

  // ───────────── العنوان ─────────────

  static Future<String> url() async => (await SharedPreferences.getInstance()).getString(_kUrl) ?? '';

  /// آخر عنوان نجح فحصه بالمفتاح الحالي (يظهر رابط الآيفون بعده).
  static Future<String> verifiedUrl() async => (await SharedPreferences.getInstance()).getString(_kOkUrl) ?? '';

  /// يقبل «example.com» أو «https://example.com/أي/مسار» ويعيد الأصل فقط.
  @visibleForTesting
  static String? normalizeUrl(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    if (!s.contains('://')) s = 'https://$s';
    final u = Uri.tryParse(s);
    if (u == null || u.host.isEmpty || !(u.scheme == 'https' || u.scheme == 'http')) return null;
    return u.hasPort && !((u.scheme == 'https' && u.port == 443) || (u.scheme == 'http' && u.port == 80))
        ? '${u.scheme}://${u.host}:${u.port}'
        : '${u.scheme}://${u.host}';
  }

  static bool _isLocal(String host) =>
      host == 'localhost' || host == '127.0.0.1' || host.startsWith('192.168.') || host.startsWith('10.');

  /// رابط الحساب الرئيسي (فيه مفتاح المالك نفسه) — لأجهزة المالك فقط، لا يُرسل لأحد.
  static String iphoneLink(String base, String key) => '$base/#k=${Uri.encodeComponent(key)}';

  /// دعوة لجهاز واحد: «exp.nonce.sig» موقّعة بمفتاح الخادم (HMAC-SHA256)، صالحة [ttl].
  /// لا تكشف أي حساب: تفتح الموقع فارغاً، ويُربط واتساب عليه كأول مرة. إن رُبط رقم له حساب
  /// على الخادم، ينضم الجهاز إلى ذلك الحساب بمحادثاته (كواتساب).
  static String invite(String key, {Duration ttl = const Duration(minutes: 30), DateTime? now, String? nonce}) {
    final exp = (now ?? DateTime.now()).add(ttl).millisecondsSinceEpoch ~/ 1000;
    final n = nonce ?? List.generate(12, (_) => Random.secure().nextInt(256)).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final sig = base64Url.encode(Hmac(sha256, utf8.encode(key)).convert(utf8.encode('$exp.$n')).bytes).replaceAll('=', '');
    return '$exp.$n.$sig';
  }

  static String inviteLink(String base, String invite) => '$base/#i=$invite';

  // ───────────── إدارة الحسابات (المالك فقط، بمفتاح الدخول) ─────────────

  /// قائمة الحسابات على الخادم. null = الخادم نسخة قديمة بلا إدارة حسابات (حدّثه).
  static Future<OwnerChatAccounts?> accounts() async {
    final base = await verifiedUrl();
    if (base.isEmpty) return null;
    final r = await http.get(Uri.parse('$base/api/admin/accounts'), headers: {'x-key': await key()}).timeout(const Duration(seconds: 20));
    if (r.statusCode == 404) return null;
    if (r.statusCode == 401) throw const OwnerChatDeployException('المفتاح هنا لا يطابق ACCESS_KEY في الاستضافة');
    if (r.statusCode != 200) throw OwnerChatDeployException('تعذّر جلب الحسابات (${r.statusCode})');
    return OwnerChatAccounts.fromJson((jsonDecode(r.body) as Map).cast<String, dynamic>());
  }

  /// يحذف حساباً من الخادم (يفك ربط رقمه أولاً). الحساب الرئيسي لا يُحذف.
  static Future<void> deleteAccount(String id) async {
    final base = await verifiedUrl();
    if (base.isEmpty) throw const OwnerChatDeployException('افحص عنوان الخادم أولاً');
    final r = await http
        .delete(Uri.parse('$base/api/admin/account?id=${Uri.encodeQueryComponent(id)}'), headers: {'x-key': await key()})
        .timeout(const Duration(seconds: 40));
    if (r.statusCode != 200 && r.statusCode != 404) throw OwnerChatDeployException('تعذّر حذف الحساب (${r.statusCode})');
  }

  static Future<OwnerChatCheckResult> check(String raw) async {
    final base = normalizeUrl(raw);
    if (base == null) return const OwnerChatCheckResult(OwnerChatCheck.unreachable, 'العنوان غير صحيح');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kUrl, base);
    final uri = Uri.parse(base);
    if (uri.scheme != 'https' && !_isLocal(uri.host)) {
      return const OwnerChatCheckResult(OwnerChatCheck.notHttps,
          'العنوان يجب أن يبدأ بـ https — بدونه لا تعمل الإشعارات ولا الميكروفون في الآيفون');
    }
    try {
      final ping = await http.get(Uri.parse('$base/ping')).timeout(const Duration(seconds: 12));
      final j = jsonDecode(ping.body);
      if (j is! Map || j['app'] != 'owner-chat') {
        return const OwnerChatCheckResult(OwnerChatCheck.notOurServer, 'العنوان يرد، لكنه ليس خادم «رسائل المالك»');
      }
      if (j['error'] == 'no-key') {
        await prefs.remove(_kOkUrl);
        return const OwnerChatCheckResult(OwnerChatCheck.badKey,
            'الخادم يعمل لكن متغير ACCESS_KEY غير موضوع في الاستضافة — اضغط «نسخ .env» والصقه في متغيرات البيئة (Import .env) ثم أعد النشر');
      }
      final k = await key();
      final auth = await http.get(Uri.parse('$base/api/vapid'), headers: {'x-key': k}).timeout(const Duration(seconds: 12));
      if (auth.statusCode == 401) {
        await prefs.remove(_kOkUrl);
        return const OwnerChatCheckResult(OwnerChatCheck.badKey,
            'الخادم يعمل لكن بمفتاح مختلف — احفظ الحزمة من جديد وارفعها (أو ضع ACCESS_KEY الحالي في الاستضافة)');
      }
      if (auth.statusCode != 200) {
        return OwnerChatCheckResult(OwnerChatCheck.unreachable, 'رد غير متوقع من الخادم (${auth.statusCode})');
      }
      await prefs.setString(_kOkUrl, base);
      return OwnerChatCheckResult(OwnerChatCheck.ok, 'الخادم يعمل والمفتاح صحيح', version: '${j['v'] ?? ''}');
    } catch (e) {
      return OwnerChatCheckResult(OwnerChatCheck.unreachable, 'لا يرد الخادم على هذا العنوان (${e.runtimeType})');
    }
  }

  // ───────────── الحزمة ─────────────

  /// يبني ZIP: ملفات الخادم + ‎.env (ACCESS_KEY). يعيد البايتات.
  static Future<List<int>> buildZip() async {
    final a = Archive();
    for (final f in files) {
      final data = await rootBundle.load('assets/owner_chat/$f');
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      a.addFile(ArchiveFile(f, bytes.length, bytes));
    }
    final env = utf8.encode('ACCESS_KEY=${await key()}\n');
    a.addFile(ArchiveFile('.env', env.length, env));
    final out = ZipEncoder().encode(a);
    if (out == null || out.isEmpty) throw StateError('zip_failed');
    return out;
  }

  /// يحفظ الحزمة في «التنزيلات» (ويندوز) أو مجلد البرنامج، ويعيد المسار.
  static Future<File> saveZip() async {
    final bytes = await buildZip();
    Directory? dir;
    if (!kIsWeb && Platform.isWindows) {
      final home = Platform.environment['USERPROFILE'];
      if (home != null) {
        final d = Directory(p.join(home, 'Downloads'));
        if (await d.exists()) dir = d;
      }
    }
    if (dir == null) {
      try {
        dir = await getDownloadsDirectory();
      } catch (_) {}
    }
    dir ??= await getApplicationDocumentsDirectory();
    final f = File(p.join(dir.path, 'owner_chat_server.zip'));
    await f.writeAsBytes(bytes, flush: true);
    return f;
  }

  // ───────────── GitHub ← استضافة تبني من المستودع (Hostless / Suga) ─────────────
  // البرنامج يرفع الكود إلى مستودع GitHub عام (لا أسرار فيه) وينشئ مستودعاً خاصاً لحالة الخادم.
  // الاستضافة تبني من المستودع (Dockerfile) وتعيد البناء مع كل رفع.
  // (Render / Northflank / Hugging Face / Koyeb طلبت بطاقة أو صارت مدفوعة — ديسمبر 2026.)

  static const _gh = 'https://api.github.com';
  static const codeRepo = 'alnaser-owner-chat';
  static const stateRepo = 'alnaser-owner-chat-state';
  static const _kGhToken = 'owner_chat_gh_token';
  static const _kGhLogin = 'owner_chat_gh_login';

  static Future<String> ghToken() async => await _secure.read(key: _kGhToken) ?? '';
  static Future<String> ghLogin() async => (await SharedPreferences.getInstance()).getString(_kGhLogin) ?? '';

  static String repoUrl(String login) => 'https://github.com/$login/$codeRepo';

  /// متغيرات خادم المحرك بصيغة ‎.env (للصقها دفعة واحدة في «Import .env» على المنصة).
  /// لا تُحفظ في أي ملف: تُنسخ إلى الحافظة فقط لأن فيها رمز GitHub.
  static String engineEnv(String accessKey, String ghToken, String login) =>
      'ACCESS_KEY=$accessKey\nGH_TOKEN=$ghToken\nSTATE_REPO=$login/$stateRepo\n';

  /// ملف ‎.env مؤقت لزر «Import .env» (يطلب ملفاً لا نصاً).
  /// في مجلد المؤقتات لا على سطح المكتب، ويُحذف وحده بعد 15 دقيقة وعند فتح الشاشة التالية
  /// لأن فيه رمز GitHub.
  static File get envFile => File(p.join(Directory.systemTemp.path, 'alnaser-owner-chat', 'owner-chat.env'));

  static Future<File> writeEnvFile(String content) async {
    final f = envFile;
    await f.parent.create(recursive: true);
    await f.writeAsString(content, flush: true);
    Future.delayed(const Duration(minutes: 15), deleteEnvFile);
    return f;
  }

  static Future<void> deleteEnvFile() async {
    try {
      if (await envFile.exists()) await envFile.delete();
    } catch (_) {}
  }

  static Map<String, String> _ghH(String t) => {
        'authorization': 'Bearer $t',
        'accept': 'application/vnd.github+json',
        'x-github-api-version': '2022-11-28',
        'user-agent': 'alnaser-accounting',
      };

  static String _ghErr(http.Response r) {
    final blocked = ghBlockedMessage(r.statusCode, r.body);
    if (blocked != null) return blocked;
    try {
      final j = jsonDecode(r.body);
      if (j is Map && j['message'] != null) return '${r.statusCode}: ${j['message']}';
    } catch (_) {}
    return '${r.statusCode}';
  }

  /// مُهَل إعادة المحاولة مع GitHub عند انقطاع الاتصال أو خطأ مؤقت في خوادمه.
  static const ghRetryDelays = [Duration(seconds: 2), Duration(seconds: 5), Duration(seconds: 10)];

  /// هل يستحق رد GitHub إعادة المحاولة فوراً؟ (أعطال خوادمه فقط). الحظر المؤقت لكثرة الطلبات
  /// لا يُعاد فيه: الإعادة السريعة تطيل الحظر.
  @visibleForTesting
  static bool ghRetryable(int status, String body) => status >= 500;

  /// رسالة عربية عند حظر GitHub المؤقت لكثرة الطلبات (secondary rate limit / 429)، وإلا null.
  @visibleForTesting
  static String? ghBlockedMessage(int status, String body) {
    final b = body.toLowerCase();
    if (status == 429 || (status == 403 && (b.contains('secondary rate limit') || b.contains('rate limit exceeded')))) {
      return 'أوقف GitHub الرفع مؤقتاً بسبب كثرة الطلبات خلال وقت قصير. انتظر نحو ساعة دون الضغط على «رفع»، '
          'فكل ضغطة أثناء الحظر تطيله، ثم ارفع مرة واحدة';
    }
    return null;
  }

  static Future<Map<String, dynamic>> _ghJson(String method, String path, String token, [Object? body]) async {
    final uri = Uri.parse('$_gh$path');
    final h = {..._ghH(token), 'content-type': 'application/json'};
    final b = body == null ? null : jsonEncode(body);
    Object? lastNet;
    for (var attempt = 0;; attempt++) {
      http.Response r;
      try {
        r = await (switch (method) {
          'GET' => http.get(uri, headers: h),
          'PATCH' => http.patch(uri, headers: h, body: b),
          _ => http.post(uri, headers: h, body: b),
        })
            .timeout(const Duration(seconds: 60));
      } on Exception catch (e) {
        // انقطاع الاتصال قبل وصول الرد (ClientException / SocketException / مهلة): نعيد المحاولة.
        // إنشاء blob/tree بالمحتوى نفسه يعطي المعرّف نفسه، فالإعادة آمنة.
        lastNet = e;
        if (attempt >= ghRetryDelays.length) {
          throw OwnerChatDeployException('انقطع الاتصال بـ GitHub أثناء الرفع (حاولنا ${attempt + 1} مرات). '
              'تأكد من الإنترنت ثم اضغط «رفع مرة أخرى» — ما رُفع يبقى ولا يُعاد. ($lastNet)');
        }
        await Future<void>.delayed(ghRetryDelays[attempt]);
        continue;
      }
      if (r.statusCode >= 300) {
        if (ghRetryable(r.statusCode, r.body) && attempt < ghRetryDelays.length) {
          await Future<void>.delayed(ghRetryDelays[attempt]);
          continue;
        }
        throw OwnerChatDeployException('GitHub $method $path (${_ghErr(r)})');
      }
      return r.body.isEmpty ? <String, dynamic>{} : (jsonDecode(r.body) as Map).cast<String, dynamic>();
    }
  }

  /// معرّف الملف كما يحسبه git — لمقارنة ما على GitHub فلا يُرفع إلا ما تغيّر.
  static String gitBlobSha(List<int> bytes) =>
      sha1.convert([...utf8.encode('blob ${bytes.length}'), 0, ...bytes]).toString();

  /// ملفات المستودع العام: الخادم + الواجهة (لا أسرار).
  static Future<Map<String, List<int>>> _repoFiles() async {
    final out = <String, List<int>>{};
    for (final f in files) {
      out[f] = await _asset(f);
    }
    return out;
  }

  /// يرفع الكود إلى GitHub ويعيد رابط المستودع. [step] لعرض التقدم.
  static Future<String> deployGithub(String token, void Function(String) step) async {
    token = token.trim();
    if (!RegExp(r'^(ghp_|github_pat_)').hasMatch(token)) {
      throw const OwnerChatDeployException('رمز GitHub يبدأ بـ ghp_ — أنشئه من Settings ← Developer settings ← Tokens (classic)');
    }
    await _secure.write(key: _kGhToken, value: token);

    step('التحقق من حساب GitHub…');
    final me = await http.get(Uri.parse('$_gh/user'), headers: _ghH(token)).timeout(const Duration(seconds: 30));
    if (me.statusCode == 401) throw const OwnerChatDeployException('رمز GitHub غير صحيح أو منتهٍ');
    if (me.statusCode != 200) throw OwnerChatDeployException('تعذّر التحقق من الحساب (${_ghErr(me)})');
    final scopes = me.headers['x-oauth-scopes'];
    if (scopes != null && !scopes.split(',').map((e) => e.trim()).contains('repo')) {
      throw const OwnerChatDeployException('الرمز بلا صلاحية repo — أنشئ رمزاً (classic) وضع علامة على repo');
    }
    final login = (jsonDecode(me.body) as Map)['login'] as String;
    await (await SharedPreferences.getInstance()).setString(_kGhLogin, login);

    step('تجهيز المستودعين: $login/$codeRepo (عام، كود فقط) و $login/$stateRepo (خاص، حالة الخادم)…');
    for (final body in [
      {'name': codeRepo, 'private': false, 'auto_init': true, 'description': 'رسائل المالك — برنامج الناصر (لا أسرار هنا)'},
      {'name': stateRepo, 'private': true, 'auto_init': true, 'description': 'حالة خادم رسائل المالك (مشفّرة)'},
    ]) {
      // موجود؟ لا نطلب الإنشاء أصلاً: كل طلب إنشاء يُحسب على حد GitHub حتى لو رُفض
      final exists = await http
          .get(Uri.parse('$_gh/repos/$login/${body['name']}'), headers: _ghH(token))
          .timeout(const Duration(seconds: 30));
      if (exists.statusCode == 200) continue;
      final blocked = ghBlockedMessage(exists.statusCode, exists.body);
      if (blocked != null) throw OwnerChatDeployException(blocked);
      final r = await http
          .post(Uri.parse('$_gh/user/repos'), headers: {..._ghH(token), 'content-type': 'application/json'}, body: jsonEncode(body))
          .timeout(const Duration(seconds: 60));
      if (r.statusCode != 201 && r.statusCode != 422) {
        throw OwnerChatDeployException('تعذّر إنشاء ${body['name']} (${_ghErr(r)})');
      }
    }

    step('رفع الملفات إلى GitHub…');
    final repo = '/repos/$login/$codeRepo';
    String? parent;
    for (var i = 0; i < 5 && parent == null; i++) {
      try {
        parent = ((await _ghJson('GET', '$repo/git/ref/heads/main', token))['object'] as Map)['sha'] as String;
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 2)); // المستودع الجديد يحتاج لحظات
      }
    }
    // ما على GitHub الآن: لا نرفع إلا الملفات التي تغيّرت (أسرع، وأقل عرضة لانقطاع الاتصال)
    final remote = <String, String>{};
    if (parent != null) {
      try {
        final commit = await _ghJson('GET', '$repo/git/commits/$parent', token);
        final treeSha = (commit['tree'] as Map)['sha'] as String;
        final t = await _ghJson('GET', '$repo/git/trees/$treeSha?recursive=1', token);
        for (final x in (t['tree'] as List).cast<Map>()) {
          if (x['type'] == 'blob') remote[x['path'] as String] = x['sha'] as String;
        }
      } catch (_) {
        // لا مقارنة ⇒ نرفع الكل كما كان
      }
    }
    final local = await _repoFiles();
    final changed = local.entries.where((e) => remote[e.key] != gitBlobSha(e.value)).length;
    step(changed == 0 ? 'لا ملفات تغيّرت — يُحدَّث الالتزام فقط…' : 'رفع $changed ملف تغيّر من ${local.length}…');
    final tree = <Map<String, String>>[];
    for (final e in local.entries) {
      var sha = gitBlobSha(e.value);
      if (remote[e.key] != sha) {
        final blob = await _ghJson('POST', '$repo/git/blobs', token, {'content': base64Encode(e.value), 'encoding': 'base64'});
        sha = blob['sha'] as String;
      }
      tree.add({'path': e.key, 'mode': '100644', 'type': 'blob', 'sha': sha});
    }
    final t = await _ghJson('POST', '$repo/git/trees', token, {'tree': tree});
    final c = await _ghJson('POST', '$repo/git/commits', token, {
      'message': 'رسائل المالك — تحديث من برنامج الناصر',
      'tree': t['sha'],
      'parents': [if (parent != null) parent],
    });
    if (parent == null) {
      await _ghJson('POST', '$repo/git/refs', token, {'ref': 'refs/heads/main', 'sha': c['sha']});
    } else {
      await _ghJson('PATCH', '$repo/git/refs/heads/main', token, {'sha': c['sha'], 'force': true});
    }
    step('✓ رُفع الكود إلى github.com/$login/$codeRepo');
    return repoUrl(login);
  }

  // ───────────── تجهيز مجلد لكل منصة (زر «تجهيز الملفات وفتح الموقع») ─────────────

  /// رابط واجهة الآيفون إن استُضيفت وحدها (Netlify / Vercel / Firebase). فارغ = على المحرك نفسه.
  static Future<String> uiUrl() async => (await SharedPreferences.getInstance()).getString(_kUiUrl) ?? '';

  /// يحفظ رابط الواجهة بعد فحص أنها واجهتنا فعلاً. يعيد null عند النجاح أو رسالة الخطأ.
  static Future<String?> setUiUrl(String raw) async {
    final prefs = await SharedPreferences.getInstance();
    if (raw.trim().isEmpty) {
      await prefs.remove(_kUiUrl);
      return null;
    }
    final base = normalizeUrl(raw);
    if (base == null) return 'العنوان غير صحيح';
    try {
      final r = await http.get(Uri.parse('$base/config.js')).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200 || !r.body.contains('OC_ENGINE')) {
        return 'هذا الموقع لا يحتوي واجهة رسائل المالك (config.js غير موجود) — تأكد أنك رفعت محتوى المجلد نفسه';
      }
      final engine = await verifiedUrl();
      if (engine.isNotEmpty && !r.body.contains(engine)) {
        return 'الواجهة المرفوعة تشير إلى محرك آخر — جهّز الملفات من جديد وارفعها';
      }
    } catch (e) {
      return 'لا يرد الموقع (${e.runtimeType})';
    }
    await prefs.setString(_kUiUrl, base);
    return null;
  }

  /// رابط الآيفون النهائي: الواجهة المستقلة إن وُجدت، وإلا المحرك.
  static Future<String> iphoneBase() async {
    final ui = await uiUrl();
    return ui.isNotEmpty ? ui : await verifiedUrl();
  }

  static Future<Directory> _outDir(String name) async {
    Directory? base;
    if (!kIsWeb && Platform.isWindows) {
      final home = Platform.environment['USERPROFILE'];
      if (home != null) {
        final d = Directory(p.join(home, 'Downloads'));
        if (await d.exists()) base = d;
      }
    }
    if (base == null) {
      try {
        base = await getDownloadsDirectory();
      } catch (_) {}
    }
    base ??= await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, name));
    if (await dir.exists()) await dir.delete(recursive: true); // مجلد نظيف كل مرة
    await dir.create(recursive: true);
    return dir;
  }

  static Future<List<int>> _asset(String f) async {
    final data = await rootBundle.load('assets/owner_chat/$f');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  static Future<void> _write(Directory dir, String rel, List<int> bytes) async {
    final f = File(p.joinAll([dir.path, ...rel.split('/')]));
    await f.parent.create(recursive: true);
    await f.writeAsBytes(bytes, flush: true);
  }

  static const _swNoCache = 'no-cache';

  /// يجهّز مجلد المنصة في «التنزيلات» ويعيده. للواجهة الثابتة يلزم محرك مفحوص أولاً.
  static Future<Directory> prepareFolder(OcPlatform pf) async {
    final dir = await _outDir(pf.folder);
    if (pf.runsEngine) {
      for (final f in files) {
        await _write(dir, f, await _asset(f));
      }
      if (!pf.fromGithub) await _write(dir, '.env', utf8.encode('ACCESS_KEY=${await key()}\n'));
      return dir;
    }
    final engine = await verifiedUrl();
    if (engine.isEmpty) {
      throw const OwnerChatDeployException('شغّل المحرك أولاً (Hostless أو Suga) وانتظر نجاح الفحص — الواجهة تحتاج عنوانه');
    }
    for (final f in uiFiles) {
      await _write(dir, f, await _asset('public/$f'));
    }
    await _write(dir, 'config.js', utf8.encode(uiConfig(engine)));
    // الأيقونات صوراً حقيقية (الاستضافة الثابتة لا تشغّل الخادم الذي يفكّها من icons.json)
    final icons = jsonDecode(utf8.decode(await _asset('public/icons.json'))) as Map<String, dynamic>;
    for (final e in icons.entries) {
      await _write(dir, e.key, base64Decode(e.value as String));
    }
    switch (pf) {
      case OcPlatform.netlify:
        await _write(dir, '_headers', utf8.encode(netlifyHeaders()));
      case OcPlatform.vercel:
        await _write(dir, 'vercel.json', utf8.encode(vercelJson()));
      case OcPlatform.firebase:
        await _write(dir, 'firebase.json', utf8.encode(firebaseJson()));
      default:
        break;
    }
    return dir;
  }

  @visibleForTesting
  static String uiConfig(String engine) => '// أنشأه برنامج الناصر: واجهة الآيفون هنا، والمحرك على العنوان التالي\n'
      'window.OC_ENGINE = ${jsonEncode(engine)};\n';

  @visibleForTesting
  static String netlifyHeaders() => '/sw.js\n  Cache-Control: $_swNoCache\n'
      '/config.js\n  Cache-Control: $_swNoCache\n'
      '/*\n  Referrer-Policy: no-referrer\n  X-Content-Type-Options: nosniff\n';

  @visibleForTesting
  static String vercelJson() => const JsonEncoder.withIndent('  ').convert({
        'headers': [
          {
            'source': '/(sw.js|config.js)',
            'headers': [
              {'key': 'Cache-Control', 'value': _swNoCache}
            ]
          },
          {
            'source': '/(.*)',
            'headers': [
              {'key': 'Referrer-Policy', 'value': 'no-referrer'},
              {'key': 'X-Content-Type-Options', 'value': 'nosniff'}
            ]
          }
        ]
      });

  @visibleForTesting
  static String firebaseJson() => const JsonEncoder.withIndent('  ').convert({
        'hosting': {
          'public': '.',
          'ignore': ['firebase.json', '.firebaserc', '**/.*'],
          'headers': [
            {
              'source': '/@(sw.js|config.js)',
              'headers': [
                {'key': 'Cache-Control', 'value': _swNoCache}
              ]
            },
            {
              'source': '**',
              'headers': [
                {'key': 'Referrer-Policy', 'value': 'no-referrer'},
                {'key': 'X-Content-Type-Options', 'value': 'nosniff'}
              ]
            }
          ]
        }
      });
}

enum OcPlatform { hostless, suga, netlify, vercel, firebase, docker }

extension OcPlatformX on OcPlatform {
  /// true = تشغّل المحرك (اتصال واتساب الدائم). false = واجهة الآيفون فقط.
  bool get runsEngine => this == OcPlatform.hostless || this == OcPlatform.suga || this == OcPlatform.docker;

  /// تبني من مستودع GitHub (الرفع إليه من البرنامج).
  bool get fromGithub => this == OcPlatform.hostless || this == OcPlatform.suga;
  String get folder => 'owner_chat_$name';
}

class OwnerChatDeployException implements Exception {
  const OwnerChatDeployException(this.message);
  final String message;
  @override
  String toString() => message;
}