import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:alnaser/services/ai_models/ai_key_capture.dart';
import 'package:alnaser/services/ai_models/ai_models_config.dart';

void main() {
  group('التعرّف على المفاتيح في الحافظة', () {
    test('Gemini وGroq وOpenRouter بصيغها، ولا يُخلط مزوّد بآخر', () {
      final gem = 'AIza${'a' * 35}';
      final groq = 'gsk_${'A1' * 26}';
      final or = 'sk-or-v1-${'0f' * 32}';
      expect(AiKeyFormats.keyFor(AiProvider.gemini, '  $gem\n'), gem);
      expect(AiKeyFormats.keyFor(AiProvider.groq, groq), groq);
      expect(AiKeyFormats.keyFor(AiProvider.openrouter, or), or);
      expect(AiKeyFormats.keyFor(AiProvider.gemini, groq), isNull);
      expect(AiKeyFormats.keyFor(AiProvider.groq, gem), isNull);
      expect(AiKeyFormats.keyFor(AiProvider.gemini, 'مرحبا'), isNull);
      expect(AiKeyFormats.keyFor(AiProvider.gemini, 'AIza short'), isNull);
    });

    test('Cloudflare: الحساب والتوكن كلٌّ وحده أو معاً', () {
      const acc = '0123456789abcdef0123456789ABCDEF';
      final tok = 'x' * 40;
      expect(AiKeyFormats.cloudflarePart(acc), (account: acc.toLowerCase(), token: null));
      expect(AiKeyFormats.cloudflarePart(tok), (account: null, token: tok));
      expect(AiKeyFormats.cloudflarePart('$acc:$tok'), (account: acc.toLowerCase(), token: tok));
      expect(AiKeyFormats.cloudflarePart('qwert'), (account: null, token: null));
      expect(AiKeyFormats.keyFor(AiProvider.cloudflare, '$acc:$tok'), '$acc:$tok');
    });
  });

  group('OpenRouter PKCE', () {
    test('التحدي = base64url(SHA-256) بلا = ، والرابط فيه المعاملات الرسمية', () {
      final v = OpenRouterOAuth.randomVerifier();
      expect(v.length, inInclusiveRange(43, 128));
      expect(v.contains('='), isFalse);
      final ch = OpenRouterOAuth.challengeOf(v);
      expect(ch, base64UrlEncode(sha256.convert(ascii.encode(v)).bytes).replaceAll('=', ''));
      final u = OpenRouterOAuth.authUrl(port: 51423, challenge: ch, state: 's1');
      expect(u.host, 'openrouter.ai');
      expect(u.queryParameters['callback_url'], 'http://localhost:51423/callback');
      expect(u.queryParameters['code_challenge_method'], 'S256');
      expect(u.queryParameters['code_challenge'], ch);
      expect(u.queryParameters['state'], 's1');
    });

    test('تبديل الرمز بمفتاح، و403 رسالة واضحة', () async {
      late Map body;
      final ok = OpenRouterOAuth(client: MockClient((r) async {
        expect(r.url.toString(), OpenRouterOAuth.exchangeUrl);
        body = jsonDecode(r.body) as Map;
        return http.Response('{"key":"sk-or-v1-abc"}', 200);
      }));
      expect(await ok.exchange('c1', 'v1'), 'sk-or-v1-abc');
      expect(body, {'code': 'c1', 'code_verifier': 'v1', 'code_challenge_method': 'S256'});

      final bad = OpenRouterOAuth(client: MockClient((_) async => http.Response('{}', 403)));
      expect(() => bad.exchange('c', 'v'), throwsA(isA<OpenRouterAuthException>()));
    });

    test('الربط كاملاً: المتصفح يرجع للعنوان المحلي بالرمز فيصل المفتاح', () async {
      final o = OpenRouterOAuth(
        client: MockClient((_) async => http.Response('{"key":"sk-or-v1-zzz"}', 200)),
        timeout: const Duration(seconds: 10),
      );
      final key = await o.connect((url) async {
        final cb = Uri.parse(url.queryParameters['callback_url']!);
        final back = Uri.parse('http://127.0.0.1:${cb.port}/callback?code=abc&state=${url.queryParameters['state']}');
        final r = await http.get(back);
        expect(r.statusCode, 200);
        return true;
      });
      expect(key, 'sk-or-v1-zzz');
    });

    test('رمز بـ state مختلف يُرفض', () async {
      final o = OpenRouterOAuth(client: MockClient((_) async => http.Response('{"key":"k"}', 200)), timeout: const Duration(seconds: 10));
      expect(
        o.connect((url) async {
          final cb = Uri.parse(url.queryParameters['callback_url']!);
          await http.get(Uri.parse('http://127.0.0.1:${cb.port}/callback?code=abc&state=wrong'));
          return true;
        }),
        throwsA(isA<OpenRouterAuthException>()),
      );
    });
  });
}
