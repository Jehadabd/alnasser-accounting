// screens/edit_invoices_screen.dart
import '../erp/sales/sales_return_screen.dart';
import '../erp/sales/sales_return_service.dart' show SalesReturnService;
import '../services/auth_service.dart';
import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter/material.dart';
import '../models/invoice.dart';
import 'create_invoice_screen.dart';
import 'package:intl/intl.dart' hide TextDirection; // NumberFormat (TextDirection من Flutter)
import '../wa_messages/wa_doc_sender.dart'; // 📨
import '../services/database_service.dart'; // Added for DatabaseService
import '../models/invoice_adjustment.dart'; // Added for InvoiceAdjustment model
import '../erp/report_export.dart'; // ⭐ مشاركة PDF الموحدة (اسم منظم + نوع PDF)
import '../services/saved_invoice_print_pdf.dart'; // 🖨️ نفس الطباعة من شاشة الفاتورة
import 'package:alnaser/services/settings_manager.dart';
import 'package:alnaser/models/app_settings.dart';
import 'dart:async'; // Added for Timer
import '../widgets/app_side_nav.dart';
import '../accounting/screens/acc_ui.dart' show accAppBar;
import '../inventory/product_lookup.dart'; // 📦 البحث بالمادة

class EditInvoicesScreen extends StatefulWidget {
  const EditInvoicesScreen({super.key});

  @override
  State<EditInvoicesScreen> createState() => _EditInvoicesScreenState();
}

