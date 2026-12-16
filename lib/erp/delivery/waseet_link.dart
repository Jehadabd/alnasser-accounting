// lib/erp/delivery/waseet_link.dart
//
// 🔗 اتصال البرنامج بخادم الناصر لطلبات «الوسيط» (/api/v1/delivery/*). البرنامج لا يتصل بالوسيط
// مباشرة ولا يحمل كلمة مروره ولا رمز دخوله: تُرسل كلمة المرور مرة واحدة عند الربط، ويحفظها الخادم
// مشفّرة، ولا يعيدها أبداً. الهوية: ترخيص البرنامج الموقَّع.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../sales_agent/sales_agent_service.dart';
import '../../services/license_service.dart';

class DeliveryLinkException implements Exception {
  DeliveryLinkException(this.message, {this.code = 'error'});
  final String message;

  /// رمز الخادم: not_connected • auth_failed • uncertain • rejected • busy • provider_down ...
  final String code;
  bool get uncertain => code == 'uncertain';
  bool get notConnected => code == 'not_connected' || code == 'auth_failed';
  @override
  String toString() => message;
}

class WaseetPlace {
  const WaseetPlace(this.id, this.name);
  final String id, name;
  static List<WaseetPlace> listOf(Object? j) => [
        if (j is List)
          for (final x in j)
            if (x is Map && x['id'] != null) WaseetPlace('${x['id']}', '${x['name'] ?? ''}'),
      ];
}

class WaseetAccount {
  const WaseetAccount({required this.connected, this.username = '', this.ok = true, this.error});
  final bool connected, ok;
  final String username;
  final String? error;
}

/// شحنة كما يحفظها الخادم (بلا بيانات الزبون).
class RemoteShipment {
  const RemoteShipment({
    required this.ref,
    required this.state,
    this.qrId,
    this.statusText = '',
    this.issueNote = '',
    this.priceIqd,
    this.feeIqd,
    this.invoiceId,
    this.paidByDriver = false,
    this.updatedAt = 0,
  });
  final String ref, state, statusText, issueNote;
  final String? qrId, invoiceId;
  final int? priceIqd, feeIqd;
  final bool paidByDriver;
  final int updatedAt;

  static RemoteShipment? of(Object? j) {
    if (j is! Map || j['ref'] is! String || j['state'] is! String) return null;
    int? n(Object? v) => v is num ? v.round() : null;
    return RemoteShipment(
      ref: j['ref'] as String,
      state: j['state'] as String,
      qrId: j['qrId'] == null ? null : '${j['qrId']}',
      statusText: '${j['status'] ?? ''}',
      issueNote: '${j['issueNote'] ?? ''}',
      priceIqd: n(j['price']),
      feeIqd: n(j['fee']),
      invoiceId: j['invoiceId'] == null ? null : '${j['invoiceId']}',
      paidByDriver: j['paidByDriver'] == true,
      updatedAt: n(j['updatedAt']) ?? 0,
    );
  }
}

class WaseetInvoice {
  const WaseetInvoice({required this.id, required this.amountIqd, required this.delivered, required this.status, this.updatedAt});
  final String id, status;
  final int amountIqd, delivered;
  final String? updatedAt;

  /// «تم الاستلام من قبل التاجر» ⇒ استُلم.
  bool get received => status.contains('التاجر') && status.contains('استلام');

  static WaseetInvoice? of(Object? j) {
    if (j is! Map || j['id'] == null) return null;
    return WaseetInvoice(
      id: '${j['id']}',
      amountIqd: (j['amount'] as num?)?.round() ?? 0,
      delivered: (j['delivered'] as num?)?.round() ?? 0,
      status: '${j['status'] ?? ''}',
      updatedAt: j['updatedAt'] as String?,
    );
  }
}

/// طلب للوسيط (الحقول كما يتحقق منها الخادم).
class WaseetOrderInput {
  const WaseetOrderInput({
    required this.name,
    required this.mobile,
    this.mobile2 = '',
    required this.cityId,
    required this.regionId,
    required this.location,
    required this.goods,
    required this.items,
    required this.priceIqd,
    required this.packageSize,
    this.notes = '',
  });
  final String name, mobile, mobile2, cityId, regionId, location, goods, packageSize, notes;
  final int items, priceIqd;

  Map<String, Object?> toJson() => {
        'name': name,
        'mobile': mobile,
        if (mobile2.trim().isNotEmpty) 'mobile2': mobile2,
        'cityId': cityId,
        'regionId': regionId,
        'location': location,
        'goods': goods,
        'items': items,
        'price': priceIqd,
        'packageSize': packageSize,
        if (notes.trim().isNotEmpty) 'notes': notes,
      };
}

class WaseetLink {
  WaseetLink({http.Client? client, Future<String> Function()? serverUrl, String? Function()? license})
      : _http = client ?? http.Client(),
        _serverUrl = serverUrl ?? SalesAgentService.serverUrl,
        _license = license ?? (() => LicenseService().currentToken);

  final http.Client _http;
  final Future<String> Function() _serverUrl;
  final String? Function() _license;
  static const _timeout = Duration(seconds: 40);

