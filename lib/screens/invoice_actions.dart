// lib/screens/invoice_actions.dart
import '../services/save_lock.dart'; // 🔒 قفل الحفظ
import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb, Uint8List; // 🌐
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart' as pp;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/customer.dart';
import '../models/invoice.dart';
import '../models/invoice_adjustment.dart';
import '../models/invoice_item.dart';
import '../models/printer_device.dart';
import '../models/product.dart';
import '../models/invoice_input_data.dart'; // ✅ Added import
import '../services/database_service.dart';
import '../services/invoice_line_product.dart'; // 📦 مادة السطر للطباعة
import '../wa_messages/wa_auto_docs.dart'; // 🤖 الإرسال التلقائي للعملاء المختارين
import '../wa_messages/wa_doc_sender.dart'; // 📨 إرسال عبر واتساب
import '../services/credit_limit_guard.dart'; // 🚫 سقف الدين
import '../services/database/business/customer_name_rule.dart'; // 🔤 الاسم بلا مسافات
import '../services/disk_space/disk_space_guard.dart'; // 💽 حماية امتلاء القرص
import '../services/invoice_safety/debt_to_cash_confirm.dart'; // 🛑 تأكيد التحويل إلى نقد
import '../services/invoice_safety/iqd_normalize.dart';
import '../services/invoice_safety/line_math_check.dart'; // 🚨 مبلغ السطر = الكمية × السعر
// import '../services/drive_service.dart'; // Removed
import '../erp/report_export.dart'; // 📤 المشاركة الموحّدة
import '../erp/sales/invoice_extras.dart' show InvoiceExtrasService; // 🏷️ المندوب
import '../erp/sales/invoice_official.dart'; // 🧾 البيانات الرسمية
import '../erp/delivery/invoice_delivery_flow.dart'; // 🚚 التوصيل
import '../erp/delivery/invoice_delivery_section.dart';
import '../services/printed_invoice_pdf.dart'; // 🖨️ التصميم الأصلي الموحّد (طباعة + تيليجرام)
import '../erp/sales/roll_invoice_pdf.dart'; // 🧾 طباعة 80mm
import '../invoice_designer/designed_rows.dart'; // 🎨 مصمم الفاتورة
import '../invoice_designer/invoice_layout_store.dart';
import '../invoice_designer/invoice_print_data.dart';
import '../invoice_designer/layout_pdf_renderer.dart';
import '../services/printing_service.dart';
import '../services/printing/printer_route.dart'; // 🖨️ طابعة حرارية شبكية
import '../services/receipt_paper.dart';
import '../services/settings_manager.dart';
import '../services/auth_service.dart'; // 👤 User authentication
import '../org/warehouse_scope.dart'; // 🔐 نطاق الموظف
import '../services/debt_reminders.dart'; // 📅
import '../services/product_codes.dart'; // 🏷️ رمز المادة
import '../services/logo_service.dart'; // 🖼️ Custom logo loading
import 'create_invoice_screen.dart';
import '../controllers/invoice_controller.dart';
import '../services/voucher_print.dart'; // 🧾 سندات التعديل بالقلم ومصمم السندات
import '../erp/control/approval_gate.dart'; // ✅ موافقة المدير قبل العمليات الحساسة
import '../erp/control/control_common.dart' show currentIsAdmin;
import '../erp/control/discount_limit.dart'; // 🏷️ أقصى خصم للموظف
import '../erp/control/print_audit.dart'; // 🖨️ تتبّع طباعة الفواتير
import '../services/invoice_edit_voucher.dart'; // 🧾 سند مرتجع/إضافة للفاتورة النقدية
import '../services/invoice_staff_service.dart'; // 👷 المجهز والمحاسب
import '../services/invoice_print_debt.dart'; // 🧾 «الدين السابق» على المطبوع
import '../services/firebase_sync/invoice_sync_service.dart'; // ⚡ رفع فوري بعد الحفظ
import '../services/firebase_sync/firebase_sync_helper.dart';
import '../owner/owner_access.dart';
import '../owner/founder_service.dart';
import '../erp/stock_reservations.dart'; // 📦 فحص الرصيد النهائي عند الحفظ

/// واجهة تحدد المتغيرات المطلوبة للتعامل مع الفواتير
abstract class InvoiceActionsInterface {
  /// 🔒 اسم العميل محجوز لهذا الجهاز؟ null = نعم، وإلا رسالة المنع
  Future<String?> verifyCustomerClaimBeforeSave();

  bool get isSaving;
  set isSaving(bool value);
  
  GlobalKey<FormState> get formKey;
  
  Invoice? get invoiceToManage;
  set invoiceToManage(Invoice? value);
  
  TextEditingController get customerNameController;
  TextEditingController get customerPhoneController;
  TextEditingController get customerAddressController;
  TextEditingController get installerNameController;

  /// 👷 المجهز والمحاسب (من «المزيد»)
  TextEditingController get preparerController;
  TextEditingController get accountantController;

  /// 🏷️ مندوب المبيعات (من «المزيد») — تُحسب عمولته وتُرحَّل
  int? get invoiceSellerId;

  /// 🧾 البيانات الرسمية (من «المزيد») — تُحفظ مع الفاتورة وتُطبع إن مُلئت
  InvoiceOfficial get invoiceOfficial;

  /// 🚚 «التوصيل» (من «المزيد») — يُسجَّل الطلب بعد الحفظ ويُعرض إرساله للوسيط
  InvoiceDeliveryDraft get deliveryDraft;

  /// 👷 نقاط المؤسس لكل 100,000 لهذه الفاتورة
  double get founderPointsRate;
  TextEditingController get paidAmountController;
  TextEditingController get loadingFeeController;
  

  
  List<InvoiceItem> get invoiceItems;
  
  double get discount;
  set discount(double value);
  
  String get paymentType;
  set paymentType(String value);
  
  DateTime get selectedDate;
  set selectedDate(DateTime value);
  
  DatabaseService get db;
  
  bool get isViewOnly;
  set isViewOnly(bool value);
  
  bool get savedOrSuspended;
  set savedOrSuspended(bool value);
  
  bool get hasUnsavedChanges;
  set hasUnsavedChanges(bool value);
  
  PrinterDevice? get selectedPrinter;
  set selectedPrinter(PrinterDevice? value);
  
  PrintingService get printingService;
  
  FlutterSecureStorage get storage;
}

