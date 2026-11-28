// lib/lan/lan_socket_web.dart — قناة الطرفية في المتصفح (آيفون/آيباد/أي متصفح):
// WebSocket المتصفح لا يقبل ترويسات ⇒ التعريف يُرسل في أول رسالة.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'lan_socket_api.dart';

export 'lan_socket_api.dart';

/// هذه المنصة ترسل التعريف في أول رسالة.
const bool lanSocketSendsAuthMessage = true;

class _WebLanSocket implements LanSocket {
  _WebLanSocket(this._ws);

  final web.WebSocket _ws;
  final _ctrl = StreamController<String>();
  int? _closeCode;

  @override
  Stream<String> get messages => _ctrl.stream;

  @override
  int? get closeCode => _closeCode;

  @override
  void send(String data) => _ws.send(data.toJS);

  @override
  Future<void> close() async {
    try {
      _ws.close();
    } catch (_) {}
  }
}

Future<LanSocket> openLanSocket(Uri uri, LanAuth auth, Duration timeout) {
  final ws = web.WebSocket(uri.toString());
  final s = _WebLanSocket(ws);
  final opened = Completer<LanSocket>();
  ws.onopen = ((web.Event _) {
    // 🔐 التعريف أول رسالة — السيرفر لا ينفّذ أي طلب قبله
    ws.send(jsonAuth(auth).toJS);
    if (!opened.isCompleted) opened.complete(s);
  }).toJS;
  ws.onmessage = ((web.MessageEvent e) {
    final d = e.data;
    if (d != null && d.isA<JSString>()) s._ctrl.add((d as JSString).toDart);
  }).toJS;
  ws.onclose = ((web.CloseEvent e) {
    s._closeCode = e.code;
    if (!opened.isCompleted) opened.completeError(StateError('closed ${e.code}'));
    s._ctrl.close();
  }).toJS;
  ws.onerror = ((web.Event _) {
    if (!opened.isCompleted) opened.completeError(StateError('websocket error'));
  }).toJS;
  return opened.future.timeout(timeout, onTimeout: () {
    try {
      ws.close();
    } catch (_) {}
    throw TimeoutException('connect');
  });
}

String jsonAuth(LanAuth a) => jsonEncode({'auth': a.toJson()});
