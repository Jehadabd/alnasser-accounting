// lib/erp/delivery/invoice_delivery_section.dart
//
// 🚚 قسم «التوصيل» في نافذة «المزيد» بشاشة الفاتورة: «هذه الفاتورة توصيل»، الشركة (الوسيط أو
// شركة تُسجَّل يدوياً)، المحافظة والمنطقة من قوائم الوسيط، العنوان، الرقم الثاني، من يدفع الأجور،
// نوع البضاعة وعدد القطع وحجم الطرد. الإرسال نفسه بعد حفظ الفاتورة (invoice_delivery_flow.dart).
// هنا واجهة وحالة فقط.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart' show Database;

import '../erp_common.dart' show erpDb;
import 'delivery_models.dart';
import 'delivery_store.dart';
import 'waseet_link.dart';

class InvoiceDeliveryDraft {
  InvoiceDeliveryDraft({WaseetLink? link, DeliveryStore? store, Future<Database> Function()? db})
      : _link = link ?? WaseetLink(),
        _store = store ?? DeliveryStore(),
        _db = db ?? erpDb;
  final WaseetLink _link;
  final DeliveryStore _store;
  final Future<Database> Function() _db;

  bool enabled = false;

  /// الشركة المختارة (null = الوسيط).
  int? manualCompanyId;
  DeliveryExt ext = const DeliveryExt();
  final location = TextEditingController();
  final phone2 = TextEditingController();
  final goods = TextEditingController();
  final items = TextEditingController(text: '1');
  final fee = TextEditingController();

  /// الطلب المحفوظ لهذه الفاتورة (إن وُجد) — المُرسل يُعرض ولا يُعدَّل هنا.
  DeliveryOrder? saved;

  // قوائم الوسيط (تُجلب عند فتح القسم)
  List<WaseetPlace> cities = const [], regions = const [], sizes = const [];
  List<DeliveryCompany> manualCompanies = const [];
  String? loadError;
  bool loading = false;

  bool get isWaseet => manualCompanyId == null;
  /// 📒 سبب يمنع حفظ الفاتورة، أو null. فاتورة «الوسيط» تُحفظ «دين»: المال لم يصل بعد، وعند
  /// التسوية ينتقل دينها من الزبون إلى حساب الشركة. «نقد» كان سيُدخل المبلغ الصندوق قبل وصوله.
  String? saveBlocker({required String paymentType}) {
    if (!enabled || !isWaseet || locked) return null;
    if (paymentType != 'دين') {
      return 'فاتورة التوصيل عبر الوسيط تُحفظ «دين»: المال لم يصل بعد، وعند التسوية ينتقل دينها إلى حساب '
          'الوسيط تلقائياً. إن دفع الزبون جزءاً مقدماً فاكتبه في «المدفوع».';
    }
    return null;
  }

  bool get locked => saved?.isSent == true || saved?.ext?.state == ExtState.uncertain || saved?.settled == true;
  int get feeFils => (int.tryParse(fee.text.replaceAll(',', '').trim()) ?? 0) * 100;

  /// القيم الحالية في الطلب (يكمّل ما في الحقول).
  DeliveryExt current() => ext.copyWith(
        phone2: phone2.text.trim(),
        goods: goods.text.trim(),
        items: int.tryParse(items.text.trim()) ?? 0,
      );

  void clear() {
    enabled = false;
    manualCompanyId = null;
    ext = const DeliveryExt();
    saved = null;
    location.clear();
    phone2.clear();
    goods.clear();
    items.text = '1';
    fee.clear();
    regions = const [];
  }

  /// 💾 ما كُتب في القسم (للمسودة والفاتورة المعلّقة) — حقول المستخدم فقط، لا الطلب المحفوظ
  /// ولا مفتاح الإرسال: الطلب يُنشأ من جديد عند حفظ الفاتورة. null إن لم تكن الفاتورة توصيلاً.
  Map<String, Object?>? toDraft() {
    if (!enabled) return null;
    final x = current();
    return {
      'v': 1,
      'company': manualCompanyId,
      'location': location.text,
      'fee': fee.text,
      'phone2': x.phone2,
      'city_id': x.cityId,
      'city_name': x.cityName,
      'region_id': x.regionId,
      'region_name': x.regionName,
      'goods': x.goods,
      'items': x.items,
      'package_size': x.packageSize,
      'fee_payer': x.feePayer.name,
    };
  }

  /// يعيد ما حفظه [toDraft]. قيمة تالفة أو من إصدار آخر تُترك (القسم فارغ) بلا خطأ.
  void restoreDraft(Object? m) {
    clear();
    if (m is! Map || m['v'] != 1) return;
    String? str(String k) => m[k] is String && (m[k] as String).isNotEmpty ? m[k] as String : null;
    enabled = true;
    manualCompanyId = m['company'] is int ? m['company'] as int : null;
    location.text = str('location') ?? '';
    fee.text = str('fee') ?? '';
    phone2.text = str('phone2') ?? '';
    goods.text = str('goods') ?? '';
    final n = m['items'] is int ? m['items'] as int : 1;
    items.text = '${n < 1 ? 1 : n}';
    ext = DeliveryExt(
      cityId: str('city_id'),
      cityName: str('city_name') ?? '',
      regionId: str('region_id'),
      regionName: str('region_name') ?? '',
      packageSize: str('package_size'),
      feePayer: m['fee_payer'] == 'shop' ? FeePayer.shop : FeePayer.customer,
    );
  }

