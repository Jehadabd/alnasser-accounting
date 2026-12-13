// lib/sales_agent/short_link.dart
//
// 🔗 فك الرابط المختصر أو رابط المشاركة (facebook.com/share/…، fb.watch، vm.tiktok.com) من جهاز
// المحل نفسه، فيُحفظ رابط المنشور الحقيقي ومفتاحه الثابت بدل أن يُطلب من صاحب المحل فتحه
// في المتصفح ونسخه. نفس منطق resolveLink في cloud/sales_agent/src/links.js:
//   • نتبع التحويل حتى 4 خطوات داخل مواقع المنصات فقط (لا نطلب موقعاً غريباً).
//   • HEAD أولاً ثم GET، وإن رجعت صفحة بلا تحويل نقرأ og:url أو canonical من أول 300 ألف حرف.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'link_key.dart';

final _follow = RegExp(r'(^|\.)(facebook\.com|fb\.com|fb\.watch|tiktok\.com|instagram\.com)$', caseSensitive: false);
const _ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36';

/// og:url أو canonical من صفحة HTML.
String? pageUrlOf(String html) {
  final h = html.length > 300000 ? html.substring(0, 300000) : html;
  final m = RegExp(r'''<meta[^>]+property=["']og:url["'][^>]+content=["']([^"']+)["']''', caseSensitive: false).firstMatch(h) ??
      RegExp(r'''<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:url["']''', caseSensitive: false).firstMatch(h) ??
      RegExp(r'''<link[^>]+rel=["']canonical["'][^>]+href=["']([^"']+)["']''', caseSensitive: false).firstMatch(h);
  return m?.group(1)?.replaceAll('&amp;', '&');
}

bool _final(String? k) => k != null && !k.startsWith('facebookshare:');

/// الرابط الحقيقي إن عُرف مفتاحه الثابت، وإلا null. لا يرمي.
Future<String?> resolveShortLink(String raw, {Duration timeout = const Duration(seconds: 8)}) async {
  var url = raw.trim();
  if (_final(linkKeyOf(url))) return url;
  final client = HttpClient()..userAgent = _ua;
  try {
    for (var i = 0; i < 4; i++) {
      final u = Uri.tryParse(url);
      if (u == null || !_follow.hasMatch(u.host)) return null;
      final next = await _hop(client, u).timeout(timeout, onTimeout: () => null);
      if (next == null || next == url) return null;
      final nu = Uri.tryParse(next);
      if (nu == null || !_follow.hasMatch(nu.host)) return null;
      url = next;
      if (_final(linkKeyOf(url))) return url;
    }
    return null;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<String?> _hop(HttpClient client, Uri u) async {
  for (final method in const ['HEAD', 'GET']) {
    final req = await client.openUrl(method, u);
    req.followRedirects = false;
    req.headers.set(HttpHeaders.acceptHeader, 'text/html');
    final res = await req.close();
    final loc = res.headers.value(HttpHeaders.locationHeader);
    if (loc != null && loc.isNotEmpty) {
      await res.drain<void>();
      return u.resolve(loc).toString();
    }
    if (method == 'GET' && res.statusCode == 200 && (res.headers.contentType?.mimeType ?? '').contains('html')) {
      final buf = StringBuffer();
      await for (final chunk in res.transform(const Utf8Decoder(allowMalformed: true))) {
        buf.write(chunk);
        if (buf.length > 300000) break;
      }
      final p = pageUrlOf(buf.toString());
      return p == null ? null : u.resolve(p).toString();
    }
    await res.drain<void>();
  }
  return null;
}
