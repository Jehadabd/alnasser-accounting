// lib/erp/delivery/delivery_models.dart
//
// 🚚 نماذج شركات التوصيل وطلباتها، والحساب الصافي (دوال صافية مختبَرة).
// المبالغ بالفلس (عدد صحيح × 100) فلا يتراكم خطأ الكسور في المجاميع.
//
// الحساب مع الشركة لكل طلب غير مُسوّى:
//   • سُلّم  ⇒ الشركة قبضت مبلغ التحصيل لنا، ولها أجرة التوصيل.
//   • راجع   ⇒ لا تحصيل، ولها أجرة التوصيل (إن سُجّلت للطلب).
//   • ملغى/جديد/مع المندوب ⇒ لا شيء بعد.
//   الصافي المستحق لنا = Σ التحصيل − Σ الأجور.

enum DeliveryStatus { pending, out, delivered, returned, cancelled }

extension DeliveryStatusX on DeliveryStatus {
  String get label => switch (this) {
        DeliveryStatus.pending => 'جديد',
        DeliveryStatus.out => 'مع المندوب',
        DeliveryStatus.delivered => 'سُلّم',
        DeliveryStatus.returned => 'راجع',
        DeliveryStatus.cancelled => 'ملغى',
      };

  /// الحالات التي يمكن الانتقال إليها من هذه الحالة. المُسوّى لا يتغير.
  List<DeliveryStatus> get next => switch (this) {
        DeliveryStatus.pending => [DeliveryStatus.out, DeliveryStatus.cancelled],
        DeliveryStatus.out => [DeliveryStatus.delivered, DeliveryStatus.returned, DeliveryStatus.pending],
        DeliveryStatus.delivered => [DeliveryStatus.returned],
        DeliveryStatus.returned => [DeliveryStatus.out],
        DeliveryStatus.cancelled => [DeliveryStatus.pending],
      };

  bool get isFinal => this == DeliveryStatus.delivered || this == DeliveryStatus.returned;

  static DeliveryStatus parse(String? s) =>
      DeliveryStatus.values.firstWhere((x) => x.name == s, orElse: () => DeliveryStatus.pending);
}

int toFils(double v) => (v * 100).round();
double fromFils(int v) => v / 100.0;

class DeliveryCompany {
  DeliveryCompany({
    this.id,
    required this.name,
    this.phone = '',
    this.notes = '',
    this.customerId,
    this.defaultFeeFils = 0,
    this.active = true,
    this.provider,
  });
  final int? id;
  final String name, phone, notes;

  /// 🔗 شركة مربوطة بواجهتها البرمجية عبر خادمنا ('waseet')، أو null لشركة تُسجَّل يدوياً.
  final String? provider;
  bool get isWaseet => provider == DeliveryExt.waseet;

  /// حساب الشركة في سجل الديون (اختياري) — للتسوية بوصل قبض.
  final int? customerId;
  final int defaultFeeFils;
  final bool active;

  DeliveryCompany copyWith({int? customerId}) => DeliveryCompany(
        id: id,
        name: name,
        phone: phone,
        notes: notes,
        customerId: customerId ?? this.customerId,
        defaultFeeFils: defaultFeeFils,
        active: active,
        provider: provider,
      );

  Map<String, Object?> toMap() => {
        'name': name.trim(),
        'phone': phone.trim(),
        'notes': notes.trim(),
        'customer_id': customerId,
        'default_fee_fils': defaultFeeFils,
        'active': active ? 1 : 0,
        'provider': provider,
      };

  factory DeliveryCompany.fromMap(Map<String, Object?> m) => DeliveryCompany(
        id: m['id'] as int?,
        name: '${m['name'] ?? ''}',
        phone: '${m['phone'] ?? ''}',
        notes: '${m['notes'] ?? ''}',
        customerId: m['customer_id'] as int?,
        defaultFeeFils: (m['default_fee_fils'] as num?)?.toInt() ?? 0,
        active: (m['active'] as int? ?? 1) == 1,
        provider: m['provider'] as String?,
      );
}