/// Mixin للتعامل مع عمليات الفواتير
mixin InvoiceActionsMixin on State<CreateInvoiceScreen> implements InvoiceActionsInterface {
  /// 📦 بعد حفظ ناجح (صارت الأسطر مطروحة من الرصيد): الشاشة تحرّر حجزها المؤقت.
  void onInvoicePersisted() {}

// الدوال المساعدة التي تم نقلها
  String formatNumber(num value, {bool forceDecimal = false}) {
    final formatter = NumberFormat('#,##0.##', 'en_US');
    return formatter.format(value);
  }


  bool _isInvoiceItemComplete(InvoiceItem item) {
    // التحقق من أن الكمية موجودة وأكبر من صفر
    final hasValidQuantity = (item.quantityIndividual != null && item.quantityIndividual! > 0) ||
                             (item.quantityLargeUnit != null && item.quantityLargeUnit! > 0);
    return (item.productName.isNotEmpty &&
        hasValidQuantity &&
        (item.appliedPrice > 0 || item.isGift) && // 🎁 الهدية سعرها صفر
        (item.itemTotal > 0 || item.isGift) &&
        (item.saleType != null && item.saleType!.isNotEmpty));
  }
  
  // Methods moved to InvoiceController

  /// 🖨️ طباعة مباشرة على ويندوز بلا نافذة: طابعة الإعدادات (الفواتير A4، أو الكاشير
  /// لـ 80 ملم) إن كانت طابعة ويندوز، وإلا طابعة ويندوز الافتراضية. false = لم تُطبع.
  Future<bool> _printDirectWindows(Uint8List bytes, String docName, {required bool roll}) async {
    Printer? printer;
    try {
      final target = roll
          ? await SettingsManager.getPosThermalPrinter()
          : await SettingsManager.getInvoicePrinter();
      if (target != null && target.connectionType == PrinterConnectionType.system) {
        final url = target.address.trim().isNotEmpty ? target.address : target.name;
        printer = Printer(url: url, name: target.name);
      } else if (roll &&
          target != null &&
          (target.connectionType == PrinterConnectionType.wifi || target.connectionType == PrinterConnectionType.network)) {
        // 🧾 إيصال 80/58 ملم إلى طابعة حرارية شبكية (ESC/POS على 9100)
        final ok = await PrinterRoute.sendPdf(target, bytes, name: docName, paperMm: await ReceiptPaper.get());
        if (ok && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('أُرسل الإيصال إلى الطابعة «${target.name}»')),
          );
        }
        return ok;
      } else {
        for (final pr in await Printing.listPrinters()) {
          if (pr.isDefault) {
            printer = pr;
            break;
          }
        }
      }
    } catch (e) {
      debugPrint('⚠️ اختيار الطابعة: $e');
    }
    if (printer == null) return false;
    var ok = false;
    try {
      ok = await Printing.directPrintPdf(printer: printer, onLayout: (_) async => bytes, name: docName);
    } catch (e) {
      debugPrint('⚠️ الطباعة المباشرة: $e');
    }
    if (ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('أُرسلت الفاتورة إلى الطابعة «${printer.name}»')),
      );
    }
    return ok;
  }

  Future<String> saveInvoicePdf(
      pw.Document pdf, String customerName, DateTime invoiceDate, {Uint8List? bytes}) async {
    try {
      final safeCustomerName =
          customerName.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '');
      final formattedDate = DateFormat('yyyy-MM-dd').format(invoiceDate);
      final fileName = '${safeCustomerName}_$formattedDate.pdf';

      final String? userProfile = Platform.environment['USERPROFILE'];
      if (userProfile == null) {
        throw Exception('Could not find user profile directory.');
      }
      final directory = Directory(p.join(userProfile, 'Documents', 'invoices'));

      if (!await directory.exists()) {
        await directory.create(recursive: true);
      }
      final filePath = p.join(directory.path, fileName);
      final file = File(filePath);
      await file.writeAsBytes(bytes ?? await pdf.save());
      return filePath;
    } catch (e) {
      debugPrint('Error saving PDF: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('حدث خطأ أثناء حفظ ملف PDF: $e')),
        );
      }
      rethrow;
    }
  }

  Future<String> saveInvoicePdfToTemp(
      pw.Document pdf, String customerName, DateTime invoiceDate) async {
    final safeCustomerName =
        customerName.replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), '');
    final formattedDate = DateFormat('yyyy-MM-dd').format(invoiceDate);
    final fileName = '${safeCustomerName}_$formattedDate.pdf';
    final dir = await pp.getTemporaryDirectory();
    final folder = Directory(p.join(dir.path, 'invoices_share_cache'));
    if (!await folder.exists()) {
      await folder.create(recursive: true);
    }
    final filePath = p.join(folder.path, fileName);
    final file = File(filePath);
    await file.writeAsBytes(await pdf.save(), flush: true);
    return filePath;
  }


