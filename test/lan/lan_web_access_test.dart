// test/lan/lan_web_access_test.dart
//
// 🌐 الآيفون والمتصفح على شبكة المحل — بكود البرنامج نفسه (سيرفر حقيقي على 127.0.0.1):
//   • الربط برمز لمرة واحدة، ورفض الرمز الخاطئ والمنتهي، وحد الأجهزة.
//   • الحاسبة تحفظ بصمة رمز الجهاز فقط.
//   • اتصال «متصفح» (التعريف في أول رسالة): مربوط ⇒ يقرأ ويكتب؛ غير مربوط ⇒ يُرفض؛
//     موقع آخر (Origin) ⇒ يُرفض؛ إلغاء الربط ⇒ يُقطع فوراً.
//   • ملفات نسخة المتصفح: لا خروج من المجلد، وصفحات التطبيق ⇒ index.html.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:alnaser/lan/lan_codec.dart';
import 'package:alnaser/lan/lan_server.dart';
import 'package:alnaser/lan/lan_web_access.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  group('الربط', () {
    late DateTime now;
    late LanWebAccess w;
    late MemoryLanWebDeviceStore store;

    setUp(() {
      now = DateTime(2026, 11, 28, 12);
      store = MemoryLanWebDeviceStore();
      w = LanWebAccess(webRoot: 'x', store: store, maxDevices: 2, now: () => now);
    });

    test('رمز صحيح ⇒ رمز جهاز، والحاسبة تحفظ بصمته فقط، والرمز لمرة واحدة', () async {
      final c = w.newPairCode();
      final r = await w.pair('${c.code.substring(0, 4)}-${c.code.substring(4).toLowerCase()}', 'آيفون جهاد');
      expect(r.token.length, greaterThanOrEqualTo(40));
      expect(store.items.single.name, 'آيفون جهاد');
      expect(store.items.single.tokenHash, LanWebAccess.hashToken(r.token));
      expect(jsonEncode(store.items.map((d) => d.toJson()).toList()), isNot(contains(r.token)));
      expect((await w.check(r.token))?.id, r.deviceId);
      expect(await w.check('${r.token}x'), isNull);
      await expectLater(w.pair(c.code, 'ثاني'), throwsA(isA<LanWebPairError>()));
    });

    test('رمز خاطئ ⇒ رفض، وبعد 8 أخطاء يُلغى الرمز', () async {
      final c = w.newPairCode();
      for (var i = 0; i < 8; i++) {
        await expectLater(w.pair('AAAAAAAA', 'x'), throwsA(isA<LanWebPairError>()));
      }
      await expectLater(w.pair(c.code, 'x'), throwsA(isA<LanWebPairError>()));
    });

    test('رمز منتهي ⇒ رفض', () async {
      final c = w.newPairCode();
      now = now.add(const Duration(minutes: 11));
      await expectLater(w.pair(c.code, 'x'), throwsA(isA<LanWebPairError>()));
    });

    test('حد الأجهزة، وإلغاء الربط يبلّغ الخادم', () async {
      await w.pair(w.newPairCode().code, 'a');
      final b = await w.pair(w.newPairCode().code, 'b');
      await expectLater(w.pair(w.newPairCode().code, 'c'), throwsA(isA<LanWebPairError>()));
      String? revoked;
      w.onRevoked = (id) => revoked = id;
      await w.revoke(b.deviceId);
      expect(revoked, b.deviceId);
      expect(await w.check(b.token), isNull);
      expect((await w.devices()).length, 1);
    });
  });

  group('الملفات', () {
    test('لا خروج من مجلد النسخة', () {
      final w = LanWebAccess(webRoot: p.join(Directory.systemTemp.path, 'wt'), store: MemoryLanWebDeviceStore());
      expect(w.resolvePath('/'), endsWith('index.html'));
      expect(w.resolvePath('/main.dart.js'), endsWith('main.dart.js'));
      expect(w.resolvePath('/../secret.db'), isNull);
      expect(w.resolvePath('/%2e%2e/secret.db'), isNull);
      expect(w.resolvePath('/a/../../x'), isNull);
      expect(w.resolvePath('/C:/Windows/win.ini'), isNull);
      expect(w.resolvePath('/a\\..\\b'), isNull);
    });
  });

  group('اتصال المتصفح بالسيرفر', () {
    late Directory tmp;
    late String dbPath;
    late Database serverDb;
    late LanDatabaseServer server;
    late LanWebAccess web;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('lan_web_');
      dbPath = p.join(tmp.path, 'server.db');
      serverDb = await databaseFactoryFfi.openDatabase(dbPath,
          options: OpenDatabaseOptions(
              version: 1, onCreate: (db, _) => db.execute('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT)')));
      final root = Directory(p.join(tmp.path, 'web_terminal'))..createSync();
      File(p.join(root.path, 'index.html')).writeAsStringSync('<html>alnaser web</html>');
      web = LanWebAccess(webRoot: root.path, store: MemoryLanWebDeviceStore());
      server = LanDatabaseServer(
        databasePath: dbPath,
        secret: 'secret-1234',
        port: 0,
        enableDiscovery: false,
        web: web,
        log: (_) {},
      );
      await server.start();
    });

    tearDown(() async {
      await server.stop();
      await serverDb.close();
      await tmp.delete(recursive: true);
    });

    /// «متصفح»: بلا ترويسة البروتوكول، والتعريف في أول رسالة.
    Future<(WebSocket, Stream<dynamic>)> browser(String token, {String? origin}) async {
      final ws = await WebSocket.connect('ws://127.0.0.1:${server.boundPort}/db',
          headers: {if (origin != null) 'Origin': origin});
      final s = ws.asBroadcastStream();
      ws.add(jsonEncode({
        'auth': {'proto': lanProtocolVersion, 'client': 'Safari', 'web': token}
      }));
      return (ws, s);
    }

    Future<Map<String, dynamic>> call(WebSocket ws, Stream<dynamic> s, int id, String m, Object? a) async {
      ws.add(lanEncodeRequest(id, m, a));
      final r = await s.map((d) => jsonDecode(d as String) as Map<String, dynamic>).firstWhere((x) => x['i'] == id);
      return r;
    }

    test('مربوط ⇒ يفتح القاعدة ويكتب، والسيرفر يرى ما كتبه', () async {
      final r = await web.pair(web.newPairCode().code, 'آيفون');
      final (ws, s) = await browser(r.token, origin: 'http://127.0.0.1:${server.boundPort}');
      final hello = jsonDecode(await s.first as String) as Map;
      expect(hello.containsKey('hello'), isTrue);
      final open = await call(ws, s, 1, 'openDatabase', {'path': 'x.db', 'singleInstance': true});
      final dbId = ((open['r'] as Map)['id'] as num).toInt();
      await call(ws, s, 2, 'insert', {'id': dbId, 'sql': 'INSERT INTO items (name) VALUES (?)', 'arguments': ['من الآيفون']});
      expect((await serverDb.query('items')).single['name'], 'من الآيفون');
      expect(server.clients.single.clientName, contains('آيفون'));
      await ws.close();
    });

    test('غير مربوط ⇒ يُقطع برمز «غير مربوط» قبل أي طلب', () async {
      final (ws, s) = await browser('not-a-real-token-0123456789abcdef');
      await s.drain<void>();
      expect(ws.closeCode, lanCloseBadKey);
      expect(server.clients, isEmpty);
    });

    test('من موقع آخر (Origin مختلف) ⇒ مرفوض', () async {
      final r = await web.pair(web.newPairCode().code, 'آيفون');
      await expectLater(browser(r.token, origin: 'http://evil.example'), throwsA(isA<WebSocketException>()));
    });

    test('إلغاء الربط ⇒ يُقطع فوراً', () async {
      final r = await web.pair(web.newPairCode().code, 'آيفون');
      final (ws, s) = await browser(r.token);
      await s.first; // hello
      final closed = s.drain<void>();
      await web.revoke(r.deviceId);
      await closed.timeout(const Duration(seconds: 5));
      expect(ws.closeCode, lanCloseBadKey);
    });

    test('الربط عبر HTTP، وملفات النسخة، وطلب الربط من موقع آخر مرفوض', () async {
      final c = web.newPairCode();
      final client = HttpClient();
      Future<(int, String)> post(Map<String, Object?> body, {String? origin}) async {
        final req = await client.post('127.0.0.1', server.boundPort, '/web/pair');
        req.headers.contentType = ContentType.json;
        if (origin != null) req.headers.set('Origin', origin);
        req.write(jsonEncode(body));
        final res = await req.close();
        return (res.statusCode, await utf8.decodeStream(res));
      }

      final bad = await post({'code': c.code, 'name': 'x'}, origin: 'http://evil.example');
      expect(bad.$1, HttpStatus.forbidden);
      final ok = await post({'code': c.code, 'name': 'آيفون'});
      expect(ok.$1, 200);
      expect(jsonDecode(ok.$2)['token'], isNotEmpty);

      final page = await (await client.get('127.0.0.1', server.boundPort, '/some/route')).close();
      expect(page.statusCode, 200);
      expect(await utf8.decodeStream(page), contains('alnaser web'));
      expect(page.headers.value('cache-control'), 'no-store');
      final out = await (await client.get('127.0.0.1', server.boundPort, '/..%2f..%2fserver.db')).close();
      expect(out.statusCode, HttpStatus.notFound);
      await out.drain<void>();
      client.close(force: true);
    });
  });
}
