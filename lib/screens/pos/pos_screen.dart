// lib/screens/pos/pos_screen.dart
//
// 🧾 نقطة البيع (الكاشير) — تخطيط مرن حسب عرض الشاشة:
//  • عريضة (≥ 1150): أقسام عمودية | المواد | السلة
//  • متوسطة (≥ 760): المواد مع شريط أقسام أفقي | السلة
//  • صغيرة (تابلت عمودي/هاتف): المواد، وشريط سفلي يفتح السلة
// اختصارات: F2 البحث، F9 الدفع. قارئ الباركود يكتب في حقل البحث، و Enter يضيف المادة.
// ↔️ الفاصل بين المواد والسلة يُسحب لتكبير السلة أو تصغيرها (نقرتان: العرض الافتراضي)؛
//    شبكة المواد تعيد ترتيب أعمدتها حسب المساحة الباقية. يُحفظ على هذا الجهاز.

import '../../guide/guide_targets.dart'; // 🎯 أهداف مساعد الناصر
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../models/app_settings.dart';
import '../../models/product.dart';
import '../../providers/pos_provider.dart';
import '../../services/barcode/scan_feedback.dart';
import '../../services/barcode/scan_settings.dart';
import '../../services/barcode/scanner_wedge.dart';
import '../../services/settings_manager.dart';
import '../../widgets/app_side_nav.dart';
import '../../widgets/camera_barcode_scanner_dialog.dart';
import '../../widgets/camera_scan_button.dart';
import 'pos_cart_layout.dart'; // 🧩 أعمدة السلة وعرضها
import 'pos_receipts_screen.dart';
import 'widgets/cart_panel.dart';
import 'widgets/categories_sidebar.dart';
import 'widgets/pos_style.dart';
import 'widgets/products_grid.dart';

class POSScreen extends StatefulWidget {
  const POSScreen({super.key});

  @override
  State<POSScreen> createState() => _POSScreenState();
}

class _POSScreenState extends State<POSScreen> {
  final _focusNode = FocusNode(debugLabel: 'pos-root');
  final _searchFocus = FocusNode(debugLabel: 'pos-search');
  final _searchController = TextEditingController();
  final _cartKey = GlobalKey<CartPanelState>();
  final _sheetCartKey = GlobalKey<CartPanelState>(); // السلة المنبثقة (شاشة صغيرة)

  String _barcodeBuffer = '';
  DateTime? _lastKeyTime;

  /// الفاصل الزمني الأقصى بين ضغطات المفاتيح من قارئ الباركود
  static const _barcodeTimeout = Duration(milliseconds: 100);

  AppSettings? _appSettings;

  /// عرض السلة أثناء سحب الفاصل (يُحفظ عند رفع الإصبع)
  double? _liveCartW;

  /// 🔫 قارئ الباركود من أي مكان في الشاشة (حتى والمؤشر في خانة العميل أو الخصم)
  late final ScannerWedge _wedge = ScannerWedge(
    context: () => context,
    isActive: () => mounted && (ModalRoute.of(context)?.isCurrent ?? true) && TickerMode.valuesOf(context).enabled,
    onScan: _processBarcode,
  );

  @override
  void initState() {
    super.initState();
    ScanSettings.ensureLoaded();
    _wedge.attach();
    _loadSettings();
    PosCartLayout.load().then((_) {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _posRef = context.read<POSProvider>()..resumeCustomerClaim(); // 🔒 عميل السلة يُحجز من جديد
      context.read<POSProvider>().loadInitialData();
      _searchFocus.requestFocus(); // قارئ الباركود يكتب في حقل البحث مباشرة
    });
  }

  /// عرض السلة الفعلي: المسحوب الآن، أو المحفوظ، أو الافتراضي — ضمن حدود الشاشة.
  double _cartWidth(double total, {required double fallback, double reserved = 0}) {
    final l = PosCartLayout.current;
    final live = _liveCartW;
    return (live == null ? l : l.copyWith(cartWidth: live)).resolveCartWidth(total, fallback: fallback, reserved: reserved);
  }

