// lib/guide/guide_service.dart
//
// ☁️ سؤال «مساعد الناصر» للنموذج على الخادم (POST /api/v1/guide).
//
//   • المفاتيح المجانية (Gemini، Groq، OpenRouter) على الخادم فقط، مشفّرة، يديرها صاحب البرنامج
//     من أداة الأدمن؛ البرنامج لا يرى أي مفتاح.
//   • يُرسل السؤال وحده + أرقام أقرب المواضيع من البحث المحلي — لا بيانات محل ولا زبائن.
//   • الهوية: ترخيص البرنامج الموقَّع (كل نسخة مرخّصة، حتى «الديون فقط»).
//   • جواب النموذج: نص + رقم موضوع من الخريطة فقط؛ الرقم يُتحقق منه هنا أيضاً، والتنقل
//     بأزرار الموضوع لا بأي شيء يكتبه النموذج.
//   • ذاكرة على الجهاز للأسئلة المكررة (60 سؤالاً، 30 يوماً، تُمسح عند تغيّر الخريطة).

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../sales_agent/sales_agent_service.dart';
import '../services/license_service.dart';
import 'guide_kb.dart';

class GuideAnswer {
  const GuideAnswer(this.text, this.topic, {this.cached = false});
  final String text;
  final GuideTopic? topic;
  final bool cached;
}

class GuideException implements Exception {
  GuideException(this.message, {this.busy = false, this.retryAfter});
  final String message;

  /// النماذج مشغولة أو بلغت حدها مؤقتاً: يُعاد بعد retryAfter.
  final bool busy;
  final Duration? retryAfter;
  @override
  String toString() => message;
}

class GuideService {
  GuideService({http.Client? client, Future<String> Function()? serverUrl, String? Function()? license})
      : _http = client ?? http.Client(),
        _serverUrl = serverUrl ?? SalesAgentService.serverUrl,
        _license = license ?? (() => LicenseService().currentToken);

  final http.Client _http;
  final Future<String> Function() _serverUrl;
  final String? Function() _license;

  static const maxQuestion = 300;
  static const _cacheKey = 'guide_answers_v1';
  static const _cacheMax = 60;
  static const _cacheTtl = Duration(days: 30);

  Future<GuideAnswer> ask(GuideKb kb, String question, {List<String> hints = const []}) async {
    final q = question.trim();
    if (q.isEmpty) throw GuideException('اكتب سؤالك أولاً');
    if (q.length > maxQuestion) throw GuideException('السؤال طويل: اكتبه في $maxQuestion حرفاً على الأكثر');
    final key = normalizeArabic(q);
    final hit = await _fromCache(kb, key);
    if (hit != null) return hit;

    final url = (await _serverUrl()).replaceAll(RegExp(r'/+$'), '');
    if (!url.startsWith('https://')) throw GuideException('رابط الخادم غير صالح');
    final token = _license();
    if (token == null || token.isEmpty) throw GuideException('البرنامج غير مفعّل بترخيص');

    late http.Response r;
    try {
      r = await _http
          .post(Uri.parse('$url/api/v1/guide'),
              headers: {'authorization': 'License $token', 'content-type': 'application/json'},
              body: jsonEncode({'q': q, 'hints': hints.take(6).toList(), 'kb': kb.version}))
          .timeout(const Duration(seconds: 45));
    } on TimeoutException {
      throw GuideException('تأخر الرد: المساعد مشغول، انتظر قليلاً ثم حاول', busy: true, retryAfter: const Duration(seconds: 10));
    } catch (_) {
      throw GuideException('تعذّر الاتصال بالإنترنت. الشروح الظاهرة أعلاه تعمل بلا إنترنت.');
    }
    Map<String, dynamic> j = const {};
    try {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (d is Map<String, dynamic>) j = d;
    } catch (_) {}
    if (r.statusCode == 503 || r.statusCode == 429 && j['error'] == 'busy') {
      final s = (j['retryAfter'] as num?)?.toInt() ?? 15;
      throw GuideException('${j['message'] ?? 'المساعد مشغول الآن'}', busy: true, retryAfter: Duration(seconds: s.clamp(3, 120)));
    }
    if (r.statusCode >= 400) throw GuideException('${j['message'] ?? 'خطأ ${r.statusCode}'}');
    final text = '${j['answer'] ?? ''}'.trim();
    if (text.isEmpty) throw GuideException('لم يصل جواب، حاول مرة أخرى');
    final topic = kb.byId(j['topic'] as String?);
    final a = GuideAnswer(text, topic, cached: j['cached'] == true);
    await _toCache(kb, key, a);
    return a;
  }

  Future<GuideAnswer?> _fromCache(GuideKb kb, String key) async {
    try {
      final m = await _load(kb);
      final e = m[key];
      if (e is! Map) return null;
      final at = DateTime.fromMillisecondsSinceEpoch((e['at'] as num?)?.toInt() ?? 0);
      if (DateTime.now().difference(at) > _cacheTtl) return null;
      return GuideAnswer('${e['a']}', kb.byId(e['t'] as String?), cached: true);
    } catch (_) {
      return null;
    }
  }

  Future<void> _toCache(GuideKb kb, String key, GuideAnswer a) async {
    try {
      final m = await _load(kb);
      m.remove(key);
      m[key] = {'a': a.text, 't': a.topic?.id, 'at': DateTime.now().millisecondsSinceEpoch};
      while (m.length > _cacheMax) {
        m.remove(m.keys.first);
      }
      final p = await SharedPreferences.getInstance();
      await p.setString(_cacheKey, jsonEncode({'v': kb.version, 'items': m}));
    } catch (e) {
      debugPrint('guide cache: $e');
    }
  }

  Future<Map<String, dynamic>> _load(GuideKb kb) async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_cacheKey);
    if (raw == null) return {};
    final j = jsonDecode(raw);
    if (j is! Map || j['v'] != kb.version || j['items'] is! Map) return {};
    return Map<String, dynamic>.from(j['items'] as Map);
  }
}
