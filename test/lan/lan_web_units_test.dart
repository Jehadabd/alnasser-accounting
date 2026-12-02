// test/lan/lan_web_units_test.dart
//
// 🧮 كل آيفون/متصفح وحدة في الترخيص — بكود البرنامج نفسه (LanWebAccess + سيرفر حقيقي):
//   • الربط يسجّل وحدة أولاً؛ لا رصيد/لا إنترنت ⇒ لا ربط، ويبقى الرمز صالحاً لمحاولة أخرى.
//   • إلغاء الربط يحرّر الوحدة؛ بلا إنترنت يُحفظ ويُعاد لاحقاً.
//   • متصفح مربوط قبل الوحدات يُسجَّل عند الصيانة إن بقي رصيد، وإلا يبقى مرفوضاً مع السبب.
//   • ترخيص قديم (stale/expired) يُجدَّد ثم يُعاد فحصه؛ أُلغي من الترخيص ⇒ يُزال ويُقطع.
//   • السيرفر يرفض متصفحاً بلا وحدة صالحة برمز «غير مرخّص» (4409) قبل أي طلب.

import 'dart:convert';
import 'dart:io';

import 'package:alnaser/lan/lan_codec.dart';
import 'package:alnaser/lan/lan_server.dart';
import 'package:alnaser/lan/lan_web_access.dart';
import 'package:alnaser/services/license_v4/license_token.dart';
import 'package:alnaser/services/seat_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// سيرفر ترخيص وهمي: رصيد وحدات، وأحكام على التراخيص.
class _FakeLicense {
  _FakeLicense(this.units);
  int units;
  bool online = true;
  final active = <String>{}; // unitId
  final verdicts = <String, String?>{}; // token -> verdict
  final released = <String>[];
  var _n = 0;
  final revokedOnServer = <String>{};

  Future<({String token, String unitId})> register(String wid, String name) async {
    if (!online) throw LanWebPairError('لا إنترنت على هذه الحاسبة');
    if (active.length >= units) throw LanWebPairError('كل الوحدات المسموحة في ترخيصك مستعملة');
    final id = 'D${++_n}';
    active.add(id);
    final t = 'tok-$id-1';
    verdicts[t] = null;
    return (token: t, unitId: id);
  }

  Future<bool> release(String id) async {
    if (!online) return false;
    active.remove(id);
    released.add(id);
    return true;
  }

  Future<({String? token, String? error})> refresh(String token, String wid) async {
    if (!online) return (token: null, error: 'NETWORK_ERROR');
    final id = token.split('-')[1];
    if (revokedOnServer.contains(id)) return (token: null, error: 'REVOKED');
    final t = 'tok-$id-${DateTime.now().microsecondsSinceEpoch}';
    verdicts[t] = null;
    return (token: t, error: null);
  }

  Future<String?> check(String token) async => verdicts.containsKey(token) ? verdicts[token] : 'invalid';

  void wire(LanWebAccess w) => w
    ..registerUnit = register
    ..releaseUnit = release
    ..refreshUnit = refresh
    ..checkUnit = check;
}

