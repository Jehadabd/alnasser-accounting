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
    'public/icon-180.png',
    'public/icon-192.png',
    'public/icon-512.png',
    'public/icon-maskable-512.png',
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
}
