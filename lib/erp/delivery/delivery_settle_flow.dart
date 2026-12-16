// lib/erp/delivery/delivery_settle_flow.dart
//
// 🤝 تسوية حساب شركة توصيل من الواجهة، بخطوات لا يُنسى منها شيء:
//   التسوية (الطلبات تُقفل) ← القيود على سجل الديون (نقل ديون الفواتير المسلّمة + أجور المحل)
//   ← «وصل قبض» بالصافي مكتوباً مسبقاً (يُراجَع ويُختار الصندوق ثم يُحفظ).
// يُستعمل من بطاقة الشركة، ومن «استلمت المبلغ» لفاتورة الوسيط (طلبات الفاتورة بعينها).

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:provider/provider.dart';

import '../../models/customer.dart';
import '../../providers/app_provider.dart';
import '../../services/save_lock.dart';
import '../../widgets/settings_kit.dart';
import '../debts/customer_money.dart';
import '../debts/receipt_screen.dart';
import '../erp_common.dart';
import '../pickers.dart';
import 'delivery_models.dart';
import 'delivery_postings.dart';
import 'delivery_store.dart';

final _n = NumberFormat('#,##0', 'en');
String _m(int fils) => _n.format(fromFils(fils).round());

class DeliverySettleFlow {
  DeliverySettleFlow(this.store);
  final DeliveryStore store;

  /// القيود عبر المسار الأصلي لسجل الديون (نفس ما يسجّله وصل القبض والخصم).
  DeliveryPostings postings(AppProvider app) => DeliveryPostings(
        store: store,
        post: ({
          required customerId,
          required amount,
          required kind,
          required note,
          required date,
          required refType,
          required refId,
          required presetUuid,
        }) =>
            CustomerMoney.post(null,
                provider: app,
                customerId: customerId,
                amount: amount,
                kind: kind,
                note: note,
                date: date,
                refType: refType,
                refId: refId,
                presetUuid: presetUuid),
      );

  /// يربط «الوسيط» بحساب في سجل الديون إن لزم (يُنشأ حساب باسمها).
  Future<DeliveryCompany> _linked(AppProvider app, DeliveryCompany c) async =>
      postings(app).ensureAccount(c, await erpDb(), (name) async {
        await app.addCustomer(Customer(name: name, generalNote: 'حساب شركة التوصيل — يُدار من «شركات التوصيل»'));
        final r = await (await erpDb()).query('customers',
            columns: ['id'], where: 'name = ? AND COALESCE(is_deleted, 0) = 0', whereArgs: [name], orderBy: 'id DESC', limit: 1);
        if (r.isEmpty) throw ErpException('تعذّر إنشاء حساب $name');
        return (r.first['id'] as num).toInt();
      });

  /// يسجّل ما ينتظر من قيود الشركة. يعيد true إن لم يبقَ شيء.
  Future<bool> postPending(BuildContext context, DeliveryCompany company, {bool ask = true}) async {
    final app = context.read<AppProvider>();
    try {
      final c = await _linked(app, company);
      if (c.customerId == null) {
        if (context.mounted) setToast(context, 'اربط ${c.name} بحساب في سجل الديون لتسجيل قيودها', error: true);
        return false;
      }
      final p = await postings(app).pending(c.id!);
      if (p.isEmpty) return true;
      if (ask && context.mounted) {
        final ok = await confirmDialog(
          context,
          'قيود ${c.name}',
          [
            if (p.transfers.isNotEmpty)
              '• ${p.transfers.length} فاتورة سُلّمت (${_m(p.transferFils)}): ينتقل دينها من الزبائن إلى حساب الشركة '
                  '— الزبون دفع للمندوب، والشركة هي المدينة لك الآن.',
            if (p.fees.isNotEmpty) '• أجور توصيل يتحملها المحل ${_m(p.feeFils)}: تُنزَل من دين الشركة وتُرحَّل مصروفاً.',
          ].join('\n'),
          ok: 'تسجيل',
        );
        if (!ok) return false;
      }
      if (!context.mounted) return false;
      final n = await SaveLock.run(() => postings(app).postAll(c), message: 'جارٍ تسجيل القيود…');
      if (n != null && context.mounted) setToast(context, 'سُجّلت قيود ${c.name}');
      return n != null;
    } catch (e) {
      if (context.mounted) setToast(context, '$e', error: true);
      return false;
    }
  }

  /// التسوية كاملة. [orderIds] طلبات فاتورة الوسيط بعينها (null = كل ما ينتظر).
  /// [receivedFils] ما قالت الشركة إنها دفعته (فاتورة الوسيط) — يُقارَن بالصافي المحسوب.
  Future<bool> settle(BuildContext context, DeliveryCompany company,
      {List<int>? orderIds, int? receivedFils, String note = ''}) async {
    final app = context.read<AppProvider>();
    final DeliveryCompany c;
    try {
      c = await _linked(app, company);
    } catch (e) {
      if (context.mounted) setToast(context, '$e', error: true);
      return false;
    }
    final all = await store.orders(companyId: c.id, unsettledOnly: true, limit: 100000);
    final b = DeliveryBalance.of(orderIds == null ? all : all.where((o) => orderIds.contains(o.id)));
    if (!context.mounted) return false;
    if (b.orders.isEmpty) {
      setToast(context, 'لا طلبات مسلّمة أو راجعة تنتظر التسوية', error: true);
      return false;
    }
    final gap = receivedFils == null ? 0 : receivedFils - b.netFils;
    final ok = await confirmDialog(
      context,
      'تسوية حساب ${c.name}',
      '${b.delivered} مسلّم و${b.returned} راجع\n'
          'التحصيل: ${_m(b.codFils)}\nأجور الشركة: ${_m(b.feeFils)}\nالصافي المستحق لك: ${_m(b.netFils)}'
          '${gap == 0 ? '' : '\n\n⚠️ الشركة تقول إنها دفعت ${_m(receivedFils!)} — فرق ${_m(gap.abs())} '
              '${gap > 0 ? 'زيادة' : 'نقص'}. راجعه معها قبل الوصل.'}\n\n'
          'تُقفل الطلبات بعد التسوية، ثم تُسجَّل القيود ويُفتح وصل القبض بالصافي.',
      ok: 'تسوية',
    );
    if (!ok || !context.mounted) return false;
    try {
      final r = await SaveLock.run(() => store.settle(c.id!, orderIds: orderIds, note: note));
      if (r == null || !context.mounted) return false;
      setToast(context, 'سُوّيت ${r.balance.orders.length} طلباً — الصافي ${_m(r.balance.netFils)}');
      final posted = await postPending(context, c, ask: false);
      if (!posted || c.customerId == null || !context.mounted) return true;
      final go = await confirmDialog(context, 'وصل القبض',
          'افتح «وصل قبض» لحساب ${c.name} بالصافي ${_m(r.balance.netFils)}؟ عدّله إن استلمت غيره.',
          ok: 'فتح الوصل');
      if (go && context.mounted) {
        await Navigator.push(
            context,
            MaterialPageRoute(
                builder: (_) => ReceiptScreen(
                      customer: PartyLite(c.customerId!, c.name, c.phone, 0),
                      amount: fromFils(r.balance.netFils),
                      note: 'تسوية ${c.name} رقم ${r.id}${note.isEmpty ? '' : ' — $note'}',
                    )));
      }
      return true;
    } catch (e) {
      if (context.mounted) setToast(context, '$e', error: true);
      return false;
    }
  }
}
