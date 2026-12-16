// lib/erp/delivery/delivery_screens.dart
//
// 🚚 شاشة شركات التوصيل: اللوحة (الوسيط وكل الشركات)، الطلبات (إضافة، حالة)، الشركات وحساب كل
// شركة وتسويته. «الوسيط» مربوط عبر خادم الناصر (حالاته تصل وحدها)؛ بقية الشركات تُسجَّل يدوياً.

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:provider/provider.dart';

import '../../providers/app_provider.dart';
import '../../widgets/settings_kit.dart';
import '../erp_common.dart';
import '../pickers.dart';
import 'delivery_models.dart';
import 'delivery_store.dart';
import 'delivery_dashboard.dart';
import 'delivery_postings.dart' show PendingPostings;
import 'delivery_settle_flow.dart';
import 'waseet_account_panel.dart';
import '../../services/save_lock.dart'; // 🔒 قفل الحفظ

final _n = NumberFormat('#,##0', 'en');
String _m(int fils) => _n.format(fromFils(fils).round());
final _d = DateFormat('yyyy/MM/dd', 'en');

Color _statusColor(DeliveryStatus s) => switch (s) {
      DeliveryStatus.pending => kSetBlue,
      DeliveryStatus.out => kSetOrange,
      DeliveryStatus.delivered => kSetGreen,
      DeliveryStatus.returned => kSetRed,
      DeliveryStatus.cancelled => kSetMuted,
    };

class DeliveryHubScreen extends StatefulWidget {
  const DeliveryHubScreen({super.key});
  @override
  State<DeliveryHubScreen> createState() => _DeliveryHubScreenState();
}

