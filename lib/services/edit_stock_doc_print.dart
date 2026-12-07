// lib/services/edit_stock_doc_print.dart
//
// 🖨️ طباعة «مرتجع مبيعات (تعديل)» و«إضافة على فاتورة» (InvoiceEditStockDocs).
// قالب السند الرسمي الافتراضي. الورقة للزبون: الكمية والسعر والمبلغ فقط — الكلفة لا تُطبع
// (تظهر داخل البرنامج للمحاسب).

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../erp/report_export.dart';
import '../invoice_designer/invoice_layout_templates.dart';
import '../invoice_designer/invoice_print_data.dart';
import 'database_service.dart';
import 'invoice_edit_stock_docs.dart';
import 'voucher_print.dart';

class EditStockDocPrint {
  EditStockDocPrint._();

  static final _nf = NumberFormat('#,##0.##', 'en_US');
  static String _m(num v) => _nf.format(v);
  static double _d(Object? v) => (v as num?)?.toDouble() ?? double.tryParse('${v ?? ''}') ?? 0;

  static Future<InvoicePrintData?> data(int docId) async {
    final db = await DatabaseService().database;
    final d = await InvoiceEditStockDocs.byId(db, docId);
    if (d == null) return null;
    final invId = (d['invoice_id'] as num).toInt();
    final inv = await db.query('invoices', where: 'id = ?', whereArgs: [invId], limit: 1);
    if (inv.isEmpty) return null;
    final i = inv.first;
    final n = (i['invoice_number'] as String?)?.trim();
    final invNo = (n != null && n.isNotEmpty) ? n : '$invId';
    final kind = '${d['kind']}';
    final when = DateTime.tryParse('${d['edited_at']}') ?? DateTime.now();
    final dateStr = InvoicePrintData.dateText(when);
    final rows = <Map<String, String>>[];
    for (final l in (d['lines'] as List).cast<Map<String, Object?>>()) {
      final q = _d(l['qty']);
      final amt = _d(l['sale_amount']);
      final unit = '${l['unit'] ?? ''}'.trim();
      rows.add({
        'serial': '${rows.length + 1}',
        'details': '${l['product_name'] ?? ''}',
        'quantity': '${_m(q)} $unit'.trim(),
        'qty': _m(q),
        'unit': unit,
        'price': q > 0 ? _m(amt / q) : '',
        'amount': _m(amt),
        'blank': kind == InvoiceEditStockDocs.kindReturn ? 'مرتجع' : 'إضافة',
      });
    }
    final total = _d(d['sale_value']);
    final by = d['edited_by'] as String?;
    return InvoicePrintData(
      company: await PrintCompany.load(),
      fields: {
        'voucherTitle': InvoiceEditStockDocs.title(kind),
        'voucherNo': '${d['doc_no']}',
        'invoiceNo': invNo,
        'date': dateStr,
        'time': InvoicePrintData.timeText(when),
        'dateTime': '$dateStr ${InvoicePrintData.timeText(when)}',
        'customer': '${i['customer_name'] ?? ''}',
        'phone': '${i['customer_phone'] ?? ''}',
        'address': '${i['customer_address'] ?? ''}',
        'paymentType': '${i['payment_type'] ?? ''}',
        'voucherReason': kind == InvoiceEditStockDocs.kindReturn
            ? 'بضاعة أُرجعت بتعديل الفاتورة رقم $invNo'
            : 'بضاعة أُضيفت بتعديل الفاتورة رقم $invNo',
        'user': by ?? '',
        'accountant': await VoucherPrint.displayNameOf(db, by),
      },
      rows: rows,
      totals: {'voucherAmount': total, 'net': total},
      paymentType: '${i['payment_type'] ?? ''}',
    );
  }

  static Future<void> open(BuildContext context, int docId) async {
    final d = await data(docId);
    if (d == null || !context.mounted) return;
    final pdf = await VoucherPrint.renderVoucher(InvoiceLayoutTemplates.defaultFor('edit_stock_doc'), d);
    final bytes = await pdf.save();
    if (!context.mounted) return;
    await ReportExport.openPdf(context, bytes, '${d.field('voucherTitle')}_${d.field('voucherNo')}'.replaceAll(' ', '_'));
  }
}
