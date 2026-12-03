import 'package:flutter/material.dart';
import 'dart:async';
import '../services/database/business/invoice_customer_claim.dart'; // 🔒 حجز اسم العميل
import '../services/name_search.dart'; // 🔤
import '../services/save_lock.dart'; // 🔒 قفل الحفظ
import 'package:shared_preferences/shared_preferences.dart';
import '../models/product.dart';
import '../models/invoice_item.dart'; // 🛡️ ضمان السطر في الإيصال
import '../models/category.dart';
import '../models/customer.dart';
import '../services/database_service.dart';
import '../services/auth_service.dart';
import '../erp/pos/scale_barcode.dart';
import '../erp/stock_reservations.dart'; // 📦 السلة تحجز كمياتها من فواتير مفتوحة أخرى
import '../services/settings_manager.dart';
import '../services/thermal_receipt_service.dart';
import '../services/firebase_sync/invoice_sync_service.dart';
import 'package:sqflite/sqflite.dart' show DatabaseExecutor;
import '../services/barcode/scan_lookup.dart'; // 🔎 نفس بحث الباركود في الفاتورة (المحذوفة والمخفية مستبعدة)
import '../erp/control/discount_limit.dart'; // 🏷️ أقصى خصم للموظف (إعداد يحدده المدير)
import 'pos_invoice_lines.dart'; // 🧾 سطور الفاتورة كما ستُحفظ (لموافقة المدير)

class CartItem {
  final String id;
  final Product product;
  int quantity;
  double price;
  String selectedUnit; // Unit type (قطعة, كرتون, باكيت, etc.)
  int unitsInLargeUnit; // How many base units in selected unit

  CartItem({
    required this.id,
    required this.product,
    this.quantity = 1,
    required this.price,
    required this.selectedUnit,
    this.unitsInLargeUnit = 1,
  });

  double get total => price * quantity;
}

enum PaymentType { cash, credit }

class POSProvider extends ChangeNotifier {
  /// 📦 السلة مسودّة مفتوحة: تحجز كمياتها (بالوحدة الأساسية) فلا تبيعها فاتورة أخرى مفتوحة
  static const String _draftId = 'pos';

  @override
  void notifyListeners() {
    final m = <int, double>{};
    for (final i in _cartItems) {
      final id = i.product.id;
      if (id != null) m[id] = (m[id] ?? 0) + i.quantity * i.unitsInLargeUnit;
    }
    StockReservations.instance.set(_draftId, m, label: 'الكاشير');
    super.notifyListeners();
  }

  List<Category> _categories = [];
  List<Product> _allProducts = [];
  List<Product> _displayedProducts = [];
  List<Customer> _allCustomers = [];
  List<Customer> _filteredCustomers = [];
  
  final List<CartItem> _cartItems = [];
  
  int? _selectedCategoryId;
  String _searchQuery = '';
  bool _isLoading = false;
  bool _allowNegativeStock = false;

  PaymentType _paymentType = PaymentType.cash;
  String _customerName = '';
  int? _lastInvoiceId;
  // 🔢 الرقم التجاري للفاتورة المحفوظة آخراً (للعرض في الـ SnackBar وغيره)
  String? _lastInvoiceDisplayNumber;
  
  double _discount = 0.0;
  double _paidAmount = 0.0;

  // 💰 مستوى السعر في الكاشير — نفس مستويات «نوع الفاتورة» في شاشة إنشاء الفاتورة.
  //    أسعار المواد محفوظة في price1..price6 (unit_price قديم ويكون صفراً غالباً).
  static const List<String> priceLevels = ['مفرد', 'مفرد 2', 'منزل', 'جملة', 'جملة 2', 'أخرى'];
  static const String _kPriceLevel = 'pos_price_level';
  String _priceLevel = 'مفرد';
  String get priceLevel => _priceLevel;

  double? _levelPrice(Product p, String level) {
    switch (level) {
      case 'مفرد 2':
        return p.price2;
      case 'منزل':
        return p.price3;
      case 'جملة':
        return p.price4;
      case 'جملة 2':
        return p.price5;
      case 'أخرى':
        return p.price6;
      default:
        return p.price1;
    }
  }

  /// سعر الوحدة الأساسية: سعر المستوى المختار، فإن كان فارغاً فسعر المفرد، ثم unit_price القديم
  double basePriceOf(Product p) {
    for (final v in [_levelPrice(p, _priceLevel), p.price1, p.unitPrice]) {
      if (v != null && v > 0) return v;
    }
    return 0.0;
  }