class _DeliveryHubScreenState extends State<DeliveryHubScreen> {
  final _store = DeliveryStore();
  List<DeliveryCompany> _companies = const [];
  List<DeliveryOrder> _orders = const [];
  int _tab = 0;
  int? _companyFilter;
  DeliveryStatus? _statusFilter;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final c = await _store.companies();
      final o = await _store.orders(companyId: _companyFilter, status: _statusFilter);
      if (!mounted) return;
      setState(() {
        _companies = c;
        _orders = o;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        setToast(context, '$e', error: true);
      }
    }
  }

  String _companyName(int id) => _companies.firstWhere((c) => c.id == id, orElse: () => DeliveryCompany(name: '#$id')).name;

  Future<void> _editCompany([DeliveryCompany? c]) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _CompanyDialog(store: _store, company: c));
    if (saved == true) await _load();
  }

  Future<void> _editOrder([DeliveryOrder? o]) async {
    if (_companies.where((c) => c.active && !c.isWaseet).isEmpty) {
      setToast(context, 'أضف شركة توصيل (تسجيل يدوي) أولاً — طلبات الوسيط تُنشأ من الفاتورة', error: true);
      setState(() => _tab = 2);
      return;
    }
    final saved = await showDialog<bool>(
        context: context,
        // 🔗 طلبات الوسيط تُنشأ من الفاتورة («المزيد» ← «التوصيل»)، لا يدوياً
        builder: (_) => _OrderDialog(store: _store, companies: _companies.where((c) => !c.isWaseet).toList(), order: o));
    if (saved == true) await _load();
  }

  // 🔒 لا يُنفَّذ مرتين مهما كانت سرعة الضغط: القفل يُؤخذ قبل أي انتظار ويغطي الشاشة حتى ينتهي
  Future<void> _changeStatus(DeliveryOrder o) async {
    await SaveLock.run(() => _changeStatusUnlocked(o));
  }

  Future<void> _changeStatusUnlocked(DeliveryOrder o) async {
    if (o.settled) return;
    // 🔗 طلبات الوسيط المرسلة: حالتها من الوسيط نفسه (اللوحة)، لا تُغيَّر يدوياً
    if (o.isSent || o.ext?.ref != null) {
      setToast(context, 'حالة طلبات الوسيط تصل منه تلقائياً — أفعالها في «اللوحة»');
      setState(() => _tab = 0);
      return;
    }
    final to = await showModalBottomSheet<DeliveryStatus>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text('${o.customerName} — ${o.status.label}', style: const TextStyle(fontWeight: FontWeight.w800))),
          for (final s in o.status.next)
            ListTile(
              leading: Icon(Icons.circle, color: _statusColor(s), size: 14),
              title: Text('إلى: ${s.label}'),
              onTap: () => Navigator.pop(ctx, s),
            ),
          ListTile(
            leading: const Icon(Icons.edit_rounded),
            title: const Text('تعديل الطلب'),
            onTap: () {
              Navigator.pop(ctx);
              _editOrder(o);
            },
          ),
        ]),
      ),
    );
    if (to == null) return;
    try {
      await _store.setStatus(o, to);
      await _load();
    } catch (e) {
      if (mounted) setToast(context, '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      title: 'شركات التوصيل',
      icon: Icons.local_shipping_rounded,
      subtitle: 'لوحة الشحنات، الطلبات وحالتها، وحساب كل شركة وتسويته',
      actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh_rounded))],
      floatingActionButton: _tab == 0
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _tab == 1 ? _editOrder() : _editCompany(),
              icon: const Icon(Icons.add_rounded),
              label: Text(_tab == 1 ? 'طلب توصيل يدوي' : 'شركة'),
            ),
      children: [
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 0, label: Text('اللوحة'), icon: Icon(Icons.dashboard_rounded)),
            ButtonSegment(value: 1, label: Text('الطلبات'), icon: Icon(Icons.inventory_rounded)),
            ButtonSegment(value: 2, label: Text('الشركات والحساب'), icon: Icon(Icons.business_rounded)),
          ],
          selected: {_tab},
          onSelectionChanged: (s) {
            setState(() => _tab = s.first);
            _load();
          },
        ),
        const SizedBox(height: 12),
        if (_tab == 0)
          DeliveryDashboard(key: ValueKey('dash_${_orders.length}'), store: _store, onOpenAccount: () => setState(() => _tab = 2))
        else if (_loading)
          const LinearProgressIndicator()
        else if (_tab == 1)
          ..._ordersView()
        else
          ..._companiesView(),
        const SizedBox(height: 80),
      ],
    );
  }

  List<Widget> _ordersView() => [
        Wrap(spacing: 8, runSpacing: 8, children: [
          DropdownButton<int?>(
            value: _companyFilter,
            hint: const Text('كل الشركات'),
            items: [
              const DropdownMenuItem(value: null, child: Text('كل الشركات')),
              for (final c in _companies) DropdownMenuItem(value: c.id, child: Text(c.name)),
            ],
            onChanged: (v) {
              _companyFilter = v;
              _load();
            },
          ),
          for (final s in [null, ...DeliveryStatus.values])
            ChoiceChip(
              label: Text(s?.label ?? 'كل الحالات'),
              selected: _statusFilter == s,
              onSelected: (_) {
                _statusFilter = s;
                _load();
              },
            ),
        ]),
        const SizedBox(height: 8),
        if (_orders.isEmpty)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('لا طلبات')))
        else
          for (final o in _orders)
            Card(
              elevation: 0,
              child: ListTile(
                onTap: () => _changeStatus(o),
                leading: CircleAvatar(
                  backgroundColor: _statusColor(o.status).withValues(alpha: 0.15),
                  child: Icon(Icons.local_shipping_rounded, color: _statusColor(o.status), size: 20),
                ),
                title: Text('${o.customerName}${o.area.isEmpty ? '' : ' — ${o.area}'}',
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                subtitle: Text([
                  _companyName(o.companyId),
                  o.status.label,
                  'تحصيل ${_m(o.codFils)}',
                  'أجرة ${_m(o.feeFils)}',
                  if (o.invoiceNumber.isNotEmpty) 'فاتورة ${o.invoiceNumber}',
                  _d.format(o.createdAt),
                  if (o.settled) 'مُسوّى',
                ].join(' • ')),
                trailing: o.settled ? const Icon(Icons.verified_rounded, color: kSetGreen) : const Icon(Icons.chevron_left_rounded),
              ),
            ),
      ];

  List<Widget> _companiesView() => [
        WaseetAccountPanel(store: _store, onChanged: () => _load()),
        const SizedBox(height: 12),
        const SetBanner(
          'الطريقة الصحيحة حسابياً: اربط الشركة بحساب في سجل الديون، واحفظ فاتورة الطلب ديناً على ذلك الحساب. '
          'عند التسوية تُسجَّل الأجور على حساب الشركة مصروفاً في «أجور شركات التوصيل»، ويُسجَّل ما تسلّمته '
          'بوصل قبض — فلا يدخل الصندوق مال لم يصل، ولا تُحسب الأجرة خصماً على المبيعات.',
        ),
        const SizedBox(height: 10),
        if (_companies.isEmpty)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('لا شركات — أضف شركة')))
        else
          for (final c in _companies)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              // المفتاح: بطاقة كل شركة تبقى لها (لا يظهر حساب شركة على أخرى بعد إعادة الترتيب)
              child: _CompanyCard(
                  key: ValueKey(c.id), store: _store, company: c, onEdit: () => _editCompany(c), onChanged: _load),
            ),
      ];
}

