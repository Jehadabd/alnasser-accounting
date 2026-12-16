// lib/erp/delivery/waseet_account_panel.dart
//
// 🔐 «حساب الوسيط»: ربط حساب التاجر (كلمة المرور تُرسل مرة لخادم الناصر وتُحفظ هناك مشفّرة، ولا تبقى
// في البرنامج ولا تُعرض)، وفواتير الوسيط للتاجر مع «استلمت المبلغ»: تُسوّى طلبات الفاتورة نفسها
// (ونقل ديونها وأجورها)، ويُفتح وصل القبض بمبلغها، ثم يُؤكَّد الاستلام عند الوسيط.

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../widgets/settings_kit.dart';
import '../erp_common.dart';
import 'delivery_settle_flow.dart';
import 'delivery_store.dart';
import 'waseet_link.dart';
import 'waseet_sync.dart';

final _n = NumberFormat('#,##0', 'en');

class WaseetAccountPanel extends StatefulWidget {
  const WaseetAccountPanel({super.key, required this.store, required this.onChanged});
  final DeliveryStore store;

  /// بعد تسوية من «استلمت المبلغ» (تُحدَّث بطاقات الشركات).
  final VoidCallback onChanged;
  @override
  State<WaseetAccountPanel> createState() => _WaseetAccountPanelState();
}

class _WaseetAccountPanelState extends State<WaseetAccountPanel> {
  final _link = WaseetLink();
  WaseetAccount? _account;
  List<WaseetInvoice> _invoices = const [];
  String? _error;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final a = await _link.account();
      final inv = a.connected && a.ok ? await _link.invoices() : const <WaseetInvoice>[];
      if (!mounted) return;
      setState(() {
        _account = a;
        _invoices = inv;
      });
    } on DeliveryLinkException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connect() async {
    final ok = await showDialog<bool>(context: context, builder: (_) => _ConnectDialog(link: _link));
    if (ok == true) {
      await widget.store.waseetCompany(); // تظهر الشركة في اللوحة والحساب
      await _load();
    }
  }

  Future<void> _disconnect() async {
    final ok = await confirmDialog(context, 'فك ربط الوسيط',
        'يُحذف حسابك من خادم الناصر، وتتوقف متابعة الحالات. الطلبات المرسلة تبقى عند الوسيط وفي البرنامج.',
        ok: 'فك الربط', color: kSetRed);
    if (!ok) return;
    try {
      await _link.disconnect();
      await _load();
    } on DeliveryLinkException catch (e) {
      if (mounted) setToast(context, e.message, error: true);
    }
  }

  /// «استلمت المبلغ»: (1) تحديث الحالات، (2) تسوية طلبات هذه الفاتورة بعينها مع قيودها ووصل القبض
  /// بمبلغها، (3) تأكيد الاستلام عند الوسيط. التسوية المحلية أولاً: إن فشل التأكيد عندهم يُعاد الزر
  /// بلا تسوية ثانية (الطلبات صارت مُسوّاة).
  Future<void> _receive(WaseetInvoice i) async {
    try {
      final sync = WaseetSync(store: widget.store, link: _link);
      await sync.sync(askServerNow: true);
      final inv = await _link.invoiceOrders(i.id);
      final ids = <int>[];
      var foreign = 0;
      var settledBefore = 0;
      for (final ref in inv.refs) {
        final o = ref == null ? null : await widget.store.orderByRef(ref);
        if (o == null) {
          foreign++;
        } else if (o.settled) {
          settledBefore++;
        } else {
          ids.add(o.id!);
        }
      }
      if (!mounted) return;
      if (ids.isEmpty) {
        final ok = await confirmDialog(
          context,
          'استلمت المبلغ؟',
          '${settledBefore > 0 ? 'طلبات هذه الفاتورة مُسوّاة في البرنامج من قبل.' : 'لا طلبات من البرنامج في هذه الفاتورة.'}\n'
              'تأكيد الاستلام عند الوسيط فقط (${_n.format(i.amountIqd)} د.ع)؟',
          ok: 'تأكيد عند الوسيط',
        );
        if (ok) await _confirmAtWaseet(i);
        return;
      }
      if (foreign > 0) {
        setToast(context, 'في الفاتورة $foreign طلب لم يُرسل من البرنامج — يُسوّى ما يخص البرنامج فقط', error: true);
      }
      final company = await widget.store.waseetCompany();
      if (!mounted) return;
      final done = await DeliverySettleFlow(widget.store).settle(
        context,
        company,
        orderIds: ids,
        receivedFils: foreign == 0 && inv.amountIqd != null ? inv.amountIqd! * 100 : null,
        note: 'فاتورة الوسيط رقم ${i.id}',
      );
      if (done) widget.onChanged();
      if (done && mounted) await _confirmAtWaseet(i);
    } on DeliveryLinkException catch (e) {
      if (mounted) setToast(context, e.message, error: true);
    } on ErpException catch (e) {
      if (mounted) setToast(context, e.message, error: true);
    }
    await _load();
  }

  Future<void> _confirmAtWaseet(WaseetInvoice i) async {
    try {
      await _link.receiveInvoice(i.id);
      if (mounted) setToast(context, 'أُكِّد الاستلام عند الوسيط — فاتورتهم رقم ${i.id}');
    } on DeliveryLinkException catch (e) {
      if (mounted) setToast(context, 'سُوّيت في البرنامج، لكن لم يُؤكَّد الاستلام عند الوسيط: ${e.message} — أعد «استلمت المبلغ»', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = _account;
    return SetCard(
      title: 'حساب الوسيط',
      subtitle: a == null
          ? '...'
          : !a.connected
              ? 'غير مربوط'
              : a.ok
                  ? 'مربوط باسم ${a.username}'
                  : 'رفض الوسيط الدخول — أعد الربط (${a.error ?? ''})',
      icon: Icons.account_balance_wallet_rounded,
      color: a?.connected == true && a!.ok ? kSetGreen : kSetOrange,
      trailing: IconButton(onPressed: _busy ? null : _load, icon: const Icon(Icons.refresh_rounded)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_busy) const LinearProgressIndicator(),
        if (_error != null) Text(_error!, style: const TextStyle(color: kSetRed, fontWeight: FontWeight.w700)),
        const Text('كلمة المرور تُحفظ مشفّرة على خادم الناصر فقط — لا تُحفظ في هذا الجهاز ولا تظهر لأحد.',
            style: TextStyle(color: kSetMuted, fontSize: 12.5)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
            onPressed: _busy ? null : _connect,
            icon: const Icon(Icons.link_rounded),
            label: Text(a?.connected == true ? 'تغيير الحساب' : 'ربط حساب الوسيط'),
          ),
          if (a?.connected == true)
            OutlinedButton.icon(onPressed: _busy ? null : _disconnect, icon: const Icon(Icons.link_off_rounded), label: const Text('فك الربط')),
        ]),
        if (_invoices.isNotEmpty) ...[
          const Divider(height: 24),
          const Text('فواتير الوسيط لك', style: TextStyle(fontWeight: FontWeight.w800)),
          for (final i in _invoices)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(i.received ? Icons.verified_rounded : Icons.payments_rounded, color: i.received ? kSetGreen : kSetOrange),
              title: Text('${_n.format(i.amountIqd)} د.ع — فاتورة ${i.id}', style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('${i.delivered} طلب • ${i.status}${i.updatedAt == null ? '' : ' • ${i.updatedAt}'}'),
              trailing: i.received
                  ? null
                  : FilledButton(onPressed: () => _receive(i), child: const Text('استلمت المبلغ')),
            ),
        ],
      ]),
    );
  }
}

