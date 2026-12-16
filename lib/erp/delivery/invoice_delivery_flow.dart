// lib/erp/delivery/invoice_delivery_flow.dart
//
// 🚚 بعد حفظ فاتورة «توصيل»: يُسجَّل طلب التوصيل، ثم (للوسيط) نافذة تأكيد مبلغ التحصيل و«إرسال
// الطلب للوسيط». لا شيء يُرسل دون ضغطة المستخدم. فشل التوصيل لا يمس الفاتورة المحفوظة.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../models/invoice.dart';
import '../../widgets/settings_kit.dart';
import '../erp_common.dart';
import 'delivery_models.dart';
import 'invoice_delivery_section.dart';
import 'waseet_link.dart';
import 'waseet_sync.dart';

final _n = NumberFormat('#,##0', 'en');

class InvoiceDeliveryFlow {
  InvoiceDeliveryFlow({WaseetSync? sync}) : sync = sync ?? WaseetSync();
  final WaseetSync sync;

  /// ما يدفعه الزبون عن الفاتورة: الدين = المتبقي بعد المدفوع، النقد = المبلغ كله (لشركة يدوية فقط:
  /// فاتورة الوسيط لا تُحفظ «نقد» — InvoiceDeliveryDraft.saveBlocker).
  static int dueFilsOf(Invoice inv) =>
      inv.paymentType == 'دين' ? inv.totalAmountCents - inv.amountPaidOnInvoiceCents : inv.totalAmountCents;

  /// بعد حفظ الفاتورة. يحدّث [d.saved].
  Future<void> afterSave(BuildContext context, InvoiceDeliveryDraft d, Invoice inv) async {
    if (!d.enabled || d.locked || inv.id == null) return;
    try {
      final o = await sync.prepare(
        InvoiceForDelivery(
          invoiceId: inv.id!,
          invoiceNumber: inv.invoiceNumber ?? '${inv.id}',
          customerName: inv.customerName,
          phone: inv.customerPhone ?? '',
          address: d.location.text.trim().isEmpty ? (inv.customerAddress ?? '') : d.location.text.trim(),
          dueFils: dueFilsOf(inv),
          customerId: inv.paymentType == 'دين' ? inv.customerId : null,
        ),
        d.current(),
        feeFils: d.feeFils,
        companyId: d.manualCompanyId,
      );
      d.saved = o;
      if (!context.mounted) return;
      if (!d.isWaseet) {
        setToast(context, 'سُجّل طلب التوصيل — تابعه من «شركات التوصيل»');
        return;
      }
      await offerSend(context, d, o, cashInvoice: inv.paymentType != 'دين');
    } catch (e) {
      if (context.mounted) setToast(context, 'حُفظت الفاتورة، لكن طلب التوصيل لم يُسجَّل: $e', error: true);
    }
  }

  /// أزرار قسم التوصيل في «المزيد» لفاتورة محفوظة لم يُرسل طلبها: «إرسال الطلب للوسيط»، أو
  /// «لم يصل، أعد الإرسال» لإرسال غير مؤكد (بعد أن يتحقق المستخدم في تطبيق الوسيط).
  static List<Widget> sendButtons(BuildContext ctx, StateSetter setD,
      {required InvoiceDeliveryDraft draft, required Invoice? invoice, required bool hasUnsavedChanges}) {
    final d = draft;
    final inv = invoice;
    final o = d.saved;
    if (!d.enabled || !d.isWaseet || inv?.id == null || inv!.status != 'محفوظة' || o?.isSent == true || o?.settled == true) {
      return const [];
    }
    final uncertain = o?.ext?.state == ExtState.uncertain;
    Future<void> go() async {
      if (hasUnsavedChanges) {
        setToast(ctx, 'احفظ تعديلات الفاتورة أولاً ثم أرسل', error: true);
        return;
      }
      final flow = InvoiceDeliveryFlow();
      if (uncertain) {
        final ok = await confirmDialog(ctx, 'إعادة الإرسال',
            'هل تحققت في تطبيق الوسيط أن الطلب لم يصل؟ إن كان وصل فلا تُعد الإرسال (يتكرر الطلب عندهم).',
            ok: 'لم يصل، أعد الإرسال');
        if (!ok) return;
        try {
          await flow.sync.dismissUncertain(o!);
          d.saved = null;
        } catch (e) {
          if (ctx.mounted) setToast(ctx, '$e', error: true);
          return;
        }
      }
      if (!ctx.mounted) return;
      await flow.afterSave(ctx, d, inv);
      setD(() {});
    }

    return [
      const SizedBox(height: 10),
      FilledButton.icon(
        onPressed: go,
        icon: Icon(uncertain ? Icons.replay_rounded : Icons.send_rounded),
        label: Text(uncertain ? 'لم يصل، أعد الإرسال' : 'إرسال الطلب للوسيط'),
      ),
    ];
  }