// ============================================
// 1. دالة حفظ الفاتورة (saveInvoice)
// ============================================
  // ============================================
  // 1. دالة حفظ الفاتورة (saveInvoice) - Refactored to use InvoiceController
  // ============================================
  // 🔒 لا يُنفَّذ مرتين مهما كانت سرعة الضغط (القفل قبل أي انتظار)
  Future<Invoice?> saveInvoice({bool printAfterSave = false}) async =>
      await SaveLock.run<Invoice?>(() => _saveInvoiceUnlocked(printAfterSave: printAfterSave), message: 'جارٍ حفظ الفاتورة…');
  Future<Invoice?> _saveInvoiceUnlocked({bool printAfterSave = false}) async {
    if (isSaving) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('جاري الحفظ بالفعل...'),
        backgroundColor: Colors.orange,
      ));
      return null;
    }

    if (!formKey.currentState!.validate()) return null;

    final controller = InvoiceController(db: db, storage: storage);

    // 💵 الفاتورة النقدية الجديدة: المسدد هو الصافي الذي تعرضه الشاشة، لا نص الحقل المخفي
    //    (كان فارغاً في فاتورة الطلب فيُرفض الحفظ حتى يُبدَّل نوع الدفع إلى دين ثم نقد)
    final double loadingFeeValue = double.tryParse(loadingFeeController.text.replaceAll(',', '')) ?? 0.0;
    final double enteredPaid = double.tryParse(paidAmountController.text.replaceAll(',', '')) ?? 0.0;
    final double paidValue = paymentType == 'نقد' && invoiceToManage == null
        ? InvoiceController.cashDue(invoiceItems, loadingFee: loadingFeeValue, discount: discount)
        : enteredPaid;

    // 💵 المبالغ كما ستُحفظ: دنانير صحيحة، والنصف لصالح المحل
    final inputData = IqdNormalize.invoiceInput(InvoiceInputData(
      invoiceToManage: invoiceToManage,
      customerName: customerNameController.text,
      customerPhone: customerPhoneController.text,
      customerAddress: customerAddressController.text,
      installerName: installerNameController.text.trim(),
      // غير المالك لا يرى حقل المؤسس: يبقى ما في الفاتورة كما هو
      pointsRate: OwnerAccess.enabled ? founderPointsRate : (invoiceToManage?.pointsRate ?? 0.0),
      paidAmount: paidValue,
      loadingFee: loadingFeeValue,
      discount: discount,
      paymentType: paymentType,
      selectedDate: selectedDate,
      invoiceItems: invoiceItems,
    ));

    // 1. Validation
    final validation = controller.validateInvoiceData(inputData);
    if (!validation.isValid) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('خطأ في البيانات: ${validation.errorMessage}'),
        backgroundColor: Colors.red,
      ));
      return null;
    }

    // 1.ج 🚚 فاتورة توصيل عبر الوسيط تُحفظ «دين» (المال مع المندوب لا في الصندوق)
    final deliveryBlock = deliveryDraft.saveBlocker(paymentType: paymentType);
    if (deliveryBlock != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(deliveryBlock),
        backgroundColor: Colors.red,
        duration: const Duration(seconds: 8),
      ));
      return null;
    }

    // 1.ب 🏷️ أقصى خصم للموظف (يحدده المدير) — حارس أخير عند الحفظ، أياً كان مصدر الخصم
    if (inputData.discount > 0 && !await currentIsAdmin()) {
      final pct = await InvoiceDiscountLimit.load().catchError((_) => InvoiceDiscountLimit.defaultPct);
      final goods = inputData.invoiceItems
          .where((it) => it.productName.trim().isNotEmpty && it.soldQuantity > 0)
          .fold<double>(0, (s, it) => s + it.itemTotal);
      final cap = InvoiceDiscountLimit.maxDiscount(goodsTotal: goods, pct: pct, isAdmin: false);
      if (inputData.discount > cap + 0.5) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('الخصم ${NumberFormat('#,##0', 'en_US').format(inputData.discount)} أكبر من المسموح لك '
                '(${pct.toStringAsFixed(pct % 1 == 0 ? 0 : 1)}% = ${NumberFormat('#,##0', 'en_US').format(cap)}) — لم تُحفظ الفاتورة'),
            backgroundColor: Colors.red,
          ));
        }
        return null;
      }
    }

    // 1.أ 🚨 مبلغ كل سطر = الكمية × السعر (منقول من التطبيق القديم): خلل في الشاشة
    //      لا يُحفظ بصمت
    {
      final mismatch = LineMathCheck.firstMismatch(inputData.invoiceItems);
      if (mismatch != null) {
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('⚠️ خلل حسابي في صنف', style: TextStyle(color: Colors.red)),
              content: Text(mismatch, style: const TextStyle(height: 1.6)),
              actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('حسناً'))],
            ),
          );
        }
        return null;
      }
    }

    // 2. Debt Validation
    final debtValidation = await controller.validateDebtChangeWontCauseNegativeBalance(inputData);
    if (!debtValidation.isValid) {
      if (mounted) {
        showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('⚠️ تحذير مالي', style: TextStyle(color: Colors.red)),
            content: Text(debtValidation.errorMessage ?? ''),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('حسناً'),
              ),
            ],
          ),
        );
      }
      return null;
    }

    // 🛑 تحويل فاتورة لها دين في السجل إلى نقد: تأكيد صريح، وتحذير إن وُجد وصل قبض
    //    بالمبلغ نفسه (يُطرح المبلغ مرتين) — منقول من التطبيق القديم
    if (!inputData.isNewInvoice) {
      if (!mounted) return null;
      if (!await DebtToCashConfirm.ask(context, inputData.invoiceToManage, inputData.paymentType)) {
        return null;
      }
    }

    // 🚫 سقف الدين: فاتورة آجلة جديدة، أو زيادة دين فاتورة عند تعديلها (الفرق فقط)
    {
      final dbx = await db.database;
      final old = inputData.invoiceToManage;
      final sameName = old != null &&
          old.customerName.trim().replaceAll(' ', '') == inputData.customerName.trim().replaceAll(' ', '');
      final int? cid = (sameName && old.customerId != null)
          ? old.customerId
          : await CreditLimitGuard.customerIdByName(dbx, inputData.customerName);
      if (cid != null) {
        final complete = inputData.invoiceItems.where((it) =>
            it.productName.isNotEmpty &&
            ((it.quantityIndividual ?? 0) > 0 || (it.quantityLargeUnit ?? 0) > 0) &&
            (it.appliedPrice > 0 || it.isGift) &&
            (it.itemTotal > 0 || it.isGift) &&
            (it.saleType ?? '').isNotEmpty);
        final total =
            complete.fold<double>(0, (s, it) => s + it.itemTotal) + inputData.loadingFee - inputData.discount;
        final increase = await CreditLimitGuard.invoiceIncrease(
          dbx,
          customerId: cid,
          credit: inputData.paymentType != 'نقد',
          total: total,
          paid: inputData.paidAmount,
          editInvoiceId: sameName ? old.id : null,
        );
        if (!mounted) return null;
        final go = await CreditLimitGuard.enforce(
          context,
          customerId: cid,
          increase: increase,
          what: '${old == null ? 'فاتورة جديدة' : 'تعديل فاتورة'} — ${inputData.customerName.trim()}',
        );
        if (!go) return null;
      }
    }

    // ✅ موافقة المدير قبل الحفظ: تاريخ سابق، بيع تحت الكلفة، خصم أعلى من المسموح
    //    (المدير المسجّل لا يُسأل)
    {
      if (!mounted) return null;
      final old = inputData.invoiceToManage;
      final go = await ApprovalGate.checkInvoice(
        context,
        items: inputData.invoiceItems,
        discount: inputData.discount,
        selectedDate: inputData.selectedDate,
        originalDate: old?.invoiceDate,
        invoiceId: old?.id,
        customerName: inputData.customerName,
      );
      if (!go) return null;
    }

    // 🔐 الموظف المقيَّد بمخازن: مخزن هذا الجهاز يجب أن يكون من مخازنه
    {
      final block = await WarehouseScope.saleBlockReason();
      if (block != null) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(block), backgroundColor: Colors.red.shade700));
        }
        return null;
      }
    }

    // 💽 القرص شبه ممتلئ: لا محاولة كتابة (رسالة واضحة بدل خطأ تقني)
    {
      final full = await DiskSpaceGuard.blockSaveReason('الفاتورة');
      if (full != null) {
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('💽 القرص ممتلئ', style: TextStyle(color: Colors.red)),
              content: Text(full, style: const TextStyle(height: 1.6)),
              actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('حسناً'))],
            ),
          );
        }
        return null;
      }
    }

    // 📦 الفحص النهائي على الرصيد الفعلي لحظة الحفظ (الأول يحفظ يفوز): فاتورة أخرى أو
    //    جهاز آخر باع المادة بين الكتابة والحفظ ⇒ لا حفظ، ورسالة بالمادة والموجود الآن.
    //    عند التعديل تُحسب الزيادة على المحفوظ فقط. البيع بالسالب مسموح ⇒ لا فحص.
    {
      final allowNeg = (await SettingsManager.getAppSettings()).allowNegativeStock;
      final block = await StockReservations.commitBlockReason(
        inputData.invoiceItems.where(_isInvoiceItemComplete),
        editInvoiceId: inputData.isNewInvoice ? null : inputData.invoiceToManage?.id,
        allowNegative: allowNeg,
      );
      if (block != null) {
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              icon: const Icon(Icons.inventory_2_outlined, color: Colors.red, size: 34),
              title: const Text('الكمية غير متوفرة الآن'),
              content: Text(block, style: const TextStyle(height: 1.6)),
              actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('حسناً'))],
            ),
          );
        }
        return null;
      }
    }

    setState(() {
      isSaving = true;
    });

    // 🔒 اسم العميل قيد الاستعمال في فاتورة مفتوحة على جهاز آخر؟ لا حفظ
    final claimMsg = await verifyCustomerClaimBeforeSave();
    if (claimMsg != null) {
      if (mounted) {
        setState(() => isSaving = false);
        await showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('⛔ العميل مستخدم على جهاز آخر'),
            content: Text(claimMsg, style: const TextStyle(height: 1.6)),
            actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('حسناً'))],
          ),
        );
      }
      return null;
    }

    // 🔒 إلغاء أي تزامن حي معلّق لمنع race condition مع الحفظ
    (this as dynamic).liveDebtTimer?.cancel();

    // 🧾 مجموع الفاتورة المحفوظة ونوع دفعها قبل التعديل (لسند المرتجع/الإضافة)
    final editId = inputData.isNewInvoice ? null : inputData.invoiceToManage?.id;
    final beforeEdit = editId == null ? null : await InvoiceEditVoucher.snapshot(editId);
    // 🤖 كانت محفوظة قبل هذا الحفظ؟ (لا ⇒ «أول حفظ» للإرسال التلقائي)
    final wasSaved = !inputData.isNewInvoice && inputData.invoiceToManage?.status == 'محفوظة';

    try {
      InvoiceController.draftKey = CreateInvoiceScreen.draftKeyFor(widget.draftSlot); // 🗂️ مسودة هذا التبويب
      final InvoiceSaveResult result;
      try {
        result = await controller.saveInvoice(inputData);
      } finally {
        InvoiceController.draftKey = null;
      }

      if (!result.success) {
        throw Exception(result.errorMessage ?? 'Unknown error');
      }

      final savedInvoice = result.invoice;
      // 🤖 عميل في «الإرسال التلقائي»؟ تُرسل له في الخلفية (لا تنتظرها الشاشة)
      if (savedInvoice != null) WaAutoDocs.invoiceSaved(savedInvoice, firstSave: !wasSaved);

      // 👷 مؤسس جديد كُتب اسمه في الفاتورة ⇒ يُسجَّل في قائمة المؤسسين
      final founderName = savedInvoice?.installerName?.trim() ?? '';
      if (OwnerAccess.enabled && founderName.isNotEmpty) {
        FounderService.ensureFounder(founderName).catchError((_) => null);
      }
      // 📥 فاتورة مستوردة عُدّلت: نقاطها من الفاتورة نفسها من الآن (لا من السجل القديم)
      final savedId = savedInvoice?.id;
      // 👷 المجهز والمحاسب
      if (savedId != null) {
        InvoiceStaff.save(savedId,
                preparer: preparerController.text, accountant: accountantController.text)
            .catchError((_) {});
        // 🏷️ المندوب وعمولته على صافي الفاتورة بعد هذا الحفظ، ثم البيانات الرسمية (بالترتيب:
        //    كلاهما يكتب صف الفاتورة نفسه في invoice_extras)
        final official = invoiceOfficial;
        InvoiceExtrasService()
            .setSeller(savedId, invoiceSellerId)
            .catchError((_) {})
            .then((_) => InvoiceOfficialStore().save(savedId, official, customerId: savedInvoice?.customerId))
            .catchError((_) {});
      }
      if (savedId != null) FounderService.refreshInvoicePoints(savedId).catchError((_) => null);

      savedOrSuspended = true;
      hasUnsavedChanges = false;
      onInvoicePersisted(); // 📦 يزول الحجز المؤقت: صارت الكميات في الرصيد نفسه
      // 🚚 فاتورة توصيل: يُسجَّل طلبها، وللوسيط نافذة تأكيد المبلغ والإرسال (فشلها لا يمس الفاتورة)
      if (savedInvoice != null && savedInvoice.status == 'محفوظة' && deliveryDraft.enabled && mounted) {
        await InvoiceDeliveryFlow().afterSave(context, deliveryDraft, savedInvoice);
      }
      // 🛍️ فاتورة فُتحت من طلب زبون: يُغلق الطلب ويُربط برقمها
      if (savedInvoice != null) {
        try {
          widget.onSaved?.call(savedInvoice);
        } catch (e) {
          debugPrint('onSaved: $e');
        }
      }

      // ⚡ رفع فوري لحزمة الفاتورة (فاتورة + عميل + معاملات) ثم رفع وثيقة العميل.
      //    fire-and-forget: لا نُعلّق تجربة المستخدم على نتيجة الشبكة.
      if (savedInvoice != null) {
        final invoiceUuid = savedInvoice.invoiceUuid;
        final customerId = savedInvoice.customerId;
        () async {
          try {
            if (invoiceUuid != null && invoiceUuid.isNotEmpty) {
              final ok = await InvoiceSyncService().syncInvoiceBundleNow(invoiceUuid);
              if (!ok) {
                debugPrint('⚠️ الرفع الفوري تأجّل (سيلتقطه المؤقت الدوري لاحقاً)');
              }
            }
            if (customerId != null && customerId != 0) {
              final customer = await db.getCustomerById(customerId);
              if (customer != null &&
                  customer.syncUuid != null &&
                  customer.syncUuid!.isNotEmpty) {
                await FirebaseSyncHelper().syncCustomer(customer.toMap());
              }
            }
          } catch (e) {
            debugPrint('⚠️ الرفع الفوري تأجّل: $e');
          }
        }();
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
                inputData.isNewInvoice ? 'تم حفظ الفاتورة بنجاح' : 'تم تعديل الفاتورة بنجاح'),
            backgroundColor: Colors.green,
          ),
        );

        // Update UI with fresh data
        if (savedInvoice != null && savedInvoice.id != null) {
          try {
            final freshItems = await db.getInvoiceItems(savedInvoice.id!);
            for (var item in freshItems) {
              item.initializeControllers();
            }
            setState(() {
              invoiceItems.clear();
              invoiceItems.addAll(freshItems);
              invoiceToManage = savedInvoice;
              isViewOnly = true;
            });
          } catch (e) {
            setState(() {
              invoiceToManage = savedInvoice;
              isViewOnly = true;
            });
          }
        } else {
           setState(() {
              invoiceToManage = savedInvoice;
              isViewOnly = true;
            });
        }

        // 🧾 فاتورة نقدية عُدّلت: يُحفظ سجل السند النقدي (يقرؤه تقرير المال الفعلي)
        int? legacyCashVoucherId;
        if (editId != null && beforeEdit != null && savedInvoice != null) {
          try {
            legacyCashVoucherId = await InvoiceEditVoucher.recordIfCash(
              invoiceId: editId,
              before: beforeEdit,
              totalAfter: savedInvoice.totalAmount,
              paymentAfter: savedInvoice.paymentType,
              user: AuthService().currentUser?.username,
            );
          } catch (e) {
            debugPrint('⚠️ سند تعديل الفاتورة: $e');
          }
        }

        // 🧾 التعديل بالقلم عملية بتاريخ اليوم: سنده حسب نوعه — نقدية: سند قبض (إضافة) أو
        //    سند صرف (مرتجع)؛ آجلة: إشعار مدين أو دائن. الطباعة حسب إعداد كل نوع.
        final editEventId = result.editEventId;
        if (editEventId != null) {
          WaAutoDocs.editVoucherSaved(editEventId, legacyCashVoucherId: legacyCashVoucherId);
        }
        if (editEventId != null && mounted) {
          try {
            await VoucherPrint.offerEditEvent(context, editEventId, legacyCashVoucherId: legacyCashVoucherId);
          } catch (e) {
            debugPrint('⚠️ سند التعديل: $e');
          }
        }

        // 📅 موعد مطالبة حُدد من «المزيد» قبل الحفظ: يُربط بالفاتورة الآن
        if (savedInvoice != null) await DebtReminders.commitPending(savedInvoice);

        // 🖨️ طباعة تلقائية بعد الحفظ (من «المزيد» في شاشة الفاتورة) — مثل الإداري
        var autoPrint = printAfterSave;
        if (!autoPrint) {
          try {
            final prefs = await SharedPreferences.getInstance();
            autoPrint = prefs.getBool('invoice_auto_print_after_save') ?? false;
          } catch (_) {}
        }
        if (autoPrint && mounted && savedInvoice != null) {
          try {
            await printInvoice();
          } catch (e) {
            debugPrint('⚠️ الطباعة بعد الحفظ: $e');
          }
        }

        if (inputData.isNewInvoice && mounted) {
          Navigator.of(context).popUntil((route) => route.isFirst);
        }
      }

      return savedInvoice;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(DiskSpaceGuard.isDiskFullError(e)
                  ? DiskSpaceGuard.friendlyMessage('الفاتورة')
                  : 'فشل حفظ الفاتورة: $e'),
              backgroundColor: Colors.red,
              duration: Duration(seconds: DiskSpaceGuard.isDiskFullError(e) ? 10 : 4)),
        );
      }
      return null;
    } finally {
      if (mounted) {
        setState(() {
          isSaving = false;
        });
      }
    }
  }

