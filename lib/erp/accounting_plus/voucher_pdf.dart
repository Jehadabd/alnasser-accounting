// lib/erp/accounting_plus/voucher_pdf.dart
//
// 🖨️ طباعة أي سند (بسيط أو مركّب) مع أسطر قيده والمبلغ كتابةً (التفقيط).
// قراءة فقط.

import '../../services/pdf_rtl.dart'; // ↔️
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../accounting/screens/acc_ui.dart';
import '../../accounting/vouchers_service.dart';
import '../../services/settings_manager.dart';
import '../../services/logo_service.dart'; // 🖼️ شعار المحل
import '../arabic_words.dart';
import '../erp_common.dart';
import '../report_export.dart';

String voucherLabel(String? type) {
  if (type == 'compound') return 'سند قيد';
  for (final t in VoucherType.values) {
    if (t.name == type) return voucherTypeLabels[t]!;
  }
  return 'سند';
}

class VoucherPdf {
  VoucherPdf._();

  static Future<void> printVoucher(BuildContext context, int voucherId) async {
    try {
      final bytes = await build(voucherId);
      if (context.mounted) await ReportExport.openPdf(context, bytes, 'سند $voucherId');
    } catch (e) {
      if (context.mounted) showError(context, 'تعذّرت طباعة السند: $e');
    }
  }

