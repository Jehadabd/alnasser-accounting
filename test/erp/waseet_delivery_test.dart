// test/erp/waseet_delivery_test.dart
//
// 🚚 التوصيل عبر الوسيط في البرنامج (بخادم مزيف):
//   • مبلغ التحصيل: المتبقي + الأجور إن دفعها الزبون.
//   • خانات اللوحة والمال عند الشركات.
//   • قاعدة قديمة بلا أعمدة الربط تُرقّى دون فقد طلباتها.
//   • الإرسال: مفتاح واحد للطلب، والإعادة لا ترسل مرتين؛ «غير مؤكد» يبقى حتى يتحقق المستخدم؛
//     الرفض يحرر المفتاح.
//   • المزامنة: الحالة والأجرة من الوسيط، والطلب المُسوّى لا تتغير أرقامه، والراجع يُسأل عنه.

import 'dart:convert';

import 'package:alnaser/erp/delivery/delivery_dashboard.dart' show DashSummary;
import 'package:alnaser/erp/delivery/delivery_models.dart';
import 'package:alnaser/erp/delivery/delivery_store.dart';
import 'package:alnaser/erp/delivery/waseet_link.dart';
import 'package:alnaser/erp/delivery/waseet_sync.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _ext = DeliveryExt(cityId: '1', cityName: 'بغداد', regionId: '5', regionName: 'الكرادة', goods: 'ملابس', items: 2, packageSize: '1');
const _inv = InvoiceForDelivery(
    invoiceId: 7, invoiceNumber: 'A-7', customerName: 'سعدون', phone: '07701234567', address: 'قرب الجسر', dueFils: 2500000);

/// خادم الناصر المزيف: يسجّل الطلبات، ويرد حسب [mode].
class _Server {
  String mode = 'ok'; // ok | reject | down
  final sent = <Map<String, dynamic>>[];
  final changes = <Map<String, dynamic>>[];
  late final client = MockClient((r) async {
    final path = r.url.path.replaceFirst('/api/v1/delivery', '');
    expect(r.headers['authorization'], 'License LIC');
    if (r.method == 'POST' && path == '/orders') {
      if (mode == 'down') throw http.ClientException('offline');
      if (mode == 'reject') return _json({'error': 'rejected', 'message': 'المنطقة غير صحيحة'}, 422);
      final b = jsonDecode(r.body) as Map<String, dynamic>;
      sent.add(b);
      return _json({'shipment': {'ref': b['ref'], 'state': 'pending', 'qrId': '9001', 'price': b['order']['price'], 'fee': 5000, 'updatedAt': 1}});
    }
    if (r.method == 'DELETE' && path.startsWith('/orders/')) return _json({'ok': true});
    if (r.method == 'POST' && path == '/orders/refresh') return _json({'changed': 0});
    if (r.method == 'GET' && path == '/orders') return _json({'shipments': changes, 'now': 99});
    return http.Response('{}', 404);
  });
  static http.Response _json(Object o, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(o)), status, headers: {'content-type': 'application/json; charset=utf-8'});
}

Future<({WaseetSync sync, DeliveryStore store, _Server server, Database db})> _setup() async {
  final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath, options: OpenDatabaseOptions(singleInstance: false));
  await DeliveryStore.ensureSchema(db);
  final store = DeliveryStore(db: () async => db);
  final server = _Server();
  final link = WaseetLink(client: server.client, serverUrl: () async => 'https://w.example', license: () => 'LIC');
  return (sync: WaseetSync(store: store, link: link), store: store, server: server, db: db);
}

