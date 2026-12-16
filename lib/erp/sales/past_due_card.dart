// lib/erp/sales/past_due_card.dart
//
// 📅 بطاقة «فواتير تجاوزت تاريخ استحقاقها» في «المتأخرون عن السداد»: فواتير دين لها تاريخ
// استحقاق (من «المزيد» في شاشة الفاتورة) مضى، وعميلها ما زال عليه دين. مطوية افتراضياً.
// الدين على مستوى العميل (التسديد لا يُنسب لفاتورة)، فيُعرض رصيده الحالي بجانب الفاتورة.

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'invoice_official.dart';

class PastDueCard extends StatelessWidget {
  const PastDueCard({super.key, required this.items, required this.onOpenCustomer, this.today});
  final List<PastDueInvoice> items;
  final void Function(int customerId) onOpenCustomer;
  final DateTime? today;

  static final _nf = NumberFormat('#,##0', 'en_US');
  static const _red = Color(0xFFB91C1C);

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final now = today ?? DateTime.now();
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: _red.withValues(alpha: 0.35))),
      color: const Color(0xFFFFF5F5),
      child: ExpansionTile(
        key: const ValueKey('pastDueCard'),
        shape: const Border(),
        leading: const Icon(Icons.event_busy_rounded, color: _red),
        title: Text('فواتير تجاوزت تاريخ استحقاقها (${items.length})',
            style: const TextStyle(fontWeight: FontWeight.w800, color: _red)),
        subtitle: const Text('حسب تاريخ الاستحقاق المكتوب في «المزيد» — الدين المعروض هو رصيد العميل الآن'),
        children: [
          for (final p in items)
            ListTile(
              dense: true,
              onTap: p.customerId == null ? null : () => onOpenCustomer(p.customerId!),
              title: Text('${p.customerName} — فاتورة ${p.invoiceNumber}', style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('استحقت ${InvoiceOfficial.dayText(p.dueDate)} • مبلغها ${_nf.format(p.invoiceTotal)}'),
              trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text('متأخرة ${p.daysLate(now)} يوماً', style: const TextStyle(color: _red, fontWeight: FontWeight.w700)),
                Text('عليه ${_nf.format(p.customerDebt)}', style: const TextStyle(fontSize: 12)),
              ]),
            ),
        ],
      ),
    );
  }
}
