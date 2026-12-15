// lib/sales_agent/sales_agent_client.dart
//
// ☁️ عميل خادم «الموظف الذكي» (cloud/sales_agent). الهوية = ترخيص البرنامج الموقَّع نفسه
// (Authorization: License <token>)؛ الخادم يقبل فقط من فُتح له الذكاء أو المزامنة.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show WebSocket;

import 'package:http/http.dart' as http;

class SalesAgentException implements Exception {
  SalesAgentException(this.message, [this.status]);
  final String message;
  final int? status;
  @override
  String toString() => message;
}

class SalesAgentClient {
  SalesAgentClient(this.baseUrl, this.licenseToken, {http.Client? client}) : _http = client ?? http.Client();

  final String baseUrl;
  final String licenseToken;
  final http.Client _http;

  Uri _u(String path, [Map<String, String>? q]) =>
      Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}/api/v1$path').replace(queryParameters: q);

  Future<Map<String, dynamic>> _send(String method, String path,
      {Object? body, Map<String, String>? query, Duration timeout = const Duration(seconds: 40)}) async {
    final req = http.Request(method, _u(path, query))
      ..headers['authorization'] = 'License $licenseToken'
      ..headers['content-type'] = 'application/json';
    if (body != null) req.body = jsonEncode(body);
    late http.Response r;
    try {
      r = await http.Response.fromStream(await _http.send(req).timeout(timeout));
    } on TimeoutException {
      throw SalesAgentException('انتهت مهلة الاتصال بخادم الموظف الذكي');
    } catch (e) {
      throw SalesAgentException('تعذّر الاتصال بخادم الموظف الذكي: $e');
    }
    Map<String, dynamic> j = const {};
    try {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (d is Map<String, dynamic>) j = d;
    } catch (_) {}
    if (r.statusCode >= 400) throw SalesAgentException('${j['message'] ?? 'خطأ ${r.statusCode}'}', r.statusCode);
    return j;
  }

  Future<Map<String, dynamic>> status() => _send('GET', '/status');

  Future<void> putSettings({Map<String, Object?>? settings, Map<String, Object?>? ai, Map<String, String>? telegram}) =>
      _send('PUT', '/settings', body: {
        if (settings != null) 'settings': settings,
        if (ai != null) 'ai': ai,
        if (telegram != null) 'telegram': telegram,
      });

  Future<void> putChannel({required String platform, required String externalId, required String token, String label = ''}) =>
      _send('PUT', '/channels', body: {'platform': platform, 'externalId': externalId, 'token': token, 'label': label});

  /// تطبيق ميتا الخاص بالمحل. يعيد {appId, name, webhook, verifyToken} للصقها في لوحة التطبيق.
  Future<Map<String, dynamic>> putMetaApp(String appId, String appSecret) async {
    final j = await _send('PUT', '/meta-app', body: {'appId': appId, 'appSecret': appSecret});
    return Map<String, dynamic>.from((j['metaApp'] as Map?) ?? const {});
  }

  /// ربط مُتحقَّق منه: يكفي التوكن. يعيد {ok, steps:[{ok,title,fix}], warnings, needChoice?, choices?}.
  Future<Map<String, dynamic>> connectChannel({required String platform, required String token, String? externalId, String? pin}) =>
      _send('POST', '/channels/connect', body: {
        'platform': platform,
        'token': token,
        if (externalId != null && externalId.isNotEmpty) 'externalId': externalId,
        if (pin != null && pin.isNotEmpty) 'pin': pin,
      });

  /// الطريقة الثالثة: رابط لمرة واحدة يُفتح في المتصفح لربط ماسنجر وإنستغرام بتسجيل الدخول بفيسبوك.
  Future<String> startFacebookLogin() async {
    final j = await _send('POST', '/fb-login/start');
    final url = '${j['url'] ?? ''}';
    if (!url.startsWith('https://')) throw SalesAgentException('رد غير متوقع من الخادم');
    return url;
  }

  Future<void> deleteChannel(String platform, String externalId) =>
      _send('DELETE', '/channels', query: {'platform': platform, 'externalId': externalId});

  Future<Map<String, dynamic>> putCatalog({
    List<Map<String, Object?>> products = const [],
    List<int> deleted = const [],
    List<Map<String, Object?>> links = const [],
    bool full = false,
  }) =>
      _send('PUT', '/catalog', body: {'products': products, 'deleted': deleted, 'links': links, 'full': full});

  /// اتصال دائم يصل منه حدث فوري ({"kind":"order"|"comment"|"hello"}) لحظة تسجيل طلب أو تعليق.
  Future<WebSocket> live() async {
    final u = _u('/live');
    final ws = await WebSocket.connect(u.replace(scheme: u.scheme == 'https' ? 'wss' : 'ws').toString(),
        headers: {'authorization': 'License $licenseToken'}).timeout(const Duration(seconds: 20));
    ws.pingInterval = const Duration(seconds: 30);
    return ws;
  }

  /// ملخص خفيف يُسأل كل بضع ثوانٍ: {last_order_id, pending_comments, comments_stamp}.
  Future<Map<String, dynamic>> inbox() => _send('GET', '/inbox');

  Future<List<Map<String, dynamic>>> orders({int after = 0}) async {
    final j = await _send('GET', '/orders', query: {'after': '$after'});
    return [for (final o in (j['orders'] as List? ?? const [])) Map<String, dynamic>.from(o as Map)];
  }

  Future<void> ackOrders(List<int> ids) => _send('POST', '/orders/ack', body: {'ids': ids});

  /// صار الطلب فاتورة (invoiced) أو رُفض (rejected) أو أُرجع بعد الرفض (open): يُفك حجز كميته أو يعود.
  Future<void> closeOrders(List<int> ids, String status) => _send('POST', '/orders/close', body: {'ids': ids, 'status': status});

  Future<List<Map<String, dynamic>>> conversations({String? state}) async {
    final j = await _send('GET', '/conversations', query: {if (state != null) 'state': state});
    return [for (final c in (j['conversations'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
  }

  Future<void> setConversationState(String id, String state) =>
      _send('POST', '/conversations/state', body: {'id': id, 'state': state});

  /// تعليقات فيسبوك وإنستغرام (pending = تنتظر موافقتك).
  Future<List<Map<String, dynamic>>> comments({String? status}) async {
    final j = await _send('GET', '/comments', query: {if (status != null) 'status': status});
    return [for (final c in (j['comments'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
  }

  /// يرسل الرد العلني والرسالة الخاصة (بعد تعديلك إن عدّلت). يعيد حالة الإرسال.
  Future<Map<String, dynamic>> approveComment(String platform, String commentId, {required String publicText, required String privateText}) =>
      _send('POST', '/comments/approve', body: {'platform': platform, 'commentId': commentId, 'public': publicText, 'private': privateText});

  Future<void> dismissComment(String platform, String commentId) =>
      _send('POST', '/comments/dismiss', body: {'platform': platform, 'commentId': commentId});

  Future<String> testChat(String text, {bool reset = false}) async {
    final j = await _send('POST', '/test-chat', body: {'text': text, 'reset': reset});
    return '${j['reply'] ?? ''}';
  }

  // ───────────── 🧠 تعلّم الموظف (لكل محل) ─────────────

  /// ما تعلّمه الموظف وما ينتظر موافقتك: مرادفات، أسئلة بلا جواب، أمثلة من ردودك.
  Future<Map<String, dynamic>> learning() => _send('GET', '/learning');

  /// قرار على عنصر: kind = alias | faq | example.
  /// alias: approve (مع pid) | reject | delete — faq: answer (مع answer) | dismiss | delete — example: approve | reject | delete.
  Future<void> learningDecide(String kind, int id, String action, {int? pid, String? question, String? answer}) => _send('POST', '/learning/decide', body: {
        'kind': kind,
        'id': id,
        'action': action,
        if (pid != null) 'pid': pid,
        if (question != null) 'question': question,
        if (answer != null) 'answer': answer,
      });

  /// إضافة يدوية: سؤال بجوابه (kind faq)، أو اسم آخر لمادة (kind alias مع pid).
  Future<void> learningAdd(Map<String, Object?> item) => _send('POST', '/learning/add', body: item);

  // ───────────── 📝 وصف المواد وأسماؤها الشائعة ─────────────

  /// كل المواد بوصفها وأسمائها: items[{pid, name, category, desc, names, ai:{desc, names}, state}], stats.
  /// state: owner (عدّلته أنت) | ai (مولَّد) | unclear (النموذج لم يفهم الاسم) | waiting (لم يُولَّد بعد).
  Future<Map<String, dynamic>> productNotes() => _send('GET', '/product-notes');

  /// تعديلك يغلب المولَّد. أرسل null للرجوع للمولَّد، واترك الحقل (لا تمرّره) ليبقى كما هو.
  Future<Map<String, dynamic>> putProductNote(int pid, {Object? desc = keepNoteField, Object? names = keepNoteField}) => _send('PUT', '/product-notes', body: {
        'pid': pid,
        if (!identical(desc, keepNoteField)) 'desc': desc,
        if (!identical(names, keepNoteField)) 'names': names,
      });

  /// «ولّد الآن»: جولة واحدة (حتى 40 مادة)، والباقي يُكمَل مع المزامنة. يعيد {done, failed, stats}.
  Future<Map<String, dynamic>> generateProductNotes() => _send('POST', '/product-notes/generate');

  // ───────────── 💳 الباقة والاستهلاك والتنبيهات وواتساب ─────────────

  /// الباقة + لكل بند {kind, label, daily, metered, limit, base, used, remaining} + حالة تيليغرام.
  Future<Map<String, dynamic>> usage() => _send('GET', '/usage');

  /// ما يريده المحل فعلاً من البنود القابلة للتنازل (image, voice_in, voice_out, invoice)؛ الباقي يصير ردود واتساب.
  Future<Map<String, dynamic>> setAllocation(Map<String, int> alloc) => _send('PUT', '/plan/alloc', body: {'alloc': alloc});

  /// رابط t.me لربط تنبيهات تيليغرام بضغطة «ابدأ».
  Future<String> telegramLink() async => '${(await _send('POST', '/telegram/link'))['url'] ?? ''}';

  Future<void> telegramUnlink() => _send('DELETE', '/telegram');

  Future<bool> telegramTest() async => (await _send('POST', '/telegram/test'))['ok'] == true;

  /// {allowed, channels, request}
  Future<Map<String, dynamic>> whatsapp() => _send('GET', '/whatsapp');

  Future<void> requestWhatsapp(String phone, {String name = ''}) =>
      _send('POST', '/whatsapp/request', body: {'phone': phone, 'name': name});

  /// فاتورة مورد بذكاء الخادم: تذكرة تُحسب فاتورة واحدة من الباقة، ثم استدعاءات النموذج بها.
  Future<Map<String, dynamic>> aiTicket() => _send('POST', '/ai/ticket', body: {'kind': 'invoice'});

  Future<String> aiChat(String ticket, List<Object?> messages,
      {int maxTokens = 8000, bool json = false, Duration timeout = const Duration(seconds: 150)}) async {
    final j = await _send('POST', '/ai/chat',
        body: {'ticket': ticket, 'messages': messages, 'maxTokens': maxTokens, 'json': json}, timeout: timeout);
    return '${j['content'] ?? ''}';
  }

  // ───────────── 👑 شاشة «الخادم» (حساب المالك فقط؛ الخادم نفسه يرفض غيره) ─────────────

  /// حالة الخادم وما يُلصق في ميتا والاستهلاك اليومي. لا يحمل App Secret أبداً.
  Future<Map<String, dynamic>> ownerServer() => _send('GET', '/owner/server');

  /// يحفظ تطبيق ميتا العام بعد أن تتحقق منه ميتا. السرّ الفارغ = يبقى المحفوظ.
  Future<Map<String, dynamic>> ownerPutMetaApp({required String appId, String appSecret = '', String configId = ''}) =>
      _send('PUT', '/owner/meta-app', body: {'appId': appId, 'appSecret': appSecret, 'configId': configId});

  /// رمز تحقق جديد للويب هوك (القديم يتوقف فوراً، فيجب لصق الجديد في ميتا).
  Future<String> ownerRotateVerifyToken() async {
    final j = await _send('POST', '/owner/verify-token/rotate');
    return '${j['verifyToken'] ?? ''}';
  }

  /// المحلات المشتركة: حالة الترخيص وحجم البيانات التقريبي، وحجم القاعدة كلها.
  Future<Map<String, dynamic>> ownerShops() => _send('GET', '/owner/shops');

  /// يحذف كل بيانات محل انتهى اشتراكه منذ 30 يوماً أو أكثر (الخادم يرفض غير ذلك).
  Future<Map<String, dynamic>> ownerPurgeShop(String shopId) =>
      _send('POST', '/owner/shops/purge', body: {'shopId': shopId, 'confirm': shopId});

  /// 🧯 أخطاء الموظف الذكي في كل المحلات (للمالك فقط): العدد حسب النوع والمحل، وآخر الأخطاء.
  Future<Map<String, dynamic>> ownerErrors({int days = 7, String? shopId}) =>
      _send('GET', '/owner/errors', query: {'days': '$days', if (shopId != null && shopId.isNotEmpty) 'shop': shopId});

  /// يمسح سجل الأخطاء (كله، أو لمحل واحد).
  Future<void> ownerClearErrors({String? shopId}) => _send('POST', '/owner/errors/clear', body: {'shopId': shopId ?? ''});

  void close() => _http.close();
}

/// قيمة «بلا تغيير» لحقول putProductNote (تختلف عن null التي تعني الرجوع للمولَّد).
const Object keepNoteField = Object();