// ═════════════════════ بطاقة حساب شركة ═════════════════════

class _CompanyCard extends StatefulWidget {
  const _CompanyCard({super.key, required this.store, required this.company, required this.onEdit, required this.onChanged});
  final DeliveryStore store;
  final DeliveryCompany company;
  final VoidCallback onEdit;
  final Future<void> Function() onChanged;
  @override
  State<_CompanyCard> createState() => _CompanyCardState();
}

class _CompanyCardState extends State<_CompanyCard> {
  DeliveryBalance? _b;
  PendingPostings _pending = const PendingPostings([], []);
  late final _flow = DeliverySettleFlow(widget.store);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final postings = _flow.postings(context.read<AppProvider>());
      final o = await widget.store.orders(companyId: widget.company.id, unsettledOnly: true, limit: 100000);
      final p = await postings.pending(widget.company.id!);
      if (mounted) {
        setState(() {
          _b = DeliveryBalance.of(o);
          _pending = p;
        });
      }
    } catch (e) {
      if (mounted) setToast(context, '$e', error: true);
    }
  }

  /// قيود تسويات سابقة لم تكتمل (انقطاع، أو شركة لم تكن مربوطة بحساب).
  Future<void> _postPending() async {
    await _flow.postPending(context, widget.company);
    await widget.onChanged();
    await _load();
  }

  Future<void> _settle() async {
    if (await _flow.settle(context, widget.company)) await widget.onChanged();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.company;
    final b = _b;
    return SetCard(
      title: c.name,
      subtitle: [if (c.phone.isNotEmpty) c.phone, if (!c.active) 'موقوفة', if (c.customerId == null) 'غير مربوطة بحساب'].join(' • '),
      icon: Icons.business_rounded,
      color: c.active ? kSetNavy : kSetMuted,
      trailing: IconButton(onPressed: widget.onEdit, icon: const Icon(Icons.edit_rounded)),
      child: b == null
          ? const LinearProgressIndicator()
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('قيد التوصيل: ${b.open} • مسلّم غير مُسوّى: ${b.delivered} • راجع: ${b.returned}'),
              Text('التحصيل ${_m(b.codFils)} − الأجور ${_m(b.feeFils)} = الصافي لك ${_m(b.netFils)}',
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              if (!_pending.isEmpty)
                Text(
                  'قيود تسويات سابقة لم تُسجَّل: ${[
                    if (_pending.transfers.isNotEmpty) 'نقل ${_pending.transfers.length} فاتورة (${_m(_pending.transferFils)})',
                    if (_pending.fees.isNotEmpty) 'أجور ${_m(_pending.feeFils)}',
                  ].join(' و')}${c.customerId == null && !c.isWaseet ? ' — اربط الشركة بحساب في سجل الديون لتسجيلها' : ''}',
                  style: const TextStyle(color: kSetOrange, fontWeight: FontWeight.w700),
                ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton.icon(
                  onPressed: b.orders.isEmpty ? null : _settle,
                  icon: const Icon(Icons.handshake_rounded),
                  label: const Text('تسوية الحساب'),
                ),
                if (!_pending.isEmpty && (c.customerId != null || c.isWaseet))
                  OutlinedButton.icon(
                    onPressed: _postPending,
                    icon: const Icon(Icons.receipt_long_rounded),
                    label: const Text('تسجيل القيود على سجل الديون'),
                  ),
              ]),
            ]),
    );
  }
}