  /// ⏸️ يحفظ ما كُتب في القسم على فاتورة معلّقة (أو يمسحه إن لم تكن توصيلاً).
  Future<void> saveHeld(int invoiceId) async {
    final m = toDraft();
    final db = await _db();
    await db.rawInsert(
        'INSERT INTO invoice_extras (invoice_id, delivery_draft) VALUES (?, ?) '
        'ON CONFLICT(invoice_id) DO UPDATE SET delivery_draft = excluded.delivery_draft',
        [invoiceId, m == null ? null : jsonEncode(m)]);
  }

  /// فتح فاتورة: طلبها إن وُجد؛ وإلا ما كُتب فيها وهي معلّقة.
  Future<void> loadFor(int invoiceId) async {
    clear();
    final o = await _store.orderOfInvoice(invoiceId);
    if (o == null) {
      final r = await (await _db())
          .query('invoice_extras', columns: ['delivery_draft'], where: 'invoice_id = ?', whereArgs: [invoiceId], limit: 1);
      final raw = r.isEmpty ? null : r.first['delivery_draft'];
      if (raw is String && raw.isNotEmpty) {
        try {
          restoreDraft(jsonDecode(raw));
        } on FormatException {
          clear();
        }
      }
      return;
    }
    final company = (await _store.companies()).where((c) => c.id == o.companyId).firstOrNull;
    saved = o;
    enabled = true;
    manualCompanyId = company?.isWaseet == false ? company!.id : null;
    ext = o.ext ?? const DeliveryExt();
    location.text = o.address;
    phone2.text = ext.phone2;
    goods.text = ext.goods;
    items.text = '${ext.items}';
    fee.text = o.feeFils == 0 ? '' : '${(o.feeFils / 100).round()}';
  }

  void dispose() {
    for (final c in [location, phone2, goods, items, fee]) {
      c.dispose();
    }
  }

  /// يجلب القوائم مرة (الخادم يخزّنها أسبوعاً).
  Future<void> ensureLists(StateSetter setD) async {
    if (loading) return;
    loading = true;
    loadError = null;
    try {
      manualCompanies = (await _store.companies(activeOnly: true)).where((c) => !c.isWaseet).toList();
      if (cities.isEmpty) cities = await _link.cities();
      if (sizes.isEmpty) sizes = await _link.sizes();
      if (ext.cityId != null && regions.isEmpty) regions = await _link.regions(ext.cityId!);
      if (ext.packageSize == null && sizes.isNotEmpty) ext = ext.copyWith(packageSize: sizes.first.id);
    } on DeliveryLinkException catch (e) {
      loadError = e.notConnected ? 'اربط حساب الوسيط أولاً: «شركات التوصيل» ← «حساب الوسيط»' : e.message;
    } catch (e) {
      loadError = '$e';
    } finally {
      loading = false;
      setD(() {});
    }
  }

  Future<void> _pickCity(String? id, StateSetter setD) async {
    final c = cities.where((x) => x.id == id).firstOrNull;
    if (c == null) return;
    setD(() {
      ext = ext.copyWith(cityId: c.id, cityName: c.name, clearRegion: true);
      regions = const [];
    });
    try {
      final r = await _link.regions(c.id);
      setD(() => regions = r);
    } on DeliveryLinkException catch (e) {
      setD(() => loadError = e.message);
    }
  }