  double _unitPriceFor(Product p, String unitName) {
    for (final u in getProductUnits(p)) {
      if (u['name'] == unitName) return (u['price'] as num).toDouble();
    }
    return basePriceOf(p);
  }

  /// تغيير مستوى السعر: تُعاد تسعيرة الأسطر التي لم يُعدَّل سعرها يدوياً، ويُحفظ الاختيار
  Future<void> setPriceLevel(String level) async {
    if (!priceLevels.contains(level) || level == _priceLevel) return;
    final before = {for (final it in _cartItems) it.id: _unitPriceFor(it.product, it.selectedUnit)};
    _priceLevel = level;
    for (final it in _cartItems) {
      final was = before[it.id];
      if (was != null && (it.price - was).abs() < 0.0001) {
        it.price = _unitPriceFor(it.product, it.selectedUnit);
      }
    }
    notifyListeners();
    try {
      await (await SharedPreferences.getInstance()).setString(_kPriceLevel, level);
    } catch (_) {}
  }

  // Getters
  List<Category> get categories => _categories;
  List<Product> get displayedProducts => _displayedProducts;
  List<CartItem> get cartItems => _cartItems;
  int? get selectedCategoryId => _selectedCategoryId;
  bool get isLoading => _isLoading;
  bool get allowNegativeStock => _allowNegativeStock;
  PaymentType get paymentType => _paymentType;
  String get customerName => _customerName;
  int? get lastInvoiceId => _lastInvoiceId;
  /// 🔢 الرقم التجاري المرئي لآخر فاتورة محفوظة (مثل 120260815)
  String? get lastInvoiceDisplayNumber => _lastInvoiceDisplayNumber;
  List<Customer> get filteredCustomers => _filteredCustomers;
  double get discount => _discount;
  double get paidAmount => _paidAmount;
  
  double get subtotal => _cartItems.fold(0, (sum, item) => sum + item.total);
  double get total => (subtotal - _discount).clamp(0, double.infinity);
  double get remainingAmount => (total - _paidAmount).clamp(0, double.infinity);

