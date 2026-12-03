// lib/screens/pos/widgets/cart_panel.dart
//
// 🧺 سلة الكاشير: العميل، أسطر المواد جدولاً بأعمدة يختارها المستخدم ويغيّر عرضها
//  (cart_table.dart)، والدفع.
//  • سعر السطر يُكتب بحرية ويُعتمد عند الخروج من الحقل أو Enter (لا يقفز المؤشر)
//  • زر الدفع يُقفل أثناء الحفظ (منع الحفظ المكرر) — والاختصار F9
//  • «مسح» السلة يطلب تأكيداً

import '../../../services/save_lock.dart'; // 🔒 قفل الحفظ
import '../../../services/credit_limit_guard.dart'; // 🚫 سقف الدين
import '../../../services/database_service.dart';
import '../../../services/disk_space/disk_space_guard.dart'; // 💽 حماية امتلاء القرص
import '../../../erp/control/approval_gate.dart'; // ✅ موافقة المدير (تحت الكلفة، الخصم، السعر)
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../providers/pos_provider.dart';
import '../../../widgets/formatters.dart';
import '../pos_receipts_screen.dart';
import 'cart_table.dart'; // ▦ أسطر السلة جدولاً
import 'pos_style.dart';

class CartPanel extends StatefulWidget {
  const CartPanel({super.key, this.onCheckedOut, this.onLayoutChanged, this.onFinished});

  /// يُستدعى بعد حفظ الفاتورة بنجاح (مثلاً لإغلاق السلة المنبثقة على الشاشات الصغيرة)
  final VoidCallback? onCheckedOut;

  /// يُستدعى بعد كل محاولة دفع (نجحت أو لا) — لإعادة المؤشر إلى حقل البحث
  final VoidCallback? onFinished;

  /// تغيّر تخطيط السلة من قائمة أعمدتها (مثل إعادة عرض السلة للافتراضي)
  final VoidCallback? onLayoutChanged;

  @override
  State<CartPanel> createState() => CartPanelState();
}

class CartPanelState extends State<CartPanel> {
  final _customerController = TextEditingController();
  final _discountController = TextEditingController();
  final _paidController = TextEditingController();

