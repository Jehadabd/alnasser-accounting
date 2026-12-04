// test/sync_harness/seat_link.dart
//
// 🔌 ربط المنسّق (seats_test.dart) بالشاشات: كل شاشة عملية ويندوز مستقلة
// (seat_host_N_test.dart) — كنوافذ البرنامج الإحدى عشرة على حاسبة المحل.
//
// لماذا عمليات لا خيوط؟ مكتبة SQLite في بيئة اختبار ويندوز تُفسد الاتصالات إذا لمسها خيطان
// من العملية نفسها في الوقت نفسه (SqliteException 21: bad parameter or other API misuse).
// كل عملية لها نسختها من المكتبة وخيط SQLite واحد، والعمليات تتزاحم على ملف القاعدة بأقفال
// ويندوز الحقيقية — كما في المحل تماماً.
//
// البروتوكول: سطر JSON لكل رسالة على اتصال TCP محلي (127.0.0.1).
//   الشاشة ← {'hello': N}
//   المنسّق ← {'id', 'op', 'args', 'ms'} ؛ الشاشة ← {'id', 'v'} أو {'id', 'e'}
//   أفعال خاصة: 'boot' {dir, prefs} يفتح جهاز الشاشة على مجلد القاعدة، 'exit' تنتهي الشاشة.
//   كل فعل آخر يُمرَّر كما هو إلى جهاز الشاشة (device.dart).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';

const seatPort = int.fromEnvironment('SEAT_PORT', defaultValue: 47311);

/// قيمة صالحة لـ JSON: مفاتيح نصية، أعداد منتهية، تواريخ نصاً.
Object? seatSan(Object? v) {
  if (v == null || v is bool || v is String || v is int) return v;
  if (v is double) return v.isFinite ? v : '$v';
  if (v is DateTime) return v.toIso8601String();
  if (v is Map) return {for (final e in v.entries) '${e.key}': seatSan(e.value)};
  if (v is Iterable) return [for (final x in v) seatSan(x)];
  return '$v';
}

// ═══════════════════════════ المنسّق ═══════════════════════════

class SeatHub {
  ServerSocket? _server;
  final Map<int, _Peer> peers = {};

  /// يفتح المنفذ وينتظر حتى تتصل [count] شاشة.
  Future<void> start(int count, {Duration wait = const Duration(minutes: 15)}) async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, seatPort);
    final all = Completer<void>();
    _server!.listen((s) {
      _Peer(s, (n, peer) {
        peers[n] = peer;
        print('🔌 اتصلت الشاشة $n (${peers.length}/$count)');
        if (peers.length >= count && !all.isCompleted) all.complete();
      });
    });
    await all.future.timeout(wait,
        onTimeout: () => throw StateError('اتصلت ${peers.length} من $count شاشة خلال ${wait.inMinutes} دقيقة '
            '(شغّل الاختبار من claude_test_marathon.bat: يشغّل ملفات الشاشات معاً)'));
  }

  Future<Object?> call(int seat, String op, Map<String, Object?> args, Duration timeout) {
    final p = peers[seat];
    if (p == null) return Future.error(StateError('الشاشة $seat غير متصلة'));
    return p.call(op, args, timeout);
  }

  Future<void> close() async {
    for (final p in peers.values) {
      try {
        await p.call('exit', const {}, const Duration(seconds: 20));
      } catch (_) {}
      p.close();
    }
    try {
      await _server?.close();
    } catch (_) {}
  }
}

class _Peer {
  _Peer(this.s, this.onHello) {
    utf8.decoder.bind(s).transform(const LineSplitter()).listen(_line, onDone: _done, onError: (_) => _done());
  }
  final Socket s;
  final void Function(int n, _Peer peer) onHello;
  final _pending = <int, Completer<Object?>>{};
  int _next = 0;
  int seat = 0;
  bool closed = false;

  void _line(String line) {
    final m = jsonDecode(line) as Map;
    if (m.containsKey('hello')) {
      seat = (m['hello'] as num).toInt();
      onHello(seat, this);
      return;
    }
    final c = _pending.remove((m['id'] as num).toInt());
    if (c == null || c.isCompleted) return;
    if (m.containsKey('e')) {
      c.completeError(DeviceError('S$seat', '${m['e']}'));
    } else {
      c.complete(m['v']);
    }
  }

  void _done() {
    closed = true;
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(StateError('انقطع الاتصال بالشاشة $seat'));
    }
    _pending.clear();
  }

  Future<Object?> call(String op, Map<String, Object?> args, Duration timeout) {
    if (closed) return Future.error(StateError('الشاشة $seat مغلقة'));
    final id = _next++;
    final c = Completer<Object?>();
    _pending[id] = c;
    s.writeln(jsonEncode({'id': id, 'op': op, 'args': seatSan(args), 'ms': timeout.inMilliseconds}));
    return c.future.timeout(timeout + const Duration(minutes: 1), onTimeout: () {
      _pending.remove(id);
      throw TimeoutException('الشاشة $seat لم تردّ على $op', timeout);
    });
  }

  void close() {
    try {
      s.destroy();
    } catch (_) {}
  }
}

// ═══════════════════════════ الشاشة ═══════════════════════════

/// جسم ملف seat_host_N_test.dart: يتصل بالمنسّق وينفّذ ما يطلبه على جهازه.
void hostSeat(int n) {
  test('الشاشة $n (عملية مستقلة على القاعدة المشتركة)', () async {
    Socket? s;
    final until = DateTime.now().add(const Duration(minutes: 10));
    while (s == null) {
      try {
        s = await Socket.connect(InternetAddress.loopbackIPv4, seatPort);
      } catch (_) {
        if (DateTime.now().isAfter(until)) fail('الشاشة $n: لم تجد المنسّق خلال 10 دقائق');
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
    final sock = s;
    final h = Harness(seed: n);
    final name = 'S$n';
    var booted = false;
    final done = Completer<void>();

    void reply(Object? id, {Object? v, Object? e}) {
      try {
        sock.writeln(jsonEncode(e == null ? {'id': id, 'v': seatSan(v)} : {'id': id, 'e': '$e'}));
      } catch (_) {}
    }

    Future<void> handle(Map m) async {
      final id = m['id'];
      final op = m['op'] as String;
      final args = ((m['args'] as Map?) ?? const {}).cast<String, Object?>();
      final t = Duration(milliseconds: (m['ms'] as num?)?.toInt() ?? 180000);
      try {
        if (op == 'boot') {
          final prefs = <String, Object>{
            for (final e in ((args['prefs'] as Map?) ?? const {}).entries)
              '${e.key}': e.value is List ? List<String>.from(e.value as List) : e.value as Object
          };
          await h.spawn(name, dir: args['dir'] as String, prefs: prefs, online: false);
          booted = true;
          reply(id, v: true);
        } else if (op == 'exit') {
          reply(id, v: true);
          if (!done.isCompleted) done.complete();
        } else {
          if (!booted) throw StateError('الشاشة $n لم تُقلع بعد');
          reply(id, v: await h.d(name).call(op, args, t));
        }
      } catch (e) {
        reply(id, e: e is DeviceError ? e.message : e);
      }
    }

    utf8.decoder.bind(sock).transform(const LineSplitter()).listen(
      (line) => unawaited(handle(jsonDecode(line) as Map)),
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      onError: (_) {
        if (!done.isCompleted) done.complete();
      },
    );
    sock.writeln(jsonEncode({'hello': n}));
    await done.future;
    try {
      await sock.flush();
    } catch (_) {}
    sock.destroy();
    await h.dispose();
  }, timeout: const Timeout(Duration(hours: 240)));
}