class DeliveryOrder {
  DeliveryOrder({
    this.id,
    required this.companyId,
    this.invoiceId,
    this.invoiceNumber = '',
    required this.customerName,
    this.phone = '',
    this.area = '',
    this.address = '',
    required this.codFils,
    required this.feeFils,
    this.status = DeliveryStatus.pending,
    this.note = '',
    required this.createdAt,
    this.updatedAt,
    this.settlementId,
    this.ext,
  });
  final int? id;
  final int companyId;

  /// 🔗 بيانات الإرسال للشركة (الوسيط)، أو null لطلب يدوي.
  final DeliveryExt? ext;
  bool get isSent => ext?.qrId != null && ext!.qrId!.isNotEmpty;
  final int? invoiceId;
  final String invoiceNumber, customerName, phone, area, address, note;

  /// مبلغ التحصيل من الزبون عند التسليم.
  final int codFils;

  /// أجرة التوصيل للشركة.
  final int feeFils;
  final DeliveryStatus status;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final int? settlementId;

  bool get settled => settlementId != null;

  /// 📒 دين الفاتورة الذي ينتقل من الزبون إلى حساب شركة التوصيل عند التسوية: لطلب «الوسيط»
  /// المسلَّم وزبونه معروف فقط (الطلب اليدوي فاتورته أصلاً دين على حساب الشركة).
  int get transferFils {
    final x = ext;
    if (status != DeliveryStatus.delivered || x?.ref == null || x!.customerId == null) return 0;
    final d = x.dueFils ?? codFils;
    return d < 0 ? 0 : d;
  }

  /// أجرة يتحملها المحل (تُرحَّل مصروفاً): الراجع = الأجرة كلها (الزبون لم يدفع شيئاً)،
  /// والمسلَّم = الأجرة − ما دفعه الزبون منها فوق فاتورته. فيتصفّر حساب الشركة بعد وصل الصافي:
  /// + التحويل − أجرة المحل − (التحصيل − الأجرة) = صفر.
  int get shopFeeFils {
    if (status == DeliveryStatus.returned) return feeFils;
    final due = ext?.dueFils;
    return due == null ? feeFils : feeFils - (codFils - due);
  }

  Map<String, Object?> toMap() => {
        'company_id': companyId,
        'invoice_id': invoiceId,
        'invoice_number': invoiceNumber.trim(),
        'customer_name': customerName.trim(),
        'phone': phone.trim(),
        'area': area.trim(),
        'address': address.trim(),
        'cod_fils': codFils,
        'fee_fils': feeFils,
        'status': status.name,
        'note': note.trim(),
        'created_at': createdAt.toIso8601String(),
        'updated_at': (updatedAt ?? createdAt).toIso8601String(),
        'settlement_id': settlementId,
        ...(ext ?? DeliveryExt.none).toMap(),
      };

  factory DeliveryOrder.fromMap(Map<String, Object?> m) => DeliveryOrder(
        id: m['id'] as int?,
        companyId: m['company_id'] as int,
        invoiceId: m['invoice_id'] as int?,
        invoiceNumber: '${m['invoice_number'] ?? ''}',
        customerName: '${m['customer_name'] ?? ''}',
        phone: '${m['phone'] ?? ''}',
        area: '${m['area'] ?? ''}',
        address: '${m['address'] ?? ''}',
        codFils: (m['cod_fils'] as num?)?.toInt() ?? 0,
        feeFils: (m['fee_fils'] as num?)?.toInt() ?? 0,
        status: DeliveryStatusX.parse(m['status'] as String?),
        note: '${m['note'] ?? ''}',
        createdAt: DateTime.tryParse('${m['created_at']}') ?? DateTime(2000),
        updatedAt: DateTime.tryParse('${m['updated_at'] ?? ''}'),
        settlementId: m['settlement_id'] as int?,
        ext: DeliveryExt.fromMap(m),
      );