  /// نافذة «إرسال الطلب للوسيط» ثم الإرسال. يُستدعى بعد الحفظ أو من «المزيد» لفاتورة محفوظة.
  Future<void> offerSend(BuildContext context, InvoiceDeliveryDraft d, DeliveryOrder o, {bool cashInvoice = false}) async {
    if (cashInvoice) {
      // فاتورة «نقد» قديمة: مبلغها في الصندوق ولا دين ينتقل للشركة ⇒ يُحسب مرتين لو أُرسل
      setToast(context, 'حوّل الفاتورة إلى «دين» واحفظها، ثم أرسل الطلب للوسيط', error: true);
      return;
    }
    final why = (o.ext ?? DeliveryExt.none).missing() ?? (o.phone.trim().isEmpty ? 'اكتب رقم موبايل الزبون' : null);
    if (why != null) {
      setToast(context, 'طلب التوصيل محفوظ ولم يُرسل — $why ثم «إرسال الطلب للوسيط» من «المزيد»', error: true);
      return;
    }
    final cod = await showDialog<int>(context: context, builder: (_) => _SendDialog(order: o));
    if (cod == null || !context.mounted) return;
    try {
      final sent = await sync.send(o, codFils: cod);
      d.saved = sent;
      if (context.mounted) setToast(context, '🚚 أُرسل الطلب للوسيط — رقم الوصل ${sent.ext?.qrId ?? ''}');
    } on DeliveryLinkException catch (e) {
      d.saved = await sync.store.orderById(o.id!);
      if (!context.mounted) return;
      if (e.uncertain) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('لم يتأكد وصول الطلب'),
            content: Text('${e.message}\n\nافتح تطبيق الوسيط: إن وجدت الطلب فلا تُعد الإرسال (يظهر هنا عند التحديث). '
                'وإن لم تجده: «شركات التوصيل» ← الطلب ← «لم يصل، أعد الإرسال».'),
            actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('فهمت'))],
          ),
        );
      } else {
        setToast(context, e.message, error: true);
      }
    } on ErpException catch (e) {
      if (context.mounted) setToast(context, e.message, error: true);
    }
  }
}

/// تأكيد مبلغ التحصيل قبل الإرسال (يُعدَّل إن لزم). يعيد المبلغ بالفلس أو null للإلغاء.
class _SendDialog extends StatefulWidget {
  const _SendDialog({required this.order});
  final DeliveryOrder order;
  @override
  State<_SendDialog> createState() => _SendDialogState();
}

class _SendDialogState extends State<_SendDialog> {
  late final _cod = TextEditingController(text: '${(widget.order.codFils / 100).round()}');

  @override
  void dispose() {
    _cod.dispose();
    super.dispose();
  }

  int? get _value => int.tryParse(_cod.text.replaceAll(',', '').trim());

  @override
  Widget build(BuildContext context) {
    final o = widget.order;
    final x = o.ext!;
    return AlertDialog(
      title: const Text('إرسال الطلب للوسيط'),
      content: SizedBox(
        width: 420,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('${o.customerName} • ${o.phone}', style: const TextStyle(fontWeight: FontWeight.w800)),
          Text('${x.cityName} — ${x.regionName}\n${o.address}'),
          Text('${x.goods} • ${x.items} قطعة'),
          const SizedBox(height: 12),
          TextField(
            controller: _cod,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(9)],
            decoration: InputDecoration(
              labelText: 'المبلغ الذي يدفعه الزبون عند الاستلام (د.ع)',
              helperText: x.feePayer == FeePayer.customer
                  ? 'شامل أجور التوصيل ${_n.format((o.feeFils / 100).round())} (يدفعها الزبون)'
                  : 'أجور التوصيل على المحل: يخصمها الوسيط من هذا المبلغ',
              helperMaxLines: 2,
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('لاحقاً')),
        FilledButton.icon(
          onPressed: _value == null ? null : () => Navigator.pop(context, _value! * 100),
          icon: const Icon(Icons.send_rounded),
          label: const Text('إرسال للوسيط'),
        ),
      ],
    );
  }
}