void main() {
  sqfliteFfiInit();

  group('الوحدات في LanWebAccess', () {
    late DateTime now;
    late MemoryLanWebDeviceStore store;
    late LanWebAccess w;
    late _FakeLicense lic;

    setUp(() {
      now = DateTime(2026, 12, 2, 12);
      store = MemoryLanWebDeviceStore();
      w = LanWebAccess(webRoot: 'x', store: store, now: () => now);
      lic = _FakeLicense(2)..wire(w);
    });

    test('الربط يأخذ وحدة ويحفظ ترخيص المتصفح', () async {
      final r = await w.pair(w.newPairCode().code, 'آيفون أحمد');
      final d = store.items.single;
      expect(d.hasUnit, isTrue);
      expect(d.unitId, 'D1');
      expect(d.unitWid.length, greaterThanOrEqualTo(16));
      expect(lic.active, {'D1'});
      expect(await w.unitVerdict((await w.check(r.token))!), isNull);
    });

    test('لا رصيد ⇒ لا ربط، والرمز يبقى صالحاً لمحاولة بعد تحرير وحدة', () async {
      lic.units = 0;
      final c = w.newPairCode();
      await expectLater(w.pair(c.code, 'x'), throwsA(isA<LanWebPairError>()));
      expect(store.items, isEmpty);
      lic.units = 1;
      await w.pair(c.code, 'x');
      expect(store.items.length, 1);
      await expectLater(w.pair(c.code, 'y'), throwsA(isA<LanWebPairError>()));
    });

    test('إلغاء الربط يحرّر الوحدة؛ بلا إنترنت يُحفظ ويُحرَّر عند الصيانة', () async {
      final a = await w.pair(w.newPairCode().code, 'a');
      final b = await w.pair(w.newPairCode().code, 'b');
      await w.revoke(a.deviceId);
      expect(lic.released, ['D1']);
      lic.online = false;
      await w.revoke(b.deviceId);
      expect(store.pending, ['D2']);
      expect(lic.active, {'D2'});
      lic.online = true;
      await w.syncUnits();
      expect(store.pending, isEmpty);
      expect(lic.active, isEmpty);
    });

    test('متصفح أقدم من الوحدات: يُسجَّل إن بقي رصيد، وإلا يبقى مرفوضاً مع السبب', () async {
      store.items = [
        LanWebDevice(id: 'old1', name: 'قديم 1', tokenHash: 'a' * 64, createdAt: now),
        LanWebDevice(id: 'old2', name: 'قديم 2', tokenHash: 'b' * 64, createdAt: now),
        LanWebDevice(id: 'old3', name: 'قديم 3', tokenHash: 'c' * 64, createdAt: now),
      ];
      expect(await w.unitVerdict((await w.devices()).first), 'unlicensed');
      await w.syncUnits();
      final ds = await w.devices();
      expect(ds.where((d) => d.hasUnit).length, 2);
      expect(w.unitErrors.keys, ['old3']);
      expect(await w.unitVerdict(ds[2]), 'unlicensed');
      // المحاولة التالية بالمعرّف نفسه (لا تُحجز وحدتان لو وصل الطلب الأول)
      final wid = ds[2].unitWid;
      await w.syncUnits();
      expect((await w.devices())[2].unitWid, wid);
    });

    test('ترخيص قديم يُجدَّد ثم يُفحص؛ المُلغى من الترخيص يُزال ويُقطع', () async {
      await w.pair(w.newPairCode().code, 'a');
      final d = (await w.devices()).single;
      lic.verdicts[d.unitToken] = 'stale';
      expect(await w.unitVerdict(d), isNull);
      expect(d.unitToken, isNot('tok-D1-1'));
      String? cut;
      w.onRevoked = (id) => cut = id;
      lic.revokedOnServer.add('D1');
      lic.verdicts[d.unitToken] = 'expired';
      expect(await w.unitVerdict(d), 'expired');
      expect(cut, d.id);
      expect(await w.devices(), isEmpty);
    });

    test('التجديد الدوري بعد 12 ساعة', () async {
      await w.pair(w.newPairCode().code, 'a');
      final t0 = (await w.devices()).single.unitToken;
      await w.syncUnits();
      expect((await w.devices()).single.unitToken, t0);
      now = now.add(const Duration(hours: 13));
      await w.syncUnits();
      expect((await w.devices()).single.unitToken, isNot(t0));
    });
  });

  test('الترخيص الموقَّع: رصيد الوحدات والحر منه', () {
    final p = LicensePayload({'max': 5, 'used': 3, 'um': 1, 'role': 'web', 'seats': 2});
    expect(p.unitsModel, isTrue);
    expect(p.unitsFree, 2);
    expect(p.isWeb, isTrue);
    expect(LicensePayload({'max': 2, 'used': 4, 'um': 1}).unitsFree, 0);
    expect(LicensePayload({'max': 2, 'seats': 3}).unitsFree, 0); // سيرفر أقدم: لا حجز
  });

  test('سيرفر ترخيص لم يُحدَّث بعد (بلا وحدات) ⇒ الربط والدخول كما كانا', () async {
    final w = LanWebAccess(webRoot: 'x', store: MemoryLanWebDeviceStore());
    final lic = _FakeLicense(0)..wire(w);
    w.unitsActive = () => false;
    final r = await w.pair(w.newPairCode().code, 'a');
    final d = (await w.check(r.token))!;
    expect(d.hasUnit, isFalse);
    expect(await w.unitVerdict(d), isNull);
    expect(lic.active, isEmpty);
  });

  test('ملف شاشات برنامج ويندوز = المحجوز + الحر (1..8)', () {
    expect(SeatService.runnerLimit(1, 0), 1);
    expect(SeatService.runnerLimit(1, 2), 3);
    expect(SeatService.runnerLimit(3, 9), 8);
    expect(SeatService.runnerLimit(0, -2), 1);
  });

  group('السيرفر والمتصفح بلا وحدة', () {
    late Directory tmp;
    late Database serverDb;
    late LanDatabaseServer server;
    late LanWebAccess web;
    late _FakeLicense lic;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('lan_web_units_');
      final dbPath = p.join(tmp.path, 'server.db');
      serverDb = await databaseFactoryFfi.openDatabase(dbPath,
          options: OpenDatabaseOptions(version: 1, onCreate: (db, _) => db.execute('CREATE TABLE t (id INTEGER PRIMARY KEY)')));
      web = LanWebAccess(webRoot: tmp.path, store: MemoryLanWebDeviceStore());
      lic = _FakeLicense(1)..wire(web);
      server = LanDatabaseServer(
          databasePath: dbPath, secret: 's-123', port: 0, enableDiscovery: false, web: web, log: (_) {});
      await server.start();
    });

    tearDown(() async {
      await server.stop();
      await serverDb.close();
      await tmp.delete(recursive: true);
    });

    Future<(WebSocket, Stream<dynamic>)> browser(String token) async {
      final ws = await WebSocket.connect('ws://127.0.0.1:${server.boundPort}/db');
      final s = ws.asBroadcastStream();
      ws.add(jsonEncode({
        'auth': {'proto': lanProtocolVersion, 'client': 'Safari', 'web': token}
      }));
      return (ws, s);
    }

    test('وحدة صالحة ⇒ يدخل؛ أُلغيت من الترخيص ⇒ يُرفض ويُقطع', () async {
      final r = await web.pair(web.newPairCode().code, 'آيفون');
      final (ws, s) = await browser(r.token);
      expect(jsonDecode(await s.first as String), contains('hello'));
      final closed = s.drain<void>();
      final d = (await web.devices()).single;
      lic.verdicts[d.unitToken] = 'revoked';
      lic.revokedOnServer.add(d.unitId);
      await server.recheckLicenses();
      await closed.timeout(const Duration(seconds: 5));
      // قد يسبق القطعَ تأكيدُ السيرفر للإلغاء (يُزال المتصفح هنا) — كلاهما رفض
      expect(ws.closeCode, anyOf(lanCloseNotLicensed, lanCloseBadKey));
      final (ws2, s2) = await browser(r.token);
      await s2.drain<void>();
      expect(ws2.closeCode, anyOf(lanCloseNotLicensed, lanCloseBadKey));
      expect(server.clients, isEmpty);
    });

    test('متصفح بلا وحدة (أقدم من الوحدات ولا رصيد) ⇒ 4409 قبل أي طلب', () async {
      lic.units = 0;
      final mem = MemoryLanWebDeviceStore();
      final token = 'legacy-token-0123456789abcdefghij';
      mem.items = [
        LanWebDevice(id: 'old', name: 'قديم', tokenHash: LanWebAccess.hashToken(token), createdAt: DateTime.now())
      ];
      await server.stop();
      web = LanWebAccess(webRoot: tmp.path, store: mem);
      lic.wire(web);
      server = LanDatabaseServer(
          databasePath: p.join(tmp.path, 'server.db'), secret: 's-123', port: 0, enableDiscovery: false, web: web, log: (_) {});
      await server.start();
      final (ws, s) = await browser(token);
      await s.drain<void>();
      expect(ws.closeCode, lanCloseNotLicensed);
      expect(server.clients, isEmpty);
    });
  });
}