  /// مبلغ تحصيل جديد، ومعه ما يدفعه الزبون عن فاتورته (المبلغ دون حصته من الأجور إن كان يدفعها).
  DeliveryOrder withCod(int cod) {
    if (cod < 0) throw ArgumentError.value(cod, 'cod', 'سالب');
    final x = ext;
    if (x == null) return copyWith(codFils: cod);
    final due = cod - (x.feePayer == FeePayer.customer ? feeFils : 0);
    return copyWith(codFils: cod, ext: x.copyWith(dueFils: due < 0 ? 0 : due));
  }

  DeliveryOrder copyWith({int? codFils, int? feeFils, DeliveryStatus? status, DeliveryExt? ext, String? note}) => DeliveryOrder(
        id: id,
        companyId: companyId,
        invoiceId: invoiceId,
        invoiceNumber: invoiceNumber,
        customerName: customerName,
        phone: phone,
        area: area,
        address: address,
        codFils: codFils ?? this.codFils,
        feeFils: feeFils ?? this.feeFils,
        status: status ?? this.status,
        note: note ?? this.note,
        createdAt: createdAt,
        updatedAt: updatedAt,
        settlementId: settlementId,
        ext: ext ?? this.ext,
      );
}

/// حساب طلبات غير مُسوّاة مع شركة. دالة صافية.
class DeliveryBalance {
  DeliveryBalance._(this.codFils, this.feeFils, this.delivered, this.returned, this.open, this.orders);

  final int codFils, feeFils, delivered, returned, open;

  /// أجور يتحملها المحل (مصروف) — قد تقل عن [feeFils] حين يدفع الزبون الأجور.
  int get expenseFils => orders.fold(0, (s, o) => s + o.shopFeeFils);

  /// ديون فواتير «الوسيط» المسلّمة التي تنتقل من الزبائن إلى حساب الشركة.
  int get transferFils => orders.fold(0, (s, o) => s + o.transferFils);

  /// الطلبات الداخلة في التسوية (سُلّم أو راجع، غير مُسوّاة).
  final List<DeliveryOrder> orders;

  int get netFils => codFils - feeFils;

  static DeliveryBalance of(Iterable<DeliveryOrder> all) {
    var cod = 0, fee = 0, delivered = 0, returned = 0, open = 0;
    final settle = <DeliveryOrder>[];
    for (final o in all) {
      if (o.settled) continue;
      switch (o.status) {
        case DeliveryStatus.delivered:
          cod += o.codFils;
          fee += o.feeFils;
          delivered++;
          settle.add(o);
        case DeliveryStatus.returned:
          fee += o.feeFils;
          returned++;
          settle.add(o);
        case DeliveryStatus.pending || DeliveryStatus.out:
          open++;
        case DeliveryStatus.cancelled:
          break;
      }
    }
    return DeliveryBalance._(cod, fee, delivered, returned, open, settle);
  }
}

// ═════════════════════ 🔗 الربط مع الوسيط ═════════════════════

/// حالة الشحنة كما يجمعها خادمنا من الشركة (أدق من الحالة المحلية: فيها «مشكلة» و«غير مؤكد»).
enum ExtState { sending, uncertain, pending, out, issue, delivered, returned, cancelled }

extension ExtStateX on ExtState {
  static ExtState? parse(String? s) => ExtState.values.where((x) => x.name == s).firstOrNull;

  /// الحالة المحلية التي يُحسب بها الحساب والتسوية.
  DeliveryStatus get local => switch (this) {
        ExtState.sending || ExtState.uncertain || ExtState.pending => DeliveryStatus.pending,
        ExtState.out || ExtState.issue => DeliveryStatus.out,
        ExtState.delivered => DeliveryStatus.delivered,
        ExtState.returned => DeliveryStatus.returned,
        ExtState.cancelled => DeliveryStatus.cancelled,
      };

