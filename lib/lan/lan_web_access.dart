// lib/lan/lan_web_access.dart
//
// 🌐 الآيفون والمتصفح على شبكة المحل — جانب حاسبة السيرفر (ويندوز).
//
// 1) نسخة المتصفح من البرنامج تُخدم من مجلد «web_terminal» بجانب البرنامج، على منفذ
//    خادم الشبكة نفسه: http://<عنوان الحاسبة>:47800 — لا متجر Apple ولا إنترنت.
// 2) الربط (مرة واحدة لكل جهاز):
//    • صاحب الحاسبة يضغط «ربط جهاز» ⇒ رمز من 8 أحرف صالح 10 دقائق ولمرة واحدة، ومعه
//      رمز QR فيه الرابط والرمز.
//    • الجهاز يرسل الرمز (POST /web/pair) ⇒ يأخذ «رمز جهاز» عشوائياً (256 بت) يحفظه
//      في متصفحه، ويُعرّف به نفسه في كل اتصال. الحاسبة تحفظ بصمته فقط (SHA-256)، لا الرمز.
//    • كل جهاز مربوط يظهر في القائمة ويُلغى ربطه بضغطة — فيُقطع فوراً.
// 3) الأمان:
//    • لا شيء يُنفَّذ قبل التعريف. رمز خاطئ ⇒ قطع الاتصال.
//    • طلبات المتصفح من موقع آخر (Origin مختلف) مرفوضة — صفحة خبيثة يفتحها الموظف لا
//      تستطيع الاتصال بالحاسبة باسمه.
//    • الملفات: GET/HEAD فقط، داخل مجلد النسخة فقط (لا «..»)، وبلا قوائم مجلدات.
//    • عدد الأجهزة المربوطة محدود ([maxDevices]).
//    • صلاحيات الموظف داخل البرنامج تُطبَّق بعد تسجيل الدخول كما في أي جهاز.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// جهاز متصفح مربوط.
class LanWebDevice {
  LanWebDevice({required this.id, required this.name, required this.tokenHash, required this.createdAt, this.lastSeen});

  final String id;
  final String name;
  final String tokenHash;
  final DateTime createdAt;
  DateTime? lastSeen;

  Map<String, Object?> toJson() => {
        'id': id,
        'n': name,
        'h': tokenHash,
        'c': createdAt.toIso8601String(),
        if (lastSeen != null) 's': lastSeen!.toIso8601String(),
      };

  static LanWebDevice? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = '${j['id'] ?? ''}', h = '${j['h'] ?? ''}';
    if (id.isEmpty || h.length != 64) return null;
    return LanWebDevice(
      id: id,
      name: '${j['n'] ?? 'متصفح'}',
      tokenHash: h,
      createdAt: DateTime.tryParse('${j['c']}') ?? DateTime.now(),
      lastSeen: DateTime.tryParse('${j['s'] ?? ''}'),
    );
  }
}

/// مخزن الأجهزة (SharedPreferences على حاسبة السيرفر؛ ذاكرة في الاختبارات).
abstract class LanWebDeviceStore {
  Future<List<LanWebDevice>> load();
  Future<void> save(List<LanWebDevice> devices);
}

class PrefsLanWebDeviceStore implements LanWebDeviceStore {
  static const _key = 'lan_web_devices_v1';

  @override
  Future<List<LanWebDevice>> load() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      if (raw == null || raw.isEmpty) return [];
      final l = jsonDecode(raw);
      if (l is! List) return [];
      return [for (final e in l) LanWebDevice.fromJson(e)].whereType<LanWebDevice>().toList();
    } catch (_) {
      return [];
    }
  }

  @override
  Future<void> save(List<LanWebDevice> devices) async {
    await (await SharedPreferences.getInstance()).setString(_key, jsonEncode([for (final d in devices) d.toJson()]));
  }
}

class MemoryLanWebDeviceStore implements LanWebDeviceStore {
  List<LanWebDevice> items = [];
  @override
  Future<List<LanWebDevice>> load() async => List.of(items);
  @override
  Future<void> save(List<LanWebDevice> devices) async => items = List.of(devices);
}