// ============================================
// 2. دالة إنشاء PDF (generateInvoicePdf)// ============================================
  /// 📦 وثيقة التجهيز بتصميم من «مصمم الفاتورة» إن رُبط تصميم بـ«وثيقة التجهيز»؛
  /// null ⇒ الشكل الأصلي. لا سعر ولا مبلغ يصل التصميم أبداً: أعمدة السعر والمبلغ
  /// والخصم فارغة، والمجاميع والدين ونوع الدفع غير مرسلة.
  Future<pw.Document?> generateDesignedPickingPdf() async {
    final designed = await InvoiceLayoutStore.activeFor(PrintTarget.pickingA4.key);
    if (designed == null) return null;
    final appSettings = await SettingsManager.getAppSettings();
    final allProducts = await db.getAllProducts();
    const money = ['price', 'amount', 'priceBeforeDiscount', 'discount'];
    final items = invoiceItems.where((it) => it.productName.trim().isNotEmpty).toList();
    final rows = <Map<String, String>>[
      for (var i = 0; i < items.length; i++)
        {
          ...DesignedRows.item(i, items[i], invoiceLineProduct(allProducts, items[i].productId, items[i].productName)),
          for (final k in money) k: '',
        },
    ];
    final created = invoiceToManage?.createdAt ?? DateTime.now();
    final dateStr = InvoicePrintData.dateText(selectedDate);
    final invoiceNo = (invoiceToManage != null && invoiceToManage!.id != null)
        ? invoiceToManage!.formattedInvoiceNumber
        : await db.getNextInvoiceNumber(selectedDate);
    return LayoutPdfRenderer.render(
      designed,
      InvoicePrintData(
        company: await PrintCompany.load(appSettings),
        fields: {
          'invoiceNo': invoiceNo,
          'date': dateStr,
          'time': InvoicePrintData.timeText(created),
          'dateTime': '$dateStr ${InvoicePrintData.timeText(created)}',
          'customer': customerNameController.text.trim(),
          'phone': customerPhoneController.text.trim(),
          'address': customerAddressController.text.trim(),
          'user': AuthService().currentUser?.username ?? '',
          'preparer': preparerController.text.trim(),
          'accountant': accountantController.text.trim(),
          'copy': '',
        },
        rows: rows,
        totals: const {}, // لا مبالغ في وثيقة التجهيز
        paymentType: '',
      ),
    );
  }

  Future<pw.Document> generateInvoicePdf({String target = 'invoice_a4'}) async {
    try {
      final pdf = pw.Document();

      final appSettings = await SettingsManager.getAppSettings();
      await ProductCodes.refresh(); // 🏷️ رموز المواد للطباعة (أحدث نسخة)

      // تحميل اللوجو باستخدام خدمة اللوجو (مخصص أو افتراضي)
      final logoImage = await LogoService.getLogoImage(appSettings: appSettings);
      final font =
          pw.Font.ttf(await rootBundle.load('assets/fonts/Amiri-Regular.ttf'));
      final alnaserFont =
          pw.Font.ttf(await rootBundle.load('assets/fonts/PTBLDHAD.TTF'));
      
      // ═══════════════════════════════════════════════════════════════════════════
      // 🔧 إصلاح: جلب الأصناف من قاعدة البيانات لضمان عرض البيانات المحدثة
      // ═══════════════════════════════════════════════════════════════════════════
      // المحفوظ يُقرأ من القاعدة فقط في العرض؛ أثناء التعديل تُطبع أسطر الشاشة — لأن الخصم
      // وأجور النقل والمدفوع تؤخذ من الشاشة، فخلطها بأسطر القاعدة يطبع مجاميع لا تتطابق
      List<InvoiceItem> itemsForPdf = invoiceItems;
      if (isViewOnly && invoiceToManage != null && invoiceToManage!.id != null) {
        try {
          final freshItems = await db.getInvoiceItems(invoiceToManage!.id!);
          if (freshItems.isNotEmpty) {
            itemsForPdf = freshItems;
          }
        } catch (e) {
          // استخدام الأصناف من الذاكرة في حالة الفشل
        }
      }


      final allProducts = await db.getAllProducts();
      final filteredItems =
          itemsForPdf.where((item) => _isInvoiceItemComplete(item)).toList();

      final itemsTotal =
          filteredItems.fold(0.0, (sum, item) => sum + item.itemTotal);
      final discount = this.discount;
      final double loadingFee =
          double.tryParse(loadingFeeController.text.replaceAll(',', '')) ??
              0.0;

      List<InvoiceAdjustment> adjs = [];
      double settlementsTotal = 0.0;
      if (invoiceToManage != null && invoiceToManage!.id != null) {
        try {
          adjs = await db.getInvoiceAdjustments(invoiceToManage!.id!);
          settlementsTotal = adjs.fold(0.0, (sum, a) => sum + a.amountDelta);
        } catch (_) {}
      }
      final DateTime invoiceDateOnly = DateTime(
          selectedDate.year, selectedDate.month, selectedDate.day);
      final List<InvoiceAdjustment> sameDayAddedItemAdjs = adjs.where((a) {
        if (a.productId == null) return false;
        if (a.type != 'debit') return false;
        final d =
            DateTime(a.createdAt.year, a.createdAt.month, a.createdAt.day);
        return d == invoiceDateOnly;
      }).toList();
      final List<InvoiceAdjustment> itemAdditionsForSection = adjs
          .where((a) =>
              a.productId != null &&
              a.type == 'debit' &&
              !sameDayAddedItemAdjs.contains(a))
          .toList();
      final List<InvoiceAdjustment> itemCreditsForSection =
          adjs.where((a) => a.productId != null && a.type == 'credit').toList();
      final List<InvoiceAdjustment> amountOnlyAdjs =
          adjs.where((a) => a.productId == null).toList();
      final bool showSettlementSections = itemAdditionsForSection.isNotEmpty ||
          itemCreditsForSection.isNotEmpty ||
          amountOnlyAdjs.isNotEmpty ||
          sameDayAddedItemAdjs.isNotEmpty;

      final bool includeSameDayOnlyCase =
          sameDayAddedItemAdjs.isNotEmpty && !showSettlementSections;

      final double sameDayAddsTotal =
          sameDayAddedItemAdjs.fold(0.0, (sum, a) {
        final double price = a.price ?? 0.0;
        final double quantity = a.quantity ?? 0.0;
        return sum + (price * quantity);
      });
      final double itemsTotalForDisplay =
          includeSameDayOnlyCase ? (itemsTotal + sameDayAddsTotal) : itemsTotal;
      final double settlementsTotalForDisplay =
          includeSameDayOnlyCase ? 0.0 : settlementsTotal;
      final double preDiscountTotal =
          (itemsTotalForDisplay + settlementsTotalForDisplay + loadingFee);
      final double afterDiscount =
          ((preDiscountTotal - discount).clamp(0.0, double.infinity)).toDouble();

        final double paid =
            double.tryParse(paidAmountController.text.replaceAll(',', '')) ??
                0.0;
        final isCash = paymentType == 'نقد';

      // (التسويات في adjs مرة واحدة — sameDayAddedItemAdjs جزء منها، وكانت تُضاف ثانية فتُحسب مرتين)
      final double cashSettlements = showSettlementSections
          ? adjs
              .where((a) => a.settlementPaymentType == 'نقد')
              .fold(0.0, (sum, a) {
              if (a.productId != null) {
                final double price = a.price ?? 0.0;
                final double quantity = a.quantity ?? 0.0;
                return sum + (price * quantity);
              } else {
                return sum + a.amountDelta;
              }
            })
          : 0.0;
      final double debtSettlements = showSettlementSections
          ? adjs
              .where((a) => a.settlementPaymentType == 'دين')
              .fold(0.0, (sum, a) {
              if (a.productId != null) {
                final double price = a.price ?? 0.0;
                final double quantity = a.quantity ?? 0.0;
                return sum + (price * quantity);
              } else {
                return sum + a.amountDelta;
              }
            })
          : 0.0;

      double displayedPaidForSettlementsCase;
      if (isCash && !showSettlementSections) {
        displayedPaidForSettlementsCase = afterDiscount;
      } else {
        displayedPaidForSettlementsCase = paid + cashSettlements;
      }

      double previousDebt = 0.0;
      double currentDebt = 0.0;
        final customerName = customerNameController.text.trim();
        if (customerName.isNotEmpty) {
          // 🔤 نفس قاعدة الحفظ: الاسم بلا مسافات يحدد الحساب، والهاتف لا يفرّق
          final nameKey = CustomerNameRule.key(customerName);
          final customers = await db.searchCustomers(customerName);
          Customer? matchedCustomer;
          for (final c in customers) {
            if (CustomerNameRule.key(c.name.trim()) == nameKey) {
              matchedCustomer = c;
              break;
            }
          }
        if (matchedCustomer != null) {
          previousDebt = matchedCustomer.currentTotalDebt;
        }
      }

      final double remainingForPdf;
      if (isCash && !showSettlementSections) {
        remainingForPdf = 0;
      } else {
        remainingForPdf = afterDiscount - displayedPaidForSettlementsCase;
      }

      if (showSettlementSections) {
        currentDebt = previousDebt + debtSettlements;
      } else {
        if (isCash) {
          currentDebt = previousDebt;
        } else {
          currentDebt = previousDebt + remainingForPdf;
        }
      }

        final bool savedInvoice = invoiceToManage != null && invoiceToManage!.status == 'محفوظة';
        final double currentDebtForPdf = savedInvoice ? previousDebt : currentDebt;
        // 🧾 فاتورة محفوظة: دين العميل الحالي يشمل ما تركته هذه الفاتورة عليه ⇒ «الدين السابق»
        //    = الحالي − أثرها (كان يُطبع مساوياً للحالي فلا يتطابق السابق + المتبقي = الحالي).
        //    طباعة فقط: لا يُكتب شيء ولا يمسّ دين العميل.
        final double previousDebtForPdf = InvoicePrintDebt.previous(
            customerDebtNow: previousDebt, invoiceEffect: currentDebt - previousDebt, saved: savedInvoice);

      // بناء رقم الفاتورة للعرض (الرقم المركّب الصحيح)
      String invoiceDisplayNumber;
      if (invoiceToManage != null && invoiceToManage!.id != null) {
        invoiceDisplayNumber = invoiceToManage!.formattedInvoiceNumber;
      } else {
        invoiceDisplayNumber = await db.getNextInvoiceNumber(selectedDate);
      }

      final List<Map<String, dynamic>> combinedRows = [
        ...filteredItems.map((it) => {'type': 'item', 'item': it}),
        if (includeSameDayOnlyCase)
          ...sameDayAddedItemAdjs.map((a) => {'type': 'adj', 'adj': a}),
      ];

      // 🎨 تصميم من «مصمم الفاتورة» مختار لهذا النوع من الطباعة؟ (وإلا التصميم الأصلي أدناه)
      final designed = await InvoiceLayoutStore.activeFor(target);
      if (designed != null) {
        Product? byId(int? id) {
          if (id == null) return null;
          for (final p in allProducts) {
            if (p.id == id) return p;
          }
          return null;
        }

        final rows = <Map<String, String>>[];
        for (var i = 0; i < combinedRows.length; i++) {
          final r = combinedRows[i];
          if (r['type'] == 'item') {
            final it = r['item'] as InvoiceItem;
            rows.add(DesignedRows.item(i, it, invoiceLineProduct(allProducts, it.productId, it.productName)));
          } else {
            final a = r['adj'] as InvoiceAdjustment;
            rows.add(DesignedRows.adjustment(i, a, byId(a.productId)));
          }
        }
        final created = invoiceToManage?.createdAt ?? DateTime.now();
        final dateStr = InvoicePrintData.dateText(selectedDate);
        return LayoutPdfRenderer.render(
          designed,
          InvoicePrintData(
            company: await PrintCompany.load(appSettings),
            fields: {
              'invoiceNo': invoiceDisplayNumber,
              'date': dateStr,
              'time': InvoicePrintData.timeText(created),
              'dateTime': '$dateStr ${InvoicePrintData.timeText(created)}',
              'customer': customerNameController.text.trim(),
              'phone': customerPhoneController.text.trim(),
              'address': customerAddressController.text.trim(),
              'paymentType': paymentType,
              'user': AuthService().currentUser?.username ?? '',
              'preparer': preparerController.text.trim(),
              // 👤 المحاسب = من سجّل الفاتورة (لا من يطبعها الآن)؛ من يطبع في «طُبع بواسطة»
              'accountant': accountantController.text.trim().isNotEmpty
                  ? accountantController.text.trim()
                  : ((invoiceToManage?.createdByUsername ?? '').trim().isNotEmpty
                      ? await VoucherPrint.displayNameOf(await db.database, invoiceToManage!.createdByUsername)
                      : (AuthService().currentUser?.shownName ?? '')),
              'copy': '',
              ...invoiceOfficial.printFields, // 🧾 البيانات الرسمية من «المزيد»
            },
            rows: rows,
            totals: {
              'beforeDiscount': preDiscountTotal,
              'discount': discount,
              'afterDiscount': afterDiscount,
              'loadingFee': loadingFee,
              'net': afterDiscount,
              'paid': displayedPaidForSettlementsCase,
              'remaining': remainingForPdf,
              'previousDebt': previousDebtForPdf,
              'currentDebt': currentDebtForPdf,
            },
            paymentType: paymentType,
          ),
        );
      }

      // 🖨️ التصميم الأصلي من المصدر الموحّد — نفسه الذي يُرسل إلى تيليجرام
      await PrintedInvoicePdf.addOriginalPages(
        pdf,
        font: font,
        alnaserFont: alnaserFont,
        logoImage: logoImage,
        appSettings: appSettings,
        combinedRows: combinedRows,
        itemsForPdf: itemsForPdf,
        allProducts: allProducts,
        showSettlementSections: showSettlementSections,
        itemAdditionsForSection: itemAdditionsForSection,
        itemCreditsForSection: itemCreditsForSection,
        amountOnlyAdjs: amountOnlyAdjs,
        invoiceDisplayNumber: invoiceDisplayNumber,
        customerName: customerNameController.text,
        customerAddress: customerAddressController.text,
        customerPhone: customerPhoneController.text.trim(),
        selectedDate: selectedDate,
        invoiceToManage: invoiceToManage,
        preDiscountTotal: preDiscountTotal,
        discount: discount,
        afterDiscount: afterDiscount,
        loadingFee: loadingFee,
        displayedPaidForSettlementsCase: displayedPaidForSettlementsCase,
        remainingForPdf: remainingForPdf,
        currentDebtForPdf: currentDebtForPdf,
        officialLines: invoiceOfficial.lines(),
      );
      return pdf;
    } catch (e) {
      debugPrint('Error generating PDF: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('حدث خطأ أثناء إنشاء ملف PDF: $e')),
        );
      }
      rethrow;
    }
  }