  String get label => switch (this) {
        ExtState.sending => 'قيد الإرسال',
        ExtState.uncertain => 'إرسال غير مؤكد',
        ExtState.pending => 'بانتظار المندوب',
        ExtState.out => 'في الطريق',
        ExtState.issue => 'فيها مشكلة',
        ExtState.delivered => 'وصلت',
        ExtState.returned => 'راجعة',
        ExtState.cancelled => 'ملغاة',
      };
}

/// من يدفع أجور التوصيل.
enum FeePayer { customer, shop }

/// قرار البضاعة الراجعة (لا يُرجَع للمخزون تلقائياً).
enum ReturnStock { undecided, restocked, kept }

class DeliveryExt {
  const DeliveryExt({
    this.ref,
    this.qrId,
    this.state,
    this.statusText = '',
    this.driverNote = '',
    this.phone2 = '',
    this.cityId,
    this.cityName = '',
    this.regionId,
    this.regionName = '',
    this.goods = '',
    this.items = 1,
    this.packageSize,
    this.feePayer = FeePayer.customer,
    this.paidByDriver = false,
    this.extInvoiceId,
    this.syncedAt,
    this.returnStock = ReturnStock.undecided,
    this.customerId,
    this.dueFils,
  });

  static const waseet = 'waseet';
  static const none = DeliveryExt();

  /// مفتاح الإرسال (يولّده البرنامج مرة لكل طلب): الإعادة به لا تُنشئ طلباً ثانياً عند الوسيط.
  final String? ref;

  /// رقم الوصل عند الوسيط.
  final String? qrId;
  final ExtState? state;
  final String statusText, driverNote, phone2, cityName, regionName, goods;
  final String? cityId, regionId, packageSize, extInvoiceId;
  final int items;
  final FeePayer feePayer;
  final bool paidByDriver;
  final DateTime? syncedAt;
  final ReturnStock returnStock;

  /// 📒 حساب الزبون صاحب الفاتورة في سجل الديون (يُنقل دينه لشركة التوصيل عند التسليم).
  final int? customerId;

  /// ما يدفعه الزبون عن الفاتورة نفسها عند الباب (التحصيل دون حصته من الأجور). null = طلب قديم.
  final int? dueFils;

  bool get isEmpty => ref == null && cityId == null && goods.isEmpty;

  /// جاهزة للإرسال: كل ما يطلبه الوسيط موجود.
  String? missing() {
    if (cityId == null) return 'اختر المحافظة';
    if (regionId == null) return 'اختر المنطقة';
    if (goods.trim().isEmpty) return 'اكتب نوع البضاعة';
    if (items < 1) return 'عدد القطع غير صحيح';
    if (packageSize == null) return 'اختر حجم الطرد';
    return null;
  }

  Map<String, Object?> toMap() => {
        'ext_ref': ref,
        'ext_qr': qrId,
        'ext_state': state?.name,
        'ext_status': statusText,
        'ext_note': driverNote,
        'phone2': phone2,
        'city_id': cityId,
        'city_name': cityName,
        'region_id': regionId,
        'region_name': regionName,
        'goods': goods,
        'items': items,
        'package_size': packageSize,
        'fee_payer': feePayer.name,
        'ext_paid': paidByDriver ? 1 : 0,
        'ext_invoice': extInvoiceId,
        'synced_at': syncedAt?.toIso8601String(),
        'return_stock': returnStock.name,
        'inv_customer_id': customerId,
        'due_fils': dueFils,
      };