/// رمز ربط مؤقت.
class LanWebPairCode {
  LanWebPairCode(this.code, this.expiresAt);
  final String code;
  final DateTime expiresAt;
}

class LanWebAccess {
  LanWebAccess({
    required this.webRoot,
    LanWebDeviceStore? store,
    this.maxDevices = 10,
    this.codeLife = const Duration(minutes: 10),
    DateTime Function()? now,
  })  : _store = store ?? PrefsLanWebDeviceStore(),
        _now = now ?? DateTime.now;

  /// مجلد نسخة المتصفح (ناتج flutter build web).
  final String webRoot;
  final int maxDevices;
  final Duration codeLife;
  final LanWebDeviceStore _store;
  final DateTime Function() _now;

  static final _rand = Random.secure();
  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  List<LanWebDevice>? _devices;
  LanWebPairCode? _code;
  int _failures = 0;

  /// يُستدعى حين يُلغى ربط جهاز (ليقطع الخادم جلساته).
  void Function(String deviceId)? onRevoked;

  /// يتغيّر عند ربط جهاز أو إلغائه.
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  /// أماكن نسخة المتصفح بالترتيب: بجانب البرنامج (النسخة المثبّتة، أو Debug/Release بعد
  /// claude_build_web_terminal.bat)، ثم build\web_terminal في مجلد المشروع (تشغيل التطوير).
  static List<String> webRootCandidates() {
    final out = <String>[];
    try {
      out.add(p.join(p.dirname(Platform.resolvedExecutable), 'web_terminal'));
    } catch (_) {}
    try {
      out.add(p.join(Directory.current.path, 'build', 'web_terminal'));
    } catch (_) {}
    return out.isEmpty ? const ['web_terminal'] : out;
  }

  /// أول مكان فيه index.html؛ وإن لم يوجد بعد فالمكان بجانب البرنامج (يُبنى إليه لاحقاً
  /// فيعمل بلا إعادة تشغيل).
  static String defaultWebRoot() {
    final c = webRootCandidates();
    for (final d in c) {
      try {
        if (File(p.join(d, 'index.html')).existsSync()) return d;
      } catch (_) {}
    }
    return c.first;
  }

  bool get webInstalled => File(p.join(webRoot, 'index.html')).existsSync();

  Future<List<LanWebDevice>> devices() async => List.unmodifiable(_devices ??= await _store.load());

  /// الرمز الحالي إن كان صالحاً.
  LanWebPairCode? get activeCode {
    final c = _code;
    return c != null && _now().isBefore(c.expiresAt) ? c : null;
  }

  /// رمز ربط جديد (يُلغي السابق).
  LanWebPairCode newPairCode() {
    final s = List.generate(8, (_) => _alphabet[_rand.nextInt(_alphabet.length)]).join();
    _failures = 0;
    return _code = LanWebPairCode(s, _now().add(codeLife));
  }

  void cancelPairCode() => _code = null;

  static String _normCode(String c) => c.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  static String hashToken(String token) => sha256.convert(utf8.encode(token)).toString();

  /// يربط جهازاً بالرمز. يُرجع رمز الجهاز (يُحفظ في متصفحه)، أو يرمي [LanWebPairError].
  Future<({String token, String deviceId})> pair(String code, String name) async {
    final c = activeCode;
    if (c == null) throw LanWebPairError('لا يوجد رمز ربط صالح — اضغط «ربط جهاز» في الحاسبة');
    if (!_constEq(_normCode(code), c.code)) {
      // 🔐 تخمين: بعد 8 محاولات خاطئة يُلغى الرمز (يلزم رمز جديد من الحاسبة)
      if (++_failures >= 8) _code = null;
      throw LanWebPairError('الرمز غير صحيح');
    }
    final list = List.of(await devices());
    if (list.length >= maxDevices) {
      throw LanWebPairError('وصلت الحاسبة إلى الحد ($maxDevices أجهزة) — ألغِ ربط جهاز قديم أولاً');
    }
    _code = null; // لمرة واحدة
    final bytes = List<int>.generate(32, (_) => _rand.nextInt(256));
    final token = base64Url.encode(bytes).replaceAll('=', '');
    final id = base64Url.encode(List<int>.generate(9, (_) => _rand.nextInt(256)));
    var n = name.trim().replaceAll(RegExp(r'[\u0000-\u001f]'), '');
    if (n.isEmpty) n = 'متصفح';
    if (n.length > 40) n = n.substring(0, 40);
    list.add(LanWebDevice(id: id, name: n, tokenHash: hashToken(token), createdAt: _now()));
    _devices = list;
    await _store.save(list);
    _changes.add(null);
    return (token: token, deviceId: id);
  }