  void _dragCart(double dx, double current, double total, double reserved) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    // السلة على يسار الفاصل في العربية: السحب يميناً يكبّرها
    final next = current + (rtl ? dx : -dx);
    setState(() => _liveCartW = PosCartLayout.current
        .copyWith(cartWidth: next)
        .resolveCartWidth(total, fallback: current, reserved: reserved));
  }

  Future<void> _saveCartWidth() async {
    final live = _liveCartW;
    if (live == null) return;
    await PosCartLayout.current.copyWith(cartWidth: live).save();
    if (mounted) setState(() => _liveCartW = null);
  }

  Future<void> _resetCartWidth() async {
    await PosCartLayout.current.copyWith(resetCartWidth: true).save();
    if (mounted) setState(() => _liveCartW = null);
  }

  Widget _cart() => CartPanel(key: _cartKey, onLayoutChanged: () => setState(() {}), onFinished: _refocusSearch);

  Future<void> _loadSettings() async {
    final settings = await SettingsManager.getAppSettings();
    if (mounted) setState(() => _appSettings = settings);
  }

  POSProvider? _posRef;

  @override
  void dispose() {
    _posRef?.pauseCustomerClaim(); // 🔒 الكاشير أُغلقت: عميل السلة يُحرَّر للأجهزة الأخرى
    _wedge.detach();
    _focusNode.dispose();
    _searchFocus.dispose();
    _searchController.dispose();
    super.dispose();
  }

  /// هل التركيز الآن داخل حقل كتابة؟ (الحقل يستقبل الحروف بنفسه)
  bool get _typingInField {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorStateOfType<EditableTextState>() != null;
  }

  void _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return;

    // ⌨️ الاختصارات
    if (event.logicalKey == LogicalKeyboardKey.f2) {
      _focusSearch();
      return;
    }
    if (event.logicalKey == LogicalKeyboardKey.f9) {
      (_cartKey.currentState ?? _sheetCartKey.currentState)?.checkout();
      return;
    }

    // 🔫 الماسح العام (ScannerWedge) يلتقط القارئ من أي مكان في الشاشة. تجميع الحروف هنا
    //    أيضاً كان يضيف المادة مرتين حين يكون التركيز على بطاقة أو زر (الحدث يصل للاثنين).
    //    فلا نجمع هنا إلا إن أطفأ المستخدم الماسح العام من الإعدادات.
    // داخل حقل كتابة: لا نجمع الحروف (كانت تختلط بكتابة اسم العميل أو الخصم)
    if (ScanSettings.current.keyboardScanner || _typingInField) {
      _barcodeBuffer = '';
      return;
    }

    // قارئ الباركود والتركيز خارج الحقول
    final now = DateTime.now();
    if (_lastKeyTime != null && now.difference(_lastKeyTime!) > _barcodeTimeout) {
      _barcodeBuffer = '';
    }
    _lastKeyTime = now;

    if (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      if (_barcodeBuffer.isNotEmpty) {
        _processBarcode(_barcodeBuffer);
        _barcodeBuffer = '';
      }
      return;
    }

    final char = event.character;
    if (char != null && char.isNotEmpty && !char.contains('\n')) {
      _barcodeBuffer += char;
    }
  }

  void _focusSearch() {
    _searchFocus.requestFocus();
    _searchController.selection = TextSelection(baseOffset: 0, extentOffset: _searchController.text.length);
  }

  void _clearSearch() {
    _searchController.clear();
    context.read<POSProvider>().setSearchQuery('');
    _searchFocus.requestFocus();
  }

  void _toast(String msg, Color color, {int ms = 1200}) {
    final m = ScaffoldMessenger.of(context);
    m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      duration: Duration(milliseconds: ms),
    ));
  }

  Future<void> _processBarcode(String barcode) async {
    final code = barcode.trim();
    if (code.isEmpty) return;
    final pos = context.read<POSProvider>();
    final product = await pos.addProductByBarcode(code, choose: _pickScanned);
    if (!mounted) return;
    if (product != null) {
      ScanFeedback.ok();
      _toast('✓ أُضيفت: ${product.name}', PosColors.cash);
    } else {
      ScanFeedback.fail();
      _toast(pos.lastErrorMessage ?? 'لم يُعثر على مادة بالباركود: $code', PosColors.credit, ms: 2200);
    }
  }

  /// 🔀 الرمز مسجّل لأكثر من مادة: يختار الكاشير (لا تُضاف مادة غير مقصودة)
  Future<Product?> _pickScanned(String code, List<Product> options) async {
    if (!mounted) return null;
    final pos = context.read<POSProvider>();
    final picked = await showDialog<Product>(
      context: context,
      builder: (ctx) => _ScanChoiceDialog(code: code, options: options, priceOf: pos.basePriceOf),
    );
    if (mounted) _searchFocus.requestFocus();
    return picked;
  }

  /// بعد الدفع (أو فشله): المؤشر يعود لحقل البحث — F2/F9 والكتابة والقارئ تعمل فوراً
  void _refocusSearch() {
    if (mounted) _searchFocus.requestFocus();
  }

  /// للمسح المستمر بالكاميرا: يضيف للسلة ويعيد الاسم أو سبب الفشل (بلا رسائل منبثقة)
  Future<({String? name, String? error})> _scanToCart(String code) async {
    final pos = context.read<POSProvider>();
    final product = await pos.addProductByBarcode(code, choose: _pickScanned);
    if (product != null) return (name: product.name, error: null);
    return (name: null, error: pos.lastErrorMessage ?? 'لا توجد مادة بهذا الباركود');
  }

  /// Enter في حقل البحث: باركود ⇒ يُضاف مباشرة، أو نتيجة واحدة ⇒ تُضاف
  Future<void> _submitSearch(String text) async {
    final q = text.trim();
    if (q.isEmpty) return;
    final pos = context.read<POSProvider>();
    final byCode = await pos.addProductByBarcode(q, choose: _pickScanned);
    if (!mounted) return;
    if (byCode != null) {
      _clearSearch();
      _toast('✓ أُضيفت: ${byCode.name}', PosColors.cash);
      return;
    }
    final list = pos.displayedProducts;
    if (list.length == 1) {
      if (_addProduct(list.first)) _clearSearch();
      return;
    }
    _toast(
      list.isEmpty ? (pos.lastErrorMessage ?? 'لا توجد مادة بهذا الاسم أو الباركود') : 'اختر المادة من النتائج (${list.length})',
      PosColors.credit,
      ms: 1800,
    );
  }

  /// إضافة مادة للسلة (مع منع المادة النافدة إن كان البيع بالسالب ممنوعاً)
  bool _addProduct(Product p) {
    final pos = context.read<POSProvider>();
    if (p.stockQuantity <= 0 && !pos.allowNegativeStock) {
      _toast('نفذت كمية «${p.name}»', PosColors.danger, ms: 1800);
      return false;
    }
    if (!pos.addToCart(p)) {
      _toast(pos.lastErrorMessage ?? 'تعذّرت إضافة «${p.name}»', PosColors.danger, ms: 2200);
      return false;
    }
    if (pos.basePriceOf(p) <= 0) {
      _toast('«${p.name}» بلا سعر — اكتب السعر في السلة', PosColors.warn, ms: 2200);
    }
    return true;
  }

  void _onProductTap(Product p) {
    _addProduct(p);
    _searchFocus.requestFocus();
  }

  Future<void> _openCartSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => FractionallySizedBox(
        heightFactor: 0.94,
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          child: Material(
            color: PosColors.surface,
            child: Column(
              children: [
                const SizedBox(height: 8),
                Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(color: PosColors.border, borderRadius: BorderRadius.circular(4)),
                ),
                Expanded(
                  child: CartPanel(key: _sheetCartKey, onCheckedOut: () => Navigator.of(ctx).maybePop()),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (mounted) _searchFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final showNav = _appSettings != null && AppSideNav.shouldShow(context, _appSettings!);
    final compactBar = MediaQuery.sizeOf(context).width < 640;

    return KeyboardListener(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        backgroundColor: PosColors.bg,
        appBar: AppBar(
          backgroundColor: PosColors.surface,
          surfaceTintColor: Colors.transparent,
          foregroundColor: PosColors.text,
          elevation: 0,
          scrolledUnderElevation: 0,
          titleSpacing: 16,
          shape: const Border(bottom: BorderSide(color: PosColors.border)),
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(color: PosColors.primary, borderRadius: BorderRadius.circular(10)),
                child: const Icon(Icons.point_of_sale_rounded, color: Colors.white, size: 19),
              ),
              const SizedBox(width: 10),
              const Flexible(
                child: Text(
                  'نقطة البيع',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          actions: [
            GuideTarget(id: 'ui:قائمة السعر', child: _PriceLevelPicker(onChanged: () => _searchFocus.requestFocus())),
            const SizedBox(width: 4),
            // 🎯 هدف «مساعد الناصر»
            GuideTarget(
              id: 'ui:الإيصالات',
              onActivate: _openReceipts,
              child: compactBar
                  ? IconButton(
                      tooltip: 'الإيصالات',
                      icon: const Icon(Icons.receipt_long_rounded, color: PosColors.primary),
                      onPressed: _openReceipts,
                    )
                  : TextButton.icon(
                      onPressed: _openReceipts,
                      icon: const Icon(Icons.receipt_long_rounded, color: PosColors.primary, size: 20),
                      label: const Text('الإيصالات', style: TextStyle(color: PosColors.primary, fontWeight: FontWeight.w700)),
                    ),
            ),
            // 📷 الهاتف: الكاميرا (ضغطة أو ضغط مستمر حسب الإعدادات). الحاسبة: إدخال يدوي/قارئ USB
            if (CameraScanButton.available)
              CameraScanButton(onCode: _scanToCart, color: PosColors.primary)
            else
              IconButton(
                tooltip: 'إدخال باركود',
                icon: const Icon(Icons.qr_code_scanner_rounded, color: PosColors.primary),
                onPressed: () async {
                  final scanned = await CameraBarcodeScannerDialog.scan(context);
                  if (scanned != null && scanned.isNotEmpty) _processBarcode(scanned);
                },
              ),
            const SizedBox(width: 8),
          ],
        ),
        body: Row(
          children: [
            if (showNav) const AppSideNav(currentRoute: '/pos'),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final w = box.maxWidth;
                  if (w >= PosBreakpoints.wide) {
                    const side = 176.0;
                    final cartW = _cartWidth(w, fallback: (w * 0.33).clamp(380.0, 470.0).toDouble(), reserved: side);
                    return Row(
                      children: [
                        const SizedBox(width: side, child: CategoriesSidebar()),
                        Expanded(child: _products(showChips: false)),
                        _CartSplitter(
                          onDrag: (dx) => _dragCart(dx, cartW, w, side),
                          onEnd: _saveCartWidth,
                          onReset: _resetCartWidth,
                        ),
                        SizedBox(width: cartW, child: _cart()),
                      ],
                    );
                  }
                  if (w >= PosBreakpoints.medium) {
                    final cartW = _cartWidth(w, fallback: (w * 0.42).clamp(330.0, 400.0).toDouble());
                    return Row(
                      children: [
                        Expanded(child: _products(showChips: true)),
                        _CartSplitter(
                          onDrag: (dx) => _dragCart(dx, cartW, w, 0),
                          onEnd: _saveCartWidth,
                          onReset: _resetCartWidth,
                        ),
                        SizedBox(width: cartW, child: _cart()),
                      ],
                    );
                  }
                  return Column(
                    children: [
                      Expanded(child: _products(showChips: true)),
                      _MiniCartBar(onOpen: _openCartSheet),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _products({required bool showChips}) => ProductsGrid(
        searchController: _searchController,
        searchFocus: _searchFocus,
        onSubmitSearch: _submitSearch,
        onProductTap: _onProductTap,
        showCategoryChips: showChips,
      );

  void _openReceipts() {
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const PosReceiptsScreen()))
        .then((_) => _searchFocus.requestFocus());
  }
}

/// 💰 مستوى السعر (مفرد، جملة…) — يُحفظ على هذا الجهاز
/// 🏷️ قائمة السعر (مفرد، مفرد 2، منزل، جملة، جملة 2، أخرى) — زر هادئ في الشريط العلوي
/// يفتح قائمة منسقة: رقم السعر ولونه واسمه، والمحدد مظلل بعلامة ✓.
class _PriceLevelPicker extends StatelessWidget {
  const _PriceLevelPicker({required this.onChanged});

  final VoidCallback onChanged;

  static const _tints = <Color>[
    Color(0xFF2563EB),
    Color(0xFF0D9488),
    Color(0xFF7C3AED),
    Color(0xFFEA580C),
    Color(0xFFDB2777),
    Color(0xFF475569),
  ];

  static const _hints = <String>[
    'سعر البيع الأساسي',
    'سعر مفرد ثانٍ',
    'سعر التوصيل للمنازل',
    'سعر البيع بالجملة',
    'سعر جملة ثانٍ',
    'سعر خاص',
  ];

  static Color _tint(int i) => _tints[i.clamp(0, _tints.length - 1)];

  @override
  Widget build(BuildContext context) {
    return Consumer<POSProvider>(
      builder: (context, pos, _) {
        const levels = POSProvider.priceLevels;
        final cur = levels.indexOf(pos.priceLevel).clamp(0, levels.length - 1);
        final c = _tint(cur);
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: PopupMenuButton<String>(
            tooltip: 'قائمة السعر',
            position: PopupMenuPosition.under,
            offset: const Offset(0, 6),
            color: Colors.white,
            surfaceTintColor: Colors.transparent,
            elevation: 10,
            shadowColor: const Color(0x330F172A),
            constraints: const BoxConstraints(minWidth: 250, maxWidth: 280),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: const BorderSide(color: PosColors.border),
            ),
            menuPadding: const EdgeInsets.symmetric(vertical: 6),
            onSelected: (v) {
              pos.setPriceLevel(v);
              onChanged();
            },
            onCanceled: onChanged,
            itemBuilder: (_) => [
              const PopupMenuItem<String>(
                enabled: false,
                height: 34,
                child: Text('قائمة السعر',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: PosColors.muted)),
              ),
              for (var i = 0; i < levels.length; i++)
                PopupMenuItem<String>(
                  value: levels[i],
                  height: 52,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: _LevelRow(
                    index: i,
                    name: levels[i],
                    hint: i < _hints.length ? _hints[i] : '',
                    color: _tint(i),
                    selected: i == cur,
                  ),
                ),
            ],
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsetsDirectional.fromSTEB(6, 0, 10, 0),
              decoration: BoxDecoration(
                color: c.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.withValues(alpha: 0.28)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(8)),
                  child: Text('${cur + 1}',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12.5)),
                ),
                const SizedBox(width: 8),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('السعر', style: TextStyle(fontSize: 10.5, height: 1.1, color: PosColors.muted)),
                    Text(pos.priceLevel,
                        style: TextStyle(fontSize: 13.5, height: 1.2, fontWeight: FontWeight.w800, color: c)),
                  ],
                ),
                const SizedBox(width: 4),
                Icon(Icons.expand_more_rounded, size: 20, color: c),
              ]),
            ),
          ),
        );
      },
    );
  }
}