class _EditInvoicesScreenState extends State<EditInvoicesScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _idController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  String _searchName = '';
  String _searchId = '';
  final List<Invoice> _invoices = [];
  bool _loading = true;
  bool _isFetchingMore = false;
  bool _hasMoreData = true;
  int _currentPage = 0;
  final int _pageSize = 50;
  Timer? _debounce;

  /// 🔢 رقم الطلب الجاري: كل تحديث (بحث/فلتر) يرفعه، فنتيجة طلب أقدم تُهمل ولا تُخلط
  /// بنتائج البحث الجديد (كانت صفحة قديمة تُلحق بالقائمة الجديدة فتظهر فواتير لا تطابق).
  int _fetchGen = 0;

  /// ⚠️ سبب فشل آخر تحميل (null = لا خطأ) — كان الفشل يظهر كأن «لا فواتير بعد».
  String? _loadError;
  final Map<int, List<InvoiceAdjustment>> _invoiceAdjustments = {};
  final Map<int, double> _settlementTotals = {}; // إجمالي التسويات لكل فاتورة
  AppSettings? _appSettings;
  String? _statusFilter; // محفوظة | معلقة
  String? _paymentFilter; // نقد | دين

  /// 📦 فلتر المادة: الفواتير التي فيها هذه المادة فقط (null = بلا فلتر)
  ({int id, String name})? _product;
  final TextEditingController _productShown = TextEditingController();
  double _productFieldWidth = 380;

  @override
  void initState() {
    super.initState();
    _fetchInvoices(refresh: true);
    _loadSettings();
    _nameController.addListener(_onSearchChanged);
    _idController.addListener(_onSearchChanged);
    _scrollController.addListener(_onScroll);
  }

  Future<void> _loadSettings() async {
    final settings = await SettingsManager.getAppSettings();
    if (mounted) setState(() => _appSettings = settings);
  }

  void _onSearchChanged() {
    // المتحكم يُبلغ أيضاً عند تحريك المؤشر أو النقر داخل الخانة: لا يُعاد التحميل
    // (وتقفز القائمة لأولها) إلا إذا تغيّر النص فعلاً.
    final name = _nameController.text.trim();
    final id = _idController.text.trim();
    if (name == _searchName && id == _searchId) {
      _debounce?.cancel();
      setState(() {}); // زر المسح داخل الخانة
      return;
    }
    setState(() {});
    _debounce?.cancel();
    // ⚡ 250ms: يكفي ليُكتب الرقم كاملاً دون انتظار ملحوظ (كان 500)
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      _searchName = _nameController.text.trim();
      _searchId = _idController.text.trim();
      _fetchInvoices(refresh: true);
    });
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >= _scrollController.position.maxScrollExtent - 200) {
      _fetchInvoices();
    }
  }

  Future<void> _fetchInvoices({bool refresh = false}) async {
    if (!mounted) return;
    if (refresh) {
      _fetchGen++;
      setState(() {
        _loading = true;
        _isFetchingMore = false;
        _loadError = null;
        _currentPage = 0;
        _hasMoreData = true;
        _invoices.clear();
        _invoiceAdjustments.clear();
        _settlementTotals.clear();
      });
    } else {
      if (_loading || _isFetchingMore || !_hasMoreData || _loadError != null) return;
      setState(() => _isFetchingMore = true);
    }
    final gen = _fetchGen;
    bool stale() => !mounted || gen != _fetchGen;

    final db = DatabaseService();
    final sw = Stopwatch()..start(); // ⏱️
    try {
      final newInvoices = await db.getInvoicesPaginated(
        limit: _pageSize,
        offset: _currentPage * _pageSize,
        searchName: _searchName,
        searchId: _searchId,
        status: _statusFilter,
        paymentType: _paymentFilter,
        productId: _product?.id,
        productName: _product?.name,
      );
      
      if (stale()) return;
      if (newInvoices.isEmpty) {
        setState(() => _hasMoreData = false);
        return;
      }

      final newInvoiceIds = newInvoices.map((e) => e.id!).toList();
      final adjustmentsMap = await db.getInvoiceAdjustmentsMapForIds(newInvoiceIds);
      if (stale()) return;
      if (sw.elapsedMilliseconds >= 150) {
        debugPrint('⏱️ تعديل الفواتير: جلب ${newInvoices.length} فاتورة في ${sw.elapsedMilliseconds}ms '
            '(بحث: «$_searchId» «$_searchName»)');
      }

      Map<int, List<InvoiceAdjustment>> adjustments = {};
      Map<int, double> totals = {};
      
      for (final invoice in newInvoices) {
        final invoiceAdjustments = adjustmentsMap[invoice.id!] ?? [];
        adjustments[invoice.id!] = invoiceAdjustments;
        
        double total = 0.0;
        for (final adj in invoiceAdjustments) {
          total += adj.amountDelta;
        }
        totals[invoice.id!] = total;
      }
      
      setState(() {
        _currentPage++;
        _invoices.addAll(newInvoices);
        _invoiceAdjustments.addAll(adjustments);
        _settlementTotals.addAll(totals);
        if (newInvoices.length < _pageSize) {
          _hasMoreData = false;
        }
      });
    } catch (e) {
      debugPrint("Error fetching paginated invoices: $e");
      if (!stale()) setState(() => _loadError = '$e');
    } finally {
      if (!stale()) {
        setState(() {
          _loading = false;
          _isFetchingMore = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _nameController.removeListener(_onSearchChanged);
    _idController.removeListener(_onSearchChanged);
    _scrollController.removeListener(_onScroll);
    _nameController.dispose();
    _idController.dispose();
    _productShown.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // ═══════════════════════════ الواجهة ═══════════════════════════

  static const _navy = Color(0xFF0F3460);
  static const _bg = Color(0xFFF3F6FB);
  static const _border = Color(0xFFE3E9F1);
  static const _text = Color(0xFF1E293B);
  static const _muted = Color(0xFF64748B);
  static const _green = Color(0xFF047857);
  static const _orange = Color(0xFFC2410C);
  static const _teal = Color(0xFF0F766E);
  static const _blue = Color(0xFF1D4ED8);

  String formatCurrency(num value) => NumberFormat('#,##0', 'en_US').format(value);

  void _setFilter({String? status, String? payment}) {
    setState(() {
      _statusFilter = status;
      _paymentFilter = payment;
    });
    _fetchInvoices(refresh: true);
  }

  Future<void> _openInvoice(Invoice invoice) async {
    // 🛡️ اقرأ الفاتورة من قاعدة البيانات قبل فتحها: كائن القائمة قد يكون قديماً.
    Invoice freshInvoice = invoice;
    bool deleted = false;
    try {
      if (invoice.id != null) {
        final loaded = await DatabaseService().getInvoiceById(invoice.id!);
        if (loaded != null) freshInvoice = loaded;
        // 🗑️ حُذفت بعد ظهورها في القائمة (مزامنة أو جهاز آخر)
        final d = await DatabaseService().database;
        final r = await d.query('invoices',
            columns: ['is_deleted'], where: 'id = ?', whereArgs: [invoice.id], limit: 1);
        deleted = r.isEmpty || ((r.first['is_deleted'] as num?) ?? 0) != 0;
      }
    } catch (e) {
      debugPrint('تعذّر تحديث الفاتورة قبل الفتح: $e');
    }
    if (!mounted) return;
    if (deleted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('هذه الفاتورة حُذفت — حُدّثت القائمة.')));
      _fetchInvoices(refresh: true);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => CreateInvoiceScreen(
          existingInvoice: freshInvoice,
          // المحفوظة أو المستوردة للعرض فقط (وزر «تعديل» داخلها يفتح التعديل بقفل).
          // كل ما ليس «معلقة» محفوظ — كما تعرضه البطاقة ويصفّيه فلتر «محفوظة».
          isViewOnly: freshInvoice.status != 'معلقة' || !freshInvoice.isCreatedByMe,
        ),
      ),
    );
    if (mounted) _fetchInvoices(refresh: true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      appBar: accAppBar(
        'تعديل الفواتير',
        icon: Icons.edit_note_rounded,
        subtitle: 'ابحث عن فاتورة لعرضها أو تعديلها أو إرجاع مواد منها',
        actions: [
          IconButton(
            tooltip: 'تحديث',
            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
            onPressed: () => _fetchInvoices(refresh: true),
          ),
        ],
      ),
      body: Row(children: [
        if (_appSettings != null && AppSideNav.shouldShow(context, _appSettings!))
          const AppSideNav(currentRoute: '/edit_invoices'),
        Expanded(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Column(children: [
                Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 6), child: _searchBar()),
                Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 6), child: _filters()),
                Expanded(child: _list()),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  InputDecoration _field(String label, IconData icon) => InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, color: _navy),
        filled: true,
        fillColor: Colors.white,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: _border)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: _border)),
        focusedBorder:
            OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: _navy, width: 1.6)),
      );

  Widget _searchBar() {
    final name = TextField(
      controller: _nameController,
      decoration: _field('اسم العميل (كلمة أو أكثر)', Icons.person_search_rounded).copyWith(
        suffixIcon: _nameController.text.isEmpty
            ? null
            : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => _nameController.clear()),
      ),
    );
    final number = TextField(
      controller: _idController,
      decoration: _field('رقم الفاتورة المطبوع', Icons.confirmation_number_outlined).copyWith(
        suffixIcon: _idController.text.isEmpty
            ? null
            : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => _idController.clear()),
      ),
      keyboardType: TextInputType.number,
    );
    final product = _productField();
    return LayoutBuilder(
      builder: (context, c) => c.maxWidth < 760
          ? Column(children: [name, const SizedBox(height: 10), number, const SizedBox(height: 10), product])
          : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 3, child: name),
              const SizedBox(width: 12),
              Expanded(flex: 2, child: number),
              const SizedBox(width: 12),
              Expanded(flex: 3, child: product),
            ]),
    );
  }

  void _setProduct(Map<String, Object?>? p) {
    setState(() {
      _product = p == null ? null : (id: p['id'] as int, name: '${p['name'] ?? ''}');
      _productShown.text = _product?.name ?? '';
    });
    _fetchInvoices(refresh: true);
  }

  /// 📦 المادة: اكتب اسمها أو رمزها أو امسح الباركود ثم اخترها ⇒ تظهر الفواتير التي فيها فقط.
  Widget _productField() {
    if (_product != null) {
      return TextField(
        controller: _productShown,
        readOnly: true,
        style: const TextStyle(fontWeight: FontWeight.w800, color: _blue),
        decoration: _field('الفواتير التي فيها المادة', Icons.inventory_2_rounded).copyWith(
          suffixIcon: IconButton(
            tooltip: 'إلغاء فلتر المادة',
            icon: const Icon(Icons.close_rounded),
            onPressed: () => _setProduct(null),
          ),
        ),
      );
    }
    return Autocomplete<Map<String, Object?>>(
      displayStringForOption: (m) => '${m['name'] ?? ''}',
      optionsBuilder: (v) async {
        final q = v.text.trim();
        if (q.isEmpty) return const <Map<String, Object?>>[];
        try {
          return await ProductLookup.search(await DatabaseService().database, q);
        } catch (_) {
          return const <Map<String, Object?>>[];
        }
      },
      onSelected: _setProduct,
      fieldViewBuilder: (context, ctrl, focus, submit) => LayoutBuilder(builder: (context, box) {
        _productFieldWidth = box.maxWidth; // عرض القائمة المنبثقة = عرض الخانة
        return TextField(
          controller: ctrl,
          focusNode: focus,
          decoration: _field('المادة: الاسم أو الرمز أو الباركود', Icons.inventory_2_outlined),
          onSubmitted: (t) async {
            // الماسح يكتب الباركود ثم Enter: مطابقة تامة تُختار فوراً
            final hit = await ProductLookup.exact(await DatabaseService().database, t);
            if (!mounted) return;
            if (hit != null) {
              _setProduct(hit);
            } else {
              submit();
            }
          },
        );
      }),
      optionsViewBuilder: (context, onSelect, options) => _ProductOptions(
        width: _productFieldWidth,
        options: options.toList(),
        onSelect: onSelect,
      ),
    );
  }

  Widget _chip(String label, bool selected, VoidCallback onTap, {Color color = _navy, IconData? icon}) => Padding(
        padding: const EdgeInsetsDirectional.only(end: 6),
        child: ChoiceChip(
          avatar: icon == null ? null : Icon(icon, size: 16, color: selected ? Colors.white : color),
          label: Text(label),
          selected: selected,
          showCheckmark: false,
          selectedColor: color,
          backgroundColor: Colors.white,
          side: BorderSide(color: selected ? color : _border),
          labelStyle: TextStyle(color: selected ? Colors.white : _text, fontWeight: FontWeight.w700),
          onSelected: (_) => onTap(),
        ),
      );

  Widget _filters() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        _chip('الكل', _statusFilter == null && _paymentFilter == null, () => _setFilter()),
        _chip('محفوظة', _statusFilter == 'محفوظة', () => _setFilter(status: 'محفوظة', payment: _paymentFilter),
            color: _green, icon: Icons.check_circle_outline_rounded),
        _chip('معلّقة', _statusFilter == 'معلقة', () => _setFilter(status: 'معلقة', payment: _paymentFilter),
            color: _orange, icon: Icons.pause_circle_outline_rounded),
        const SizedBox(width: 10),
        _chip('نقد', _paymentFilter == 'نقد', () => _setFilter(status: _statusFilter, payment: _paymentFilter == 'نقد' ? null : 'نقد'),
            color: _teal, icon: Icons.payments_outlined),
        _chip('آجل', _paymentFilter == 'دين', () => _setFilter(status: _statusFilter, payment: _paymentFilter == 'دين' ? null : 'دين'),
            color: _orange, icon: Icons.schedule_rounded),
        const SizedBox(width: 12),
        if (!_loading) Text('${_invoices.length}${_hasMoreData ? '+' : ''} فاتورة', style: const TextStyle(color: _muted)),
      ]),
    );
  }

  Widget _list() {
    if (_loading) return const Center(child: CircularProgressIndicator(color: _navy));
    if (_loadError != null && _invoices.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline_rounded, size: 52, color: Color(0xFFDC2626)),
            const SizedBox(height: 10),
            const Text('تعذّر تحميل الفواتير',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: _text)),
            const SizedBox(height: 4),
            Text(_loadError!,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: _muted, fontSize: 12.5)),
            const SizedBox(height: 14),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: _navy,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              onPressed: () => _fetchInvoices(refresh: true),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('إعادة المحاولة'),
            ),
          ]),
        ),
      );
    }
    if (_invoices.isEmpty) {
      final searching = _searchName.isNotEmpty ||
          _searchId.isNotEmpty ||
          _statusFilter != null ||
          _paymentFilter != null ||
          _product != null;
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(searching ? Icons.search_off_rounded : Icons.receipt_long_outlined, size: 56, color: _border),
          const SizedBox(height: 10),
          Text(searching ? 'لا فواتير مطابقة' : 'لا فواتير بعد',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: _text)),
          if (searching)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text('جرّب جزءاً من الاسم أو من رقم الفاتورة، أو أزل التصفية.', style: TextStyle(color: _muted)),
            ),
        ]),
      );
    }
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 30),
      itemCount: _invoices.length + (_isFetchingMore || _loadError != null ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == _invoices.length) {
          if (_loadError != null) {
            // فشل تحميل الصفحة التالية: زر إعادة بدل التوقف الصامت
            return Padding(
              padding: const EdgeInsets.all(12),
              child: Center(
                child: TextButton.icon(
                  onPressed: () {
                    setState(() => _loadError = null);
                    _fetchInvoices();
                  },
                  icon: const Icon(Icons.refresh_rounded, color: _navy),
                  label: const Text('تعذّر تحميل المزيد — إعادة المحاولة', style: TextStyle(color: _navy)),
                ),
              ),
            );
          }
          return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(color: _navy)));
        }
        return _invoiceCard(_invoices[index]);
      },
    );
  }

  String? _returnBlock(Invoice invoice) => SalesReturnService.returnBlockReasonFor(
        createdByMe: invoice.isCreatedByMe,
        creatorUsername: invoice.createdByUsername,
        currentUsername: AuthService().currentUser?.username,
      );

  Widget _pill(String text, Color c, {IconData? icon}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: c.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 13, color: c), const SizedBox(width: 4)],
          Text(text, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: c)),
        ]),
      );

  Widget _invoiceCard(Invoice invoice) {
    final pending = invoice.status == 'معلقة';
    final cash = invoice.paymentType == 'نقد';
    final statusColor = pending ? _orange : _green;
    final adjs = _invoiceAdjustments[invoice.id] ?? const <InvoiceAdjustment>[];
    final adjTotal = _settlementTotals[invoice.id] ?? 0.0;
    final paid = cash ? invoice.totalAmount : invoice.amountPaidOnInvoice;
    final remaining = cash ? 0.0 : (invoice.totalAmount - invoice.amountPaidOnInvoice);
    final time = '${invoice.invoiceDate.hour.toString().padLeft(2, '0')}:${invoice.invoiceDate.minute.toString().padLeft(2, '0')}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: _border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openInvoice(invoice),
          child: Container(
            decoration: BoxDecoration(border: BorderDirectional(start: BorderSide(color: statusColor, width: 4))),
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    Text('فاتورة ${invoice.formattedInvoiceNumber}',
                        textDirection: TextDirection.rtl,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: _navy)),
                    _pill(pending ? 'معلّقة' : 'محفوظة', statusColor,
                        icon: pending ? Icons.pause_circle_outline_rounded : Icons.check_circle_outline_rounded),
                    _pill(cash ? 'نقد' : 'آجل', cash ? _teal : _orange),
                    if (!invoice.isCreatedByMe) _pill('مستوردة', _blue, icon: Icons.cloud_download_outlined),
                    if (adjs.isNotEmpty)
                      _pill('عُدّلت ${adjs.length} مرة (${adjTotal >= 0 ? '+' : '−'}${formatCurrency(adjTotal.abs())})', _blue,
                          icon: Icons.edit_note_rounded),
                  ]),
                  const SizedBox(height: 6),
                  Text(invoice.customerName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: _text)),
                  const SizedBox(height: 2),
                  Text(
                    [
                      '${invoice.formattedInvoiceDate}  $time',
                      if (invoice.discount > 0) 'خصم ${formatCurrency(invoice.discount)}',
                      if (invoice.loadingFee > 0) 'تحميل ${formatCurrency(invoice.loadingFee)}',
                      if (invoice.returnAmount > 0) 'راجع ${formatCurrency(invoice.returnAmount)}',
                    ].join(' • '),
                    style: const TextStyle(fontSize: 12.5, color: _muted),
                  ),
                  if (invoice.notes != null && invoice.notes!.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('📝 ${invoice.notes!.trim()}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, color: Color(0xFF92400E))),
                    ),
                ]),
              ),
              const SizedBox(width: 10),
              Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(formatCurrency(invoice.totalAmount),
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: _text)),
                const Text('المجموع', style: TextStyle(fontSize: 11, color: _muted)),
                if (!cash) ...[
                  const SizedBox(height: 4),
                  Text(remaining > 0.5 ? 'المتبقي ${formatCurrency(remaining)}' : 'مدفوعة كاملة',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: remaining > 0.5 ? _orange : _green)),
                  if (paid > 0.5 && remaining > 0.5)
                    Text('دُفع ${formatCurrency(paid)}', style: const TextStyle(fontSize: 11.5, color: _muted)),
                ],
              ]),
              const SizedBox(width: 4),
              Column(children: [
                IconButton(
                  tooltip: 'مشاركة الفاتورة PDF',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.share_rounded, color: _muted),
                  onPressed: () => _shareInvoicePdf(invoice),
                ),
                // 📨 إرسال الفاتورة لصاحبها عبر واتساب (الخادم) — رقم الفاتورة أو رقم العميل
                if (invoice.id != null)
                  WaSendDocButton(
                    color: _green,
                    source: 'invoice',
                    make: () async {
                      final pdf = await _invoicePdf(invoice);
                      return WaDoc(
                        showsDebt: true,
                        bytes: pdf.bytes,
                        fileName: pdf.fileName,
                        caption: 'فاتورة رقم ${invoice.invoiceNumber ?? invoice.id} — ${invoice.customerName}',
                        customerId: invoice.customerId,
                        customerName: invoice.customerName,
                        phone: invoice.customerPhone,
                      );
                    },
                  ),
                // ↩️ مرتجع من هذه الفاتورة (مستند مستقل، موادها فقط).
                // 🔒 فاتورة المزامنة: من جهازها أو بحساب محاسبها فقط.
                if (!pending && invoice.id != null && _returnBlock(invoice) != null)
                  IconButton(
                    tooltip: _returnBlock(invoice)!,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.lock_outline_rounded, color: _muted),
                    onPressed: () => ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(_returnBlock(invoice)!), duration: const Duration(seconds: 5))),
                  )
                else if (!pending && invoice.id != null)
                  IconButton(
                    tooltip: 'مرتجع من هذه الفاتورة',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.assignment_return_outlined, color: _orange),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => SalesReturnScreen(invoiceId: invoice.id)),
                    ).then((_) => _fetchInvoices(refresh: true)),
                  ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  /// 📄 PDF الفاتورة (بايتات واسم الملف) — للمشاركة وللإرسال عبر واتساب: نفس ما يُطبع من
  /// شاشة الفاتورة حرفياً (التصميم، الشعار، الأرقام، الهاتف، رقم الفاتورة، دين العميل).
  Future<({Uint8List bytes, String fileName})> _invoicePdf(Invoice invoice) async {
    final bytes = await SavedInvoicePrintPdf.build(invoice);
    return (bytes: bytes, fileName: ReportExport.shareFileName(_invoiceDocName(invoice), date: invoice.invoiceDate));
  }

  /// ⭐ اسم الفاتورة كما يصل للزبون: «فاتورة 245 - أحمد علي - 2026-11-15.pdf»
  String _invoiceDocName(Invoice invoice) {
    final no = (invoice.invoiceNumber ?? '').trim().isNotEmpty ? invoice.invoiceNumber!.trim() : '${invoice.id ?? ''}';
    final name = invoice.customerName.trim();
    return 'فاتورة $no${name.isEmpty ? '' : ' - $name'}';
  }

  /// ⭐ مشاركة الفاتورة PDF (واتساب وغيره) بالمسار نفسه الذي تُشارك به السندات:
  /// ملف مؤقت بنوع PDF صريح. السابق كتبه في مجلد USERPROFILE بلا نوع ملف، فكان
  /// واتساب يستلم النص وحده (وعلى أندرويد لا يوجد USERPROFILE أصلاً).
  Future<void> _shareInvoicePdf(Invoice invoice) async {
    try {
      final bytes = await SavedInvoicePrintPdf.build(invoice);
      if (!mounted) return;
      await ReportExport.sharePdf(context, bytes, _invoiceDocName(invoice),
          date: invoice.invoiceDate, text: 'فاتورة ${invoice.customerName}');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('فشل مشاركة الفاتورة: $e')),
        );
      }
    }
  }


}