  /// يتحقق من رمز جهاز. يُرجع الجهاز أو null.
  Future<LanWebDevice?> check(String token) async {
    if (token.length < 20 || token.length > 200) return null;
    final h = hashToken(token);
    for (final d in await devices()) {
      if (_constEq(d.tokenHash, h)) {
        final t = _now();
        final last = d.lastSeen;
        d.lastSeen = t;
        // لا نكتب في كل اتصال: مرة كل ساعة تكفي لعرض «آخر ظهور»
        if (last == null || t.difference(last) > const Duration(hours: 1)) {
          unawaited(_store.save(List.of(await devices())));
        }
        return d;
      }
    }
    return null;
  }

  Future<void> revoke(String deviceId) async {
    final list = List.of(await devices())..removeWhere((d) => d.id == deviceId);
    _devices = list;
    await _store.save(list);
    _changes.add(null);
    onRevoked?.call(deviceId);
  }

  // ───────────────────────── HTTP ─────────────────────────

  /// طلب من متصفح من موقع آخر؟ (Origin لا يطابق الحاسبة نفسها)
  static bool foreignOrigin(HttpRequest req) {
    final origin = req.headers.value('origin');
    if (origin == null || origin.isEmpty) return false; // ليس متصفحاً (أو طلب من الصفحة نفسها بلا Origin)
    final host = req.headers.value('host') ?? '';
    final o = Uri.tryParse(origin);
    if (o == null) return true;
    final oHostPort = o.hasPort ? '${o.host}:${o.port}' : o.host;
    return oHostPort.toLowerCase() != host.toLowerCase();
  }

  /// يعالج طلبات المتصفح (الربط والملفات). true = عولج.
  Future<bool> handle(HttpRequest req) async {
    final path = req.uri.path;
    if (path == '/web/pair') {
      await _handlePair(req);
      return true;
    }
    if (req.method != 'GET' && req.method != 'HEAD') return false;
    await _serveFile(req);
    return true;
  }