void main() {
  sqfliteFfiInit();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('💰 التحصيل: المتبقي + الأجور إن دفعها الزبون، ولا سالب', () {
    expect(codFor(dueFils: 2500000, feeFils: 500000, payer: FeePayer.customer), 3000000);
    expect(codFor(dueFils: 2500000, feeFils: 500000, payer: FeePayer.shop), 2500000);
    expect(codFor(dueFils: -100, feeFils: 500000, payer: FeePayer.shop), 0);
  });

  test('📊 خانات اللوحة: «مشكلة» و«غير مؤكد» مع الراجعة، والمال عند الشركات للواصلة غير المسوّاة', () {
    DeliveryOrder o(ExtState? s, {int? settlement}) => DeliveryOrder(
        companyId: 1, customerName: 'x', codFils: 3000000, feeFils: 500000, createdAt: DateTime(2026), settlementId: settlement,
        status: s?.local ?? DeliveryStatus.out, ext: s == null ? null : DeliveryExt(ref: 'r', state: s));
    final sum = DashSummary.of([
      o(ExtState.pending),
      o(ExtState.out),
      o(null), // طلب يدوي «مع المندوب»
      o(ExtState.delivered),
      o(ExtState.delivered, settlement: 3),
      o(ExtState.issue),
      o(ExtState.uncertain),
      o(ExtState.returned),
      o(ExtState.cancelled),
    ]);
    expect(sum.counts[DashBucket.waiting], 1);
    expect(sum.counts[DashBucket.onWay], 2);
    expect(sum.counts[DashBucket.arrived], 2);
    expect(sum.counts[DashBucket.problem], 3);
    expect(sum.heldFils, 2500000, reason: 'المُسوّاة لا تُحسب');
    expect(ExtState.issue.local, DeliveryStatus.out);
    expect(ExtState.uncertain.local, DeliveryStatus.pending);
  });

  test('🗄️ قاعدة قديمة بلا أعمدة الربط تُرقّى وتبقى طلباتها', () async {
    final db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath, options: OpenDatabaseOptions(singleInstance: false));
    addTearDown(db.close);
    await db.execute('CREATE TABLE delivery_companies (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, phone TEXT, notes TEXT, customer_id INTEGER, default_fee_fils INTEGER NOT NULL DEFAULT 0, active INTEGER NOT NULL DEFAULT 1)');
    await db.execute('''CREATE TABLE delivery_orders (id INTEGER PRIMARY KEY AUTOINCREMENT, company_id INTEGER NOT NULL, invoice_id INTEGER, invoice_number TEXT,
        customer_name TEXT NOT NULL, phone TEXT, area TEXT, address TEXT, cod_fils INTEGER NOT NULL DEFAULT 0, fee_fils INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'pending', note TEXT, created_at TEXT NOT NULL, updated_at TEXT, settlement_id INTEGER)''');
    await db.insert('delivery_companies', {'name': 'قديمة'});
    await db.insert('delivery_orders', {'company_id': 1, 'customer_name': 'قديم', 'cod_fils': 100, 'created_at': '2026-01-01'});
    await DeliveryStore.ensureSchema(db);
    await DeliveryStore.ensureSchema(db); // مرتين بلا خطأ
    final store = DeliveryStore(db: () async => db);
    final old = (await store.orders()).single;
    expect(old.customerName, 'قديم');
    expect(old.ext, isNull, reason: 'طلب يدوي');
    final w1 = await store.waseetCompany();
    final w2 = await store.waseetCompany();
    expect(w1.id, w2.id, reason: 'شركة وسيط واحدة');
    expect(w1.isWaseet, isTrue);
  });

  test('📤 الإرسال: مفتاح واحد، والإعادة لا ترسل مرتين، والمبلغ المؤكد يُحفظ', () async {
    final t = await _setup();
    addTearDown(t.db.close);
    final o = await t.sync.prepare(_inv, _ext, feeFils: 500000);
    expect(o.codFils, 3000000, reason: 'المتبقي + أجور الزبون');
    expect(o.ext!.cityName, 'بغداد');
    // تعديل الفاتورة قبل الإرسال يحدّث الطلب نفسه
    final again = await t.sync.prepare(_inv, _ext.copyWith(feePayer: FeePayer.shop), feeFils: 500000);
    expect(again.id, o.id);
    expect(again.codFils, 2500000);

    final sent = await t.sync.send(again, codFils: 2600000);
    expect(sent.isSent, isTrue);
    expect(sent.ext!.qrId, '9001');
    expect(sent.ext!.state, ExtState.pending);
    expect(sent.feeFils, 500000, reason: 'أجرة الوسيط الفعلية');
    expect(sent.codFils, 2600000);
    expect(t.server.sent.single['order']['price'], 26000);
    expect(t.server.sent.single['order']['mobile'], '07701234567');

    await t.sync.send(sent);
    expect(t.server.sent.length, 1, reason: 'المُرسل لا يُرسل ثانية');
    // الفاتورة بعد الإرسال: الطلب لا يتغير من «المزيد»
    final locked = await t.sync.prepare(_inv, _ext.copyWith(goods: 'غيره'), feeFils: 0);
    expect(locked.ext!.goods, 'ملابس');
  });

  test('⚠️ انقطاع أثناء الإرسال ⇒ «غير مؤكد» بلا إعادة تلقائية، والرفض يحرر المفتاح', () async {
    final t = await _setup();
    addTearDown(t.db.close);
    var o = await t.sync.prepare(_inv, _ext, feeFils: 500000);

    t.server.mode = 'reject';
    await expectLater(t.sync.send(o), throwsA(isA<DeliveryLinkException>().having((e) => e.message, 'msg', 'المنطقة غير صحيحة')));
    o = (await t.store.orderById(o.id!))!;
    expect(o.ext!.ref, isNull, reason: 'رُفض: لم يُنشأ شيء');

    t.server.mode = 'down';
    await expectLater(t.sync.send(o), throwsA(isA<DeliveryLinkException>().having((e) => e.uncertain, 'uncertain', isTrue)));
    o = (await t.store.orderById(o.id!))!;
    final ref = o.ext!.ref;
    expect(o.ext!.state, ExtState.uncertain);
    t.server.mode = 'ok';
    await expectLater(t.sync.send(o), throwsA(anything), reason: 'لا إعادة قبل التحقق');
    expect(t.server.sent, isEmpty);

    await t.sync.dismissUncertain(o);
    o = (await t.store.orderById(o.id!))!;
    expect(o.ext!.ref, isNull);
    final sent = await t.sync.send(o);
    expect(sent.isSent, isTrue);
    expect(sent.ext!.ref, isNot(ref), reason: 'مفتاح جديد بعد التحقق');
  });

  test('🔄 المزامنة: الحالة من الوسيط، والمُسوّى لا تتغير أرقامه، والراجع يُسأل عنه مرة', () async {
    final t = await _setup();
    addTearDown(t.db.close);
    final a = await t.sync.send(await t.sync.prepare(_inv, _ext, feeFils: 500000));
    final b = await t.sync.send(await t.sync.prepare(
        const InvoiceForDelivery(invoiceId: 8, invoiceNumber: 'A-8', customerName: 'ب', phone: '07701111111', address: 'x', dueFils: 1000000),
        _ext,
        feeFils: 0));
    // ب تُسلَّم ثم تُسوّى محلياً
    await t.store.applyRemote(ref: b.ext!.ref!, state: ExtState.delivered);
    await t.store.settle(b.companyId);

    t.server.changes
      ..add({'ref': a.ext!.ref, 'state': 'returned', 'qrId': '9001', 'status': 'راجع للمخزن', 'issueNote': 'الزبون رفض', 'fee': 6000, 'price': 30000, 'updatedAt': 50})
      ..add({'ref': b.ext!.ref, 'state': 'returned', 'qrId': '9002', 'fee': 9000, 'price': 1, 'updatedAt': 60})
      ..add({'ref': 'unknown-ref-123', 'state': 'delivered', 'updatedAt': 70});
    final returned = await t.sync.sync(askServerNow: true);
    // كلاهما رجع للتو: يُسأل عن بضاعتهما (حتى المُسوّى — البضاعة رجعت فعلاً)، والمجهول يُهمل
    expect(returned.map((o) => o.id), [a.id, b.id]);

    final a2 = (await t.store.orderById(a.id!))!;
    expect(a2.status, DeliveryStatus.returned);
    expect(a2.ext!.driverNote, 'الزبون رفض');
    expect(a2.feeFils, 600000);
    final b2 = (await t.store.orderById(b.id!))!;
    expect(b2.settled, isTrue);
    expect(b2.status, DeliveryStatus.delivered, reason: 'المُسوّى: الحالة والأرقام كما سُوّيت');
    expect(b2.codFils, 1000000);
    expect(b2.ext!.state, ExtState.returned, reason: 'لكن حالة الوسيط تظهر');

    // المزامنة الثانية لا تسأل عن الراجع ثانية
    expect(await t.sync.sync(), isEmpty);
    await t.store.setReturnStock(a.id!, ReturnStock.kept);
    expect((await t.store.orderById(a.id!))!.ext!.returnStock, ReturnStock.kept);
  });
}
