// lib/erp/sales/invoice_official_fields.dart
//
// 🧾 حقول «بيانات رسمية» في نافذة «المزيد» بشاشة إنشاء الفاتورة (واجهة فقط):
// تحمل نصوص الحقول وتاريخ الاستحقاق، وتبني قسمها في النافذة. البيانات والحفظ والطباعة في
// invoice_official.dart — هنا لا قاعدة بيانات.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'invoice_official.dart';

class InvoiceOfficialFields {
  final tax = TextEditingController();
  final ref = TextEditingController();
  final note = TextEditingController();
  DateTime? dueDate;

  /// الرقم الضريبي المقترح من العميل (يُملأ إن كان الحقل فارغاً فقط).
  void suggestTax(String taxNo) {
    if (tax.text.trim().isEmpty && taxNo.trim().isNotEmpty) tax.text = taxNo.trim();
  }

  /// القيم الحالية. الاستحقاق لفاتورة الدين فقط (النقد مدفوع، لا استحقاق له).
  InvoiceOfficial value({required bool isDebt}) => InvoiceOfficial(
        customerTax: tax.text,
        customerRef: ref.text,
        printNote: note.text,
        dueDate: isDebt ? dueDate : null,
      ).normalized();

  void set(InvoiceOfficial v) {
    tax.text = v.customerTax;
    ref.text = v.customerRef;
    note.text = v.printNote;
    dueDate = v.dueDate;
  }

  void clear() => set(InvoiceOfficial.empty);

  void dispose() {
    tax.dispose();
    ref.dispose();
    note.dispose();
  }

  /// حقول القسم داخل «المزيد». [onChanged] يُعلِم الشاشة بتعديل غير محفوظ.
  List<Widget> build(
    BuildContext context,
    StateSetter setD, {
    required bool editable,
    required bool isDebt,
    required DateTime invoiceDate,
    required InputDecoration Function(String label, IconData icon) dec,
    required VoidCallback onChanged,
  }) {
    void changed(String _) => onChanged();
    return [
      TextField(
        key: const ValueKey('officialTax'),
        controller: tax,
        enabled: editable,
        maxLength: InvoiceOfficial.maxTax,
        inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'[\n\r]'))],
        decoration: dec('الرقم الضريبي للعميل', Icons.badge_outlined).copyWith(counterText: '', helperText: 'يُحفظ مع العميل ويُقترح في فواتيره التالية'),
        onChanged: changed,
      ),
      const SizedBox(height: 10),
      TextField(
        key: const ValueKey('officialRef'),
        controller: ref,
        enabled: editable,
        maxLength: InvoiceOfficial.maxRef,
        inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'[\n\r]'))],
        decoration: dec('رقم مرجع العميل (رقم طلب الشراء)', Icons.tag).copyWith(counterText: ''),
        onChanged: changed,
      ),
      const SizedBox(height: 10),
      TextField(
        key: const ValueKey('officialNote'),
        controller: note,
        enabled: editable,
        maxLength: InvoiceOfficial.maxNote,
        minLines: 1,
        maxLines: 3,
        decoration: dec('ملاحظة تُطبع على الفاتورة', Icons.sticky_note_2_outlined).copyWith(counterText: ''),
        onChanged: changed,
      ),
      if (isDebt) ...[
        const SizedBox(height: 10),
        _DueDateRow(
          value: dueDate,
          enabled: editable,
          invoiceDate: invoiceDate,
          onPick: (d) => setD(() {
            dueDate = d;
            onChanged();
          }),
        ),
      ],
    ];
  }
}

/// تاريخ الاستحقاق: أزرار سريعة (15/30/60 يوماً من تاريخ الفاتورة) أو اختيار يوم، أو بلا.
class _DueDateRow extends StatelessWidget {
  const _DueDateRow({required this.value, required this.enabled, required this.invoiceDate, required this.onPick});
  final DateTime? value;
  final bool enabled;
  final DateTime invoiceDate;
  final ValueChanged<DateTime?> onPick;

  DateTime _after(int days) => DateTime(invoiceDate.year, invoiceDate.month, invoiceDate.day + days);

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.event_available_outlined, size: 20, color: Color(0xFF4F46E5)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value == null ? 'تاريخ الاستحقاق: بلا' : 'تاريخ الاستحقاق: ${InvoiceOfficial.dayText(value!)}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          if (value != null && enabled)
            IconButton(tooltip: 'بلا استحقاق', onPressed: () => onPick(null), icon: const Icon(Icons.close, size: 18)),
        ]),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final d in const [15, 30, 60])
            ChoiceChip(
              label: Text('بعد $d يوماً'),
              selected: value == _after(d),
              onSelected: enabled ? (_) => onPick(_after(d)) : null,
            ),
          ActionChip(
            avatar: const Icon(Icons.calendar_month_outlined, size: 18),
            label: const Text('اختيار يوم'),
            onPressed: !enabled
                ? null
                : () async {
                    final d = await showDatePicker(
                      context: context,
                      initialDate: value ?? _after(30),
                      firstDate: DateTime(invoiceDate.year, invoiceDate.month, invoiceDate.day),
                      lastDate: DateTime(invoiceDate.year + 5),
                    );
                    if (d != null) onPick(d);
                  },
          ),
        ]),
      ]);
}