// ========================================
// 
// ====
// 3. دالة طباعة الفاتورة (printInvoice)
// ============================================
  Future<void> printInvoice() async {
    try {
      // 🧾 نوع الطباعة الافتراضي (A4 أو حرارية 80mm) من إعدادات الطباعة
      // 🎨 طابعة حرارية مع تصميم إيصال مختار في «مصمم الفاتورة»
      final rollFormat = await InvoicePrintFormat.get() == '80mm';
      final rollDesigned = rollFormat ? await InvoiceLayoutStore.activeFor(PrintTarget.invoiceRoll.key) : null;
      final pdf = rollDesigned != null
          ? await generateInvoicePdf(target: PrintTarget.invoiceRoll.key)
          : rollFormat
          ? await RollInvoicePdf.build(
              items: invoiceItems,
              customerName: customerNameController.text,
              date: selectedDate,
              discount: discount,
              loadingFee: double.tryParse(loadingFeeController.text.replaceAll(',', '')) ?? 0.0,
              paid: double.tryParse(paidAmountController.text.replaceAll(',', '')) ?? 0.0,
              paymentType: paymentType,
              invoiceNumber: invoiceToManage?.invoiceNumber ?? (invoiceToManage?.id == null ? null : '#${invoiceToManage!.id}'),
            )
          : await generateInvoicePdf();

      // 🖨️ تسجيل الطباعة (فاتورة محفوظة فقط؛ لا يوقف الطباعة إن فشل)
      await PrintAudit.record(invoiceToManage?.id, kind: rollFormat ? 'roll' : 'a4');

      // 🌐 على الويب: فتح نافذة طباعة المتصفح مباشرة وتجنب استدعاءات Platform
      if (kIsWeb) {
        await Printing.layoutPdf(
          onLayout: (PdfPageFormat format) async => pdf.save(),
          name: 'فاتورة_${customerNameController.text}.pdf',
        );
        return;
      }

      if (Platform.isWindows) {
        // 🖨️ زر «طباعة» على الحاسبة — حسب «الطباعة التلقائية» (المزيد في شاشة الفاتورة،
        //    أو الإعدادات ← الفاتورة والطباعة):
        //    • مفعّلة: تُرسل فوراً إلى الطابعة المختارة في الإعدادات، وإلا طابعة ويندوز
        //      الافتراضية — بلا أي نافذة.
        //    • مطفأة (الافتراضي): تُفتح الفاتورة PDF في العارض الافتراضي (إيدج عادة)
        //      وتُطبع منه — كما كان البرنامج سابقاً.
        final bytes = await pdf.save();
        String? saved;
        try {
          // نسخة محفوظة في «المستندات\invoices» كما كانت
          saved = await saveInvoicePdf(pdf, customerNameController.text, selectedDate, bytes: bytes);
        } catch (_) {}
        final no = invoiceToManage?.invoiceNumber ?? (invoiceToManage?.id == null ? '' : '${invoiceToManage!.id}');
        final docName = 'فاتورة $no ${customerNameController.text}'.replaceAll(RegExp(r'\s+'), ' ').trim();
        var auto = false;
        try {
          auto = (await SharedPreferences.getInstance()).getBool('invoice_auto_print_after_save') ?? false;
        } catch (_) {}
        if (auto && await _printDirectWindows(bytes, docName, roll: rollFormat)) return;
        if (saved != null && saved.isNotEmpty) {
          await Process.start('cmd', ['/c', 'start', '/min', '', saved]);
          if (mounted && auto) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              backgroundColor: Colors.orange,
              content: Text('تعذّرت الطباعة المباشرة — فُتحت الفاتورة لتطبعها من العارض'),
            ));
          }
          return;
        }
        // تعذّر حفظ الملف: نافذة الطباعة في ويندوز
        await Printing.layoutPdf(onLayout: (_) async => bytes, name: docName);
        return;
      }
      if (Platform.isAndroid) {
        if (selectedPrinter == null) {
          List<PrinterDevice> printers = [];
          final bluetoothPrinters =
              await printingService.findBluetoothPrinters();
          final systemPrinters =
              await printingService.findSystemPrinters();
          printers = [...bluetoothPrinters, ...systemPrinters];
          if (printers.isEmpty) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('لا توجد طابعات متاحة.')),
              );
            }
            return;
          }
          if (!mounted) return;
          final selected = await showDialog<PrinterDevice>(
            context: context,
            builder: (context) {
              return AlertDialog(
                title: const Text('اختر الطابعة'),
                content: SizedBox(
                  width: double.maxFinite,
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: printers.length,
                    itemBuilder: (context, index) {
                      final printer = printers[index];
                      return ListTile(
                        title: Text(printer.name),
                        subtitle: Text(printer.connectionType.name),
                        onTap: () => Navigator.of(context).pop(printer),
                      );
                    },
                  ),
                ),
              );
            },
          );
          if (selected == null) return;
          setState(() {
            selectedPrinter = selected;
          });
        }
        if (selectedPrinter != null) {
          try {
            await printingService.printData(
              await pdf.save(),
              printerDevice: selectedPrinter,
              escPosCommands: null,
            );
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                    content: Text(
                        'تم إرسال الفاتورة إلى الطابعة: ${selectedPrinter!.name}')),
              );
            }
          } catch (e) {
            debugPrint('Error during print: $e');
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                    content: Text('حدث خطأ أثناء الطباعة: ${e.toString()}')),
              );
            }
          }
        }
        return;
      }
    } catch (e) {
      debugPrint('Error printing invoice: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('حدث خطأ أثناء الطباعة: $e')),
        );
      }
    }
  }

