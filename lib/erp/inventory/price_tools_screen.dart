// lib/erp/inventory/price_tools_screen.dart
//
// 💲 تعديل الأسعار الجماعي (مثل «تعديل قائمة المواد» في الإداري):
//   اختيار المواد (قسم/بحث) ← سعر منطلق ← أسعار هدف ← طريقة (نسبة/مبلغ/توحيد/مسح)
//   ← تقريب ← معاينة الفروقات ← تنفيذ كدفعة قابلة للتراجع. + سجل الدفعات.
// كل تغيير عبر PriceTools (DatabaseService.updateProduct — يزامن ولا يلمس الكمية).

import 'package:flutter/material.dart';

import '../../accounting/screens/acc_ui.dart';
import '../../models/app_user.dart';
import '../../services/auth_service.dart';
import '../erp_common.dart';
import '../erp_ui.dart';
import '../stock_helpers.dart';
import 'barcode_labels.dart';
import 'price_tools.dart';
import 'margin_alert.dart';
import 'margin_review.dart';
import '../../services/database_service.dart';

class PriceToolsScreen extends StatefulWidget {
  const PriceToolsScreen({super.key});
  @override
  State<PriceToolsScreen> createState() => _PriceToolsScreenState();
}

class _PriceToolsScreenState extends State<PriceToolsScreen> with SingleTickerProviderStateMixin {
  // يُنشأ في initState: الإنشاء الكسول كان يحدث أول مرة داخل dispose (حين لا تُستعمل
  // التبويبات في التخطيط العريض) ⇒ «Looking up a deactivated widget's ancestor is unsafe»
  late final TabController _tabs;
  final _tools = PriceTools();

  // اختيار المواد
  List<Map<String, Object?>> _cats = const [];
  int? _categoryId;
  String _q = '';
  List<ProductLite> _products = const [];
  final Set<int> _selected = {};

  // المعاملات
  int _source = 0;
  final Set<int> _targets = {1};
  String _method = 'percent';
  bool _increase = true;
  final _value = TextEditingController(text: '10');
  double _rounding = 0;
  bool _onlyZero = false;

  List<PriceChange> _preview = const [];
  bool _busy = false;
  List<Map<String, Object?>> _batches = const [];