  /// null إن لم يكن للطلب بيانات ربط (طلب يدوي قديم).
  static DeliveryExt? fromMap(Map<String, Object?> m) {
    if (m['ext_ref'] == null && m['city_id'] == null && '${m['goods'] ?? ''}'.isEmpty) return null;
    return DeliveryExt(
      ref: m['ext_ref'] as String?,
      qrId: m['ext_qr'] as String?,
      state: ExtStateX.parse(m['ext_state'] as String?),
      statusText: '${m['ext_status'] ?? ''}',
      driverNote: '${m['ext_note'] ?? ''}',
      phone2: '${m['phone2'] ?? ''}',
      cityId: m['city_id'] as String?,
      cityName: '${m['city_name'] ?? ''}',
      regionId: m['region_id'] as String?,
      regionName: '${m['region_name'] ?? ''}',
      goods: '${m['goods'] ?? ''}',
      items: (m['items'] as num?)?.toInt() ?? 1,
      packageSize: m['package_size'] as String?,
      feePayer: m['fee_payer'] == 'shop' ? FeePayer.shop : FeePayer.customer,
      paidByDriver: (m['ext_paid'] as num?)?.toInt() == 1,
      extInvoiceId: m['ext_invoice'] as String?,
      syncedAt: DateTime.tryParse('${m['synced_at'] ?? ''}'),
      returnStock: ReturnStock.values.where((x) => x.name == m['return_stock']).firstOrNull ?? ReturnStock.undecided,
      customerId: (m['inv_customer_id'] as num?)?.toInt(),
      dueFils: (m['due_fils'] as num?)?.toInt(),
    );
  }

  DeliveryExt copyWith({
    String? ref,
    String? qrId,
    ExtState? state,
    String? statusText,
    String? driverNote,
    String? phone2,
    String? cityId,
    String? cityName,
    String? regionId,
    String? regionName,
    String? goods,
    int? items,
    String? packageSize,
    FeePayer? feePayer,
    bool? paidByDriver,
    String? extInvoiceId,
    DateTime? syncedAt,
    ReturnStock? returnStock,
    int? customerId,
    int? dueFils,
    bool clearRegion = false,
  }) =>
      DeliveryExt(
        ref: ref ?? this.ref,
        qrId: qrId ?? this.qrId,
        state: state ?? this.state,
        statusText: statusText ?? this.statusText,
        driverNote: driverNote ?? this.driverNote,
        phone2: phone2 ?? this.phone2,
        cityId: cityId ?? this.cityId,
        cityName: cityName ?? this.cityName,
        regionId: clearRegion ? null : (regionId ?? this.regionId),
        regionName: clearRegion ? '' : (regionName ?? this.regionName),
        goods: goods ?? this.goods,
        items: items ?? this.items,
        packageSize: packageSize ?? this.packageSize,
        feePayer: feePayer ?? this.feePayer,
        paidByDriver: paidByDriver ?? this.paidByDriver,
        extInvoiceId: extInvoiceId ?? this.extInvoiceId,
        syncedAt: syncedAt ?? this.syncedAt,
        returnStock: returnStock ?? this.returnStock,
        customerId: customerId ?? this.customerId,
        dueFils: dueFils ?? this.dueFils,
      );
}

/// مبلغ التحصيل من الزبون عند الباب: المتبقي من الفاتورة، وأجور التوصيل فوقه إن كان الزبون يدفعها.
/// (الوسيط يأخذ أجرته من هذا المبلغ: صافي المحل = التحصيل − الأجرة.)
int codFor({required int dueFils, required int feeFils, required FeePayer payer}) =>
    (dueFils < 0 ? 0 : dueFils) + (payer == FeePayer.customer ? feeFils : 0);

/// خانات لوحة التوصيل الأربع.
enum DashBucket { waiting, onWay, arrived, problem }

DashBucket? bucketOf(DeliveryOrder o) {
  final x = o.ext?.state;
  if (x != null) {
    return switch (x) {
      ExtState.sending || ExtState.pending => DashBucket.waiting,
      ExtState.out => DashBucket.onWay,
      ExtState.delivered => DashBucket.arrived,
      ExtState.returned || ExtState.issue || ExtState.uncertain => DashBucket.problem,
      ExtState.cancelled => null,
    };
  }
  return switch (o.status) {
    DeliveryStatus.pending => DashBucket.waiting,
    DeliveryStatus.out => DashBucket.onWay,
    DeliveryStatus.delivered => DashBucket.arrived,
    DeliveryStatus.returned => DashBucket.problem,
    DeliveryStatus.cancelled => null,
  };
}