// ============================================
// 4ب. 📨 إرسال الفاتورة لصاحبها عبر واتساب (الخادم)
// ============================================
  /// نفس ملف «مشاركة»، يُرسل مباشرة إلى رقم الفاتورة أو رقم العميل في سجل الديون.
  Future<void> sendInvoiceWhatsApp() => WaDocSender.send(context, () async {
        final pdf = await generateInvoicePdf();
        final bytes = await pdf.save();
        await PrintAudit.record(invoiceToManage?.id, kind: 'share');
        final name = customerNameController.text.trim();
        final safe = (name.isEmpty ? 'نقدية' : name).replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
        return WaDoc(
 showsDebt: true,
          bytes: bytes,
          fileName: 'فاتورة_$safe.pdf',
          caption: 'فاتورة${invoiceToManage?.invoiceNumber == null ? '' : ' رقم ${invoiceToManage!.invoiceNumber}'}'
              '${name.isEmpty ? '' : ' — $name'}',
          customerId: invoiceToManage?.customerId,
          customerName: name,
          phone: customerPhoneController.text.trim(),
        );
      }, source: 'invoice');

// ============================================
// 4. دالة مشاركة الفاتورة (shareInvoice)
// ============================================
  Future<void> shareInvoice() async {
    try {
      final pdf = await generateInvoicePdf();
      await PrintAudit.record(invoiceToManage?.id, kind: 'share');
      // 🌐 الويب: مشاركة وتنزيل PDF مباشرة عبر المتصفح دون مجلدات مؤقتة
      if (kIsWeb) {
        final bytes = await pdf.save();
        await Printing.sharePdf(
          bytes: bytes,
          filename: 'فاتورة_${customerNameController.text.isNotEmpty ? customerNameController.text : "نقدية"}.pdf',
        );
        return;
      }
      // ⭐ المسار الموحّد للمشاركة: اسم منظم، وعلى ويندوز اسم إنجليزي (واتساب ديسكتوب
      //    يشوّه الاسم العربي القادم من نافذة المشاركة)
      final no = invoiceToManage?.invoiceNumber ?? (invoiceToManage?.id == null ? '' : '${invoiceToManage!.id}');
      final who = customerNameController.text.trim();
      final bytes = await pdf.save();
      if (!mounted) return;
      await ReportExport.sharePdf(context, bytes, 'فاتورة $no${who.isEmpty ? '' : ' - $who'}',
          date: selectedDate, text: 'فاتورة ${customerNameController.text}');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('فشل مشاركة الفاتورة: $e')),
        );
      }
    }
  }
}

// Helper function that might be in another file, but is needed for the PDF generation.
String formatProductId5(int? id) {
  if (id == null) return '-----';
  return id.toString().padLeft(5, '0');
}