class _LevelRow extends StatelessWidget {
  const _LevelRow({
    required this.index,
    required this.name,
    required this.hint,
    required this.color,
    required this.selected,
  });

  final int index;
  final String name;
  final String hint;
  final Color color;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: selected ? color.withValues(alpha: 0.09) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? color : color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Text('${index + 1}',
              style: TextStyle(
                  color: selected ? Colors.white : color, fontWeight: FontWeight.w800, fontSize: 13.5)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name,
                  style: TextStyle(
                      fontWeight: FontWeight.w800, fontSize: 14, color: selected ? color : PosColors.text)),
              if (hint.isNotEmpty)
                Text('السعر ${index + 1} • $hint',
                    style: const TextStyle(fontSize: 11.5, color: PosColors.muted)),
            ],
          ),
        ),
        if (selected) Icon(Icons.check_circle_rounded, color: color, size: 20),
      ]),
    );
  }
}

/// ↔️ الفاصل بين المواد والسلة: يُسحب بالماوس أو بالإصبع، ونقرتان تعيدان العرض الافتراضي.
class _CartSplitter extends StatefulWidget {
  const _CartSplitter({required this.onDrag, required this.onEnd, required this.onReset});

  final ValueChanged<double> onDrag;
  final VoidCallback onEnd;
  final VoidCallback onReset;

