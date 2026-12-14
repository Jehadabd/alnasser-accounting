// 🔑 جلب مفاتيح الذكاء بأقل نسخ ولصق ممكن، وكله من الطرق الرسمية للمزوّدين:
//   • OpenRouter: تسجيل دخول رسمي (OAuth PKCE) — المستخدم يوافق في صفحتهم فيصل المفتاح للبرنامج.
//   • Gemini / Groq / Cloudflare: يفتح البرنامج صفحة المفاتيح الرسمية، ويتعرّف على المفتاح
//     من الحافظة لحظة نسخه (فقط والنافذة مفتوحة، ولا يحفظ شيئاً غير المفتاح المتعرَّف عليه).
// البرنامج لا يرى كلمة مرور أي حساب، ولا يتحكم بصفحات المواقع.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'ai_models_config.dart';

/// ما تُعرَف به مفاتيح كل مزوّد في الحافظة.
class AiKeyFormats {
  AiKeyFormats._();

  static final _gemini = RegExp(r'^AIza[0-9A-Za-z_\-]{35}$');
  static final _groq = RegExp(r'^gsk_[0-9A-Za-z]{40,}$');
  static final _openrouter = RegExp(r'^sk-or-v1-[0-9a-fA-F]{40,}$');
  static final _cfAccount = RegExp(r'^[0-9a-fA-F]{32}$');
  static final _cfToken = RegExp(r'^[0-9A-Za-z_\-]{35,80}$');

  /// مفتاح المزوّد إن كان النص مفتاحاً له (null إن لم يكن). لـ Cloudflare استعمل [cloudflarePart].
  static String? keyFor(AiProvider p, String? text) {
    final t = (text ?? '').trim();
    if (t.isEmpty || t.length > 300) return null;
    final ok = switch (p) {
      AiProvider.gemini => _gemini.hasMatch(t),
      AiProvider.groq => _groq.hasMatch(t),
      AiProvider.openrouter => _openrouter.hasMatch(t),
      AiProvider.cloudflare => cloudflareKeyParts(t) != null,
    };
    return ok ? t : null;
  }

  /// نص منسوخ من لوحة Cloudflare: معرّف الحساب (32 خانة hex)، أو التوكن، أو الاثنان معاً «الحساب:التوكن».
  static ({String? account, String? token}) cloudflarePart(String? text) {
    final t = (text ?? '').trim();
    final both = cloudflareKeyParts(t);
    if (both != null) return (account: both.account, token: both.token);
    if (_cfAccount.hasMatch(t)) return (account: t.toLowerCase(), token: null);
    if (_cfToken.hasMatch(t) && !_cfAccount.hasMatch(t)) return (account: null, token: t);
    return (account: null, token: null);
  }
}

/// صفحات المفاتيح الرسمية التي يفتحها زر «احصل على مفتاح».
class AiKeyPages {
  AiKeyPages._();

  /// صفحة Workers AI في لوحة Cloudflare: فيها «Use REST API» ← «Create a Workers AI API Token»
  /// (توكن جاهز الصلاحيات)، ومعرّف الحساب في الصفحة نفسها. الرابط من وثائق Cloudflare الرسمية.
  static const cloudflareWorkersAi = 'https://dash.cloudflare.com/?to=/:account/ai/workers-ai';

  static String of(AiProvider p) => switch (p) {
        AiProvider.cloudflare => cloudflareWorkersAi,
        _ => p.keysUrl,
      };
}

class OpenRouterAuthException implements Exception {
  OpenRouterAuthException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// تسجيل الدخول الرسمي في OpenRouter (OAuth PKCE):
/// https://openrouter.ai/docs/use-cases/oauth-pkce
/// يفتح البرنامج صفحة الموافقة في المتصفح، ويستقبل الرمز على عنوان محلي في هذا الجهاز فقط
/// (http://localhost:منفذ/callback)، ثم يبدّله بمفتاح من OpenRouter مباشرة.
class OpenRouterOAuth {
  OpenRouterOAuth({http.Client? client, this.timeout = const Duration(minutes: 5)}) : _client = client ?? http.Client();

  final http.Client _client;
  final Duration timeout;
  final List<HttpServer> _servers = [];
  Completer<String>? _code;

  static const authBase = 'https://openrouter.ai/auth';
  static const exchangeUrl = 'https://openrouter.ai/api/v1/auth/keys';

  static bool get supported => !kIsWeb;

  /// سلسلة عشوائية بحروف base64url (43–128 حرفاً كما يطلب PKCE).
  @visibleForTesting
  static String randomVerifier([Random? rnd]) {
    final r = rnd ?? Random.secure();
    return base64UrlEncode(List<int>.generate(48, (_) => r.nextInt(256))).replaceAll('=', '');
  }