// ═════════════════════ نوافذ الإدخال ═════════════════════

class _CompanyDialog extends StatefulWidget {
  const _CompanyDialog({required this.store, this.company});
  final DeliveryStore store;
  final DeliveryCompany? company;
  @override
  State<_CompanyDialog> createState() => _CompanyDialogState();
}

class _CompanyDialogState extends State<_CompanyDialog> {
  late final _name = TextEditingController(text: widget.company?.name ?? '');
  late final _phone = TextEditingController(text: widget.company?.phone ?? '');
  late final _notes = TextEditingController(text: widget.company?.notes ?? '');
  late final _fee = TextEditingController(text: _n.format(fromFils(widget.company?.defaultFeeFils ?? 0).round()));
  late bool _active = widget.company?.active ?? true;
  PartyLite? _customer;
  late int? _customerId = widget.company?.customerId;

  @override
  void dispose() {
    for (final c in [_name, _phone, _notes, _fee]) {
      c.dispose();
    }
    super.dispose();
  }

  // 🔒 لا يُنفَّذ مرتين مهما كانت سرعة الضغط: القفل يُؤخذ قبل أي انتظار ويغطي الشاشة حتى ينتهي
  Future<void> _save() async {
    await SaveLock.run(() => _saveUnlocked());
  }

  Future<void> _saveUnlocked() async {
    try {
      await widget.store.saveCompany(DeliveryCompany(
        id: widget.company?.id,
        name: _name.text,
        phone: _phone.text,
        notes: _notes.text,
        customerId: _customerId,
        defaultFeeFils: toFils(parseMoney(_fee.text) ?? 0),
        active: _active,
      ));
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setToast(context, '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.company == null ? 'شركة توصيل جديدة' : 'تعديل الشركة'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: _name, decoration: const InputDecoration(labelText: 'الاسم')),
              TextField(controller: _phone, decoration: const InputDecoration(labelText: 'الهاتف'), keyboardType: TextInputType.phone),
              TextField(controller: _fee, decoration: const InputDecoration(labelText: 'الأجرة الافتراضية للطلب'), keyboardType: TextInputType.number),
              TextField(controller: _notes, decoration: const InputDecoration(labelText: 'ملاحظات')),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.account_balance_wallet_rounded),
                title: Text(_customer?.name ?? (_customerId == null ? 'غير مربوطة بحساب في سجل الديون' : 'حساب #$_customerId')),
                subtitle: const Text('للتسوية بوصل قبض'),
                trailing: TextButton(
                  onPressed: () async {
                    final p = await Pickers.customer(context, title: 'حساب الشركة في سجل الديون');
                    if (p != null) {
                      setState(() {
                        _customer = p;
                        _customerId = p.id;
                      });
                    }
                  },
                  child: const Text('اختيار'),
                ),
              ),
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('فعّالة'), value: _active, onChanged: (v) => setState(() => _active = v)),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
          FilledButton(onPressed: _save, child: const Text('حفظ')),
        ],
      );
}

class _OrderDialog extends StatefulWidget {
  const _OrderDialog({required this.store, required this.companies, this.order});
  final DeliveryStore store;
  final List<DeliveryCompany> companies;
  final DeliveryOrder? order;
  @override
  State<_OrderDialog> createState() => _OrderDialogState();
}