  Future<http.Response> _send(String method, String path, [Object? body]) async {
    final url = (await _serverUrl()).replaceAll(RegExp(r'/+$'), '');
    if (!url.startsWith('https://')) throw DeliveryLinkException('رابط الخادم غير صالح');
    final token = _license();
    if (token == null || token.isEmpty) throw DeliveryLinkException('البرنامج غير مفعّل بترخيص');
    final req = http.Request(method, Uri.parse('$url/api/v1/delivery$path'))
      ..headers['authorization'] = 'License $token'
      ..headers['content-type'] = 'application/json';
    if (body != null) req.body = jsonEncode(body);
    try {
      return await http.Response.fromStream(await _http.send(req).timeout(_timeout));
    } on TimeoutException {
      throw DeliveryLinkException('تأخر رد الخادم', code: method == 'POST' && path == '/orders' ? 'uncertain' : 'timeout');
    } catch (_) {
      throw DeliveryLinkException('تعذّر الاتصال بالإنترنت', code: method == 'POST' && path == '/orders' ? 'uncertain' : 'offline');
    }
  }

  Future<Map<String, dynamic>> _json(String method, String path, [Object? body]) async {
    final r = await _send(method, path, body);
    Map<String, dynamic> j = const {};
    try {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (d is Map<String, dynamic>) j = d;
    } catch (_) {}
    if (r.statusCode >= 400) {
      throw DeliveryLinkException('${j['message'] ?? 'خطأ ${r.statusCode}'}', code: '${j['error'] ?? 'error'}');
    }
    return j;
  }

  // ───────────── الحساب

  Future<WaseetAccount> account() async => _accountOf(await _json('GET', '/account'));

  Future<WaseetAccount> connect(String username, String password) async =>
      _accountOf(await _json('PUT', '/account', {'username': username.trim(), 'password': password}));

  Future<void> disconnect() => _json('DELETE', '/account');

  WaseetAccount _accountOf(Map<String, dynamic> j) => WaseetAccount(
        connected: j['connected'] == true,
        username: '${j['username'] ?? ''}',
        ok: j['ok'] != false,
        error: j['error'] as String?,
      );

  // ───────────── القوائم

  Future<List<WaseetPlace>> cities() async => WaseetPlace.listOf((await _json('GET', '/lookups/cities'))['items']);
  Future<List<WaseetPlace>> regions(String cityId) async =>
      WaseetPlace.listOf((await _json('GET', '/lookups/regions?city=${Uri.encodeQueryComponent(cityId)}'))['items']);
  Future<List<WaseetPlace>> sizes() async => WaseetPlace.listOf((await _json('GET', '/lookups/sizes'))['items']);

  // ───────────── الطلبات

  Future<RemoteShipment> send(String ref, WaseetOrderInput o) async {
    final s = RemoteShipment.of((await _json('POST', '/orders', {'ref': ref, 'order': o.toJson()}))['shipment']);
    if (s == null) throw DeliveryLinkException('رد غير مفهوم من الخادم', code: 'uncertain');
    return s;
  }

  Future<RemoteShipment> edit(String ref, WaseetOrderInput o) async {
    final s = RemoteShipment.of((await _json('PUT', '/orders/$ref', {'order': o.toJson()}))['shipment']);
    if (s == null) throw DeliveryLinkException('رد غير مفهوم من الخادم');
    return s;
  }

  Future<void> dismiss(String ref) => _json('DELETE', '/orders/$ref');

  /// الشحنات التي تغيّرت بعد [since] (ms من الخادم) + وقت الخادم الآن.
  Future<({List<RemoteShipment> items, int now})> changes(int since) async {
    final j = await _json('GET', '/orders?since=$since');
    return (
      items: (j['shipments'] as List? ?? const []).map(RemoteShipment.of).whereType<RemoteShipment>().toList(),
      now: (j['now'] as num?)?.toInt() ?? since,
    );
  }

  Future<int> refreshNow() async => ((await _json('POST', '/orders/refresh', const {}))['changed'] as num?)?.toInt() ?? 0;

  Future<Uint8List> receipt(String ref) async {
    final r = await _send('GET', '/orders/$ref/receipt');
    if (r.statusCode != 200 || !(r.headers['content-type'] ?? '').contains('pdf')) {
      String msg = 'تعذّر جلب الوصل';
      try {
        msg = '${(jsonDecode(utf8.decode(r.bodyBytes)) as Map)['message'] ?? msg}';
      } catch (_) {}
      throw DeliveryLinkException(msg);
    }
    return r.bodyBytes;
  }

  // ───────────── حساب الوسيط

  Future<List<WaseetInvoice>> invoices() async =>
      ((await _json('GET', '/invoices'))['invoices'] as List? ?? const []).map(WaseetInvoice.of).whereType<WaseetInvoice>().toList();

  /// طلبات فاتورة الوسيط بمفاتيح البرنامج (null لطلب لم يُرسل من البرنامج) ومبلغ الفاتورة.
  Future<({int? amountIqd, List<String?> refs})> invoiceOrders(String id) async {
    final j = await _json('GET', '/invoices/$id');
    final inv = j['invoice'];
    return (
      amountIqd: inv is Map ? (inv['amount'] as num?)?.toInt() : null,
      refs: [for (final o in (j['orders'] as List? ?? const [])) if (o is Map) o['ref'] as String?],
    );
  }

  Future<void> receiveInvoice(String id) => _json('POST', '/invoices/$id/receive', const {});
}