  /// حقول القسم. [address] عنوان الزبون من الفاتورة (يُقترح للوصف إن كان فارغاً).
  List<Widget> build(
    BuildContext context,
    StateSetter setD, {
    required bool editable,
    required String address,
    required InputDecoration Function(String label, IconData icon) dec,
    required VoidCallback onChanged,
  }) {
    final can = editable && !locked;
    void changed([_]) => onChanged();
    if (enabled && cities.isEmpty && !loading && loadError == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => ensureLists(setD));
    }
    return [
      SwitchListTile(
        key: const ValueKey('deliveryOn'),
        contentPadding: EdgeInsets.zero,
        value: enabled,
        onChanged: can
            ? (v) => setD(() {
                  enabled = v;
                  if (v && location.text.trim().isEmpty) location.text = address.trim();
                  changed();
                })
            : null,
        title: const Text('هذه الفاتورة توصيل', style: TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(saved == null ? 'يُرسل الطلب لشركة التوصيل بعد حفظ الفاتورة' : _savedLine(saved!)),
      ),
      if (enabled) ...[
        if (loading) const LinearProgressIndicator(),
        if (loadError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(loadError!, style: const TextStyle(color: Color(0xFFB91C1C), fontWeight: FontWeight.w600)),
          ),
        DropdownButtonFormField<int?>(
          key: ValueKey('deliveryCompany_$manualCompanyId'),
          initialValue: manualCompanyId,
          decoration: dec('الشركة', Icons.local_shipping_outlined),
          items: [
            const DropdownMenuItem(value: null, child: Text('الوسيط (إرسال تلقائي)')),
            for (final c in manualCompanies) DropdownMenuItem(value: c.id, child: Text('${c.name} (تسجيل يدوي)')),
          ],
          onChanged: can
              ? (v) => setD(() {
                    manualCompanyId = v;
                    changed();
                  })
              : null,
        ),
        const SizedBox(height: 10),
        if (isWaseet) ...[
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                key: ValueKey('city_${ext.cityId}_${cities.length}'),
                initialValue: cities.any((c) => c.id == ext.cityId) ? ext.cityId : null,
                isExpanded: true,
                decoration: dec('المحافظة', Icons.map_outlined),
                items: [for (final c in cities) DropdownMenuItem(value: c.id, child: Text(c.name))],
                onChanged: can
                    ? (v) {
                        changed();
                        _pickCity(v, setD);
                      }
                    : null,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: DropdownButtonFormField<String>(
                key: ValueKey('region_${ext.cityId}_${ext.regionId}_${regions.length}'),
                initialValue: regions.any((r) => r.id == ext.regionId) ? ext.regionId : null,
                isExpanded: true,
                decoration: dec('المنطقة', Icons.place_outlined),
                items: [for (final r in regions) DropdownMenuItem(value: r.id, child: Text(r.name))],
                onChanged: can
                    ? (v) {
                        final r = regions.where((x) => x.id == v).firstOrNull;
                        if (r == null) return;
                        setD(() => ext = ext.copyWith(regionId: r.id, regionName: r.name));
                        changed();
                      }
                    : null,
              ),
            ),
          ]),
          const SizedBox(height: 10),
        ],
        TextField(
          controller: location,
          enabled: can,
          maxLength: 300,
          decoration: dec('وصف العنوان (أقرب نقطة دالة)', Icons.signpost_outlined).copyWith(counterText: ''),
          onChanged: changed,
        ),
        const SizedBox(height: 10),
        TextField(
          controller: phone2,
          enabled: can,
          keyboardType: TextInputType.phone,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ٠-٩]')), LengthLimitingTextInputFormatter(16)],
          decoration: dec('رقم ثانٍ للزبون (اختياري)', Icons.phone_android_outlined),
          onChanged: changed,
        ),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            flex: 3,
            child: TextField(
              controller: goods,
              enabled: can,
              maxLength: 100,
              decoration: dec('نوع البضاعة', Icons.category_outlined).copyWith(counterText: ''),
              onChanged: changed,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: items,
              enabled: can,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
              decoration: dec('القطع', Icons.numbers),
              onChanged: changed,
            ),
          ),
        ]),
        if (isWaseet && sizes.isNotEmpty) ...[
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey('size_${ext.packageSize}'),
            initialValue: sizes.any((s) => s.id == ext.packageSize) ? ext.packageSize : null,
            decoration: dec('حجم الطرد', Icons.inventory_2_outlined),
            items: [for (final s in sizes) DropdownMenuItem(value: s.id, child: Text(s.name))],
            onChanged: can
                ? (v) {
                    setD(() => ext = ext.copyWith(packageSize: v));
                    changed();
                  }
                : null,
          ),
        ],
        const SizedBox(height: 10),
        const Text('أجور التوصيل يدفعها:', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        SegmentedButton<FeePayer>(
          segments: const [
            ButtonSegment(value: FeePayer.customer, label: Text('الزبون'), icon: Icon(Icons.person_outline)),
            ButtonSegment(value: FeePayer.shop, label: Text('المحل'), icon: Icon(Icons.storefront_outlined)),
          ],
          selected: {ext.feePayer},
          onSelectionChanged: can
              ? (s) {
                  setD(() => ext = ext.copyWith(feePayer: s.first));
                  changed();
                }
              : null,
        ),
        const SizedBox(height: 10),
        TextField(
          controller: fee,
          enabled: can,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(7)],
          decoration: dec('أجور التوصيل المتوقعة (د.ع)', Icons.payments_outlined).copyWith(
            helperText: isWaseet ? 'تُستبدل بأجرة الوسيط الفعلية بعد الإرسال' : null,
          ),
          onChanged: changed,
        ),
      ],
    ];
  }

  static String _savedLine(DeliveryOrder o) {
    final x = o.ext;
    if (o.isSent) return 'أُرسل — الوصل ${x!.qrId} • ${x.state?.label ?? o.status.label}';
    if (x?.state == ExtState.uncertain) return '⚠️ إرسال غير مؤكد — تحقق في تطبيق الوسيط';
    return 'محفوظ ولم يُرسل بعد';
  }
}