  static Future<Uint8List> build(int voucherId) async {
    final db = await erpDb();
    final vr = await db.rawQuery('''
      SELECT v.*, b.name AS box_name, tb.name AS to_box_name, a.name AS account_name
      FROM vouchers v LEFT JOIN cash_boxes b ON b.id = v.cash_box_id
      LEFT JOIN cash_boxes tb ON tb.id = v.to_cash_box_id LEFT JOIN accounts a ON a.id = v.account_id
      WHERE v.id = ?''', [voucherId]);
    if (vr.isEmpty) throw ErpException('السند غير موجود');
    final v = vr.first;
    final lines = await db.rawQuery('''
      SELECT l.debit, l.credit, l.currency, l.fc_amount, l.memo, a.code, a.name
      FROM journal_lines l JOIN journal_entries e ON e.id = l.entry_id JOIN accounts a ON a.id = l.account_id
      WHERE e.source_type = 'voucher' AND e.source_id = ? ORDER BY l.debit DESC, l.id''', [voucherId]);
    final f = await ReportExport.font();
    pw.Font fb;
    try {
      fb = await ReportExport.boldFont();
    } catch (_) {
      fb = f;
    }
    final settings = await SettingsManager.getAppSettings();
    final shop = settings.invoiceDesign.companyName.trim().isEmpty ? 'الناصر' : settings.invoiceDesign.companyName.trim();
    final branch = settings.branchName.trim();
    final phones = settings.invoiceDesign.phoneNumbers.where((x) => x.trim().isNotEmpty).take(2).join('  •  ');
    pw.MemoryImage? logo; // 🖼️ شعار المحل في كل السندات
    try {
      logo = await LogoService.getLogoImage(appSettings: settings);
    } catch (_) {}

    final type = v['voucher_type'] as String?;
    final amount = d0(v['amount']);
    final cur = (v['currency'] as String?) ?? 'IQD';
    final fc = d0(v['fc_amount']);
    final deleted = (v['is_deleted'] as int? ?? 0) == 1;
    final title = voucherLabel(type);
    final number = '${v['voucher_number'] ?? voucherId}';
    final date = fmtDate(parseDate(v['voucher_date']));
    final ref = (v['reference'] as String?)?.trim() ?? '';
    final desc = (v['description'] as String?)?.trim() ?? '';
    final words = cur != 'IQD' && fc > 0 ? ArabicWords.money(fc, currency: cur) : ArabicWords.money(amount);

    // 🎨 لون كل نوع (قبض/إيراد أخضر، صرف/مصروف أحمر داكن، تحويل أزرق، قيد بنفسجي)
    final accent = switch (type) {
      'receipt' || 'income' => const PdfColor.fromInt(0xFF0F766E),
      'payment' || 'expense' => const PdfColor.fromInt(0xFF9F1239),
      'transfer' => const PdfColor.fromInt(0xFF1D4ED8),
      'compound' => const PdfColor.fromInt(0xFF6D28D9),
      _ => const PdfColor.fromInt(0xFF0F3460),
    };
    // خلفية فاتحة من لون النوع (مزج مع الأبيض — بلا شفافية لتطابق الطباعة والشاشة)
    PdfColor mix(PdfColor c, double k) => PdfColor(1 - (1 - c.red) * k, 1 - (1 - c.green) * k, 1 - (1 - c.blue) * k);
    final tint = mix(accent, 0.08);
    const ink = PdfColor.fromInt(0xFF0F172A);
    const muted = PdfColor.fromInt(0xFF64748B);
    const line = PdfColor.fromInt(0xFFCBD5E1);

    // من/إلى حسب نوع السند
    final (String partyLabel, String party) = switch (type) {
      'receipt' => ('استلمنا من', '${v['account_name'] ?? ''}'),
      'income' => ('إيراد من حساب', '${v['account_name'] ?? ''}'),
      'payment' => ('صرفنا إلى', '${v['account_name'] ?? ''}'),
      'expense' => ('مصروف على حساب', '${v['account_name'] ?? ''}'),
      'transfer' => ('تحويل', 'من «${v['box_name'] ?? ''}» إلى «${v['to_box_name'] ?? ''}»'),
      'opening' => ('رصيد افتتاحي', '${v['box_name'] ?? ''}'),
      _ => ('الحساب', '${v['account_name'] ?? ''}'),
    };

    pw.TextStyle st(double s, {PdfColor color = ink, bool bold = false}) =>
        pw.TextStyle(font: bold ? fb : f, fontSize: s, color: color, fontWeight: bold ? pw.FontWeight.bold : null);

    pw.Widget field(String k, String val, {int flex = 1}) => pw.Expanded(
          flex: flex,
          child: pw.Container(
            padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: line, width: 0.6))),
            child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
              pw.Text('$k: ', style: st(9.5, color: muted)),
              pw.Expanded(child: pw.Text(val.isEmpty ? '—' : val, style: st(11.5, bold: true), maxLines: 2)),
            ]),
          ),
        );

    final linesTable = lines.isEmpty
        ? pw.SizedBox()
        : pw.TableHelper.fromTextArray(
            // ↔️ «الرمز» أقصى اليمين
            headers: PdfRtl.row(['الرمز', 'الحساب', 'مدين', 'دائن', 'البيان']),
            data: PdfRtl.rows([
              for (final l in lines)
                [
                  '${l['code']}',
                  '${l['name']}',
                  d0(l['debit']) > 0 ? fmtMoney(d0(l['debit'])) : '',
                  d0(l['credit']) > 0 ? fmtMoney(d0(l['credit'])) : '',
                  '${l['memo'] ?? ''}${l['currency'] != null && l['currency'] != 'IQD' && d0(l['fc_amount']) > 0 ? ' (${fmtMoney(d0(l['fc_amount']))} ${l['currency']})' : ''}',
                ],
            ], 5),
            headerStyle: st(8.5, color: PdfColors.white, bold: true),
            headerDecoration: pw.BoxDecoration(color: accent),
            cellStyle: st(8.5),
            cellAlignment: pw.Alignment.centerRight,
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 2.5),
            oddRowDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFF8FAFC)),
            border: const pw.TableBorder(
              horizontalInside: pw.BorderSide(color: line, width: 0.4),
              bottom: pw.BorderSide(color: line, width: 0.6),
            ),
          );

    pw.Widget sign(String label) => pw.Column(children: [
          pw.SizedBox(height: 22),
          pw.Container(width: 120, height: 0.6, color: muted),
          pw.SizedBox(height: 3),
          pw.Text(label, style: st(9.5, color: muted)),
        ]);

    /// نسخة واحدة من السند. [compact]: نصف صفحة (أصل + نسخة على ورقة واحدة).
    pw.Widget copy(String copyLabel, {required bool compact}) => pw.Stack(children: [
          pw.Container(
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: line, width: 0.8),
              borderRadius: pw.BorderRadius.circular(10),
            ),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
              // ── الرأس ──
              pw.Container(
                padding: const pw.EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: pw.BoxDecoration(
                  color: tint,
                  borderRadius: const pw.BorderRadius.only(topLeft: pw.Radius.circular(9), topRight: pw.Radius.circular(9)),
                  border: pw.Border(bottom: pw.BorderSide(color: accent, width: 2)),
                ),
                child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
                  if (logo != null) ...[
                    pw.SizedBox(width: 46, height: 40, child: pw.Image(logo, fit: pw.BoxFit.contain)),
                    pw.SizedBox(width: 8),
                  ],
                  pw.Expanded(
                    child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                      pw.Text(shop, style: st(15, color: accent, bold: true)),
                      if (branch.isNotEmpty) pw.Text(branch, style: st(9, color: muted)),
                      if (phones.isNotEmpty) pw.Text(phones, style: st(8.5, color: muted), textDirection: pw.TextDirection.ltr),
                    ]),
                  ),
                  pw.Column(children: [
                    pw.Container(
                      padding: const pw.EdgeInsets.symmetric(horizontal: 18, vertical: 5),
                      decoration: pw.BoxDecoration(color: accent, borderRadius: pw.BorderRadius.circular(20)),
                      child: pw.Text(title, style: st(14, color: PdfColors.white, bold: true)),
                    ),
                    pw.SizedBox(height: 3),
                    pw.Text(copyLabel, style: st(8.5, color: muted)),
                  ]),
                  pw.SizedBox(width: 14),
                  pw.Container(
                    width: 120,
                    padding: const pw.EdgeInsets.all(6),
                    decoration: pw.BoxDecoration(
                      color: PdfColors.white,
                      border: pw.Border.all(color: line, width: 0.6),
                      borderRadius: pw.BorderRadius.circular(6),
                    ),
                    child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                      pw.Row(children: [
                        pw.Text('الرقم', style: st(8.5, color: muted)),
                        pw.Spacer(),
                        pw.Text(number, style: st(11, bold: true)),
                      ]),
                      pw.Row(children: [
                        pw.Text('التاريخ', style: st(8.5, color: muted)),
                        pw.Spacer(),
                        pw.Text(date, style: st(10, bold: true)),
                      ]),
                    ]),
                  ),
                ]),
              ),
              // ── المبلغ ──
              pw.Padding(
                padding: const pw.EdgeInsets.fromLTRB(12, 10, 12, 4),
                child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
                  pw.Container(
                    width: 170,
                    padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: pw.BoxDecoration(
                      border: pw.Border.all(color: accent, width: 1.2),
                      borderRadius: pw.BorderRadius.circular(8),
                    ),
                    child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                      pw.Text('المبلغ', style: st(8.5, color: muted)),
                      pw.Text(cur != 'IQD' && fc > 0 ? '${fmtMoney(fc)} $cur' : '${fmtMoney(amount)} د.ع',
                          style: st(17, color: accent, bold: true)),
                      if (cur != 'IQD' && fc > 0) pw.Text('= ${fmtMoney(amount)} د.ع', style: st(9, color: muted)),
                    ]),
                  ),
                  pw.SizedBox(width: 10),
                  pw.Expanded(
                    child: pw.Container(
                      padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: pw.BoxDecoration(color: tint, borderRadius: pw.BorderRadius.circular(8)),
                      alignment: pw.Alignment.centerRight,
                      child: pw.Text('فقط $words لا غير', style: st(11.5, bold: true)),
                    ),
                  ),
                ]),
              ),
              // ── البيانات ──
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(horizontal: 6),
                child: pw.Column(children: [
                  pw.Row(children: [
                    field(partyLabel, party, flex: 2),
                    if (v['box_name'] != null && type != 'transfer' && type != 'opening') field('الصندوق', '${v['box_name']}'),
                  ]),
                  if (desc.isNotEmpty || ref.isNotEmpty)
                    pw.Row(children: [
                      if (desc.isNotEmpty) field('وذلك عن', desc, flex: 2),
                      if (ref.isNotEmpty) field('المرجع', ref),
                    ]),
                ]),
              ),
              // ── القيد ──
              if (lines.isNotEmpty) ...[
                pw.Padding(
                  padding: const pw.EdgeInsets.fromLTRB(12, 8, 12, 3),
                  child: pw.Text('القيد المحاسبي', style: st(9, color: muted, bold: true)),
                ),
                pw.Padding(padding: const pw.EdgeInsets.symmetric(horizontal: 12), child: linesTable),
              ],
              pw.Spacer(),
              // ── التواقيع ──
              pw.Padding(
                padding: const pw.EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceAround, children: [
                  sign(type == 'payment' || type == 'expense' ? 'المستلم' : 'المسلِّم'),
                  sign('المحاسب'),
                  sign('المدير'),
                ]),
              ),
            ]),
          ),
          if (deleted)
            pw.Positioned(
              left: 0,
              top: 0,
              right: 0,
              bottom: 0,
              child: pw.Center(
                child: pw.Transform.rotate(
                  angle: 0.35,
                  child: pw.Opacity(
                    opacity: 0.18,
                    child: pw.Text('ملغى', style: st(90, color: PdfColors.red, bold: true)),
                  ),
                ),
              ),
            ),
        ]);

    // نصف صفحة × 2 (الأصل ونسخة الحسابات، مع خط قص) ما دام القيد قصيراً؛ وإلا صفحة كاملة
    final twoUp = lines.length <= 6;
    final doc = pw.Document(title: '$title $number');
    doc.addPage(pw.Page(
      pageFormat: PdfPageFormat.a4, // 📄 كل السندات A4
      margin: const pw.EdgeInsets.all(18),
      textDirection: pw.TextDirection.rtl,
      theme: pw.ThemeData.withFont(base: f, bold: fb),
      build: (ctx) => twoUp
          ? pw.Column(children: [
              pw.Expanded(child: copy('الأصل', compact: true)),
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 8),
                child: pw.Row(children: [
                  pw.Expanded(child: pw.Container(height: 0.6, color: line)),
                  pw.Padding(
                    padding: const pw.EdgeInsets.symmetric(horizontal: 6),
                    child: pw.Text('- - قص هنا - -', style: st(8, color: muted)),
                  ),
                  pw.Expanded(child: pw.Container(height: 0.6, color: line)),
                ]),
              ),
              pw.Expanded(child: copy('نسخة الحسابات', compact: true)),
            ])
          : copy('الأصل', compact: false),
    ));
    return doc.save();
  }
}
