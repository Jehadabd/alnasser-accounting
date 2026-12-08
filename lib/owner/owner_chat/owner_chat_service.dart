// lib/owner/owner_chat/owner_chat_service.dart
//
// 👑💬 «رسائل المالك»: رقم واتساب للأعمال على الآيفون كتطبيق ثالث (ميزة حساب المالك فقط).
// المحرك على Render المجاني (من مستودع GitHub)، والواجهة عليه أو على Netlify / Vercel / Firebase.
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

class OwnerChatService {
  OwnerChatService._();

  static const _secure = FlutterSecureStorage();
  static const _kKey = 'owner_chat_key';
  static const _kUrl = 'owner_chat_url';
  static const _kOkUrl = 'owner_chat_ok_url';
  static const _kUiUrl = 'owner_chat_ui_url';

  /// ملفات الخادم وتطبيق الويب كما في assets/owner_chat (يجب أن تطابق pubspec.yaml).
  static const files = [
    'server.js',
    'package.json',
    'Dockerfile',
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

  static String iphoneLink(String base, String key) => '$base/#k=${Uri.encodeComponent(key)}';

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

  // ───────────── GitHub + Render (المحرك مجاناً بلا بطاقة) ─────────────
  // البرنامج يرفع الكود إلى مستودع GitHub عام (لا أسرار فيه) وينشئ مستودعاً خاصاً لحالة الخادم،
  // ثم يفتح «Deploy to Render» على المستودع: Render يقرأ render.yaml ويطلب قيمتين فقط
  // (ACCESS_KEY و GH_TOKEN) ثم يبني ويشغّل. كل ضغطة لاحقة = التزام جديد ⇒ Render يعيد النشر وحده.

  static const _gh = 'https://api.github.com';
  static const codeRepo = 'alnaser-owner-chat';
  static const stateRepo = 'alnaser-owner-chat-state';
  static const _kGhToken = 'owner_chat_gh_token';
  static const _kGhLogin = 'owner_chat_gh_login';

  static Future<String> ghToken() async => await _secure.read(key: _kGhToken) ?? '';
  static Future<String> ghLogin() async => (await SharedPreferences.getInstance()).getString(_kGhLogin) ?? '';

  static String renderDeployUrl(String login) => 'https://render.com/deploy?repo=https://github.com/$login/$codeRepo';

  /// العنوان المتوقع على Render (إن لم يكن الاسم محجوزاً يضيف Render لاحقة؛ الفحص يكشف ذلك).
  static String renderGuessUrl() => 'https://$codeRepo.onrender.com';

  /// إعداد Render (Blueprint): خطة مجانية، Docker، فرانكفورت (الأقرب للعراق)، والأسرار تُطلب عند الإنشاء.
  @visibleForTesting
  static String renderYaml(String login) => '# أنشأه برنامج الناصر — رسائل المالك\n'
      'services:\n'
      '  - type: web\n'
      '    name: $codeRepo\n'
      '    runtime: docker\n'
      '    plan: free\n'
      '    region: frankfurt\n'
      '    dockerfilePath: ./Dockerfile\n'
      '    healthCheckPath: /ping\n'
      '    autoDeploy: true\n'
      '    envVars:\n'
      '      - key: ACCESS_KEY\n'
      '        sync: false\n'
      '      - key: GH_TOKEN\n'
      '        sync: false\n'
      '      - key: STATE_REPO\n'
      '        value: $login/$stateRepo\n';

  static Map<String, String> _ghH(String t) => {
        'authorization': 'Bearer $t',
        'accept': 'application/vnd.github+json',
        'x-github-api-version': '2022-11-28',
        'user-agent': 'alnaser-accounting',
      };

  static String _ghErr(http.Response r) {
    try {
      final j = jsonDecode(r.body);
      if (j is Map && j['message'] != null) return '${r.statusCode}: ${j['message']}';
    } catch (_) {}
    return '${r.statusCode}';
  }

  static Future<Map<String, dynamic>> _ghJson(String method, String path, String token, [Object? body]) async {
    final uri = Uri.parse('$_gh$path');
    final h = {..._ghH(token), 'content-type': 'application/json'};
    final b = body == null ? null : jsonEncode(body);
    final r = await (switch (method) {
      'GET' => http.get(uri, headers: h),
      'PATCH' => http.patch(uri, headers: h, body: b),
      _ => http.post(uri, headers: h, body: b),
    })
        .timeout(const Duration(seconds: 60));
    if (r.statusCode >= 300) throw OwnerChatDeployException('GitHub $method $path (${_ghErr(r)})');
    return r.body.isEmpty ? <String, dynamic>{} : (jsonDecode(r.body) as Map).cast<String, dynamic>();
  }

  /// ملفات المستودع العام: الخادم + الواجهة + render.yaml.
  static Future<Map<String, List<int>>> _repoFiles(String login) async {
    final out = <String, List<int>>{};
    for (final f in files) {
      out[f] = await _asset(f);
    }
    out['render.yaml'] = utf8.encode(renderYaml(login));
    return out;
  }

  /// يرفع الكود إلى GitHub ويعيد رابط «Deploy to Render». [step] لعرض التقدم.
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
    final tree = <Map<String, String>>[];
    for (final e in (await _repoFiles(login)).entries) {
      final blob = await _ghJson('POST', '$repo/git/blobs', token, {'content': base64Encode(e.value), 'encoding': 'base64'});
      tree.add({'path': e.key, 'mode': '100644', 'type': 'blob', 'sha': blob['sha'] as String});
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
    return renderDeployUrl(login);
  }

  // ───────────── Northflank: كل شيء تلقائياً (رمز GitHub + رمز Northflank) ─────────────
  // يرفع الكود إلى GitHub، ثم عبر واجهة Northflank: مشروع ← خدمة من المستودع (Dockerfile، المنفذ 8080
  // عاماً، المتغيرات) ← ينتظر البناء والتشغيل ← يجلب الرابط ‎(…code.run) ويفحصه. لا خطوات يدوية بعده.

  static const _nf = 'https://api.northflank.com/v1';
  static const _kNfToken = 'owner_chat_nf_token';
  static const nfProject = 'alnaser-owner-chat';
  static const nfService = 'owner-chat';

  static Future<String> nfToken() async => await _secure.read(key: _kNfToken) ?? '';

  static String _nfErr(http.Response r) {
    try {
      final j = jsonDecode(r.body);
      final e = j is Map ? (j['error'] ?? j) : null;
      if (e is Map && e['message'] != null) {
        final details = e['details'];
        return '${r.statusCode}: ${e['message']}${details != null ? ' ${jsonEncode(details)}' : ''}';
      }
    } catch (_) {}
    return '${r.statusCode}: ${r.body.length > 200 ? r.body.substring(0, 200) : r.body}';
  }

  static Future<http.Response> _nfCall(String method, String path, String token, [Object? body]) {
    final uri = Uri.parse('$_nf$path');
    final h = {'authorization': 'Bearer $token', 'content-type': 'application/json'};
    final b = body == null ? null : jsonEncode(body);
    return (switch (method) {
      'GET' => http.get(uri, headers: h),
      _ => http.post(uri, headers: h, body: b),
    })
        .timeout(const Duration(seconds: 60));
  }

  /// يشرح خطأ Northflank بالعربية (الأسباب الشائعة أولاً).
  static Never _nfFail(String what, http.Response r) {
    final m = _nfErr(r);
    if (r.statusCode == 401) throw const OwnerChatDeployException('رمز Northflank غير صحيح أو منتهٍ');
    if (r.statusCode == 403) {
      throw OwnerChatDeployException('رمز Northflank بلا صلاحيات كافية — أنشئ دور API بكل الصلاحيات ثم رمزاً منه ($m)');
    }
    if (RegExp(r'card|payment|billing method', caseSensitive: false).hasMatch(m)) {
      throw const OwnerChatDeployException('Northflank يطلب بطاقة لهذا الحساب — استخدم Render (مجاني بلا بطاقة)');
    }
    throw OwnerChatDeployException('$what ($m)');
  }

  /// الإعداد الكامل على Northflank. يعيد عنوان الخادم بعد نجاح الفحص.
  static Future<String> deployNorthflank(String ghTok, String nfTok, void Function(String) step) async {
    nfTok = nfTok.trim();
    if (nfTok.length < 20) throw const OwnerChatDeployException('الصق رمز Northflank (من صفحة API tokens)');
    await _secure.write(key: _kNfToken, value: nfTok);

    await deployGithub(ghTok, step);
    final login = await ghLogin();
    final ghTokSaved = await ghToken();

    step('Northflank: إنشاء المشروع $nfProject…');
    var pid = nfProject;
    http.Response? pr;
    for (final region in ['europe-west', 'us-central', null]) {
      pr = await _nfCall('POST', '/projects', nfTok, {
        'name': nfProject,
        'description': 'رسائل المالك — برنامج الناصر',
        if (region != null) 'region': region,
      });
      if (pr.statusCode < 300 || pr.statusCode == 409) break;
      if (pr.statusCode == 401 || pr.statusCode == 403) _nfFail('تعذّر إنشاء المشروع', pr);
    }
    if (pr!.statusCode >= 300 && pr.statusCode != 409) _nfFail('تعذّر إنشاء المشروع', pr);
    try {
      final id = ((jsonDecode(pr.body) as Map)['data'] as Map?)?['id'];
      if (id is String && id.isNotEmpty) pid = id;
    } catch (_) {}

    final env = {
      'ACCESS_KEY': await key(),
      'GH_TOKEN': ghTokSaved,
      'STATE_REPO': '$login/$stateRepo',
    };
    step('Northflank: إنشاء الخدمة من github.com/$login/$codeRepo…');
    http.Response? sr;
    for (final plan in ['nf-compute-20', 'nf-compute-10']) {
      sr = await _nfCall('POST', '/projects/$pid/services/combined', nfTok, {
        'name': nfService,
        'description': 'محرك رسائل المالك',
        'billing': {'deploymentPlan': plan},
        'deployment': {'instances': 1},
        'vcsData': {
          'projectUrl': 'https://github.com/$login/$codeRepo',
          'projectType': 'github',
          'projectBranch': 'main',
        },
        'buildSettings': {
          'dockerfile': {'buildEngine': 'buildkit', 'dockerFilePath': '/Dockerfile', 'dockerWorkDir': '/'},
        },
        'ports': [
          {'name': 'p01', 'internalPort': 8080, 'public': true, 'protocol': 'HTTP'},
        ],
        'runtimeEnvironment': env,
      });
      if (sr.statusCode < 300 || sr.statusCode == 409) break;
      if (sr.statusCode == 401 || sr.statusCode == 403) _nfFail('تعذّر إنشاء الخدمة', sr);
      // الخطة غير متاحة في الحساب المجاني ⇒ الأصغر
    }
    if (sr!.statusCode == 409) {
      step('الخدمة موجودة: تحديث المتغيرات وإعادة البناء من آخر التزام…');
      final u = await _nfCall('POST', '/projects/$pid/services/$nfService/runtime-environment', nfTok, {'runtimeEnvironment': env});
      if (u.statusCode >= 300) _nfFail('تعذّر تحديث المتغيرات', u);
      await _nfCall('POST', '/projects/$pid/services/$nfService/build', nfTok, {'branch': 'main'});
    } else if (sr.statusCode >= 300) {
      _nfFail('تعذّر إنشاء الخدمة', sr);
    }

    step('البناء والتشغيل على Northflank (أول مرة 5–8 دقائق)…');
    final end = DateTime.now().add(const Duration(minutes: 15));
    var lastState = '';
    String? host;
    while (DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(seconds: 8));
      try {
        final r = await _nfCall('GET', '/projects/$pid/services/$nfService', nfTok);
        if (r.statusCode >= 300) continue;
        final d = ((jsonDecode(r.body) as Map)['data'] as Map?) ?? const {};
        // الرابط العام ‎(…code.run): من ports[].dns، وإلا أي نص بهذا الشكل في الرد، وإلا قائمة المنافذ
        host ??= findCodeRunHost(d);
        if (host == null) {
          final pr2 = await _nfCall('GET', '/projects/$pid/services/$nfService/ports', nfTok);
          if (pr2.statusCode < 300) host = findCodeRunHost(jsonDecode(pr2.body));
        }
        final st = (d['status'] as Map?) ?? const {};
        final build = '${(st['build'] as Map?)?['status'] ?? ''}';
        final dep = '${(st['deployment'] as Map?)?['status'] ?? ''}';
        final state = '$build/$dep';
        if (state != lastState) {
          lastState = state;
          step('الحالة: بناء ${_nfAr(build)} — تشغيل ${_nfAr(dep)}');
        }
        if (build == 'FAILURE') {
          throw OwnerChatDeployException('فشل البناء — افتح سجلات البناء: https://app.northflank.com/p/$pid/services/$nfService/builds');
        }
        if (host != null) {
          final chk = await check(host);
          if (chk.ok) {
            step('✓ يعمل: $host');
            return host;
          }
        }
      } on OwnerChatDeployException {
        rethrow;
      } catch (_) {
        // انقطاع لحظي
      }
    }
    throw OwnerChatDeployException('لم يكتمل التشغيل خلال 15 دقيقة (آخر حالة: $lastState). '
        'افتح https://app.northflank.com/p/$pid/services/$nfService');
  }