  bool get _canEdit =>
      AuthService().hasPermission(AppPermissions.editProducts) && AuthService().hasPermission(AppPermissions.priceTools);

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 3, vsync: this);
    _init();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _value.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final db = await erpDb();
    try {
      _cats = await db.query('categories', orderBy: 'name');
    } catch (_) {}
    await _loadProducts();
    await _loadBatches();
  }

  Future<void> _loadProducts() async {
    final db = await erpDb();
    final where = <String>[];
    final args = <Object?>[];
    if (_categoryId != null) {
      where.add('p.category_id = ?');
      args.add(_categoryId);
    }
    final t = _q.trim();
    if (t.isNotEmpty) {
      where.add('(p.name LIKE ? OR p.barcode = ? OR d.item_code = ?)');
      args.addAll(['%$t%', t, t]);
    }
    final r = await ErpStock.all(db, where: where.isEmpty ? null : where.join(' AND '), args: args.isEmpty ? null : args);
    if (mounted) {
      setState(() {
        _products = r;
        _preview = const [];
      });
    }
  }

  Future<void> _loadBatches() async {
    final b = await _tools.batches();
    if (mounted) setState(() => _batches = b);
  }

  List<int> get _ids => _selected.isEmpty ? [for (final p in _products) p.id] : _selected.toList();

  Future<void> _doPreview() async {
    final v = parseMoney(_value.text) ?? 0;
    if (_targets.isEmpty) {
      showError(context, 'اختر سعراً هدفاً واحداً على الأقل');
      return;
    }
    if ((_method == 'percent' || _method == 'amount') && v <= 0) {
      showError(context, 'اكتب قيمة أكبر من صفر');
      return;
    }
    if (_method == 'percent' && !_increase && v >= 100) {
      showError(context, 'نسبة التخفيض يجب أن تكون أقل من 100%');
      return;
    }
    if (_targets.contains(_source) && _method != 'set' && _method != 'clear') {
      // مسموح: مثلاً رفع المفرد 10% من نفسه
    }
    setState(() => _busy = true);
    try {
      final p = await _tools.preview(
        productIds: _ids,
        source: _source,
        targets: _targets.toList()..sort(),
        method: _method,
        increase: _increase,
        value: v,
        rounding: _rounding,
        onlyZero: _onlyZero,
      );
      if (mounted) setState(() => _preview = p);
      if (p.isEmpty && mounted) showOk(context, 'لا توجد أسعار ستتغير بهذه المعاملات');
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    if (!_canEdit) {
      showError(context, 'لا تملك صلاحية تعديل الأسعار');
      return;
    }
    if (_preview.isEmpty) return;
    final products = _preview.map((c) => c.productId).toSet().length;
    final ok = await confirmDialog(
      context,
      'تنفيذ تعديل الأسعار',
      'سيتغير ${fmtQty(_preview.length)} سعراً لـ ${fmtQty(products)} مادة، وتُزامَن المواد مع الفروع.\n'
          'يمكنك التراجع عن الدفعة كاملة من «سجل الدفعات».',
      color: ErpColors.green,
    );
    if (!ok) return;
    setState(() => _busy = true);
    try {
      final batch = await _tools.apply(_preview);
      if (!mounted) return;
      showOk(context, 'نُفِّذ التعديل (دفعة #$batch)');
      await _loadProducts();
      await _loadBatches();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undo(int batch) async {
    if (!_canEdit) {
      showError(context, 'لا تملك صلاحية تعديل الأسعار');
      return;
    }
    final ok = await confirmDialog(context, 'التراجع عن الدفعة #$batch',
        'تعود أسعار هذه الدفعة إلى قيمها السابقة (يُسجَّل التراجع كدفعة جديدة).\n'
            'السعر الذي عُدِّل بعد الدفعة يُترك كما هو. متابعة؟',
        color: ErpColors.orange);
    if (!ok) return;
    try {
      final r = await _tools.undoBatchDetailed(batch);
      if (mounted) {
        showOk(context,
            'أُعيد ${fmtQty(r.restored)} سعراً${r.skipped > 0 ? ' — تُرك ${fmtQty(r.skipped)} سعراً عُدِّل بعد الدفعة' : ''}');
      }
      await _loadProducts();
      await _loadBatches();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _refreshMarkups() async {
    if (!_canEdit) {
      showError(context, 'لا تملك صلاحية تعديل الأسعار');
      return;
    }
    final ok = await confirmDialog(context, 'تحديث الأسعار المحسوبة بالنسبة',
        'إعادة حساب أسعار كل المواد المسعّرة «كنسبة ربح على الكلفة» من كلفتها الحالية؟');
    if (!ok) return;
    try {
      final n = await _tools.refreshAllMarkups();
      if (mounted) showOk(context, 'تحدّث ${fmtQty(n)} سعراً');
      await _loadProducts();
      await _loadBatches();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ErpPage(
      title: 'أدوات الأسعار',
      subtitle: 'تعديل جماعي بمعاينة وتراجع • قوائم أسعار • ملصقات',
      icon: Icons.price_change_rounded,
      actions: [
        IconButton(
          tooltip: 'تحديث أسعار النِّسب من الكلفة',
          icon: const Icon(Icons.autorenew_rounded, color: Colors.white),
          onPressed: _refreshMarkups,
        ),
        IconButton(
          tooltip: 'قائمة أسعار PDF',
          icon: const Icon(Icons.picture_as_pdf_rounded, color: Colors.white),
          onPressed: () => BarcodeLabels.priceList(context, _ids, _targets.isEmpty ? [1] : (_targets.toList()..sort())),
        ),
        IconButton(
          tooltip: 'ملصقات باركود للمحدد',
          icon: const Icon(Icons.qr_code_2_rounded, color: Colors.white),
          onPressed: () => BarcodeLabels.printForProducts(context, _ids),
        ),
      ],
      headerExtra: TabBar(
        controller: _tabs,
        labelColor: Colors.white,
        unselectedLabelColor: Colors.white70,
        indicatorColor: Colors.white,
        tabs: const [
          Tab(icon: Icon(Icons.tune_rounded), text: 'تعديل جماعي'),
          Tab(icon: Icon(Icons.history_rounded), text: 'سجل الدفعات'),
          Tab(icon: Icon(Icons.trending_down_rounded), text: 'نزل ربحها'),
        ],
      ),
      body: TabBarView(controller: _tabs, children: [
        _editor(),
        _history(),
        // 📉 مواد ربح سعر المفرد فيها أقل من حد تختاره — مع سعر مقترح وتطبيق قابل للتراجع
        _MarginTab(onApplied: () async {
          await _init();
          if (mounted) setState(() {});
        }),
      ]),
    );
  }

  Widget _editor() {
    final wide = MediaQuery.of(context).size.width > 1000;
    final params = _paramsPanel();
    final list = _productsPanel();
    if (wide) {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 480, child: ListView(padding: const EdgeInsets.only(bottom: 16), children: [params])),
        Expanded(child: list),
      ]);
    }
    return ListView(children: [params, SizedBox(height: 520, child: list)]);
  }

  Widget _paramsPanel() {
    final levels = [for (var i = 0; i < 6; i++) i + 1];
    return Column(children: [
      ErpSection(
        title: 'المواد',
        icon: Icons.inventory_2_outlined,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          DropBox<int?>(
            label: 'القسم',
            width: 400,
            value: _categoryId,
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('كل الأقسام')),
              for (final c in _cats) DropdownMenuItem<int?>(value: c['id'] as int, child: Text('${c['name']}')),
            ],
            onChanged: (v) {
              _categoryId = v;
              _selected.clear();
              _loadProducts();
            },
          ),
          const SizedBox(height: 10),
          SearchBox(
            hint: 'تصفية بالاسم/الباركود/الرمز',
            onChanged: (v) {
              _q = v;
              _loadProducts();
            },
          ),
          const SizedBox(height: 8),
          Text(
            _selected.isEmpty
                ? 'سيُطبَّق على كل المواد المعروضة (${fmtQty(_products.length)})'
                : 'سيُطبَّق على ${fmtQty(_selected.length)} مادة محددة',
            style: const TextStyle(color: ErpColors.muted),
          ),
        ]),
      ),
      ErpSection(
        title: 'طريقة التعديل',
        icon: Icons.tune_rounded,
        color: ErpColors.purple,
        child: LayoutBuilder(builder: (context, box) {
          final w3 = (box.maxWidth - 16) / 3;
          final w2 = (box.maxWidth - 8) / 2;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const StepTitle(1, 'من أي سعر نحسب؟', subtitle: 'السعر الذي تُطبَّق عليه النسبة أو المبلغ', color: ErpColors.purple),
            Wrap(spacing: 8, runSpacing: 8, children: [
              ChoiceTile(
                  title: 'الكلفة',
                  icon: Icons.calculate_outlined,
                  dense: true,
                  width: w3,
                  color: ErpColors.purple,
                  selected: _source == 0,
                  onTap: () => setState(() => _source = 0)),
              for (final l in levels)
                ChoiceTile(
                    title: priceFieldNames[l - 1],
                    icon: Icons.sell_outlined,
                    dense: true,
                    width: w3,
                    color: ErpColors.purple,
                    selected: _source == l,
                    onTap: () => setState(() => _source = l)),
            ]),
            const SizedBox(height: 18),
            const StepTitle(2, 'أي الأسعار تتغير؟', subtitle: 'يمكن اختيار أكثر من سعر', color: ErpColors.purple),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final l in levels)
                ChoiceTile(
                  title: priceFieldNames[l - 1],
                  icon: _targets.contains(l) ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                  dense: true,
                  width: w3,
                  color: ErpColors.green,
                  selected: _targets.contains(l),
                  onTap: () => setState(() => _targets.contains(l) ? _targets.remove(l) : _targets.add(l)),
                ),
            ]),
            const SizedBox(height: 18),
            const StepTitle(3, 'كيف يتغير؟', color: ErpColors.purple),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final m in const [
                ('percent', 'نسبة مئوية', 'رفع أو خفض بنسبة %', Icons.percent_rounded),
                ('amount', 'مبلغ ثابت', 'إضافة أو طرح مبلغ', Icons.add_card_rounded),
                ('set', 'توحيد', 'سعر واحد لكل المواد', Icons.drag_handle_rounded),
                ('clear', 'مسح', 'إفراغ السعر', Icons.backspace_outlined),
              ])
                ChoiceTile(
                  title: m.$2,
                  subtitle: m.$3,
                  icon: m.$4,
                  width: w2,
                  color: ErpColors.blue,
                  selected: _method == m.$1,
                  onTap: () => setState(() => _method = m.$1),
                ),
            ]),
            const SizedBox(height: 12),
            if (_method == 'percent' || _method == 'amount')
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: true, label: Text('زيادة'), icon: Icon(Icons.trending_up_rounded)),
                  ButtonSegment(value: false, label: Text('نقصان'), icon: Icon(Icons.trending_down_rounded)),
                ],
                selected: {_increase},
                onSelectionChanged: (s) => setState(() => _increase = s.first),
              ),
            if (_method != 'clear') ...[
              const SizedBox(height: 10),
              MoneyField(
                controller: _value,
                label: _method == 'percent' ? 'النسبة %' : (_method == 'set' ? 'السعر الموحّد' : 'المبلغ'),
                onChanged: (_) => setState(() {}),
              ),
            ],
            const SizedBox(height: 18),
            const StepTitle(4, 'تقريب وتصفية', color: ErpColors.purple),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final r in const [0.0, 50.0, 100.0, 250.0, 500.0, 1000.0])
                ChoiceChip(
                  label: Text(r == 0 ? 'بلا تقريب' : 'لأقرب ${fmtQty(r)}'),
                  selected: _rounding == r,
                  onSelected: (_) => setState(() => _rounding = r),
                ),
            ]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _onlyZero,
              onChanged: (v) => setState(() => _onlyZero = v),
              title: const Text('الأسعار الفارغة فقط', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('تعبئة المواد التي ليس لها سعر بعد، دون لمس الأسعار الموجودة',
                  style: TextStyle(fontSize: 12)),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: ErpColors.purple.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: ErpColors.purple.withValues(alpha: 0.25)),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.summarize_outlined, size: 19, color: ErpColors.purple),
                const SizedBox(width: 8),
                Expanded(child: Text(_summary(), style: const TextStyle(fontSize: 13.5, height: 1.55, fontWeight: FontWeight.w600))),
              ]),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _doPreview,
                  icon: const Icon(Icons.visibility_rounded),
                  label: const Text('معاينة الفروقات'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: PrimaryButton(
                  label: 'تنفيذ (${fmtQty(_preview.length)})',
                  icon: Icons.done_all_rounded,
                  color: ErpColors.green,
                  busy: _busy,
                  onPressed: _preview.isEmpty ? null : _apply,
                ),
              ),
            ]),
          ]);
        }),
      ),
    ]);
  }

  /// جملة تشرح ما سيحدث بلغة بسيطة
  String _summary() {
    if (_targets.isEmpty) return 'اختر سعراً واحداً على الأقل في الخطوة 2.';
    final targets = (_targets.toList()..sort()).map((l) => priceFieldNames[l - 1]).join('، ');
    final src = _source == 0 ? 'الكلفة' : priceFieldNames[_source - 1];
    final v = _value.text.trim().isEmpty ? '…' : _value.text.trim();
    final what = switch (_method) {
      'percent' => '${_increase ? 'رفع' : 'خفض'} $targets بنسبة $v% محسوبة من $src',
      'amount' => '${_increase ? 'زيادة' : 'إنقاص'} $targets بمبلغ $v عن $src',
      'set' => 'جعل $targets = $v',
      _ => 'مسح $targets (تصبح بلا سعر)',
    };
    final count = _selected.isEmpty ? _products.length : _selected.length;
    final round = _rounding > 0 && _method != 'clear' ? '، مع التقريب لأقرب ${fmtQty(_rounding)}' : '';
    final zero = _onlyZero ? '، للأسعار الفارغة فقط' : '';
    return '$what$round$zero — على ${fmtQty(count)} مادة.';
  }

  Widget _productsPanel() {
    if (_preview.isNotEmpty) {
      var up = 0, down = 0;
      for (final c in _preview) {
        if (c.newValue > c.oldValue) {
          up++;
        } else {
          down++;
        }
      }
      return Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            StatusBadge('معاينة: ${fmtQty(_preview.length)} تغيير', color: ErpColors.purple),
            const SizedBox(width: 8),
            StatusBadge('↑ ${fmtQty(up)}', color: ErpColors.green),
            const SizedBox(width: 8),
            StatusBadge('↓ ${fmtQty(down)}', color: ErpColors.red),
            const Spacer(),
            TextButton.icon(
                onPressed: () => setState(() => _preview = const []),
                icon: const Icon(Icons.close),
                label: const Text('إلغاء المعاينة')),
          ]),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: _preview.length,
            itemBuilder: (_, i) {
              final c = _preview[i];
              final upd = c.newValue > c.oldValue;
              final pct = c.oldValue <= 0 ? null : (c.newValue - c.oldValue) / c.oldValue * 100;
              return Card(
                elevation: 0,
                margin: const EdgeInsets.only(bottom: 6),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12), side: const BorderSide(color: ErpColors.border)),
                child: ListTile(
                  dense: true,
                  title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(priceFieldNames[c.level - 1]),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(fmtMoney(c.oldValue),
                        style: const TextStyle(color: ErpColors.muted, decoration: TextDecoration.lineThrough)),
                    const SizedBox(width: 8),
                    Icon(upd ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                        size: 16, color: upd ? ErpColors.green : ErpColors.red),
                    const SizedBox(width: 4),
                    Text(fmtMoney(c.newValue),
                        style: TextStyle(fontWeight: FontWeight.bold, color: upd ? ErpColors.green : ErpColors.red)),
                    if (pct != null) ...[
                      const SizedBox(width: 8),
                      Text('${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(1)}%',
                          style: const TextStyle(fontSize: 11, color: ErpColors.muted)),
                    ],
                  ]),
                ),
              );
            },
          ),
        ),
      ]);
    }
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: Row(children: [
          Text('${fmtQty(_products.length)} مادة', style: const TextStyle(fontWeight: FontWeight.bold)),
          const Spacer(),
          TextButton(
              onPressed: () => setState(() => _selected.addAll(_products.map((p) => p.id))), child: const Text('تحديد الكل')),
          TextButton(onPressed: () => setState(_selected.clear), child: const Text('إلغاء التحديد')),
        ]),
      ),
      Expanded(
        child: _products.isEmpty
            ? const EmptyState('لا توجد مواد')
            : ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: _products.length,
                itemBuilder: (_, i) {
                  final p = _products[i];
                  final sel = _selected.contains(p.id);
                  return CheckboxListTile(
                    dense: true,
                    value: sel,
                    onChanged: (v) => setState(() => v == true ? _selected.add(p.id) : _selected.remove(p.id)),
                    title: Text(p.name),
                    subtitle: Wrap(spacing: 10, children: [
                      Text('الكلفة ${fmtMoney(p.cost)}', style: const TextStyle(fontSize: 11)),
                      for (var l = 0; l < 6; l++)
                        if (p.prices[l] > 0)
                          Text('${priceFieldNames[l]} ${fmtMoney(p.prices[l])}',
                              style: const TextStyle(fontSize: 11, color: ErpColors.navy)),
                    ]),
                  );
                },
              ),
      ),
    ]);
  }

  Widget _history() {
    if (_batches.isEmpty) return const EmptyState('لا توجد دفعات تعديل بعد', icon: Icons.history);
    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: _batches.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        final b = _batches[i];
        final no = b['batch_no'] as int;
        return Card(
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: ErpColors.border)),
          child: ExpansionTile(
            leading: CircleAvatar(
              backgroundColor: ErpColors.purple.withValues(alpha: .12),
              child: Text('$no', style: const TextStyle(color: ErpColors.purple, fontWeight: FontWeight.bold)),
            ),
            title: Text('دفعة #$no — ${fmtQty(d0(b['n']))} تغيير'),
            subtitle: Text('${fmtDate(parseDate(b['at']))} • ${b['by'] ?? ''}'),
            trailing: TextButton.icon(
              onPressed: () => _undo(no),
              icon: const Icon(Icons.undo_rounded, color: ErpColors.orange),
              label: const Text('تراجع', style: TextStyle(color: ErpColors.orange)),
            ),
            children: [
              FutureBuilder<List<Map<String, Object?>>>(
                future: _batchLines(no),
                builder: (_, s) {
                  final rows = s.data ?? const [];
                  return Padding(
                    padding: const EdgeInsets.all(8),
                    child: SimpleTable(
                      headers: const ['المادة', 'السعر', 'قبل', 'بعد'],
                      numericColumns: const {2, 3},
                      rows: [
                        for (final r in rows)
                          [
                            '${r['name'] ?? r['product_id']}',
                            _fieldLabel('${r['field']}'),
                            fmtMoney(d0(r['old_value'])),
                            fmtMoney(d0(r['new_value'])),
                          ],
                      ],
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  String _fieldLabel(String f) {
    final i = int.tryParse(f.replaceAll('price', ''));
    if (i == null || i < 1 || i > 6) return f;
    return priceFieldNames[i - 1];
  }

  Future<List<Map<String, Object?>>> _batchLines(int batch) async {
    final db = await erpDb();
    return db.rawQuery('''
      SELECT l.*, p.name FROM price_change_log l LEFT JOIN products p ON p.id = l.product_id
      WHERE l.batch_no = ? ORDER BY p.name''', [batch]);
  }
}

/// تبويب «نزل ربحها»: حد الربح الأدنى (يُحفظ)، ثم المواد التي تحته.
class _MarginTab extends StatefulWidget {
  const _MarginTab({required this.onApplied});
  final Future<void> Function() onApplied;

  @override
  State<_MarginTab> createState() => _MarginTabState();
}

class _MarginTabState extends State<_MarginTab> {
  final _min = TextEditingController();
  List<MarginRow>? _rows;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _min.dispose();
    super.dispose();
  }

  Future<void> _load({double? minOverride}) async {
    setState(() => _loading = true);
    try {
      final min = minOverride ?? await MarginAlert.minPct();
      if (_min.text.isEmpty || minOverride != null) _min.text = min.toStringAsFixed(min == min.roundToDouble() ? 0 : 1);
      final products = await DatabaseService().getAllProducts();
      final rows = MarginAlert.belowMinimum(products, min);
      if (mounted) setState(() => _rows = rows);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _saveMin() async {
    final v = double.tryParse(_min.text.trim().replaceAll('%', ''));
    if (v == null) return;
    await MarginAlert.setMinPct(v);
    await _load(minOverride: v.clamp(0, 95).toDouble());
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        child: Row(children: [
          const Icon(Icons.trending_down_rounded, color: ErpColors.orange),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('مواد ربح سعر المفرد فيها أقل من:',
                style: TextStyle(fontWeight: FontWeight.w700)),
          ),
          SizedBox(
            width: 90,
            child: TextField(
              controller: _min,
              textAlign: TextAlign.center,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(isDense: true, suffixText: '%', border: OutlineInputBorder()),
              onSubmitted: (_) => _saveMin(),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(onPressed: _loading ? null : _saveMin, child: const Text('عرض')),
        ]),
      ),
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 2, 16, 6),
        child: Text('المقترح = الكلفة ÷ (1 − الحد)، مقرّباً للأعلى. التطبيق دفعة في «سجل الدفعات» يمكن التراجع عنها.',
            style: TextStyle(fontSize: 12, color: ErpColors.muted)),
      ),
      if (_loading) const LinearProgressIndicator(minHeight: 2),
      Expanded(
        child: rows == null
            ? const SizedBox.shrink()
            : rows.isEmpty
                ? const EmptyState('لا مواد ربحها أقل من الحد ✓', icon: Icons.verified_rounded)
                : MarginReview(
                    rows: rows,
                    onApplied: (_) async {
                      await widget.onApplied();
                      await _load();
                    },
                  ),
      ),
    ]);
  }
}
