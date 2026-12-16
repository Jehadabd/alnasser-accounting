// lib/erp/delivery/delivery_dashboard.dart
//
// 📊 لوحة التوصيل: أربع خانات كبيرة (بانتظار المندوب • في الطريق • وصلت + المال عند الشركات •
// راجعة أو مشكلة)، ثم قائمة الشحنات ملوّنة. الضغط على شحنة: فتح فاتورتها، وصل الوسيط، تعديلها قبل
// المندوب، إعادة إرسال «غير مؤكد»، وقرار البضاعة الراجعة (لا تعود للمخزون تلقائياً).

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:printing/printing.dart';

import '../../screens/create_invoice_screen.dart';
import '../../services/database_service.dart';
import '../../widgets/settings_kit.dart';
import '../erp_common.dart';
import '../sales/sales_return_screen.dart';
import 'delivery_models.dart';
import 'delivery_store.dart';
import 'waseet_link.dart';
import 'waseet_sync.dart';

final _n = NumberFormat('#,##0', 'en');
String _m(int fils) => _n.format((fils / 100).round());
final _d = DateFormat('MM/dd HH:mm', 'en');

const _blue = Color(0xFF2563EB), _orange = Color(0xFFEA580C), _green = Color(0xFF16A34A), _red = Color(0xFFDC2626);

extension on DashBucket {
  String get label => switch (this) {
        DashBucket.waiting => 'بانتظار المندوب',
        DashBucket.onWay => 'في الطريق',
        DashBucket.arrived => 'وصلت',
        DashBucket.problem => 'راجعة أو مشكلة',
      };
  Color get color => switch (this) {
        DashBucket.waiting => _blue,
        DashBucket.onWay => _orange,
        DashBucket.arrived => _green,
        DashBucket.problem => _red,
      };
  IconData get icon => switch (this) {
        DashBucket.waiting => Icons.hourglass_top_rounded,
        DashBucket.onWay => Icons.local_shipping_rounded,
        DashBucket.arrived => Icons.check_circle_rounded,
        DashBucket.problem => Icons.report_rounded,
      };
}

/// أرقام اللوحة من الطلبات (دالة صافية مختبَرة).
class DashSummary {
  DashSummary._(this.counts, this.heldFils);
  final Map<DashBucket, int> counts;

  /// مال الطلبات الواصلة غير المسوّاة عند شركات التوصيل (التحصيل − الأجرة).
  final int heldFils;

  static DashSummary of(Iterable<DeliveryOrder> orders) {
    final c = {for (final b in DashBucket.values) b: 0};
    var held = 0;
    for (final o in orders) {
      final b = bucketOf(o);
      if (b == null) continue;
      c[b] = c[b]! + 1;
      if (b == DashBucket.arrived && !o.settled) held += o.codFils - o.feeFils;
    }
    return DashSummary._(c, held);
  }
}

class DeliveryDashboard extends StatefulWidget {
  const DeliveryDashboard({super.key, required this.store, required this.onOpenAccount});
  final DeliveryStore store;
  final VoidCallback onOpenAccount;
  @override
  State<DeliveryDashboard> createState() => _DeliveryDashboardState();
}

class _DeliveryDashboardState extends State<DeliveryDashboard> {
  late final _sync = WaseetSync(store: widget.store);
  List<DeliveryOrder> _orders = const [];
  Map<int, DeliveryCompany> _companies = const {};
  DashBucket? _filter;
  bool _loading = true, _syncing = false;
  DateTime? _syncedAt;

  @override
  void initState() {
    super.initState();
    _load().then((_) => _refresh(quiet: true));
  }

