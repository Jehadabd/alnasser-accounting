// services/thermal_receipt_service.dart
// خدمة إنشاء وطباعة الإيصالات الحرارية باستخدام PDF للنص العربي

import 'package:flutter/foundation.dart' show debugPrint;
import '../invoice_designer/designed_rows.dart';
import '../invoice_designer/invoice_layout_store.dart';
import '../invoice_designer/invoice_print_data.dart';
import '../invoice_designer/layout_pdf_renderer.dart';
import 'dart:io';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'printing/printer_route.dart'; // 🖨️ إرسال حسب نوع الطابعة
import 'package:flutter/services.dart';
import 'package:alnaser/services/settings_manager.dart';
import 'package:intl/intl.dart';
import 'receipt_paper.dart';
import '../erp/warranty/item_warranty.dart'; // 🛡️ ضمان السطر

/// 🎨 بيانات الإيصال لتصميم من «مصمم الفاتورة»
InvoicePrintData designedReceiptData(ReceiptData r, PrintCompany company) {
  final d = InvoicePrintData.dateText(r.dateTime);
  return InvoicePrintData(
    company: company,
    fields: {
      'invoiceNo': r.invoiceId,
      'date': d,
      'time': InvoicePrintData.timeText(r.dateTime),
      'dateTime': '$d ${InvoicePrintData.timeText(r.dateTime)}',
      'customer': r.customerName ?? '',
      'paymentType': r.paymentType,
      'copy': r.isCopy ? 'نسخة' : '',
    },
    rows: [
      for (var i = 0; i < r.items.length; i++)
        {
          ...DesignedRows.simple(i, r.items[i].name, r.items[i].quantity, r.items[i].unit, r.items[i].price),
          // 🛡️ الضمان المثبَّت على السطر عند البيع
          for (final k in ItemWarranty.printColumns)
            k: ItemWarranty.cellText(k, spec: r.items[i].warrantySpec, end: r.items[i].warrantyEnd,
                    start: r.items[i].warrantyStart) ??
                '',
          InvoicePrintData.termsKey:
              (r.items[i].warrantyEnd ?? '').isEmpty ? '' : (r.items[i].warrantyTerms ?? ''),
        },
    ],
    totals: {
      'beforeDiscount': r.subtotal,
      'discount': r.discount,
      'afterDiscount': r.total,
      'net': r.total,
      'paid': r.paidAmount,
      'remaining': r.remainingAmount,
    },
    paymentType: r.paymentType,
  );
}

/// بيانات صنف في الإيصال
class ReceiptItem {
  final String name;
  final num quantity; // قد تكون كسرية (متر/كغم)
  final double price;
  final String? unit;

  /// 🛡️ الضمان المثبَّت على سطر الفاتورة المحفوظة (null = بلا ضمان)
  final String? warrantySpec;
  final String? warrantyStart;
  final String? warrantyEnd;
  final String? warrantyTerms;

  ReceiptItem({
    required this.name,
    required this.quantity,
    required this.price,
    this.unit,
    this.warrantySpec,
    this.warrantyStart,
    this.warrantyEnd,
    this.warrantyTerms,
  });

  double get total => price * quantity;
}

/// بيانات الإيصال الكاملة
class ReceiptData {
  final String invoiceId; // رقم الفاتورة المركّب للعرض
  final DateTime dateTime;
  final List<ReceiptItem> items;
  final double subtotal;
  final double discount;
  final double total;
  final double paidAmount;
  final String? customerName;
  final String paymentType;
  /// 🔁 إعادة طباعة: يُكتب «نسخة» تحت الرقم كما في أنظمة البيع العالمية
  final bool isCopy;

  ReceiptData({
    required this.invoiceId,
    required this.dateTime,
    required this.items,
    required this.subtotal,
    required this.discount,
    required this.total,
    required this.paidAmount,
    this.customerName,
    required this.paymentType,
    this.isCopy = false,
  });