  @override
  State<_CartSplitter> createState() => _CartSplitterState();
}

class _CartSplitterState extends State<_CartSplitter> {
  bool _hover = false;
  bool _drag = false;

  @override
  Widget build(BuildContext context) {
    final active = _hover || _drag;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) => setState(() => _drag = true),
        onHorizontalDragUpdate: (d) => widget.onDrag(d.delta.dx),
        onHorizontalDragEnd: (_) {
          setState(() => _drag = false);
          widget.onEnd();
        },
        onHorizontalDragCancel: () {
          setState(() => _drag = false);
          widget.onEnd();
        },
        onDoubleTap: widget.onReset,
        child: Tooltip(
          message: 'اسحب لتكبير السلة أو تصغيرها • نقرتان: العرض الافتراضي',
          waitDuration: const Duration(milliseconds: 700),
          child: Container(
            width: 14,
            color: active ? PosColors.accentSoft : PosColors.bg,
            alignment: Alignment.center,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: active ? 5 : 4,
              height: active ? 64 : 44,
              decoration: BoxDecoration(
                color: active ? PosColors.accent : const Color(0xFFCBD5E1),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// شريط السلة السفلي على الشاشات الصغيرة
class _MiniCartBar extends StatelessWidget {
  const _MiniCartBar({required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return Consumer<POSProvider>(
      builder: (context, pos, _) {
        final n = pos.cartItems.length;
        final cash = pos.paymentType == PaymentType.cash;
        return Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: const BoxDecoration(
            color: PosColors.surface,
            border: Border(top: BorderSide(color: PosColors.border)),
            boxShadow: [BoxShadow(color: Color(0x140F172A), blurRadius: 14, offset: Offset(0, -4))],
          ),
          child: SafeArea(
            top: false,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        n == 0 ? 'السلة فارغة' : '$n مادة في السلة',
                        style: const TextStyle(fontSize: 12.5, color: PosColors.muted),
                      ),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          posMoney(pos.total),
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            color: cash ? PosColors.cash : PosColors.credit,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  height: 48,
                  child: FilledButton.icon(
                    onPressed: onOpen,
                    style: FilledButton.styleFrom(
                      backgroundColor: PosColors.primary,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                    ),
                    icon: const Icon(Icons.shopping_basket_outlined, size: 20),
                    label: const Text('السلة والدفع', style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}


/// 🔀 اختيار المادة حين يكون الرمز مسجّلاً لأكثر من مادة — بطاقات واضحة بالسعر والرصيد
class _ScanChoiceDialog extends StatelessWidget {
  const _ScanChoiceDialog({required this.code, required this.options, required this.priceOf});

  final String code;
  final List<Product> options;
  final double Function(Product) priceOf;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      backgroundColor: PosColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440, maxHeight: 520),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(color: PosColors.accentSoft, borderRadius: BorderRadius.circular(11)),
                child: const Icon(Icons.qr_code_2_rounded, color: PosColors.accent, size: 21),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('الرمز لأكثر من مادة',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: PosColors.text)),
                  Text('«$code» — اختر المادة المقصودة',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: PosColors.muted)),
                ]),
              ),
            ]),
            const SizedBox(height: 12),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: options.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (ctx, i) {
                  final p = options[i];
                  final price = priceOf(p);
                  return Semantics(
                    button: true,
                    label: p.name,
                    child: Material(
                      color: PosColors.surfaceAlt,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: const BorderSide(color: PosColors.border),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        autofocus: i == 0,
                        onTap: () => Navigator.pop(ctx, p),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          child: Row(children: [
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(p.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w700, color: PosColors.text)),
                                Text('الرصيد ${posQty(p.stockQuantity)} ${p.translatedUnit}',
                                    style: const TextStyle(fontSize: 11.5, color: PosColors.muted)),
                              ]),
                            ),
                            const SizedBox(width: 8),
                            Text(price > 0 ? posMoney(price) : 'بلا سعر',
                                textDirection: TextDirection.ltr,
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  color: price > 0 ? PosColors.primary : PosColors.danger,
                                )),
                          ]),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
            ),
          ]),
        ),
      ),
    );
  }
}