  /// base64url(SHA-256(verifier)) بلا «=».
  @visibleForTesting
  static String challengeOf(String verifier) =>
      base64UrlEncode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');

  @visibleForTesting
  static Uri authUrl({required int port, required String challenge, required String state}) => Uri.parse(authBase).replace(
        queryParameters: {
          'callback_url': 'http://localhost:$port/callback',
          'code_challenge': challenge,
          'code_challenge_method': 'S256',
          'key_label': 'الناصر',
          'state': state,
        },
      );

  /// يبدأ الربط: [open] يفتح الرابط في المتصفح. يرجع المفتاح، أو يرمي [OpenRouterAuthException].
  Future<String> connect(Future<bool> Function(Uri url) open) async {
    if (!supported) throw OpenRouterAuthException('الربط التلقائي غير متاح هنا — انسخ المفتاح من موقع OpenRouter');
    final verifier = randomVerifier();
    final state = randomVerifier().substring(0, 24);
    final codeC = _code = Completer<String>();
    // قد يرجع المتصفح (أو يُلغى الربط) قبل أن نبدأ الانتظار: نعلّم الخطأ كمُعالَج كي لا ينهار البرنامج
    unawaited(codeC.future.then((_) {}, onError: (_) {}));
    try {
      final port = await _listen(state);
      final ok = await open(authUrl(port: port, challenge: challengeOf(verifier), state: state));
      if (!ok) throw OpenRouterAuthException('تعذّر فتح المتصفح');
      final code = await codeC.future.timeout(timeout,
          onTimeout: () => throw OpenRouterAuthException('انتهت المهلة قبل الموافقة في OpenRouter — جرّب مرة أخرى'));
      return await exchange(code, verifier);
    } finally {
      await close();
    }
  }

  /// يوقف الانتظار (زر إلغاء).
  Future<void> cancel() async {
    final c = _code;
    if (c != null && !c.isCompleted) c.completeError(OpenRouterAuthException('أُلغي الربط'));
    await close();
  }

  Future<void> close() async {
    for (final s in _servers) {
      await s.close(force: true);
    }
    _servers.clear();
  }

  /// يفتح منفذاً على عنوان الجهاز المحلي فقط (لا يصل إليه أحد من الشبكة).
  Future<int> _listen(String state) async {
    final v4 = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _servers.add(v4);
    // المتصفح قد يترجم «localhost» إلى ‎::1 — نستمع على المنفذ نفسه هناك إن أمكن
    try {
      _servers.add(await HttpServer.bind(InternetAddress.loopbackIPv6, v4.port));
    } catch (_) {}
    for (final s in _servers) {
      s.listen((req) => _handle(req, state), onError: (_) {});
    }
    return v4.port;
  }

  Future<void> _handle(HttpRequest req, String state) async {
    final q = req.uri.queryParameters;
    final res = req.response..headers.contentType = ContentType.html;
    if (req.uri.path != '/callback') {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }
    final code = q['code'] ?? '';
    final good = code.isNotEmpty && (q['state'] == null || q['state'] == state);
    res.write(_page(good));
    await res.close();
    final c = _code;
    if (c == null || c.isCompleted) return;
    if (good) {
      c.complete(code);
    } else {
      c.completeError(OpenRouterAuthException('لم تتم الموافقة في OpenRouter'));
    }
  }

  static String _page(bool ok) => '<!doctype html><html dir="rtl" lang="ar"><head><meta charset="utf-8">'
      '<title>الناصر</title></head><body style="font-family:Tahoma,sans-serif;text-align:center;padding:60px">'
      '<h2>${ok ? 'تم الربط ✅' : 'لم يكتمل الربط'}</h2>'
      '<p>${ok ? 'ارجع إلى برنامج الناصر، المفتاح يُحفظ ويُختبر الآن. يمكنك إغلاق هذه الصفحة.' : 'ارجع إلى البرنامج وجرّب مرة أخرى.'}</p>'
      '</body></html>';

  /// يبدّل الرمز بمفتاح API.
  Future<String> exchange(String code, String verifier) async {
    final r = await _client
        .post(Uri.parse(exchangeUrl),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'code': code, 'code_verifier': verifier, 'code_challenge_method': 'S256'}))
        .timeout(const Duration(seconds: 30));
    if (r.statusCode != 200) {
      throw OpenRouterAuthException(r.statusCode == 403
          ? 'رفض OpenRouter الرمز (انتهى أو استُعمل) — جرّب مرة أخرى'
          : 'تعذّر جلب المفتاح من OpenRouter (${r.statusCode})');
    }
    final key = (jsonDecode(r.body) as Map?)?['key'];
    if (key is! String || key.trim().isEmpty) throw OpenRouterAuthException('ردّ OpenRouter بلا مفتاح');
    return key.trim();
  }
}