  double get remainingAmount => (total - paidAmount).clamp(0, double.infinity);
}

/// خدمة الطباعة الحرارية
class ThermalReceiptService {
  static final ThermalReceiptService _instance = ThermalReceiptService._internal();
  factory ThermalReceiptService() => _instance;
  ThermalReceiptService._internal();

  pw.Font? _arabicFont;
  pw.MemoryImage? _logoImage;

  /// تحميل الخط العربي واللوجو
  Future<void> _loadAssets(String? logoPath) async {
    try {
      // تحميل الخط
      if (_arabicFont == null) {
        final fontData = await rootBundle.load('assets/fonts/Cairo-Regular.ttf');
        _arabicFont = pw.Font.ttf(fontData);
      }
      
      // تحميل اللوجو من الإعدادات أو الافتراضي
      if (logoPath != null && logoPath.isNotEmpty) {
        try {
          final file = File(logoPath);
          if (await file.exists()) {
            final bytes = await file.readAsBytes();
            _logoImage = pw.MemoryImage(bytes);
          }
        } catch (e) {
          debugPrint('تعذر تحميل اللوجو المخصص: $e');
        }
      }
      
      // استخدام اللوجو الافتراضي إذا لم يتم تحميل المخصص
      if (_logoImage == null) {
        try {
          final logoData = await rootBundle.load('assets/icon/alnasser.jpg');
          _logoImage = pw.MemoryImage(logoData.buffer.asUint8List());
        } catch (e) {
          debugPrint('تعذر تحميل اللوجو الافتراضي: $e');
        }
      }
    } catch (e) {
      debugPrint('خطأ في تحميل الأصول: $e');
    }
  }

  /// طباعة إيصال POS
  Future<bool> printReceipt(ReceiptData receipt) async {
    try {
      // جلب الطابعة الحرارية المحفوظة
      final printer = await SettingsManager.getPosThermalPrinter();
      if (printer == null) {
        debugPrint('🖨️ لم يتم تحديد طابعة حرارية');
        return false;
      }

      // جلب إعدادات الشركة من تصميم الفاتورة
      final settings = await SettingsManager.getAppSettings();
      final invoiceDesign = settings.invoiceDesign;
      
      // قراءة البيانات من تخصيص الفاتورة
      String companyName = invoiceDesign.companyName;
      // إزالة الفواصل الزائدة من اسم الشركة
      companyName = companyName.replaceAll('ـ', '');
      
      String phoneNumber = '';
      if (invoiceDesign.phoneNumbers.isNotEmpty) {
        phoneNumber = invoiceDesign.phoneNumbers.first;
      } else if (settings.phoneNumbers.isNotEmpty) {
        phoneNumber = settings.phoneNumbers.first;
      }
      
      String? logoPath = invoiceDesign.logoPath;

      // تحميل الأصول
      await _loadAssets(logoPath);

      // إنشاء PDF
      // 🎨 تصميم إيصال من «مصمم الفاتورة»؟ (وإلا الإيصال الأصلي)
      final designed = await InvoiceLayoutStore.activeFor(PrintTarget.posReceipt.key);
      final pdf = designed != null
          ? await (await LayoutPdfRenderer.render(
                  designed, designedReceiptData(receipt, await PrintCompany.load(settings))))
              .save()
          : await _buildReceiptPdf(receipt, companyName, phoneNumber);

      // طباعة على الطابعة المحددة حسب نوعها (نظام / Wi‑Fi / بلوتوث / USB) — والنتيجة الحقيقية
      final ok = await PrinterRoute.sendPdf(printer, pdf,
          name: 'فاتورة #${receipt.invoiceId}', paperMm: await ReceiptPaper.get());
      debugPrint(ok
          ? '🖨️ طُبع الإيصال - فاتورة #${receipt.invoiceId}'
          : '❌ لم يُطبع الإيصال - فاتورة #${receipt.invoiceId}: ${PrinterRoute.lastError}');
      return ok;
      
    } catch (e) {
      debugPrint('❌ خطأ في طباعة الإيصال: $e');
      return false;
    }
  }