class _ConnectDialog extends StatefulWidget {
  const _ConnectDialog({required this.link});
  final WaseetLink link;
  @override
  State<_ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<_ConnectDialog> {
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false, _hide = true;
  String? _error;

  @override
  void dispose() {
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    if (_user.text.trim().isEmpty || _pass.text.isEmpty) return setState(() => _error = 'اكتب اسم المستخدم وكلمة المرور');
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.link.connect(_user.text, _pass.text);
      _pass.clear(); // لا تبقى في الذاكرة بعد الربط
      if (mounted) Navigator.pop(context, true);
    } on DeliveryLinkException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('ربط حساب الوسيط'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('حساب التاجر نفسه في تطبيق الوسيط (لا حساب موظف: حساب الموظف لا يرى فواتير المال).',
                style: TextStyle(fontSize: 12.5)),
            const SizedBox(height: 12),
            TextField(
              controller: _user,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'اسم المستخدم', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _pass,
              obscureText: _hide,
              enableSuggestions: false,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'كلمة المرور',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(onPressed: () => setState(() => _hide = !_hide), icon: Icon(_hide ? Icons.visibility : Icons.visibility_off)),
              ),
              onSubmitted: (_) => _go(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: const TextStyle(color: kSetRed, fontWeight: FontWeight.w700)),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('إلغاء')),
          FilledButton(
            onPressed: _busy ? null : _go,
            child: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('ربط'),
          ),
        ],
      );
}
