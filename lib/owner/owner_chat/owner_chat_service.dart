// lib/owner/owner_chat/owner_chat_service.dart
//
// 👑💬 «رسائل المالك»: رقم واتساب للأعمال على الآيفون كتطبيق ثالث (ميزة حساب المالك فقط).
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
  static const _kHfToken = 'owner_chat_hf_token';
  static const _kHfSpace = 'owner_chat_hf_space';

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
    'public/icons.json', // الأيقونات نصاً: يقدّمها الخادم كصور (بعض الاستضافات ترفض الملفات الثنائية)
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

  // ───────────── Hugging Face Spaces (رفع وتشغيل تلقائي) ─────────────
  // مجاني بلا بطاقة: حاوية Docker (معالجان، 16GB). قرصها يُمسح عند إعادة التشغيل، فالخادم يحفظ
  // حالته مشفّرة في مستودع بيانات خاص على الحساب نفسه (STORE_REPO) ويستعيدها وحده.

  static const _hub = 'https://huggingface.co';
  static const spaceName = 'alnaser-owner-chat';
  static const storeName = 'alnaser-owner-chat-state';

  static Future<String> hfToken() async => await _secure.read(key: _kHfToken) ?? '';
  static Future<void> setHfToken(String t) => _secure.write(key: _kHfToken, value: t.trim());
  static Future<String> hfSpace() async => (await SharedPreferences.getInstance()).getString(_kHfSpace) ?? '';

  /// اسم النطاق كما يبنيه Hugging Face: user/name ⇒ user-name.hf.space (حروف صغيرة، والرموز «-»).
  @visibleForTesting
  static String hfHost(String spaceId) =>
      'https://${spaceId.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '')}.hf.space';

  /// README الخاص بالمساحة: رأس YAML يخبر Hugging Face أنها Docker على المنفذ 8080.
  @visibleForTesting
  static String hfReadme() => '---\n'
      'title: Alnaser Owner Chat\n'
      'emoji: 💬\n'
      'colorFrom: green\n'
      'colorTo: gray\n'
      'sdk: docker\n'
      'app_port: 8080\n'
      'pinned: false\n'
      '---\n\n'
      'خادم «رسائل المالك» — برنامج الناصر. التفاصيل في DOCS.md.\n';

  static Map<String, String> _auth(String token) => {'authorization': 'Bearer $token'};

  static Future<http.Response> _post(String path, String token, Object body, {Duration timeout = const Duration(seconds: 60)}) =>
      http
          .post(Uri.parse('$_hub$path'), headers: {..._auth(token), 'content-type': 'application/json'}, body: jsonEncode(body))
          .timeout(timeout);

  static String _err(http.Response r) {
    try {
      final j = jsonDecode(r.body);
      if (j is Map && j['error'] != null) return '${r.statusCode}: ${j['error']}';
    } catch (_) {}
    return '${r.statusCode}: ${r.body.length > 160 ? r.body.substring(0, 160) : r.body}';
  }

  /// يرفع الخادم ويشغّله على Hugging Face ثم ينتظر حتى يعمل. يعيد عنوانه.
  /// [step] يُستدعى بكل خطوة (نص عربي) للعرض.
  static Future<String> deployHf(String token, void Function(String) step) async {
    token = token.trim();
    if (!token.startsWith('hf_')) throw const OwnerChatDeployException('الرمز يبدأ بـ hf_ — انسخه من صفحة Access Tokens');
    await setHfToken(token);

    step('التحقق من الحساب…');
    final who = await http.get(Uri.parse('$_hub/api/whoami-v2'), headers: _auth(token)).timeout(const Duration(seconds: 30));
    if (who.statusCode == 401) throw const OwnerChatDeployException('الرمز غير صحيح أو منتهٍ');
    if (who.statusCode != 200) throw OwnerChatDeployException('تعذّر التحقق من الحساب (${_err(who)})');
    final user = (jsonDecode(who.body) as Map)['name'] as String?;
    if (user == null || user.isEmpty) throw const OwnerChatDeployException('لم يُعرف اسم الحساب');
    final spaceId = '$user/$spaceName';
    final storeId = '$user/$storeName';

    step('تجهيز المساحة $spaceId…');
    for (final body in [
      {'name': spaceName, 'type': 'space', 'sdk': 'docker', 'private': false},
      {'name': storeName, 'type': 'dataset', 'private': true},
    ]) {
      final r = await _post('/api/repos/create', token, body);
      if (r.statusCode != 200 && r.statusCode != 201 && r.statusCode != 409) {
        if (r.statusCode == 403) throw const OwnerChatDeployException('الرمز للقراءة فقط — أنشئ رمزاً بصلاحية Write');
        throw OwnerChatDeployException('تعذّر إنشاء ${body['name']} (${_err(r)})');
      }
    }

    // العنوان كما يعرفه Hugging Face (وإلا نبنيه بقاعدته)
    var host = hfHost(spaceId);
    try {
      final info = await http.get(Uri.parse('$_hub/api/spaces/$spaceId'), headers: _auth(token)).timeout(const Duration(seconds: 30));
      final j = jsonDecode(info.body);
      if (j is Map) {
        final h = j['host'] ?? (j['subdomain'] != null ? 'https://${j['subdomain']}.hf.space' : null);
        if (h is String && h.startsWith('https://')) host = h.replaceAll(RegExp(r'/+$'), '');
      }
    } catch (_) {}

    step('حفظ الأسرار في المساحة (المفتاح، مستودع الحالة)…');
    final secrets = {
      'ACCESS_KEY': await key(),
      'HF_TOKEN': token,
      'STORE_REPO': storeId,
      'PUBLIC_URL': host,
    };
    for (final e in secrets.entries) {
      final r = await _post('/api/spaces/$spaceId/secrets', token, {'key': e.key, 'value': e.value});
      if (r.statusCode != 200 && r.statusCode != 201) throw OwnerChatDeployException('تعذّر حفظ ${e.key} (${_err(r)})');
    }

    step('رفع الملفات…');
    final files = <Map<String, String>>[];
    for (final f in files0) {
      final data = await rootBundle.load('assets/owner_chat/$f');
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final path = f == 'README.md' ? 'DOCS.md' : f;
      files.add({'path': path, 'content': base64Encode(bytes), 'encoding': 'base64'});
    }
    files.add({'path': 'README.md', 'content': base64Encode(utf8.encode(hfReadme())), 'encoding': 'base64'});
    final c = await _post('/api/spaces/$spaceId/commit/main', token, {'summary': 'رسائل المالك', 'files': files},
        timeout: const Duration(minutes: 3));
    if (c.statusCode != 200 && c.statusCode != 201) throw OwnerChatDeployException('تعذّر رفع الملفات (${_err(c)})');
    await (await SharedPreferences.getInstance()).setString(_kHfSpace, spaceId);

    step('البناء والتشغيل على Hugging Face (أول مرة 3–6 دقائق)…');
    final end = DateTime.now().add(const Duration(minutes: 15));
    String last = '';
    var restarted = false;
    while (DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(seconds: 6));
      try {
        final r = await http.get(Uri.parse('$_hub/api/spaces/$spaceId/runtime'), headers: _auth(token)).timeout(const Duration(seconds: 20));
        final stage = '${(jsonDecode(r.body) as Map)['stage'] ?? ''}';
        if (stage != last) {
          last = stage;
          step('الحالة: ${_stageAr(stage)}');
        }
        if (stage == 'RUNNING') {
          final chk = await check(host);
          if (chk.ok) return host;
        } else if (stage.endsWith('_ERROR')) {
          throw OwnerChatDeployException('فشل ${_stageAr(stage)} — افتح سجلات المساحة: $_hub/spaces/$spaceId?logs=build');
        } else if ((stage == 'SLEEPING' || stage == 'PAUSED' || stage == 'STOPPED') && !restarted) {
          restarted = true;
          await _post('/api/spaces/$spaceId/restart', token, const {});
        }
      } on OwnerChatDeployException {
        rethrow;
      } catch (_) {
        // انقطاع لحظي: نعيد المحاولة
      }
    }
    throw OwnerChatDeployException('لم يكتمل التشغيل خلال 15 دقيقة — آخر حالة: ${_stageAr(last)}. افتح $_hub/spaces/$spaceId');
  }

  /// ملفات الرفع إلى Hugging Face (README.md الخاص بنا يُرفع باسم DOCS.md).
  static List<String> get files0 => files;

  static String _stageAr(String s) => const {
        'NO_APP_FILE': 'بانتظار الملفات',
        'BUILDING': 'يُبنى',
        'APP_STARTING': 'يبدأ التشغيل',
        'RUNNING': 'يعمل',
        'RUNNING_BUILDING': 'يعمل ويُعاد بناؤه',
        'BUILD_ERROR': 'البناء',
        'RUNTIME_ERROR': 'التشغيل',
        'CONFIG_ERROR': 'الإعدادات',
        'SLEEPING': 'نائم',
        'PAUSED': 'متوقف مؤقتاً',
        'STOPPED': 'متوقف',
      }[s] ??
      s;
}

class OwnerChatDeployException implements Exception {
  const OwnerChatDeployException(this.message);
  final String message;
  @override
  String toString() => message;
}