class _OrderDialogState extends State<_OrderDialog> {
  late int _companyId = widget.order?.companyId ?? widget.companies.firstWhere((c) => c.active).id!;
  late final _customer = TextEditingController(text: widget.order?.customerName ?? '');
  late final _phone = TextEditingController(text: widget.order?.phone ?? '');
  late final _area = TextEditingController(text: widget.order?.area ?? '');
  late final _address = TextEditingController(text: widget.order?.address ?? '');
  late final _invoice = TextEditingController(text: widget.order?.invoiceNumber ?? '');
  late final _cod = TextEditingController(text: widget.order == null ? '' : _n.format(fromFils(widget.order!.codFils).round()));
  late final _fee = TextEditingController(
      text: _n.format(fromFils(widget.order?.feeFils ??
              widget.companies.firstWhere((c) => c.id == _companyId, orElse: () => widget.companies.first).defaultFeeFils)
          .round()));
  late final _note = TextEditingController(text: widget.order?.note ?? '');

  @override
  void dispose() {
    for (final c in [_customer, _phone, _area, _address, _invoice, _cod, _fee, _note]) {
      c.dispose();
    }
    super.dispose();
  }

  // 🔒 لا يُنفَّذ مرتين مهما كانت سرعة الضغط: القفل يُؤخذ قبل أي انتظار ويغطي الشاشة حتى ينتهي
  Future<void> _save() async {
    await SaveLock.run(() => _saveUnlocked());
  }

  Future<void> _saveUnlocked() async {
    final o = widget.order;
    try {
      await widget.store.saveOrder(DeliveryOrder(
        id: o?.id,
        companyId: _companyId,
        invoiceId: o?.invoiceId,
        invoiceNumber: _invoice.text,
        customerName: _customer.text,
        phone: _phone.text,
        area: _area.text,
        address: _address.text,
        codFils: toFils(parseMoney(_cod.text) ?? 0),
        feeFils: toFils(parseMoney(_fee.text) ?? 0),
        status: o?.status ?? DeliveryStatus.pending,
        note: _note.text,
        createdAt: o?.createdAt ?? DateTime.now(),
        updatedAt: DateTime.now(),
      ));
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setToast(context, '$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.order == null ? 'طلب توصيل جديد' : 'تعديل الطلب'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              DropdownButtonFormField<int>(
                initialValue: _companyId,
                decoration: const InputDecoration(labelText: 'الشركة'),
                items: [
                  for (final c in widget.companies)
                    if (c.active || c.id == _companyId) DropdownMenuItem(value: c.id, child: Text(c.name)),
                ],
                onChanged: (v) => setState(() {
                  _companyId = v ?? _companyId;
                  // طلب جديد: الأجرة تتبع أجرة الشركة المختارة الافتراضية
                  if (widget.order == null) {
                    final c = widget.companies.where((x) => x.id == _companyId);
                    if (c.isNotEmpty) _fee.text = _n.format(fromFils(c.first.defaultFeeFils).round());
                  }
                }),
              ),
              TextField(controller: _customer, decoration: const InputDecoration(labelText: 'اسم الزبون')),
              TextField(controller: _phone, decoration: const InputDecoration(labelText: 'هاتف الزبون'), keyboardType: TextInputType.phone),
              TextField(controller: _area, decoration: const InputDecoration(labelText: 'المحافظة / المنطقة')),
              TextField(controller: _address, decoration: const InputDecoration(labelText: 'العنوان')),
              TextField(controller: _invoice, decoration: const InputDecoration(labelText: 'رقم الفاتورة (اختياري)')),
              TextField(controller: _cod, decoration: const InputDecoration(labelText: 'مبلغ التحصيل من الزبون'), keyboardType: TextInputType.number),
              TextField(controller: _fee, decoration: const InputDecoration(labelText: 'أجرة التوصيل للشركة'), keyboardType: TextInputType.number),
              TextField(controller: _note, decoration: const InputDecoration(labelText: 'ملاحظة')),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('إلغاء')),
          FilledButton(onPressed: _save, child: const Text('حفظ')),
        ],
      );
}