  /// إنشاء PDF للإيصال
  Future<Uint8List> _buildReceiptPdf(ReceiptData receipt, String companyName, String phoneNumber) async {
    // 🧻 عرض الورق من الإعدادات (80 أو 58 ملم): مساحة الطباعة الفعلية، ومعامل تصغير k
    //    لكل الخطوط والأعمدة كي يبقى الإيصال نفسه مقروءاً على 58 ملم.
    final paper = await ReceiptPaper.get();
    final receiptWidth = ReceiptPaper.printableMm(paper) * PdfPageFormat.mm;
    final k = ReceiptPaper.scale(paper);
    
    final pdf = pw.Document();

    final baseStyle = pw.TextStyle(
      font: _arabicFont,
      fontSize: 9 * k, // تصغير الخط ليناسب 58mm
    );
    
    final boldStyle = pw.TextStyle(
      font: _arabicFont,
      fontSize: 10 * k,
      fontWeight: pw.FontWeight.bold,
    );
    
    final titleStyle = pw.TextStyle(
      font: _arabicFont,
      fontSize: 12 * k,
      fontWeight: pw.FontWeight.bold,
    );

    final smallStyle = pw.TextStyle(
      font: _arabicFont,
      fontSize: 8 * k,
    );
    
    final tableHeaderStyle = pw.TextStyle(
      font: _arabicFont,
      fontSize: 9 * k,
      fontWeight: pw.FontWeight.bold,
    );

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat(receiptWidth, double.infinity, marginAll: 0.5), // هوامش شبه معدومة (0.5mm)
        textDirection: pw.TextDirection.rtl,
        build: (context) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: [
              // ═══════════════════════════════════════════════════════════
              // رأس الإيصال - اللوجو واسم الشركة ورقم الهاتف
              // ═══════════════════════════════════════════════════════════
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.end,
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  // اسم الشركة ورقم الهاتف (يمين)
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.end,
                      children: [
                        pw.Text(companyName.isNotEmpty ? companyName : 'الناصر', 
                          style: titleStyle, 
                          textAlign: pw.TextAlign.right,
                          textDirection: pw.TextDirection.rtl,
                        ),
                        if (phoneNumber.isNotEmpty)
                          pw.Text(phoneNumber, style: baseStyle, textAlign: pw.TextAlign.right),
                      ],
                    ),
                  ),
                  pw.SizedBox(width: 5 * k),
                  // اللوجو (يسار)
                  if (_logoImage != null)
                    pw.Container(
                      width: 55 * k, // تكبير عرض اللوجو
                      height: 55 * k,
                      child: pw.Image(_logoImage!),
                    ),
                ],
              ),
              pw.SizedBox(height: 5 * k),
              pw.Divider(thickness: 1),
              pw.SizedBox(height: 2 * k),
              
              // ═══════════════════════════════════════════════════════════
              // رقم الفاتورة والتاريخ (كل واحد في سطر)
              // ═══════════════════════════════════════════════════════════
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start, // لضمان محاذاة العرض
                children: [
                  // رقم الفاتورة (يمين)
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, // لتوزيع المساحة
                    children: [
                      pw.Expanded(
                        child: pw.Text('فاتورة #${receipt.invoiceId}', 
                          style: boldStyle, 
                          textAlign: pw.TextAlign.right, 
                          textDirection: pw.TextDirection.rtl
                        ),
                      ),
                      if (receipt.isCopy)
                        pw.Text('نسخة', style: boldStyle, textDirection: pw.TextDirection.rtl),
                    ],
                  ),
                  pw.SizedBox(height: 1 * k),
                  // التاريخ والوقت (يمين - تحت رقم الفاتورة)
                  pw.Text(_formatDateTime(receipt.dateTime), 
                    style: smallStyle, 
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl
                  ),
                ],
              ),
              
              // اسم العميل (إذا وجد)
              if (receipt.customerName != null && receipt.customerName!.isNotEmpty)
                pw.Container(
                  alignment: pw.Alignment.centerRight,
                  child: pw.Text('العميل: ${receipt.customerName}', 
                    style: baseStyle, 
                    textDirection: pw.TextDirection.rtl),
                ),
              pw.SizedBox(height: 4 * k),
              pw.Divider(thickness: 1),
              pw.SizedBox(height: 2 * k),
              
              // ═══════════════════════════════════════════════════════════
              // رأس الجدول: الصنف | العدد | السعر (سعر القطعة)
              // ═══════════════════════════════════════════════════════════
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(vertical: 2),
                decoration: const pw.BoxDecoration(
                  border: pw.Border(bottom: pw.BorderSide(width: 0.5)),
                ),
                child: pw.Row(
                  children: [
                    pw.Expanded(
                      flex: 4,
                      child: pw.Text('الصنف', style: tableHeaderStyle, textAlign: pw.TextAlign.right, textDirection: pw.TextDirection.rtl),
                    ),
                    pw.SizedBox(
                      width: 25 * k,
                      child: pw.Text('عدد', style: tableHeaderStyle, textAlign: pw.TextAlign.center),
                    ),
                    pw.SizedBox(
                      width: 45 * k, // زيادة العرض قليلاً للأرقام الكبيرة
                      child: pw.Text('سعر', style: tableHeaderStyle, textAlign: pw.TextAlign.center),
                    ),
                  ],
                ),
              ),
              
              // ═══════════════════════════════════════════════════════════
              // صفوف الأصناف
              // ═══════════════════════════════════════════════════════════
              ...receipt.items.map((item) => pw.Container(
                padding: const pw.EdgeInsets.symmetric(vertical: 2),
                child: pw.Row(
                  children: [
                    pw.Expanded(
                      flex: 4,
                      child: pw.Text(item.name, 
                        style: baseStyle, 
                        textAlign: pw.TextAlign.right,
                        textDirection: pw.TextDirection.rtl,
                        maxLines: 2,
                        overflow: pw.TextOverflow.clip,
                      ),
                    ),
                    pw.SizedBox(
                      width: 25 * k,
                      child: pw.Text(_formatNumber(item.quantity.toDouble()), style: baseStyle, textAlign: pw.TextAlign.center),
                    ),
                    pw.SizedBox(
                      width: 45 * k,
                      // عرض سعر القطعة الواحدة كما طلب المستخدم
                      child: pw.Text(_formatNumber(item.price), style: baseStyle, textAlign: pw.TextAlign.center),
                    ),
                  ],
                ),
              )),
              // 🛡️ أسطر الضمان: تحت الأصناف مرة واحدة لكل مادة لها ضمان
              ...{
                for (final item in receipt.items)
                  if ((item.warrantyEnd ?? '').isNotEmpty)
                    '${item.name}: ضمان ${ItemWarranty.cellText(ItemWarranty.colPeriod, spec: item.warrantySpec, end: item.warrantyEnd)} '
                        'حتى ${ItemWarranty.show(item.warrantyEnd)}',
              }.map((t) => pw.Text(t,
                  style: baseStyle.copyWith(fontSize: (baseStyle.fontSize ?? 10) * 0.85),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl)),
              // 🛡️ شروط الضمان كما ثُبِّتت على سطور الفاتورة
              if (ItemWarranty.termsNote([
                for (final item in receipt.items)
                  if ((item.warrantyEnd ?? '').isNotEmpty) (item.name, item.warrantyTerms)
              ]).isNotEmpty)
                pw.Text(
                    'شروط الضمان:\n${ItemWarranty.termsNote([
                          for (final item in receipt.items)
                            if ((item.warrantyEnd ?? '').isNotEmpty) (item.name, item.warrantyTerms)
                        ])}',
                    style: baseStyle.copyWith(fontSize: (baseStyle.fontSize ?? 10) * 0.8),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl),
              
              pw.Divider(thickness: 1),
              pw.SizedBox(height: 2 * k),
              
              // ═══════════════════════════════════════════════════════════
              // المجاميع (محاذاة التسميات تحت عمود الصنف - يمين)
              // ═══════════════════════════════════════════════════════════
              // الإجمالي قبل الخصم
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                   // التسمية (يمين)
                  pw.Text('الإجمالي قبل الخصم:', style: baseStyle, textDirection: pw.TextDirection.rtl),
                  // القيمة (يسار)
                  pw.Text(_formatNumber(receipt.subtotal), style: baseStyle),
                ],
              ),
              
              // الخصم
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('الخصم:', style: baseStyle, textDirection: pw.TextDirection.rtl),
                  pw.Text(_formatNumber(receipt.discount), style: baseStyle),
                ],
              ),
              
              // الإجمالي النهائي
              pw.SizedBox(height: 4 * k),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(vertical: 2),
                decoration: const pw.BoxDecoration(
                  color: PdfColors.grey200,
                ),
                child: pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text('الإجمالي:', style: boldStyle, textDirection: pw.TextDirection.rtl),
                    pw.Text(_formatNumber(receipt.total), style: pw.TextStyle(font: _arabicFont, fontSize: 13 * k, fontWeight: pw.FontWeight.bold)),
                  ],
                ),
              ),
              
              // المدفوع والمتبقي (للدين)
              if (receipt.paymentType == 'دين' && receipt.remainingAmount > 0) ...[
                pw.SizedBox(height: 2 * k),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(_formatNumber(receipt.paidAmount), style: baseStyle),
                    pw.Text('المدفوع:', style: baseStyle, textDirection: pw.TextDirection.rtl),
                  ],
                ),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(_formatNumber(receipt.remainingAmount), style: boldStyle),
                    pw.Text('المتبقي:', style: boldStyle, textDirection: pw.TextDirection.rtl),
                  ],
                ),
              ],
              
              pw.Divider(thickness: 1),
              pw.SizedBox(height: 10 * k),
              
              // ═══════════════════════════════════════════════════════════
              // ذيل الإيصال
              // ═══════════════════════════════════════════════════════════
              pw.Center(child: pw.Text('شكراً لتعاملكم معنا', style: smallStyle, textDirection: pw.TextDirection.rtl)),
              pw.SizedBox(height: 2 * k),
              pw.Center(child: pw.Text('تطبيق الناصر', style: boldStyle, textDirection: pw.TextDirection.rtl)),
              pw.SizedBox(height: 20 * k), // مسافة للقطع
            ],
          );
        },
      ),
    );

    return pdf.save();
  }

  /// تنسيق الرقم (فواصل الآلاف + بدون أصفار عشرية زائدة)
  String _formatNumber(double value) {
    // تنسيق مع فواصل الآلاف
    final formatter = NumberFormat("#,##0.##", "en_US");
    return formatter.format(value);
  }

  /// تنسيق التاريخ والوقت
  String _formatDateTime(DateTime dt) {
    return '${dt.year}/${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')} '
           '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  /// طباعة إيصال تجريبي
  Future<bool> printTestReceipt() async {
    final testReceipt = ReceiptData(
      invoiceId: '0',
      dateTime: DateTime.now(),
      items: [
        ReceiptItem(name: 'منتج تجريبي للاختبار', quantity: 2, price: 50.0),
        ReceiptItem(name: 'منتج آخر', quantity: 1, price: 100.0),
      ],
      subtotal: 200.0,
      discount: 20.0,
      total: 180.0,
      paidAmount: 180.0,
      paymentType: 'نقد',
    );
    
    return await printReceipt(testReceipt);
  }
}
