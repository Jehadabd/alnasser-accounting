// lib/erp/delivery/waseet_sync.dart
//
// 🔄 طلبات «الوسيط» بين قاعدة البرنامج وخادم الناصر:
//   • prepare: طلب توصيل محلي للفاتورة (يُحدَّث ما دام لم يُرسل).
//   • send: مفتاح إرسال يُحجز مرة واحدة للطلب ⇒ إعادة الضغط أو انقطاع الشبكة لا تُنشئ طلبين.
//     انقطاع أثناء الإرسال ⇒ «غير مؤكد»: لا إعادة حتى يتحقق المستخدم في تطبيق الوسيط.
//   • sync: الحالات من الخادم (يسأل الوسيط كل 15 دقيقة) ← الطلبات المحلية بمفتاحها.
// الحساب والتسوية كما هما في delivery_store (التحصيل − الأجرة، وصل قبض، أجور على حساب الشركة).

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../erp_common.dart';
import 'delivery_models.dart';
import 'delivery_store.dart';
import 'waseet_link.dart';

/// بيانات الفاتورة التي يحتاجها طلب التوصيل.
class InvoiceForDelivery {
  const InvoiceForDelivery({
    required this.invoiceId,
    required this.invoiceNumber,
    required this.customerName,
    required this.phone,
    required this.address,
    required this.dueFils,
    this.customerId,
  });
  final int invoiceId;

  /// حساب الزبون في سجل الديون (فاتورة الدين) — يُنقل دينه لشركة التوصيل عند التسوية.
  final int? customerId;
  final String invoiceNumber, customerName, phone, address;

  /// ما يدفعه الزبون عن الفاتورة عند الباب (قبل أجور التوصيل).
  final int dueFils;
}

class WaseetSync {
  WaseetSync({DeliveryStore? store, WaseetLink? link, Future<SharedPreferences> Function()? prefs})
      : store = store ?? DeliveryStore(),
        link = link ?? WaseetLink(),
        _prefs = prefs ?? SharedPreferences.getInstance;

  final DeliveryStore store;
  final WaseetLink link;
  final Future<SharedPreferences> Function() _prefs;
  static const _sinceKey = 'waseet_sync_since_v1';

  static int _fils(int iqd) => iqd * 100;
  static int _iqd(int fils) => (fils / 100).round();

  /// طلب التوصيل المحلي للفاتورة، يُنشأ أو يُحدَّث ما دام لم يُرسل. المُرسل لا يتغيّر هنا
  /// (تعديله من لوحة التوصيل عبر الوسيط نفسه، وقبل استلام المندوب فقط).
  /// [companyId] شركة تُسجَّل يدوياً، أو null للوسيط.
  Future<DeliveryOrder> prepare(InvoiceForDelivery inv, DeliveryExt draft,
      {required int feeFils, int? companyId, String note = ''}) async {
    final cid = companyId ?? (await store.waseetCompany()).id!;
    final cur = await store.orderOfInvoice(inv.invoiceId);
    if (cur != null && (cur.isSent || cur.ext?.ref != null)) return cur;
    final o = DeliveryOrder(
      id: cur?.id,
      companyId: cid,
      invoiceId: inv.invoiceId,
      invoiceNumber: inv.invoiceNumber,
      customerName: inv.customerName,
      phone: inv.phone,
      area: [draft.cityName, draft.regionName].where((x) => x.isNotEmpty).join(' — '),
      address: inv.address,
      codFils: codFor(dueFils: inv.dueFils, feeFils: feeFils, payer: draft.feePayer),
      feeFils: feeFils,
      note: note,
      createdAt: cur?.createdAt ?? DateTime.now(),
      updatedAt: DateTime.now(),
      ext: draft.copyWith(customerId: inv.customerId, dueFils: inv.dueFils < 0 ? 0 : inv.dueFils),
    );
    final id = await store.saveOrder(o);
    return (await store.orderById(id))!;
  }

  WaseetOrderInput _input(DeliveryOrder o, {int? codFils}) {
    final x = o.ext ?? DeliveryExt.none;
    return WaseetOrderInput(
      name: o.customerName,
      mobile: o.phone,
      mobile2: x.phone2,
      cityId: x.cityId ?? '',
      regionId: x.regionId ?? '',
      location: o.address.trim().isEmpty ? o.area : o.address,
      goods: x.goods,
      items: x.items,
      priceIqd: _iqd(codFils ?? o.codFils),
      packageSize: x.packageSize ?? '',
      notes: [if (o.invoiceNumber.isNotEmpty) 'فاتورة ${o.invoiceNumber}', o.note].where((s) => s.trim().isNotEmpty).join(' — '),
    );
  }