  /// يبحث في رد Northflank عن الرابط العام للخدمة (أي نص ينتهي بـ ‎.code.run).
  @visibleForTesting
  static String? findCodeRunHost(Object? j) {
    final re = RegExp(r'^(https://)?[a-z0-9-]+(\.[a-z0-9-]+)*\.code\.run/?$');
    String? hit;
    void walk(Object? o) {
      if (hit != null) return;
      if (o is String && re.hasMatch(o)) {
        hit = (o.startsWith('https://') ? o : 'https://$o').replaceAll(RegExp(r'/+$'), '');
      } else if (o is Map) {
        if (o['dns'] is String && re.hasMatch(o['dns'] as String)) return walk(o['dns']);
        o.values.forEach(walk);
      } else if (o is List) {
        o.forEach(walk);
      }
    }

    walk(j);
    return hit;
  }

  static String _nfAr(String s) => const {
        'QUEUED': 'في الانتظار',
        'PENDING': 'في الانتظار',
        'BUILDING': 'جارٍ',
        'IN_PROGRESS': 'جارٍ',
        'SUCCESS': 'تم',
        'COMPLETED': 'تم',
        'FAILURE': 'فشل',
        '': '…',
      }[s] ??
      s;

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
      if (pf == OcPlatform.render || pf == OcPlatform.northflank) {
        final login = await ghLogin();
        await _write(dir, 'render.yaml', utf8.encode(renderYaml(login.isEmpty ? 'YOUR_GITHUB_USER' : login)));
      } else {
        await _write(dir, '.env', utf8.encode('ACCESS_KEY=${await key()}\n'));
      }
      return dir;
    }
    final engine = await verifiedUrl();
    if (engine.isEmpty) {
      throw const OwnerChatDeployException('شغّل المحرك أولاً (Render) وانتظر نجاح الفحص — الواجهة تحتاج عنوانه');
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

enum OcPlatform { render, northflank, netlify, vercel, firebase, docker }

extension OcPlatformX on OcPlatform {
  /// true = تشغّل المحرك (اتصال واتساب الدائم). false = واجهة الآيفون فقط.
  bool get runsEngine => this == OcPlatform.render || this == OcPlatform.northflank || this == OcPlatform.docker;
  String get folder => 'owner_chat_$name';
}

class OwnerChatDeployException implements Exception {
  const OwnerChatDeployException(this.message);
  final String message;
  @override
  String toString() => message;
}