  Future<void> _load() async {
    try {
      final c = await widget.store.companies();
      final o = await widget.store.orders(limit: 2000);
      if (!mounted) return;
      setState(() {
        _companies = {for (final x in c) x.id!: x};
        _orders = o.where((x) => bucketOf(x) != null).toList();
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        setToast(context, '$e', error: true);
      }
    }
  }

  bool get _hasWaseet => _companies.values.any((c) => c.isWaseet);

  /// تحديث من الوسيط (الخادم يسأله الآن)، ثم سؤال البضاعة الراجعة.
  Future<void> _refresh({bool quiet = false}) async {
    if (_syncing || !_hasWaseet) return;
    setState(() => _syncing = true);
    try {
      final returned = await _sync.sync(askServerNow: !quiet);
      _syncedAt = DateTime.now();
      await _load();
      for (final o in returned) {
        if (!mounted) break;
        await _askReturnStock(o);
      }
    } on DeliveryLinkException catch (e) {
      if (mounted && !quiet) setToast(context, e.notConnected ? 'اربط حساب الوسيط أولاً' : e.message, error: true);
    } catch (e) {
      if (mounted && !quiet) setToast(context, '$e', error: true);
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  // ───────────── أفعال الشحنة

  Future<void> _openInvoice(DeliveryOrder o) async {
    if (o.invoiceId == null) return;
    final inv = await DatabaseService().getInvoiceById(o.invoiceId!);
    if (!mounted) return;
    if (inv == null) return setToast(context, 'الفاتورة غير موجودة', error: true);
    await Navigator.push(context, MaterialPageRoute(builder: (_) => CreateInvoiceScreen(existingInvoice: inv, isViewOnly: true)));
  }

  Future<void> _receipt(DeliveryOrder o) async {
    try {
      final bytes = await _sync.link.receipt(o.ext!.ref!);
      await Printing.layoutPdf(onLayout: (_) async => bytes, name: 'وصل الوسيط ${o.ext!.qrId}');
    } catch (e) {
      if (mounted) setToast(context, '$e', error: true);
    }
  }

  Future<void> _resend(DeliveryOrder o) async {
    final ok = await confirmDialog(context, 'إعادة الإرسال',
        'هل تحققت في تطبيق الوسيط أن الطلب لم يصل؟ إن كان وصل فلا تُعد الإرسال (يتكرر الطلب عندهم).',
        ok: 'لم يصل، أعد الإرسال');
    if (!ok) return;
    try {
      await _sync.dismissUncertain(o);
      final fresh = await widget.store.orderById(o.id!);
      if (fresh != null) await _sync.send(fresh);
      if (mounted) setToast(context, 'أُعيد إرسال الطلب للوسيط');
    } catch (e) {
      if (mounted) setToast(context, '$e', error: true);
    }
    await _load();
  }

  Future<void> _editCod(DeliveryOrder o) async {
    final c = TextEditingController(text: '${(o.codFils / 100).round()}');
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تعديل المبلغ عند الوسيط'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'المبلغ الذي يدفعه الزبون (د.ع)', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(ctx, int.tryParse(c.text.replaceAll(',', '').trim())), child: const Text('حفظ')),
        ],
      ),
    );
    c.dispose();
    if (v == null || v < 0) return;
    try {
      await _sync.edit(o.withCod(v * 100));
      if (mounted) setToast(context, 'عُدّل الطلب عند الوسيط');
    } catch (e) {
      if (mounted) setToast(context, '$e', error: true);
    }
    await _load();
  }

  /// 📦 الشحنة الراجعة: هل عادت البضاعة للمخزون؟ (يُفتح مرتجع المبيعات للفاتورة، لا شيء تلقائي)
  Future<void> _askReturnStock(DeliveryOrder o) async {
    final v = await showDialog<ReturnStock>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('↩️ شحنة راجعة: ${o.customerName}'),
        content: Text([
          'الوصل ${o.ext?.qrId ?? ''} — فاتورة ${o.invoiceNumber}',
          if ((o.ext?.driverNote ?? '').isNotEmpty) 'ملاحظة المندوب: ${o.ext!.driverNote}',
          '',
          'هل استلمت البضاعة وتريد إرجاعها للمخزون؟ يُفتح «مرتجع مبيعات» للفاتورة لتختار ما رجع.',
        ].join('\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('لاحقاً')),
          OutlinedButton(onPressed: () => Navigator.pop(ctx, ReturnStock.kept), child: const Text('لا ترجع للمخزون')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ReturnStock.restocked), child: const Text('نعم، مرتجع مبيعات')),
        ],
      ),
    );
    if (v == null || !mounted) return;
    await widget.store.setReturnStock(o.id!, v);
    if (v == ReturnStock.restocked && o.invoiceId != null && mounted) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => SalesReturnScreen(invoiceId: o.invoiceId)));
    }
    await _load();
  }

  Future<void> _actions(DeliveryOrder o) async {
    final x = o.ext;
    final sent = o.isSent;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) {
        void run(Future<void> Function() f) {
          Navigator.pop(ctx);
          f();
        }

        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
              title: Text(o.customerName, style: const TextStyle(fontWeight: FontWeight.w800)),
              subtitle: Text([
                if (sent) 'الوصل ${x!.qrId}',
                x?.state?.label ?? o.status.label,
                if ((x?.statusText ?? '').isNotEmpty) 'عند الشركة: ${x!.statusText}',
              ].join(' • ')),
            ),
            if (o.invoiceId != null)
              ListTile(leading: const Icon(Icons.receipt_long_rounded), title: const Text('فتح الفاتورة'), onTap: () => run(() => _openInvoice(o))),
            if (sent)
              ListTile(leading: const Icon(Icons.print_rounded), title: const Text('طباعة وصل الوسيط'), onTap: () => run(() => _receipt(o))),
            if (sent && x?.state == ExtState.pending && !o.settled)
              ListTile(leading: const Icon(Icons.edit_rounded), title: const Text('تعديل المبلغ (قبل استلام المندوب)'), onTap: () => run(() => _editCod(o))),
            if (x?.state == ExtState.uncertain)
              ListTile(leading: const Icon(Icons.replay_rounded, color: _red), title: const Text('لم يصل، أعد الإرسال'), onTap: () => run(() => _resend(o))),
            if (x?.state == ExtState.returned && x?.returnStock == ReturnStock.undecided)
              ListTile(leading: const Icon(Icons.inventory_rounded), title: const Text('البضاعة الراجعة: إرجاع للمخزون؟'), onTap: () => run(() => _askReturnStock(o))),
          ]),
        );
      },
    );
  }

  // ───────────── الواجهة

  @override
  Widget build(BuildContext context) {
    if (_loading) return const LinearProgressIndicator();
    final sum = DashSummary.of(_orders);
    final shown = _filter == null ? _orders : _orders.where((o) => bucketOf(o) == _filter).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Text(
            !_hasWaseet
                ? 'الوسيط غير مربوط بعد — اربطه لتصل الحالات تلقائياً'
                : _syncedAt == null
                    ? 'الحالات تُحدَّث من الوسيط كل 15 دقيقة'
                    : 'آخر تحديث ${_d.format(_syncedAt!)}',
            style: const TextStyle(color: kSetMuted),
          ),
        ),
        if (!_hasWaseet)
          FilledButton.icon(onPressed: widget.onOpenAccount, icon: const Icon(Icons.link_rounded), label: const Text('ربط الوسيط'))
        else
          FilledButton.tonalIcon(
            onPressed: _syncing ? null : _refresh,
            icon: _syncing
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.sync_rounded),
            label: const Text('تحديث من الوسيط'),
          ),
      ]),
      const SizedBox(height: 12),
      LayoutBuilder(builder: (ctx, c) {
        final cols = c.maxWidth > 900 ? 4 : 2;
        final w = (c.maxWidth - (cols - 1) * 10) / cols;
        return Wrap(spacing: 10, runSpacing: 10, children: [
          for (final b in DashBucket.values)
            SizedBox(
              width: w,
              child: _BucketCard(
                bucket: b,
                count: sum.counts[b]!,
                extra: b == DashBucket.arrived && sum.heldFils > 0 ? 'عند الشركات: ${_m(sum.heldFils)} د.ع' : null,
                selected: _filter == b,
                onTap: () => setState(() => _filter = _filter == b ? null : b),
              ),
            ),
        ]);
      }),
      const SizedBox(height: 12),
      if (_filter != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: InputChip(label: Text('المعروض: ${_filter!.label}'), onDeleted: () => setState(() => _filter = null)),
        ),
      if (shown.isEmpty)
        const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('لا شحنات هنا')))
      else
        for (final o in shown) _ShipmentRow(order: o, company: _companies[o.companyId]?.name ?? '', onTap: () => _actions(o)),
    ]);
  }
}