  /// 💵 المستلم من الزبون (نقداً) لحساب «الباقي للزبون» — عرض فقط، لا يُحفظ
  final _tenderedController = TextEditingController();
  final _discountFocus = FocusNode(debugLabel: 'pos-discount');
  final _paidFocus = FocusNode(debugLabel: 'pos-paid');
  double _tendered = 0;
  bool _showSuggestions = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // عند فتح السلة من جديد (الورقة المنبثقة) تبقى القيم الحالية ظاهرة
    final pos = context.read<POSProvider>();
    _customerController.text = pos.customerName;
    if (pos.discount > 0) _discountController.text = posMoney(pos.discount);
    if (pos.paidAmount > 0) _paidController.text = posMoney(pos.paidAmount);
    _pos = pos;
    pos.customerBlocked.addListener(_onCustomerBlocked);
    // 🔢 الخصم والمسدد يُحدّان بالإجمالي: الخانة تعرض المحفوظ فعلاً بعد الكتابة وبعد أي
    //    تغيير في السلة (كانت تبقى على رقم أكبر من المحفوظ)
    pos.addListener(_syncMoneyFields);
    _discountFocus.addListener(_syncMoneyFields);
    _paidFocus.addListener(_syncMoneyFields);
    // منع وصل والسلة مغلقة (الورقة المنبثقة على الشاشات الضيقة): يُعرض عند فتحها
    if (pos.customerBlocked.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onCustomerBlocked());
    }
  }

  POSProvider? _pos;
  bool _blockDialogOpen = false;

  /// 🔒 العميل في فاتورة مفتوحة على جهاز آخر: يُمسح الاسم ويظهر سبب المنع ومن يحجزه
  Future<void> _onCustomerBlocked() async {
    final msg = _pos?.customerBlocked.value;
    if (msg == null || !mounted || _blockDialogOpen) return;
    _pos!.customerBlocked.value = null;
    _customerController.clear();
    setState(() => _showSuggestions = false);
    _blockDialogOpen = true;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Row(children: [
          Icon(Icons.lock_person_rounded, color: PosColors.danger),
          SizedBox(width: 10),
          Expanded(child: Text('العميل مستخدم في فاتورة أخرى', style: TextStyle(fontWeight: FontWeight.w800))),
        ]),
        content: Text(msg, style: const TextStyle(height: 1.7)),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('حسناً'))],
      ),
    );
    _blockDialogOpen = false;
  }

  static double _parse(String t) => double.tryParse(t.replaceAll(',', '')) ?? 0;

  void _syncField(TextEditingController c, FocusNode f, double value) {
    if (f.hasFocus || (_parse(c.text) - value).abs() < 0.005) return;
    c.text = value > 0 ? posMoney(value) : '';
  }

  void _syncMoneyFields() {
    final pos = _pos;
    if (pos == null || !mounted) return;
    _syncField(_discountController, _discountFocus, pos.discount);
    if (pos.paymentType == PaymentType.credit) _syncField(_paidController, _paidFocus, pos.paidAmount);
  }

  @override
  void dispose() {
    _pos?.removeListener(_syncMoneyFields);
    _discountFocus.dispose();
    _paidFocus.dispose();
    _pos?.customerBlocked.removeListener(_onCustomerBlocked);
    _customerController.dispose();
    _discountController.dispose();
    _paidController.dispose();
    _tenderedController.dispose();
    super.dispose();
  }

  void _resetFields() {
    _customerController.clear();
    _discountController.clear();
    _paidController.clear();
    _tenderedController.clear();
    _tendered = 0;
    _showSuggestions = false;
  }

  /// 💳 حفظ الفاتورة (زر الدفع أو F9)
  // 🔒 لا يُنفَّذ مرتين مهما كانت سرعة الضغط (القفل قبل أي انتظار)
  Future<void> checkout() async {
    await SaveLock.run(() => _checkoutUnlocked(), message: 'جارٍ حفظ البيع…');
    if (mounted) widget.onFinished?.call();
  }

  DateTime? _discountCapAt;

  /// 🏷️ كُتب خصم أكبر من المسموح ⇒ يُطبَّق الحد ويُنبَّه الكاشير (مرة كل بضع ثوانٍ)
  void _discountCapNotice(POSProvider pos) {
    final now = DateTime.now();
    if (_discountCapAt != null && now.difference(_discountCapAt!).inSeconds < 3) return;
    _discountCapAt = now;
    _snack('أقصى خصم مسموح ${posMoney(pos.maxDiscount)} — طُبِّق الحد (يحدده المدير من «موافقات المدير»)',
        PosColors.warn);
  }

  void _snack(String text, Color color, {SnackBarAction? action, int seconds = 4}) {
    if (!mounted) return;
    final m = ScaffoldMessenger.of(context);
    m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      duration: Duration(seconds: seconds),
      action: action,
    ));
  }
  Future<void> _checkoutUnlocked() async {
    final pos = context.read<POSProvider>();
    if (_busy || pos.cartItems.isEmpty) return;
    FocusScope.of(context).unfocus(); // يُعتمد أي سعر ما زال قيد الكتابة
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    // 🚫 سقف الدين: الباقي على العميل في البيع الآجل
    if (pos.paymentType == PaymentType.credit) {
      final dbx = await DatabaseService().database;
      final cid = await CreditLimitGuard.customerIdByName(dbx, pos.customerName);
      if (!mounted) return;
      final go = await CreditLimitGuard.enforce(
        context,
        customerId: cid,
        increase: pos.remainingAmount,
        what: 'بيع آجل (كاشير) — ${pos.customerName.trim()}',
      );
      if (!go || !mounted) return;
    }
    // ✅ موافقة المدير قبل الحفظ — نفس قواعد الفاتورة العادية (بيع تحت الكلفة، خصم أعلى من
    //    النسبة، تغيير السعر لمن لا يملك صلاحيته). المدير لا يُسأل؛ غيره يحتاج كلمة سر المدير.
    final lines = await pos.previewInvoiceLines();
    if (!mounted) return;
    final approved = await ApprovalGate.checkInvoice(
      context,
      items: lines,
      discount: pos.discount,
      selectedDate: DateTime.now(),
      customerName: pos.customerName.trim().isEmpty ? 'كاشير' : 'كاشير — ${pos.customerName.trim()}',
    );
    if (!approved || !mounted) return;
    // 💽 القرص شبه ممتلئ ⇒ لا حفظ (لم يتغير شيء)
    final full = await DiskSpaceGuard.blockSaveReason('البيع');
    if (!mounted) return;
    if (full != null) {
      _snack(full, PosColors.danger, seconds: 8);
      return;
    }
    setState(() => _busy = true);
    final ok = await pos.processCheckout();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) _resetFields();
    });
    if (ok) {
      final no = pos.lastInvoiceDisplayNumber ?? pos.lastInvoiceId;
      final nav = Navigator.of(context); // السلة المنبثقة تُغلق بعد الحفظ: الملاح يُؤخذ الآن
      if (pos.lastPrintFailed) {
        // 🖨️ البيع محفوظ، والإيصال لم يُطبع: لا يمر بصمت
        _snack(
          'حُفظت الفاتورة #$no — لكن الإيصال لم يُطبع (تحقق من الطابعة)',
          PosColors.warn,
          seconds: 7,
          action: SnackBarAction(
            label: 'الإيصالات',
            textColor: Colors.white,
            onPressed: () => nav.push(MaterialPageRoute(builder: (_) => const PosReceiptsScreen())),
          ),
        );
      } else {
        _snack('تم حفظ الفاتورة #$no', PosColors.cash);
      }
      widget.onCheckedOut?.call();
    } else {
      final err = pos.lastErrorMessage ?? 'حدث خطأ أثناء حفظ الفاتورة';
      _snack(DiskSpaceGuard.isDiskFullError(err) ? DiskSpaceGuard.friendlyMessage('البيع') : err, PosColors.danger);
    }
  }

  Future<void> _confirmClear(POSProvider pos) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('مسح السلة؟'),
        content: Text('ستُحذف ${pos.cartItems.length} مادة من السلة الحالية.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: PosColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('مسح'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    pos.clearCart();
    setState(_resetFields);
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<POSProvider>(
      builder: (context, pos, _) {
        return Container(
          decoration: const BoxDecoration(
            color: PosColors.surface,
            border: BorderDirectional(start: BorderSide(color: PosColors.border)),
          ),
          child: LayoutBuilder(
            builder: (context, box) => Column(
              children: [
                _header(pos),
                _customerField(pos),
                Expanded(
                  // ▦ رأس الأعمدة ظاهر دائماً، حتى والسلة فارغة
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(10, 2, 10, 8),
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: PosColors.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: PosColors.border),
                    ),
                    child: CartTable(pos: pos, onLayoutChanged: widget.onLayoutChanged, empty: const _EmptyCart()),
                  ),
                ),
                ConstrainedBox(
                  // على الشاشات القصيرة يُمرَّر الملخص بدل أن يفيض
                  constraints: BoxConstraints(maxHeight: box.maxHeight * 0.62),
                  child: SingleChildScrollView(child: _summary(pos)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _header(POSProvider pos) {
    final n = pos.cartItems.length;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(14, 4, 6, 2),
      child: Row(
        children: [
          const Icon(Icons.shopping_basket_outlined, color: PosColors.primary, size: 21),
          const SizedBox(width: 8),
          const Text('السلة', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: PosColors.text)),
          const SizedBox(width: 8),
          AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: n > 0 ? PosColors.accent : PosColors.surfaceAlt,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              '$n',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: n > 0 ? Colors.white : PosColors.muted,
              ),
            ),
          ),
          const Spacer(),
          IconButton(
            tooltip: 'إيصالات الكاشير',
            icon: const Icon(Icons.history_rounded, color: PosColors.muted, size: 21),
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const PosReceiptsScreen()))
                .then((_) => widget.onFinished?.call()),
          ),
          if (n > 0)
            TextButton.icon(
              onPressed: () => _confirmClear(pos),
              icon: const Icon(Icons.delete_sweep_outlined, size: 18, color: PosColors.danger),
              label: const Text('مسح', style: TextStyle(color: PosColors.danger, fontSize: 12.5)),
            ),
        ],
      ),
    );
  }

  Widget _customerField(POSProvider pos) {
    final suggestions = pos.filteredCustomers;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
      child: Column(
        children: [
          // 👤 العميل ونوع الدفع في سطر واحد (الدين يحتاج العميل — مكانهما معاً)
          Row(children: [
            Expanded(
              child: TextField(
                controller: _customerController,
                onChanged: (v) {
                  pos.setCustomerName(v);
                  setState(() => _showSuggestions = v.trim().isNotEmpty);
                },
                style: const TextStyle(fontSize: 13.5),
                decoration: _inputDecoration(
                  hint: pos.paymentType == PaymentType.credit ? 'اسم العميل (مطلوب للدين)' : 'اسم العميل (اختياري)',
                  icon: Icons.person_outline_rounded,
                  dense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 132,
              child: _PaySwitch(
                cash: pos.paymentType == PaymentType.cash,
                onChanged: (isCash) {
                  pos.setPaymentType(isCash ? PaymentType.cash : PaymentType.credit);
                  setState(() {
                    _paidController.clear();
                    _tenderedController.clear();
                    _tendered = 0;
                  });
                },
              ),
            ),
          ]),
          if (_showSuggestions && suggestions.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 4),
              constraints: const BoxConstraints(maxHeight: 220),
              decoration: BoxDecoration(
                color: PosColors.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: PosColors.border),
                boxShadow: const [BoxShadow(color: Color(0x140F172A), blurRadius: 12, offset: Offset(0, 4))],
              ),
              child: Material(
                type: MaterialType.transparency,
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  children: [
                    for (final c in suggestions)
                      ListTile(
                        dense: true,
                        visualDensity: VisualDensity.compact,
                        leading: const CircleAvatar(
                          radius: 13,
                          backgroundColor: PosColors.accentSoft,
                          child: Icon(Icons.person_rounded, size: 15, color: PosColors.accent),
                        ),
                        title: Text(c.name, style: const TextStyle(fontSize: 13)),
                        subtitle: c.currentTotalDebt > 0
                            ? Text('عليه ${posMoney(c.currentTotalDebt)}',
                                style: const TextStyle(fontSize: 11, color: PosColors.credit))
                            : null,
                        onTap: () {
                          _customerController.text = c.name;
                          pos.selectCustomer(c);
                          setState(() => _showSuggestions = false);
                        },
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _summary(POSProvider pos) {
    final cash = pos.paymentType == PaymentType.cash;
    final payColor = cash ? PosColors.cash : PosColors.credit;
    final total = pos.total;
    final change = _tendered - total;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: const BoxDecoration(
        color: PosColors.surfaceAlt,
        border: Border(top: BorderSide(color: PosColors.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // الخصم + المستلم (نقد) أو المسدد (دين) — سطر واحد مضغوط
          Row(
            children: [
              Expanded(
                child: _moneyField(
                  label: 'الخصم',
                  icon: Icons.local_offer_outlined,
                  controller: _discountController,
                  focusNode: _discountFocus,
                  onChanged: (v) {
                    final applied = pos.setDiscount(v);
                    if (applied + 0.004 < v) _discountCapNotice(pos);
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: cash
                    ? _moneyField(
                        label: 'المستلم من الزبون',
                        icon: Icons.payments_outlined,
                        controller: _tenderedController,
                        onChanged: (v) => setState(() => _tendered = v),
                      )
                    : _moneyField(
                        label: 'المبلغ المسدد',
                        icon: Icons.price_check_rounded,
                        controller: _paidController,
                        focusNode: _paidFocus,
                        onChanged: (v) => pos.setPaidAmount(v),
                      ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // شريط معلومات صغير: المجموع، الخصم، الباقي للزبون أو المتبقي ديناً
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _InfoChip(label: 'المجموع', value: posMoney(pos.subtotal)),
              if (pos.discount > 0) _InfoChip(label: 'خصم', value: '− ${posMoney(pos.discount)}', color: PosColors.danger),
              if (cash && _tendered > 0)
                _InfoChip(
                  label: change >= 0 ? 'الباقي للزبون' : 'ناقص',
                  value: posMoney(change.abs()),
                  color: change >= 0 ? PosColors.cash : PosColors.danger,
                  strong: true,
                ),
              if (!cash)
                _InfoChip(label: 'المتبقي ديناً', value: posMoney(pos.remainingAmount), color: PosColors.credit, strong: true),
            ],
          ),
          const SizedBox(height: 8),
          // زر الدفع وفيه الإجمالي كبيراً (سطر واحد بدل سطرين)
          SizedBox(
            height: 54,
            child: FilledButton(
              onPressed: pos.cartItems.isEmpty || _busy ? null : checkout,
              style: FilledButton.styleFrom(
                backgroundColor: payColor,
                disabledBackgroundColor: PosColors.border,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              child: Row(
                children: [
                  if (_busy)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                    )
                  else
                    Icon(cash ? Icons.payments_rounded : Icons.receipt_long_rounded, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    _busy ? 'جارٍ الحفظ…' : (cash ? 'دفع نقدي' : 'حفظ كدين'),
                    style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerEnd,
                      child: Text(
                        posMoney(total),
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.3,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.22),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text('F9', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _moneyField({
    required String label,
    required TextEditingController controller,
    required ValueChanged<double> onChanged,
    FocusNode? focusNode,
    IconData? icon,
  }) {
    return TextField(
      controller: controller,
      focusNode: focusNode,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [ThousandSeparatorDecimalInputFormatter()],
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, fontFeatures: [FontFeature.tabularFigures()]),
      onChanged: (v) => onChanged(double.tryParse(v.replaceAll(',', '')) ?? 0),
      decoration: _inputDecoration(label: label, hint: '0', icon: icon, dense: true),
    );
  }
}

InputDecoration _inputDecoration({String? label, String? hint, IconData? icon, bool dense = false}) {
  OutlineInputBorder border(Color c, [double w = 1]) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: c, width: w),
      );
  return InputDecoration(
    labelText: label,
    hintText: hint,
    labelStyle: const TextStyle(fontSize: 12.5, color: PosColors.muted),
    hintStyle: const TextStyle(fontSize: 13, color: PosColors.faint),
    prefixIcon: icon == null ? null : Icon(icon, size: dense ? 17 : 19, color: PosColors.muted),
    prefixIconConstraints: dense ? const BoxConstraints(minWidth: 34, minHeight: 34) : null,
    isDense: true,
    filled: true,
    fillColor: PosColors.surface,
    contentPadding: EdgeInsets.symmetric(horizontal: dense ? 8 : 12, vertical: dense ? 9 : 11),
    border: border(PosColors.border),
    enabledBorder: border(PosColors.border),
    focusedBorder: border(PosColors.accent, 1.5),
  );
}

class _EmptyCart extends StatelessWidget {
  const _EmptyCart();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.shopping_basket_outlined, size: 52, color: Color(0xFFCBD5E1)),
          SizedBox(height: 10),
          Text('السلة فارغة', style: TextStyle(color: PosColors.muted, fontSize: 14, fontWeight: FontWeight.w600)),
          SizedBox(height: 4),
          Text('اضغط على مادة أو امسح باركودها', style: TextStyle(color: PosColors.faint, fontSize: 12)),
        ],
      ),
    );
  }
}

class _PaySwitch extends StatelessWidget {
  const _PaySwitch({required this.cash, required this.onChanged});

  final bool cash;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget seg(bool isCash, String label, IconData icon) {
      final sel = cash == isCash;
      final c = isCash ? PosColors.cash : PosColors.credit;
      return Expanded(
        child: GestureDetector(
          onTap: sel ? null : () => onChanged(isCash),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            height: 34,
            decoration: BoxDecoration(
              color: sel ? c : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              boxShadow: sel ? [BoxShadow(color: c.withValues(alpha: 0.25), blurRadius: 8, offset: const Offset(0, 3))] : null,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 16, color: sel ? Colors.white : PosColors.muted),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: sel ? Colors.white : PosColors.muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: PosColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: PosColors.border),
      ),
      child: Row(
        children: [
          seg(true, 'نقد', Icons.payments_outlined),
          const SizedBox(width: 3),
          seg(false, 'دين', Icons.account_balance_wallet_outlined),
        ],
      ),
    );
  }
}

/// معلومة صغيرة في شريط الملخص: «المجموع 15,000»
class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.label, required this.value, this.color, this.strong = false});

  final String label;
  final String value;
  final Color? color;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final c = color ?? PosColors.text;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color == null ? PosColors.surface : c.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color == null ? PosColors.border : c.withValues(alpha: 0.25)),
      ),
      child: Text.rich(
        TextSpan(children: [
          TextSpan(text: '$label  ', style: const TextStyle(color: PosColors.muted, fontWeight: FontWeight.w500)),
          TextSpan(
            text: value,
            style: TextStyle(
              color: c,
              fontWeight: strong ? FontWeight.w900 : FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ]),
        style: const TextStyle(fontSize: 12.5),
      ),
    );
  }
}