  /// يرسل الطلب للوسيط. [codFils] المبلغ المؤكد من المستخدم (يُحفظ للطلب قبل الإرسال).
  Future<DeliveryOrder> send(DeliveryOrder o, {int? codFils}) async {
    if (o.id == null) throw ErpException('احفظ الفاتورة أولاً');
    if (o.isSent) return o;
    if (o.ext?.state == ExtState.uncertain) {
      throw ErpException('إرسال سابق لم يُعرف مصيره — تحقق في تطبيق الوسيط، ثم «لم يصل، أعد الإرسال»');
    }
    final why = (o.ext ?? DeliveryExt.none).missing();
    if (why != null) throw ErpException(why);
    if (o.phone.trim().isEmpty) throw ErpException('اكتب رقم موبايل الزبون');
    if (o.settled) throw ErpException('طلب مُسوّى');
    var cur = o;
    if (codFils != null && codFils != o.codFils) {
      if (codFils < 0) throw ErpException('المبلغ لا يكون سالباً');
      await store.saveOrder(o.withCod(codFils));
      cur = (await store.orderById(o.id!))!;
    }
    final ref = await store.sendRef(cur.id!, () => 'o${const Uuid().v4().replaceAll('-', '')}');
    try {
      final s = await link.send(ref, _input(cur));
      return await _apply(s) ?? cur;
    } on DeliveryLinkException catch (e) {
      if (e.uncertain) {
        await store.applyRemote(ref: ref, state: ExtState.uncertain);
      } else if (e.code != 'in_progress') {
        // رُفض صراحة (أو لا حساب): لم يُنشأ شيء ⇒ يُترك المفتاح لإرسال جديد بعد التصحيح
        await store.dropRef(cur.id!);
      }
      rethrow;
    }
  }

  /// تحقق المستخدم أن الإرسال «غير المؤكد» لم يصل للوسيط ⇒ يُلغى المفتاح ليُرسل من جديد.
  Future<void> dismissUncertain(DeliveryOrder o) async {
    final ref = o.ext?.ref;
    if (ref == null || o.isSent) return;
    await link.dismiss(ref);
    await store.dropRef(o.id!);
  }

  /// تعديل طلب ما زال بانتظار المندوب (المبلغ أو العنوان...).
  Future<DeliveryOrder> edit(DeliveryOrder o) async {
    final ref = o.ext?.ref;
    if (ref == null || !o.isSent) throw ErpException('الطلب لم يُرسل بعد');
    if (o.ext?.state != ExtState.pending) throw ErpException('لا يُعدَّل الطلب بعد أن يستلمه المندوب');
    await store.saveOrder(o);
    final s = await link.edit(ref, _input(o));
    return await _apply(s) ?? o;
  }

  Future<DeliveryOrder?> _apply(RemoteShipment s) {
    final state = ExtStateX.parse(s.state);
    if (state == null) return Future.value(null);
    return store.applyRemote(
      ref: s.ref,
      state: state,
      qrId: s.qrId,
      statusText: s.statusText,
      driverNote: s.issueNote,
      feeFils: s.feeIqd == null ? null : _fils(s.feeIqd!),
      codFils: s.priceIqd == null ? null : _fils(s.priceIqd!),
      paidByDriver: s.paidByDriver,
      extInvoiceId: s.invoiceId,
    );
  }

  /// يجلب ما تغيّر من الخادم. يعيد الطلبات التي صارت «راجعة» الآن (لسؤال إرجاع البضاعة).
  Future<List<DeliveryOrder>> sync({bool askServerNow = false}) async {
    if (askServerNow) await link.refreshNow();
    final prefs = await _prefs();
    var since = prefs.getInt(_sinceKey) ?? 0;
    final returned = <DeliveryOrder>[];
    for (var page = 0; page < 20; page++) {
      final r = await link.changes(since);
      for (final s in r.items) {
        final was = (await store.orderByRef(s.ref))?.ext?.state;
        final o = await _apply(s);
        final nowReturned = o?.ext?.state == ExtState.returned && was != ExtState.returned;
        if (nowReturned && o!.ext!.returnStock == ReturnStock.undecided) returned.add(o);
        if (s.updatedAt > since) since = s.updatedAt;
      }
      if (r.items.length < 500) break;
    }
    await prefs.setInt(_sinceKey, since);
    return returned;
  }
}