class _BucketCard extends StatelessWidget {
  const _BucketCard({required this.bucket, required this.count, required this.selected, required this.onTap, this.extra});
  final DashBucket bucket;
  final int count;
  final bool selected;
  final String? extra;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = bucket.color;
    return Material(
      color: selected ? c.withValues(alpha: 0.14) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: c.withValues(alpha: selected ? 0.9 : 0.35), width: selected ? 2 : 1)),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            CircleAvatar(radius: 24, backgroundColor: c.withValues(alpha: 0.12), child: Icon(bucket.icon, color: c, size: 26)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('$count', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: c, height: 1.1)),
                Text(bucket.label, style: const TextStyle(fontWeight: FontWeight.w700)),
                if (extra != null) Text(extra!, style: TextStyle(fontSize: 12, color: c, fontWeight: FontWeight.w700)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class _ShipmentRow extends StatelessWidget {
  const _ShipmentRow({required this.order, required this.company, required this.onTap});
  final DeliveryOrder order;
  final String company;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final o = order;
    final x = o.ext;
    final b = bucketOf(o)!;
    final note = x?.driverNote ?? '';
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: b.color.withValues(alpha: 0.3))),
      child: ListTile(
        onTap: onTap,
        leading: Container(width: 6, height: 44, decoration: BoxDecoration(color: b.color, borderRadius: BorderRadius.circular(3))),
        title: Text('${o.customerName}${o.area.isEmpty ? '' : ' — ${o.area}'}', style: const TextStyle(fontWeight: FontWeight.w800)),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text([
            company,
            if (o.invoiceNumber.isNotEmpty) 'فاتورة ${o.invoiceNumber}',
            if (o.isSent) 'وصل ${x!.qrId}',
            'التحصيل ${_m(o.codFils)}',
            if (o.feeFils > 0) 'الأجرة ${_m(o.feeFils)}',
            if (o.settled) 'مُسوّى',
          ].join(' • ')),
          if ((x?.statusText ?? '').isNotEmpty) Text('عند الشركة: ${x!.statusText}', style: const TextStyle(fontSize: 12)),
          if (note.isNotEmpty) Text('ملاحظة المندوب: $note', style: const TextStyle(color: _red, fontWeight: FontWeight.w700, fontSize: 12.5)),
        ]),
        trailing: Chip(
          label: Text(x?.state?.label ?? o.status.label, style: TextStyle(color: b.color, fontWeight: FontWeight.w800)),
          backgroundColor: b.color.withValues(alpha: 0.1),
          side: BorderSide.none,
        ),
      ),
    );
  }
}