/// 📦 قائمة المواد المقترحة تحت خانة «المادة»: بيضاء بإطار وظل ناعم كبقية الشاشة،
/// والعنصر المحدد بالأسهم مميَّز، وتحت كل مادة رمزها وباركودها.
class _ProductOptions extends StatelessWidget {
  const _ProductOptions({required this.width, required this.options, required this.onSelect});
  final double width;
  final List<Map<String, Object?>> options;
  final AutocompleteOnSelected<Map<String, Object?>> onSelect;

  static const _navy = Color(0xFF0F3460);
  static const _border = Color(0xFFE3E9F1);
  static const _text = Color(0xFF1E293B);
  static const _muted = Color(0xFF64748B);

  Widget _tag(IconData icon, String text) => Container(
        margin: const EdgeInsetsDirectional.only(end: 6, top: 4),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: const Color(0xFFF1F5F9), borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 13, color: _muted),
          const SizedBox(width: 4),
          Text(text, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 11.5, color: _muted)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final highlighted = AutocompleteHighlightedOption.of(context);
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        // أبيض بإطار وظل ناعم (بلا صبغة Material 3 البنفسجية التي كانت تلوّن الخلفية)
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _border),
            boxShadow: const [BoxShadow(color: Color(0x1A0F172A), blurRadius: 24, offset: Offset(0, 10))],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(15),
            child: Material(
            type: MaterialType.transparency,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: 340, maxWidth: width < 300 ? 300 : width),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                  color: const Color(0xFFF8FAFC),
                  child: Text(
                    options.isEmpty ? 'لا مواد مطابقة' : 'المواد المطابقة (${options.length}) — اختر مادة لعرض فواتيرها',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _muted),
                  ),
                ),
                const Divider(height: 1, color: _border),
                Flexible(
                  child: ListView.separated(
                    padding: const EdgeInsets.all(6),
                    shrinkWrap: true,
                    itemCount: options.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 2),
                    itemBuilder: (context, i) {
                      final m = options[i];
                      final selected = i == highlighted;
                      final code = '${m['item_code'] ?? ''}'.trim();
                      final barcode = '${m['barcode'] ?? ''}'.trim();
                      return Material(
                        color: selected ? const Color(0xFFEFF4FF) : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          hoverColor: const Color(0xFFF5F8FF),
                          onTap: () => onSelect(m),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            child: Row(children: [
                              Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: _navy.withValues(alpha: selected ? 0.14 : 0.07),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(Icons.inventory_2_rounded, size: 19, color: _navy),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text('${m['name'] ?? ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontWeight: FontWeight.w800, color: _text)),
                                  if (code.isNotEmpty || barcode.isNotEmpty)
                                    Wrap(children: [
                                      if (code.isNotEmpty) _tag(Icons.tag_rounded, code),
                                      if (barcode.isNotEmpty) _tag(Icons.qr_code_rounded, barcode),
                                    ]),
                                ]),
                              ),
                              Icon(Icons.chevron_left_rounded, color: selected ? _navy : const Color(0xFFCBD5E1)),
                            ]),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ]),
            ),
            ),
          ),
        ),
      ),
    );
  }
}