  Future<void> loadInitialData() async {
    _isLoading = true;
    notifyListeners();
    InvoiceDiscountLimit.load().catchError((_) => InvoiceDiscountLimit.defaultPct); // 🏷️

    try {
      final db = await DatabaseService().database;
      
      final catsData = await db.query('categories');
      _categories = catsData.map((e) => Category.fromMap(e)).toList();
      
      // 🚫 لا تُعرض ولا تُباع: المادة المحذوفة، ومادة «مخفية عن الموظفين» لغير المدير
      //    (نفس شروط بحث الفاتورة ScanLookup/ProductLookup)
      final List<Map<String, Object?>> prodsData;
      if (_isAdminSafe()) {
        prodsData = await db.rawQuery('SELECT * FROM products WHERE COALESCE(is_deleted, 0) = 0');
      } else {
        prodsData = await _queryOr(
          db,
          'SELECT * FROM products p WHERE COALESCE(p.is_deleted, 0) = 0 AND NOT EXISTS '
              "(SELECT 1 FROM product_details d WHERE d.product_id = p.id AND COALESCE(d.min_role, '') = 'admin')",
          // قاعدة قديمة بلا جدول product_details: لا مواد مخفية فيها أصلاً
          'SELECT * FROM products WHERE COALESCE(is_deleted, 0) = 0',
        );
      }
      _allProducts = prodsData.map((e) => Product.fromMap(e)).toList();
      
      final customersData = await db.query('customers', where: 'is_deleted = 0 OR is_deleted IS NULL');
      _allCustomers = customersData.map((e) => Customer.fromMap(e)).toList();
      
      final settings = await SettingsManager.getAppSettings();
      _allowNegativeStock = settings.allowNegativeStock;

      try {
        final lv = (await SharedPreferences.getInstance()).getString(_kPriceLevel);
        if (lv != null && priceLevels.contains(lv)) _priceLevel = lv;
      } catch (_) {}
      
      _applyFilter();
    } catch (e) {
      debugPrint("Error loading POS data: $e");
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void selectCategory(int? categoryId) {
    _selectedCategoryId = categoryId;
    _applyFilter();
    notifyListeners();
  }
  
  void setSearchQuery(String query) {
    _searchQuery = query;
    _applyFilter();
    notifyListeners();
  }

  void setPaymentType(PaymentType type) {
    _paymentType = type;
    if (type == PaymentType.cash) {
      _paidAmount = 0.0;
    }
    notifyListeners();
  }

  // ───────── 🔒 حجز اسم العميل (نفس حجز شاشة الفاتورة: جهازان لا يبيعان للعميل نفسه معاً) ─────────
  late final InvoiceCustomerClaim _custClaim = InvoiceCustomerClaim(DatabaseService().lockingService);
  Timer? _claimDebounce;

  /// رسالة منع: العميل في فاتورة مفتوحة على جهاز آخر. السلة تعرضها ثم تمسحها.
  final ValueNotifier<String?> customerBlocked = ValueNotifier<String?>(null);

  void _scheduleClaim() {
    _claimDebounce?.cancel();
    _claimDebounce = Timer(const Duration(milliseconds: 900), _claimNow);
  }

  Future<void> _claimNow() async {
    final name = _customerName;
    final msg = await _custClaim.claim(name); // اسم فارغ ⇒ يحرر الحجز السابق
    if (msg == null || _customerName != name) return;
    _customerName = '';
    _filteredCustomers = [];
    customerBlocked.value = msg;
    notifyListeners();
  }

  /// شاشة الكاشير أُغلقت: السلة تبقى محفوظة، لكن عميلها لم يعد «في فاتورة مفتوحة» —
  /// يُحرَّر حجزه فلا يبقى محجوزاً عن الأجهزة الأخرى ما دام البرنامج مفتوحاً.
  void pauseCustomerClaim() {
    _claimDebounce?.cancel();
    _custClaim.release();
  }

  /// فُتحت الكاشير من جديد: يُعاد حجز اسم السلة (أو يُمسح إن أخذه جهاز آخر في الأثناء)
  void resumeCustomerClaim() {
    if (_customerName.trim().isNotEmpty) _scheduleClaim();
  }

  void setCustomerName(String name) {
    _customerName = name;
    _scheduleClaim();
    if (name.isEmpty) {
      _filteredCustomers = [];
    } else {
      // Normalize input name for comparison
      // 🔤 نفس بحث الأسماء في كل البرنامج (NameSearch): المسافات وعددها والهمزات لا تفرّق
      //    «جهاد    عبد الناصر» = «جهاد عبد الناصر» = «جهادعبدالناصر»
      _filteredCustomers = _allCustomers
          .where((c) => NameSearch.matches(c.name, name))
          .take(5)
          .toList();
    }
    notifyListeners();
  }

  void selectCustomer(Customer customer) {
    _customerName = customer.name;
    _filteredCustomers = [];
    _scheduleClaim();
    notifyListeners();
  }

  /// المدير (أو جهاز بلا مستخدمين) بلا حد نسبي؛ الموظف بحسب «أقصى خصم للموظف».
  static bool get _isOwnerUser {
    final u = AuthService().currentUser;
    return u == null || u.isAdmin;
  }

  /// أقصى خصم مسموح الآن على هذه السلة (نفس قاعدة فاتورة البيع).
  double get maxDiscount => InvoiceDiscountLimit.maxDiscount(
      goodsTotal: subtotal, pct: InvoiceDiscountLimit.cachedPct, isAdmin: _isOwnerUser);

  /// يضع الخصم مقصوصاً إلى المسموح، ويعيد الخصم المطبَّق فعلاً (أقل من المكتوب ⇒ قُصّ).
  double setDiscount(double value) {
    final cap = maxDiscount;
    _discount = value < 0 ? 0.0 : (value > cap ? cap : value);
    // Recalculate paid if it now exceeds total
    if (_paidAmount > total) {
      _paidAmount = total;
    }
    notifyListeners();
    return _discount;
  }

  void setPaidAmount(double value) {
    // Cannot exceed total
    _paidAmount = value.clamp(0, total);
    notifyListeners();
  }

  void _applyFilter() {
    _displayedProducts = _allProducts.where((p) {
      bool matchesCategory = _selectedCategoryId == null || p.categoryId == _selectedCategoryId;
      // 🔤 نفس بحث الأسماء في كل البرنامج: الهمزات والتاء والياء والمسافات لا تفرّق
      bool matchesSearch = _searchQuery.trim().isEmpty ||
          NameSearch.matches(p.name, _searchQuery) ||
          (p.barcode != null && p.barcode!.contains(_searchQuery.trim()));
          
      return matchesCategory && matchesSearch;
    }).toList();
  }

  // Get available units for a product
  // السعر من مستوى السعر المختار (price1..price6). الوحدات الأكبر بمضاعف تراكمي
  // (صندوق = 12 كيس × 25 قطعة) كما في شاشة إنشاء الفاتورة.
  List<Map<String, dynamic>> getProductUnits(Product product) {
    final units = <Map<String, dynamic>>[];
    final base = basePriceOf(product);

    // Base unit
    String baseUnitName = product.unit == 'piece' ? 'قطعة' : (product.unit == 'meter' ? 'متر' : product.unit);
    units.add({'name': baseUnitName, 'quantity': 1, 'price': base});

    // Hierarchy units
    double multiplier = 1.0;
    for (final item in product.getUnitHierarchyList()) {
      final unitName = (item['unit_name'] ?? item['name'] ?? '').toString();
      final q = item['quantity'];
      final qty = q is num ? q.toDouble() : (double.tryParse('$q') ?? 1.0);
      multiplier *= qty > 0 ? qty : 1.0;
      if (unitName.isEmpty || units.any((u) => u['name'] == unitName)) continue;
      final own = (item['price'] as num?)?.toDouble();
      units.add({
        'name': unitName,
        'quantity': multiplier.round(),
        'price': (own != null && own > 0) ? own : base * multiplier,
      });
    }

    return units;
  }

  /// كم في السلة من هذه المادة بالوحدة الأساسية (كل الوحدات معاً)
  double _cartBaseQty(int? productId, {String? exceptId}) => _cartItems
      .where((i) => i.product.id == productId && i.id != exceptId)
      .fold(0.0, (s, i) => s + i.quantity * i.unitsInLargeUnit);

  /// 📦 البيع بالسالب ممنوع ⇒ لا تتجاوز السلة رصيد المادة (لا الإضافة الأولى فقط:
  /// الزيادة بـ«+» وتكرار المسح وتغيير الوحدة إلى كرتون كانت تتجاوزه).
  bool _fits(Product p, double baseQtyAfter) {
    // 📦 المتاح = الرصيد − ما تحجزه فواتير مفتوحة أخرى على هذا الجهاز
    final reserved = StockReservations.instance.reservedByOthers(p.id, _draftId);
    final avail = p.stockQuantity - reserved;
    if (_allowNegativeStock || baseQtyAfter <= avail + 1e-9) return true;
    final held = StockReservations.instance.holdersText(p.id, _draftId);
    _lastErrorMessage = 'الكمية تتجاوز المتاح من «${p.name}» (${_fmtQty(avail < 0 ? 0 : avail)})'
        '${held.isEmpty ? '' : ' — $held'} — البيع بالسالب ممنوع من الإعدادات';
    notifyListeners();
    return false;
  }

  static String _fmtQty(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  /// الخصم والمدفوع لا يتجاوزان الإجمالي بعد أي تغيير في السلة
  /// (حذف سطر بعد خصم كان يحفظ خصماً أكبر من المجموع، ومدفوعاً أكبر من الإجمالي في الآجل).
  void _reclamp() {
    // الخصم يتبع السلة: حذف سطر يُنزل المجموع فيُنزل حدّ الخصم معه
    final cap = maxDiscount;
    if (_discount > cap) _discount = cap;
    if (_paidAmount > total) _paidAmount = total;
  }

  /// معرّف فريد لكل سطر: سطران للمادة نفسها بسعرين (باركود بسعر خاص، أو سعر معدَّل)
  /// لا يتشاركان معرّفاً، فلا يحذف «حذف» أحدهما الآخر.
  int _lineSeq = 0;
  String _newLineId(Product p, String unit) => '${p.id}_${unit}_${++_lineSeq}';

  static bool _samePrice(double a, double b) => (a - b).abs() < 1e-9;

  /// يضيف للسلة [quantity] من المادة. false = لم يُضف (السبب في lastErrorMessage).
  /// المادة نفسها بالوحدة نفسها وبالسعر نفسه ⇒ تزيد الكمية؛ بسعر آخر ⇒ سطر جديد
  /// (كان باركود بسعر خاص يُدمج في سطر بسعر القائمة فيضيع فرق السعر).
  bool addToCart(Product product, {String? unitName, double? price, int? unitsInLargeUnit, int quantity = 1}) {
    final units = getProductUnits(product);
    final selectedUnitName = unitName ?? units.first['name'] as String;
    final selectedPrice = price ?? (units.first['price'] as num).toDouble();
    final selectedUnitsQty = unitsInLargeUnit ?? units.first['quantity'] as int;
    final q = quantity < 1 ? 1 : quantity;
    _lastErrorMessage = null;
    if (!_fits(product, _cartBaseQty(product.id) + selectedUnitsQty * q)) return false;

    final existingIndex = _cartItems.indexWhere((item) =>
        item.product.id == product.id &&
        item.selectedUnit == selectedUnitName &&
        _samePrice(item.price, selectedPrice));

    if (existingIndex >= 0) {
      _cartItems[existingIndex].quantity += q;
    } else {
      _cartItems.add(CartItem(
        id: _newLineId(product, selectedUnitName),
        product: product,
        price: selectedPrice,
        quantity: q,
        selectedUnit: selectedUnitName,
        unitsInLargeUnit: selectedUnitsQty,
      ));
    }
    notifyListeners();
    return true;
  }

  static bool _isAdminSafe() {
    try {
      return AuthService().isAdmin;
    } catch (_) {
      return false;
    }
  }

  static Future<List<Map<String, Object?>>> _queryOr(DatabaseExecutor db, String sql, String fallback) async {
    try {
      return await db.rawQuery(sql);
    } catch (_) {
      return db.rawQuery(fallback);
    }
  }

  /// المادة الموجودة (أو الجديدة) في قائمة الكاشير بنسختها الأحدث من القاعدة
  void _remember(Product p) {
    final i = _allProducts.indexWhere((x) => x.id == p.id);
    if (i >= 0) {
      _allProducts[i] = p;
    } else {
      _allProducts.add(p);
    }
    _applyFilter();
  }

  /// سعر الباركود الخاص (جدول product_barcodes) لهذه المادة، أو null
  static Future<double?> _barcodePrice(DatabaseExecutor db, int? productId, String code) async {
    if (productId == null) return null;
    final codes = [code, ...ScanLookup.variants(code)];
    try {
      final r = await db.rawQuery(
        'SELECT sell_price FROM product_barcodes WHERE product_id = ? '
        'AND TRIM(barcode) COLLATE NOCASE IN (${List.filled(codes.length, '?').join(',')}) '
        'AND sell_price > 0 LIMIT 1',
        [productId, ...codes],
      );
      return r.isEmpty ? null : (r.first['sell_price'] as num?)?.toDouble();
    } catch (_) {
      return null;
    }
  }

  /// مادة الميزان: محذوفة أو «مخفية عن الموظفين» (لغير المدير)؟
  static Future<bool> _notSellable(DatabaseExecutor db, Product p) async {
    if (p.isDeleted) return true;
    if (_isAdminSafe() || p.id == null) return false;
    try {
      final r = await db.rawQuery(
          "SELECT 1 FROM product_details WHERE product_id = ? AND COALESCE(min_role, '') = 'admin' LIMIT 1", [p.id]);
      return r.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// إضافة مادة بالباركود مباشرة — نفس بحث الفاتورة (ScanLookup): الباركود الأساسي أو
  /// الإضافي، ثم رمز المادة، ثم صيغتا EAN-13/UPC-A؛ المحذوفة و«المخفية عن الموظفين»
  /// لا تُعاد. الرمز لأكثر من مادة ⇒ [choose] يختار (null ⇒ لا شيء يُضاف).
  /// يعيد المادة إن أُضيفت، أو null (السبب في lastErrorMessage إن وُجد).
  Future<Product?> addProductByBarcode(
    String barcode, {
    Future<Product?> Function(String code, List<Product> options)? choose,
  }) async {
    final cleanBarcode = barcode.trim();
    if (cleanBarcode.isEmpty) return null;
    _lastErrorMessage = null;

    final db = await DatabaseService().database;
    ScanMatch match = const ScanNotFound();
    try {
      match = await ScanLookup.find(db, cleanBarcode);
    } catch (e) {
      debugPrint('Error searching product by barcode: $e');
    }

    Product? product;
    switch (match) {
      case ScanFound(product: final p):
        product = p;
      case ScanAmbiguous(products: final list):
        product = choose == null ? null : await choose(cleanBarcode, list);
        if (product == null) {
          _lastErrorMessage = 'الرمز «$cleanBarcode» مسجّل لأكثر من مادة — لم تُختر مادة';
          notifyListeners();
          return null;
        }
      case ScanNotFound():
        product = null;
    }

    if (product != null) {
      _remember(product);
      // سعر بيع خاص بهذا الباركود (إن وُجد) — سطره منفصل عن سطر سعر القائمة
      final customPrice = await _barcodePrice(db, product.id, cleanBarcode);
      return addToCart(product, price: customPrice) ? product : null;
    }

    // ⚖️ باركود ميزان (بادئة + رمز المادة + الوزن/العدد)
    try {
      final hit = await ScaleBarcode.parse(cleanBarcode);
      if (hit != null) {
        final scaled = await DatabaseService().getProductById(hit.productId);
        if (scaled != null) {
          if (await _notSellable(db, scaled)) return null;
          final qty = ScaleBarcode.integralBaseQty(hit);
          if (qty == null) {
            _lastErrorMessage =
                'مادة موزونة (${scaled.name}) بكمية كسرية — الكاشير يقبل كميات صحيحة؛ استخدم «إنشاء فاتورة» لهذه المادة';
            notifyListeners();
            return null;
          }
          _remember(scaled);
          return addToCart(scaled, quantity: qty) ? scaled : null;
        }
      }
    } catch (e) {
      debugPrint('scale barcode: $e');
    }
    return null;
  }

  /// تغيير وحدة السطر أو سعره. false = رُفض (السبب في lastErrorMessage).
  bool updateCartItemUnit(String cartItemId, String newUnit, double newPrice, int unitsQty) {
    final index = _cartItems.indexWhere((item) => item.id == cartItemId);
    if (index >= 0) {
      final item = _cartItems[index];
      _lastErrorMessage = null;
      if (!_fits(item.product, _cartBaseQty(item.product.id, exceptId: item.id) + item.quantity * unitsQty)) return false;
      // سطر آخر للمادة نفسها بالوحدة والسعر الجديدين ⇒ دمج (بسعر آخر يبقى سطراً منفصلاً)
      final twin = _cartItems.indexWhere((x) =>
          x.id != item.id &&
          x.product.id == item.product.id &&
          x.selectedUnit == newUnit &&
          _samePrice(x.price, newPrice));
      if (twin >= 0) {
        _cartItems[twin].quantity += item.quantity;
        _cartItems.removeAt(index);
        _reclamp();
        notifyListeners();
        return true;
      }
      // السطر نفسه بوحدته أو سعره الجديد (المعرّف يبقى: لا تفقد خانات السطر حالتها)
      _cartItems[index] = CartItem(
        id: item.id,
        product: item.product,
        quantity: item.quantity,
        price: newPrice,
        selectedUnit: newUnit,
        unitsInLargeUnit: unitsQty,
      );
      _reclamp();
      notifyListeners();
    }
    return true;
  }

  void removeFromCart(String cartItemId) {
    _cartItems.removeWhere((item) => item.id == cartItemId);
    _reclamp();
    notifyListeners();
  }

  /// false = رُفضت الزيادة (السبب في lastErrorMessage).
  bool updateQuantity(String cartItemId, int delta) {
    final index = _cartItems.indexWhere((item) => item.id == cartItemId);
    if (index >= 0) {
      final it = _cartItems[index];
      _lastErrorMessage = null;
      if (delta > 0 && !_fits(it.product, _cartBaseQty(it.product.id) + delta * it.unitsInLargeUnit)) return false;
      it.quantity += delta;
      if (it.quantity <= 0) {
        _cartItems.removeAt(index);
      }
      _reclamp();
      notifyListeners();
    }
    return true;
  }

  void clearCart() {
    _cartItems.clear();
    _customerName = '';
    _claimDebounce?.cancel();
    _custClaim.release(); // 🔒 العميل لم يعد في فاتورة مفتوحة هنا
    _paymentType = PaymentType.cash;
    _discount = 0.0;
    _paidAmount = 0.0;
    _filteredCustomers = [];
    notifyListeners();
  }

  String? _lastErrorMessage;
  String? get lastErrorMessage => _lastErrorMessage;

  /// 🖨️ آخر بيع حُفظ لكن إيصاله لم يُطبع على الطابعة المحددة (يُعاد طبعه من «الإيصالات»)
  bool _lastPrintFailed = false;
  bool get lastPrintFailed => _lastPrintFailed;

  /// سطور السلة بصيغة الحفظ (الكمية بالوحدة الأساسية)
  List<Map<String, dynamic>> _checkoutRows() => _cartItems
      .map((item) => <String, dynamic>{
            'product_id': item.product.id,
            'product_name': item.product.name,
            'quantity': item.quantity * item.unitsInLargeUnit, // Convert to base units
            'price': item.price,
            'unit': item.selectedUnit,
            'cost_price': item.product.costPrice,
            'sale_type': item.selectedUnit,
            'units_in_large_unit': item.unitsInLargeUnit,
          })
      .toList();

  /// ✅ سطور الفاتورة كما ستُحفظ تماماً (الكلفة من القاعدة الآن) — لفحص موافقة المدير قبل الحفظ
  Future<List<InvoiceItem>> previewInvoiceLines() async {
    final rows = _checkoutRows();
    final fresh = <int, double>{};
    try {
      final db = await DatabaseService().database;
      for (final r in rows) {
        final pid = r['product_id'] as int?;
        if (pid == null || fresh.containsKey(pid)) continue;
        final c = await db.query('products', columns: ['cost_price'], where: 'id = ?', whereArgs: [pid], limit: 1);
        final v = c.isEmpty ? null : (c.first['cost_price'] as num?)?.toDouble();
        if (v != null) fresh[pid] = v;
      }
    } catch (_) {}
    return posInvoiceLines(rows, fresh);
  }

  // 🔒 لا يُنفَّذ مرتين مهما كانت سرعة الضغط (القفل قبل أي انتظار)
  Future<bool> processCheckout() async =>
      (await SaveLock.run(() => _processCheckoutUnlocked(), message: 'جارٍ حفظ البيع…')) ?? false;
  Future<bool> _processCheckoutUnlocked() async {
    _lastErrorMessage = null;
    _lastPrintFailed = false;
    if (_cartItems.isEmpty) return false;
    // 🏷️ حارس أخير: الحد كما هو في القاعدة الآن (قد يكون المدير غيّره من جهاز آخر).
    //    لا يُقصّ الخصم بصمت هنا — الزبون رأى المبلغ ودفع عليه — بل يُرفض البيع ليُصحَّح.
    await InvoiceDiscountLimit.load().catchError((_) => InvoiceDiscountLimit.cachedPct);
    if (_discount > maxDiscount + 0.5) {
      _lastErrorMessage = 'الخصم أكبر من المسموح لك (${InvoiceDiscountLimit.cachedPct.toStringAsFixed(0)}%'
          ' = ${maxDiscount.toStringAsFixed(0)}) — صحّح الخصم ثم احفظ';
      notifyListeners();
      return false;
    }
    _reclamp();

    _isLoading = true;
    notifyListeners();

    try {
        // 🔒 فحص أخير قبل الحفظ: الاسم ما زال محجوزاً لهذا الجهاز (أو يُحجز الآن)
        if (_customerName.trim().isNotEmpty) {
          _claimDebounce?.cancel();
          final blocked = await _custClaim.verify(_customerName);
          if (blocked != null) {
            _lastErrorMessage = blocked;
            return false;
          }
        }

        // 📦 البيع بالسالب ممنوع ⇒ فحص أخير بالرصيد الحالي من القاعدة (قد يكون بيع من جهاز/نافذة أخرى)
        if (!_allowNegativeStock) {
          final need = <int, double>{};
          for (final it in _cartItems) {
            if (it.product.id != null) need[it.product.id!] = (need[it.product.id!] ?? 0) + it.quantity * it.unitsInLargeUnit;
          }
          final db = await DatabaseService().database;
          for (final e in need.entries) {
            final r = await db.query('products', columns: ['name', 'stock_quantity'], where: 'id = ?', whereArgs: [e.key], limit: 1);
            if (r.isEmpty) continue;
            final have = (r.first['stock_quantity'] as num?)?.toDouble() ?? 0;
            if (e.value > have + 1e-9) {
              _lastErrorMessage = 'لم يُحفظ البيع: «${r.first['name']}» المطلوب ${_fmtQty(e.value)} والموجود ${_fmtQty(have)}'
                  ' — البيع بالسالب ممنوع من الإعدادات';
              return false;
            }
          }
        }

        final items = _checkoutRows();

        final invoiceId = await DatabaseService().createPosInvoice(
            items: items,
            totalAmount: total,
            paymentType: _paymentType == PaymentType.cash ? 'نقد' : 'دين',
            customerName: _customerName.isNotEmpty ? _customerName : null,
            discount: _discount,
            paidAmount: _paymentType == PaymentType.credit ? _paidAmount : total,
            createdByUserId: AuthService().currentUser?.id,
            createdByUsername: AuthService().currentUser?.username,
        );
        
        _lastInvoiceId = invoiceId;

        // جلب الفاتورة المحفوظة للحصول على رقمها التجاري المركّب
        final savedInvoice = await DatabaseService().getInvoiceById(invoiceId);
        final invoiceDisplayNumber = savedInvoice?.formattedInvoiceNumber ?? invoiceId.toString();
        _lastInvoiceDisplayNumber = invoiceDisplayNumber;

        // ⚡ رفع فوري للحزمة المدمجة (فاتورة + معاملاتها + items) عبر Firebase.
        //    fire-and-forget: لا نُعلّق تجربة المستخدم على نتيجة الشبكة؛
        //    عند الفشل يلتقطها المؤقت الدوري لاحقاً (ضمان عدم الفقدان).
        final invoiceUuid = savedInvoice?.invoiceUuid;
        if (invoiceUuid != null && invoiceUuid.isNotEmpty) {
          InvoiceSyncService().syncInvoiceBundleNow(invoiceUuid).then((ok) {
            if (!ok) {
              debugPrint('⚠️ الرفع الفوري تأجّل (سيلتقطه المؤقت الدوري لاحقاً)');
            }
          }).catchError((e) {
            debugPrint('⚠️ الرفع الفوري تأجّل (سيلتقطه المؤقت): $e');
          });
        }
        
        // 🖨️ طباعة إيصال حراري تلقائياً
        try {
          // 🛡️ الضمان كما ثُبِّت على سطور الفاتورة المحفوظة (بالمادة)
          final saved = <String, InvoiceItem>{};
          try {
            for (final it in await DatabaseService().getInvoiceItems(invoiceId)) {
              if (it.hasWarranty) saved[it.productName] = it;
            }
          } catch (_) {}
          final receiptItems = _cartItems.map((item) {
            final w = saved[item.product.name];
            return ReceiptItem(
              name: item.product.name,
              quantity: item.quantity,
              price: item.price,
              unit: item.selectedUnit,
              warrantySpec: w?.warrantySpec,
              warrantyStart: w?.warrantyStart,
              warrantyEnd: w?.warrantyEnd,
              warrantyTerms: w?.warrantyTerms,
            );
          }).toList();
          
          final receipt = ReceiptData(
            invoiceId: invoiceDisplayNumber, // الرقم المركّب كـ String للعرض
            dateTime: DateTime.now(),
            items: receiptItems,
            subtotal: subtotal,
            discount: _discount,
            total: total,
            paidAmount: _paymentType == PaymentType.credit ? _paidAmount : total,
            customerName: _customerName.isNotEmpty ? _customerName : null,
            paymentType: _paymentType == PaymentType.cash ? 'نقد' : 'دين',
          );
          
          // طابعة محددة ولم تطبع (أو علقت 20 ثانية) ⇒ تنبيه بعد الحفظ. بلا طابعة: لا طباعة ولا تنبيه
          if (await SettingsManager.getPosThermalPrinter() != null) {
            final printed = await ThermalReceiptService()
                .printReceipt(receipt)
                .timeout(const Duration(seconds: 20), onTimeout: () => false);
            _lastPrintFailed = !printed;
          }
        } catch (e) {
          _lastPrintFailed = true;
          debugPrint('⚠️ فشل طباعة الإيصال: $e');
        }
        
        await loadInitialData();
        
        clearCart();
        StockReservations.committed.value++; // 📦 الفواتير المفتوحة تقرأ الأرصدة الجديدة
        return true;
    } catch(e) {
        _lastErrorMessage = e.toString().replaceAll('Exception: ', '');
        debugPrint("Checkout error: $e");
        return false;
    } finally {
        _isLoading = false;
        notifyListeners();
    }
  }
}
