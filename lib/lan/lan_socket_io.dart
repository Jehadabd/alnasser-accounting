// lib/lan/lan_socket_io.dart — قناة الطرفية بـ dart:io (ويندوز/أندرويد): التعريف في الترويسات.

import 'dart:async';
import 'dart:io';

import 'lan_socket_api.dart';

export 'lan_socket_api.dart';

/// هذه المنصة ترسل التعريف في ترويسات الاتصال.
const bool lanSocketSendsAuthMessage = false;

class _IoLanSocket implements LanSocket {
  _IoLanSocket(this._ws) {
    _ws.pingInterval = const Duration(seconds: 10);
    _ws.listen(
      (d) {
        if (d is String) _ctrl.add(d);
      },
      onDone: () => _ctrl.close(),
      onError: (Object e) {
        _ctrl.addError(e);
        _ctrl.close();
      },
      cancelOnError: true,
    );
  }

  final WebSocket _ws;
  final _ctrl = StreamController<String>();

  @override
  Stream<String> get messages => _ctrl.stream;

  @override
  int? get closeCode => _ws.closeCode;

  @override
  void send(String data) => _ws.add(data);

  @override
  Future<void> close() => _ws.close();
}

Future<LanSocket> openLanSocket(Uri uri, LanAuth auth, Duration timeout) async {
  final ws = await WebSocket.connect(
    uri.toString(),
    headers: {
      if (auth.secret.isNotEmpty) 'x-alnaser-key': auth.secret,
      'x-alnaser-proto': '${auth.proto}',
      'x-alnaser-client': Uri.encodeComponent(auth.clientName),
      if (auth.licenseToken.isNotEmpty) 'x-alnaser-license': auth.licenseToken,
    },
  ).timeout(timeout);
  return _IoLanSocket(ws);
}
