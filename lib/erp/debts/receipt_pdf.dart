// lib/erp/debts/receipt_pdf.dart
//
// 🖨️ طباعة وصل القبض بالمبلغ كتابةً (التفقيط).

import '../../services/pdf_rtl.dart'; // ↔️
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../accounting/screens/acc_ui.dart';
import '../../services/settings_manager.dart';
import '../../services/logo_service.dart'; // 🖼️ شعار المحل
import '../../services/printed_vouchers.dart' show PrintStamp; // 🧾 رمز التحقق
import '../../services/voucher_print.dart'; // 🧾 تصميم سند القبض
import '../arabic_words.dart';
import '../erp_common.dart';
import '../report_export.dart';

class ReceiptPdf {
  ReceiptPdf._();

  static Future<Uint8List> build({
    required String title,
    required int number,
    required DateTime date,
    required String boxName,
    required String currency,
    required double fxRate,
    required List<Map<String, Object?>> lines, // customer_name, amount, discount, fc_amount, balance_before, balance_after
    String? docNo,
    String? notes,
    double commission = 0,
    String? recordedBy, // 👤 من سجّل الوصل (المحاسب) — بلا قيمة: المستخدم الحالي (وقت الإنشاء)
    PrintStamp? stamp, // 🔐 رمز التحقق ورقم النسخة (سجل السندات المطبوعة)
  }) async {
    // 💵 مبالغ الدينار تُطبع أرقاماً صحيحة: تسديدٌ صفّى كسراً قديماً في رصيد العميل
    //    (1,250.2 مثلاً) يظهر 1,250 — كما في سجل العميل. المخزَّن لا يتغير.
    lines = [
      for (final l in lines)
        {
          ...l,
          for (final k in const ['amount', 'discount', 'balance_before', 'balance_after'])
            if (l[k] is num) k: (l[k] as num).toDouble().roundToDouble(),
        },
    ];
    // 🎨 تصميم «سند قبض» من مصمم السندات إن اختير؛ وإلا هذا الشكل كما هو
    try {
      final designed = await VoucherPrint.receiptPdf(
        number: number,
        date: date,
        lines: lines,
        boxName: boxName,
        docNo: docNo,
        notes: notes,
        recordedBy: recordedBy ?? currentUserName(),
        stamp: stamp,
      );
      if (designed != null) return designed;
    } catch (_) {}
    final f = await ReportExport.font();
    final settings = await SettingsManager.getAppSettings();
    final branch = settings.branchName.trim();
    final shopName = settings.invoiceDesign.companyName.trim().isEmpty ? 'الناصر' : settings.invoiceDesign.companyName.trim();
    pw.MemoryImage? logo; // 🖼️ شعار المحل في كل السندات
    try {
      logo = await LogoService.getLogoImage(appSettings: settings);
    } catch (_) {}
    final isBase = currency == 'IQD';
    final total = lines.fold<double>(0, (s, l) => s + d0(l['amount']));
    final totalFc = lines.fold<double>(0, (s, l) => s + d0(l['fc_amount']));
    final totalDisc = lines.fold<double>(0, (s, l) => s + d0(l['discount']));
    pw.Font fb;
    try {
      fb = await ReportExport.boldFont();
    } catch (_) {
      fb = f;
    }
    final phones = settings.invoiceDesign.phoneNumbers.where((x) => x.trim().isNotEmpty).take(2).join('  •  ');
    // 🎨 (p283) تصميم حديث: رأس بلون القبض، المبلغ بارز وكتابةً، جدول خفيف، تواقيع بخطوط،
    //    وأصل + نسخة على ورقة واحدة مع خط قص (حين تكفي المساحة).
    const accent = PdfColor.fromInt(0xFF0F766E);
    const tint = PdfColor.fromInt(0xFFEDF7F6);
    const ink = PdfColor.fromInt(0xFF0F172A);
    const muted = PdfColor.fromInt(0xFF64748B);
    const line = PdfColor.fromInt(0xFFCBD5E1);
    pw.TextStyle st(double size, {PdfColor color = ink, bool bold = false}) =>
        pw.TextStyle(font: bold ? fb : f, fontSize: size, color: color, fontWeight: bold ? pw.FontWeight.bold : null);
    final words = isBase ? ArabicWords.money(total) : ArabicWords.money(totalFc, currency: currency);
    final single = lines.length == 1 ? '${lines.first['customer_name'] ?? ''}' : '';

    pw.Widget sign(String label) => pw.Column(children: [
          pw.SizedBox(height: 20),
          pw.Container(width: 130, height: 0.6, color: muted),
          pw.SizedBox(height: 3),
          pw.Text(label, style: st(9.5, color: muted)),
        ]);

    pw.Widget table() => pw.TableHelper.fromTextArray(
          // ↔️ «العميل» أقصى اليمين
          headers: PdfRtl.row([
            'العميل',
            if (!isBase) 'المبلغ ($currency)',
            'المبلغ (دينار)',
            'الخصم',
            'الرصيد قبل',
            'الرصيد بعد',
          ]),
          data: PdfRtl.rows([
            for (final l in lines)
              [
                '${l['customer_name'] ?? ''}',
                if (!isBase) fmtMoney(d0(l['fc_amount'])),
                fmtMoney(d0(l['amount'])),
                d0(l['discount']) > 0 ? fmtMoney(d0(l['discount'])) : '—',
                l['balance_before'] == null ? '' : fmtMoney(d0(l['balance_before'])),
                l['balance_after'] == null ? '' : fmtMoney(d0(l['balance_after'])),
              ],
          ], isBase ? 5 : 6),
          headerStyle: st(9, color: PdfColors.white, bold: true),
          headerDecoration: const pw.BoxDecoration(color: accent),
          cellStyle: st(9.5),
          cellAlignment: pw.Alignment.centerRight,
          cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3),
          oddRowDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFF8FAFC)),
          border: const pw.TableBorder(
            horizontalInside: pw.BorderSide(color: line, width: 0.4),
            bottom: pw.BorderSide(color: line, width: 0.6),
          ),
        );

    pw.Widget copy(String copyLabel) => pw.Container(
          decoration: pw.BoxDecoration(border: pw.Border.all(color: line, width: 0.8), borderRadius: pw.BorderRadius.circular(10)),
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
            pw.Container(
              padding: const pw.EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: const pw.BoxDecoration(
                color: tint,
                borderRadius: pw.BorderRadius.only(topLeft: pw.Radius.circular(9), topRight: pw.Radius.circular(9)),
                border: pw.Border(bottom: pw.BorderSide(color: accent, width: 2)),
              ),
              child: pw.Row(children: [
                if (logo != null) ...[
                  pw.SizedBox(width: 46, height: 40, child: pw.Image(logo, fit: pw.BoxFit.contain)),
                  pw.SizedBox(width: 8),
                ],
                pw.Expanded(
                  child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                    pw.Text(shopName, style: st(15, color: accent, bold: true)),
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
                  width: 125,
                  padding: const pw.EdgeInsets.all(6),
                  decoration: pw.BoxDecoration(
                      color: PdfColors.white, border: pw.Border.all(color: line, width: 0.6), borderRadius: pw.BorderRadius.circular(6)),
                  child: pw.Column(children: [
                    pw.Row(children: [pw.Text('الرقم', style: st(8.5, color: muted)), pw.Spacer(), pw.Text('$number', style: st(11, bold: true))]),
                    pw.Row(children: [pw.Text('التاريخ', style: st(8.5, color: muted)), pw.Spacer(), pw.Text(fmtDate(date), style: st(10, bold: true))]),
                    if (docNo != null && docNo.isNotEmpty)
                      pw.Row(children: [pw.Text('المستند', style: st(8.5, color: muted)), pw.Spacer(), pw.Text(docNo, style: st(9.5))]),
                  ]),
                ),
              ]),
            ),
            pw.Padding(
              padding: const pw.EdgeInsets.fromLTRB(12, 10, 12, 6),
              child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
                pw.Container(
                  width: 175,
                  padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: pw.BoxDecoration(border: pw.Border.all(color: accent, width: 1.2), borderRadius: pw.BorderRadius.circular(8)),
                  child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                    pw.Text('المبلغ المستلم', style: st(8.5, color: muted)),
                    pw.Text(isBase ? '${fmtMoney(total)} د.ع' : '${fmtMoney(totalFc)} $currency', style: st(17, color: accent, bold: true)),
                    if (!isBase) pw.Text('= ${fmtMoney(total)} د.ع (سعر ${fmtMoney(fxRate)})', style: st(8.5, color: muted)),
                  ]),
                ),
                pw.SizedBox(width: 10),
                pw.Expanded(
                  child: pw.Container(
                    padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: pw.BoxDecoration(color: tint, borderRadius: pw.BorderRadius.circular(8)),
                    alignment: pw.Alignment.centerRight,
                    child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, mainAxisAlignment: pw.MainAxisAlignment.center, children: [
                      if (single.isNotEmpty) pw.Text('استلمنا من: $single', style: st(11.5, bold: true)),
                      pw.Text('فقط $words لا غير', style: st(10.5)),
                    ]),
                  ),
                ),
              ]),
            ),
            pw.Padding(padding: const pw.EdgeInsets.symmetric(horizontal: 12), child: table()),
            pw.Padding(
              padding: const pw.EdgeInsets.fromLTRB(12, 6, 12, 0),
              child: pw.Wrap(spacing: 18, runSpacing: 2, children: [
                pw.Text('الصندوق: $boxName', style: st(9.5, color: muted)),
                if (totalDisc > 0) pw.Text('الخصم: ${fmtMoney(totalDisc)}', style: st(9.5, color: muted)),
                if (commission > 0) pw.Text('عمولة التحصيل: ${fmtMoney(commission)}', style: st(9.5, color: muted)),
                if (notes != null && notes.isNotEmpty) pw.Text('البيان: $notes', style: st(9.5)),
              ]),
            ),
            pw.Spacer(),
            pw.Padding(
              padding: const pw.EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceAround, children: [
                sign('توقيع المستلم'),
                sign('توقيع المحاسب'),
              ]),
            ),
            if (stamp != null)
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: const pw.BoxDecoration(border: pw.Border(top: pw.BorderSide(color: line, width: 0.4))),
                child: pw.Text('رمز التحقق: ${stamp.line}', style: st(9, color: accent)),
              ),
          ]),
        );

    final twoUp = lines.length <= 4;
    final doc = pw.Document(title: '$title $number');
    doc.addPage(pw.Page(
      pageFormat: PdfPageFormat.a4, // 📄 كل السندات A4
      margin: const pw.EdgeInsets.all(18),
      textDirection: pw.TextDirection.rtl,
      theme: pw.ThemeData.withFont(base: f, bold: fb),
      build: (ctx) => twoUp
          ? pw.Column(children: [
              pw.Expanded(child: copy('نسخة العميل')),
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 8),
                child: pw.Row(children: [
                  pw.Expanded(child: pw.Container(height: 0.6, color: line)),
                  pw.Padding(padding: const pw.EdgeInsets.symmetric(horizontal: 6), child: pw.Text('- - قص هنا - -', style: st(8, color: muted))),
                  pw.Expanded(child: pw.Container(height: 0.6, color: line)),
                ]),
              ),
              pw.Expanded(child: copy('نسخة المحل')),
            ])
          : copy('الأصل'),
    ));
    return doc.save();
  }
}