  Future<void> _handlePair(HttpRequest req) async {
    final res = req.response;
    _secureHeaders(res);
    res.headers.set('Cache-Control', 'no-store');
    if (req.method != 'POST' || foreignOrigin(req)) {
      res.statusCode = HttpStatus.forbidden;
      await res.close();
      return;
    }
    try {
      final body = await utf8.decoder.bind(req).join().timeout(const Duration(seconds: 10));
      if (body.length > 2000) throw LanWebPairError('طلب غير صالح');
      final m = jsonDecode(body);
      if (m is! Map) throw LanWebPairError('طلب غير صالح');
      final r = await pair('${m['code'] ?? ''}', '${m['name'] ?? ''}');
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode({'token': r.token, 'device': r.deviceId}));
    } on LanWebPairError catch (e) {
      res.statusCode = HttpStatus.unauthorized;
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode({'error': e.message}));
    } catch (_) {
      res.statusCode = HttpStatus.badRequest;
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode({'error': 'طلب غير صالح'}));
    }
    await res.close();
  }

  static void _secureHeaders(HttpResponse res) {
    res.headers
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('Referrer-Policy', 'no-referrer')
      ..set('X-Frame-Options', 'DENY');
  }

  static const _types = <String, String>{
    '.html': 'text/html; charset=utf-8',
    '.js': 'text/javascript; charset=utf-8',
    '.mjs': 'text/javascript; charset=utf-8',
    '.json': 'application/json; charset=utf-8',
    '.wasm': 'application/wasm',
    '.css': 'text/css; charset=utf-8',
    '.png': 'image/png',
    '.jpg': 'image/jpeg',
    '.jpeg': 'image/jpeg',
    '.svg': 'image/svg+xml',
    '.ico': 'image/x-icon',
    '.ttf': 'font/ttf',
    '.otf': 'font/otf',
    '.woff': 'font/woff',
    '.woff2': 'font/woff2',
    '.bin': 'application/octet-stream',
    '.frag': 'application/octet-stream',
    '.txt': 'text/plain; charset=utf-8',
  };

  /// المسار الآمن داخل [webRoot] لطلب، أو null (خارج المجلد/غير صالح).
  String? resolvePath(String uriPath) {
    String rel;
    try {
      rel = Uri.decodeComponent(uriPath);
    } catch (_) {
      return null;
    }
    if (rel.contains('\u0000') || rel.contains('\\')) return null;
    final segs = rel.split('/').where((s) => s.isNotEmpty).toList();
    if (segs.any((s) => s == '..' || s == '.' || s.contains(':'))) return null;
    final root = p.normalize(p.absolute(webRoot));
    final full = p.normalize(p.join(root, p.joinAll(segs.isEmpty ? ['index.html'] : segs)));
    if (full != root && !p.isWithin(root, full)) return null;
    return full;
  }

  Future<void> _serveFile(HttpRequest req) async {
    final res = req.response;
    _secureHeaders(res);
    var full = resolvePath(req.uri.path);
    if (full == null) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }
    var f = File(full);
    if (!await f.exists()) {
      // مسار داخل التطبيق (بلا امتداد) ⇒ الصفحة الرئيسية
      if (p.extension(full).isEmpty) {
        f = File(p.join(webRoot, 'index.html'));
        full = f.path;
      }
    }
    if (!await f.exists()) {
      if (!webInstalled && (req.uri.path == '/' || req.uri.path.isEmpty)) {
        res.headers.contentType = ContentType.html;
        res.write(_notInstalledPage);
      } else {
        res.statusCode = HttpStatus.notFound;
      }
      await res.close();
      return;
    }
    final ext = p.extension(full).toLowerCase();
    res.headers.set('Content-Type', _types[ext] ?? 'application/octet-stream');
    // الصفحة الرئيسية وملف الإقلاع لا يُحفظان: تحديث البرنامج على الحاسبة يصل فوراً
    final name = p.basename(full);
    res.headers.set('Cache-Control',
        name == 'index.html' || name == 'flutter_bootstrap.js' || name == 'version.json' ? 'no-store' : 'no-cache');
    final len = await f.length();
    res.contentLength = len;
    if (req.method == 'HEAD') {
      await res.close();
      return;
    }
    await res.addStream(f.openRead());
    await res.close();
  }

  static const _notInstalledPage = '''<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>الناصر</title>
<style>body{font-family:-apple-system,Segoe UI,Tahoma,sans-serif;background:#f1f5f9;margin:0;display:flex;min-height:100vh;align-items:center;justify-content:center}
.c{background:#fff;border-radius:20px;padding:28px;max-width:420px;margin:16px;box-shadow:0 10px 30px rgba(15,23,42,.08);text-align:center;color:#1e293b;line-height:1.8}</style></head>
<body><div class="c"><h2>نسخة المتصفح غير مثبّتة على هذه الحاسبة</h2>
<p>الحاسبة تعمل سيرفراً، لكن ملفات نسخة الآيفون والمتصفح غير موجودة بجانب البرنامج.</p></div></body></html>''';

  static bool _constEq(String a, String b) {
    final x = utf8.encode(a), y = utf8.encode(b);
    var diff = x.length ^ y.length;
    for (var i = 0; i < x.length && i < y.length; i++) {
      diff |= x[i] ^ y[i];
    }
    return diff == 0;
  }
}

class LanWebPairError implements Exception {
  LanWebPairError(this.message);
  final String message;
  @override
  String toString() => message;
}
