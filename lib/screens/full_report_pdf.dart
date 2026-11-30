// lib/screens/full_report_pdf.dart
//
// 📄 «التقرير الشامل» كملف PDF — يرسم [FullReport] نفسه الذي تعرضه الشاشة، فلا يختلف
// رقم بين الشاشة والملف المرسل بالواتساب. عربي من اليمين (الجداول عبر [PdfRtl]).

import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../erp/report_export.dart';
import '../services/pdf_rtl.dart';
import '../services/reports/full_report.dart';
import '../services/settings_manager.dart';

class FullReportPdf {
  FullReportPdf._();

  static const _navy = PdfColor.fromInt(0xFF0F3460);
  static const _muted = PdfColor.fromInt(0xFF64748B);
  static const _line = PdfColor.fromInt(0xFFE2E8F0);
  static const _soft = PdfColor.fromInt(0xFFF3F6FA);

  static Future<Uint8List> build(FullReport r) async {
    final f = await ReportExport.font();
    final b = await ReportExport.boldFont();
    final settings = await SettingsManager.getAppSettings();
    final shop = settings.invoiceDesign.companyName.trim().isEmpty ? 'الناصر' : settings.invoiceDesign.companyName.trim();

    pw.TextStyle st(double size, {PdfColor color = PdfColors.black, bool bold = false}) =>
        pw.TextStyle(font: bold ? b : f, fontSize: size, color: color, lineSpacing: 2);

    pw.Widget table(FrTable t) {
      final w = t.headers.length;
      return pw.Padding(
        padding: const pw.EdgeInsets.only(top: 4, bottom: 8),
        child: pw.TableHelper.fromTextArray(
          headers: PdfRtl.row(t.headers),
          data: PdfRtl.rows(t.rows, w),
          headerStyle: st(9, color: PdfColors.white, bold: true),
          cellStyle: st(9),
          headerDecoration: const pw.BoxDecoration(color: _navy),
          oddRowDecoration: const pw.BoxDecoration(color: _soft),
          border: pw.TableBorder.all(color: _line, width: 0.5),
          cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 3),
          // العمود الأول (اسم) أعرض ومحاذى لليمين، والأرقام في الوسط
          columnWidths: PdfRtl.columns({0: const pw.FlexColumnWidth(2.6)}, w)
            ..addAll({for (var i = 0; i < w; i++) if (i != w - 1) i: const pw.FlexColumnWidth(1)}),
          cellAlignments: {for (var i = 0; i < w; i++) i: i == w - 1 ? pw.Alignment.centerRight : pw.Alignment.center},
          headerAlignments: {for (var i = 0; i < w; i++) i: i == w - 1 ? pw.Alignment.centerRight : pw.Alignment.center},
        ),
      );
    }

    pw.Widget block(FrBlock x) => switch (x) {
          FrText(:final text, :final muted) => pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 5),
              child: pw.Text(text, style: st(muted ? 9 : 10.5, color: muted ? _muted : PdfColors.black)),
            ),
          FrBullets(:final items) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              for (final i in items)
                pw.Padding(
                  padding: const pw.EdgeInsets.only(bottom: 4),
                  child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                    pw.Text('•  ', style: st(10.5, color: _navy)),
                    pw.Expanded(child: pw.Text(i, style: st(10.5))),
                  ]),
                ),
            ]),
          FrTable t => table(t),
          FrChecklist(:final items) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              for (final i in items)
                pw.Padding(
                  padding: const pw.EdgeInsets.only(bottom: 5),
                  child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                    pw.Container(
                      width: 9,
                      height: 9,
                      margin: const pw.EdgeInsets.only(top: 3, left: 6),
                      decoration: pw.BoxDecoration(border: pw.Border.all(color: _navy, width: 0.8)),
                    ),
                    pw.Expanded(child: pw.Text(i, style: st(10.5))),
                  ]),
                ),
            ]),
        };

    final doc = pw.Document(title: r.title, author: shop);
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(30, 26, 30, 26),
      textDirection: pw.TextDirection.rtl,
      theme: pw.ThemeData.withFont(base: f, bold: b),
      footer: (ctx) => pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
        pw.Text(shop, style: st(8, color: _muted)),
        pw.Text('صفحة ${ctx.pageNumber} من ${ctx.pagesCount}', style: st(8, color: _muted)),
      ]),
      build: (ctx) => [
        pw.Text(r.title, style: st(18, color: _navy, bold: true)),
        pw.SizedBox(height: 2),
        pw.Text('${r.period} · $shop', style: st(9.5, color: _muted)),
        pw.SizedBox(height: 10),
        pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(color: _soft, borderRadius: pw.BorderRadius.circular(6)),
          child: pw.Text(r.headline, style: st(11.5, bold: true)),
        ),
        if (r.kpis.isNotEmpty) ...[
          pw.SizedBox(height: 8),
          pw.Row(children: [
            for (final (label, value) in r.kpis)
              pw.Expanded(
                child: pw.Container(
                  margin: const pw.EdgeInsets.symmetric(horizontal: 2),
                  padding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                  decoration: pw.BoxDecoration(border: pw.Border.all(color: _line), borderRadius: pw.BorderRadius.circular(5)),
                  child: pw.Column(children: [
                    pw.Text(label, style: st(8, color: _muted)),
                    pw.Text(value, style: st(10.5, color: _navy, bold: true)),
                  ]),
                ),
              ),
          ]),
        ],
        for (final s in r.sections) ...[
          pw.SizedBox(height: 12),
          pw.Text(s.title, style: st(13.5, color: _navy, bold: true)),
          pw.Container(height: 1, color: _line, margin: const pw.EdgeInsets.only(top: 3, bottom: 6)),
          if (s.lead != null)
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 6),
              child: pw.Text(s.lead!, style: st(11, bold: true)),
            ),
          for (final x in s.blocks) block(x),
        ],
      ],
    ));
    return doc.save();
  }
}
