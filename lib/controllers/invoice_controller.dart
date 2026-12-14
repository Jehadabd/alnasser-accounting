import 'package:flutter/foundation.dart' show debugPrint;
import '../services/customer_name_clean.dart'; // 🧹
import '../erp/erp_common.dart' show PeriodLock;
import '../erp/device_defaults.dart'; // 🖥️ صندوق الحاسبة ومخزنها على فاتورتها
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:sqflite/sqflite.dart' show DatabaseException;

import '../models/customer.dart';
import '../models/invoice.dart';
import '../models/invoice_input_data.dart';
import '../models/invoice_item.dart';
import '../models/product.dart';
import '../services/database_service.dart';
import '../services/database/business/invoice_debt_reconciler.dart';
import '../services/invoice_safety/iqd_normalize.dart'; // 💵 دنانير صحيحة
import '../services/smart_search/smart_search.dart';
import '../services/smart_pricing_service.dart';
import '../services/auth_service.dart';
import '../services/invoice_settings_service.dart';
import '../services/database/business/invoice_numbering.dart';
import '../services/seat_service.dart';
import '../services/invoice_edit_log.dart'; // ✏️ إضافة/مرتجع عند التعديل
import '../services/invoice_edit_events.dart'; // ✏️ التعديل عملية بتاريخ يومه
import '../services/settings_manager.dart';
import '../accounting/posting_engine.dart' show PostingEngine;
import '../erp/warranty/item_warranty.dart'; // 🛡️ ضمان السطر يُثبَّت عند الحفظ
import '../erp/sales/invoice_returns.dart'; // ↩️ حارس الفاتورة التي عليها مرتجع
import '../services/fifo_cost.dart'; // 📦 كلفة FIFO عند البيع
import '../services/edit_cost_keeper.dart'; // ✏️ القلم = المرتجع في الكلفة
import '../services/invoice_edit_stock_docs.dart'; // 📄 مستندا المرتجع والإضافة بالقلم
import '../services/unit_cost_math.dart'; // 📐 كلفة الوحدة = كلفة الأساس × المعامل التراكمي
import '../sales_agent/sales_agent_service.dart' show SalesAgentService; // 🛍️ ربط الفاتورة اليدوية بطلبها فوراً


class InvoiceValidationResult {
  final bool isValid;
  final String? errorMessage;
  final bool isWarning; // If true, can proceed after confirmation (not used for now, logic seems to be hard blocking)

  InvoiceValidationResult({required this.isValid, this.errorMessage, this.isWarning = false});
}

class InvoiceSaveResult {
  final bool success;
  final Invoice? invoice;
  final String? errorMessage;

  /// ✏️ حدث التعديل (إضافة/مرتجع بتاريخ اليوم) إن كان للحفظ أثر مالي — لطباعة سنده.
  final int? editEventId;

  InvoiceSaveResult({required this.success, this.invoice, this.errorMessage, this.editEventId});
}

class InvoiceController {
  /// 🗂️ مفتاح مسودة الشاشة التي تحفظ الآن (لكل تبويب فاتورة مسودته). null = المسودة الرئيسية.
  static String? draftKey;

  final DatabaseService _db;
  final FlutterSecureStorage _storage;

  InvoiceController({DatabaseService? db, FlutterSecureStorage? storage})
      : _db = db ?? DatabaseService(),
        _storage = storage ?? const FlutterSecureStorage();

  // ═══════════════════════════════════════════════════════════════════════════
  // Helpers
  // ═══════════════════════════════════════════════════════════════════════════
  
  /// 💵 المبلغ المسدد في الفاتورة النقدية = الصافي (المواد + أجور النقل − الخصم)، كما تعرضه الشاشة.
  ///    لا يُعتمد على نص حقل «الواصل» المخفي في النقد: قد يبقى فارغاً (فاتورة من طلب الموظف الذكي
  ///    أو مسودة) فتعرض الشاشة 40,000 ويُحفظ 0 ويرفض الفحص.
  static double cashDue(Iterable<InvoiceItem> items, {double loadingFee = 0.0, double discount = 0.0}) {
    final v = items.fold(0.0, (s, i) => s + i.itemTotal) + loadingFee - discount;
    return v < 0 ? 0.0 : v;
  }

  String formatNumber(num value, {bool forceDecimal = false}) {
    final formatter = NumberFormat('#,##0.##', 'en_US');
    return formatter.format(value);
  }

  String _normalizePhoneNumber(String phone) {
    String cleaned = phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (cleaned.startsWith('+')) {
      cleaned = cleaned.substring(1);
    }
    if (cleaned.startsWith('0')) {
      cleaned = '964${cleaned.substring(1)}';
    }
    if (!cleaned.startsWith('964')) {
      cleaned = '964$cleaned';
    }
    return cleaned;
  }

  static String _nameKey(String n) => n.replaceAll(RegExp(r'\s+'), '').toLowerCase();

  /// 🗑️ هل الفاتورة محذوفة حذفاً منطقياً؟ (قاعدة قديمة بلا العمود ⇒ لا)
  Future<bool> _isInvoiceDeleted(int id) async {
    try {
      final d = await _db.database;
      final r = await d.query('invoices', columns: ['is_deleted'], where: 'id = ?', whereArgs: [id], limit: 1);
      return r.isNotEmpty && ((r.first['is_deleted'] as num?) ?? 0) != 0;
    } catch (_) {
      return false;
    }
  }

  bool _isInvoiceItemComplete(InvoiceItem item) {
    final hasValidQuantity = (item.quantityIndividual != null && item.quantityIndividual! > 0) ||
                             (item.quantityLargeUnit != null && item.quantityLargeUnit! > 0);
    return (item.productName.isNotEmpty &&
        hasValidQuantity &&
        (item.appliedPrice > 0 || item.isGift) && // 🎁 الهدية سعرها صفر
        (item.itemTotal > 0 || item.isGift) &&
        (item.saleType != null && item.saleType!.isNotEmpty));
  }


  double calculateActualCostPrice(
      Product product, String saleUnit, double quantity) {
    final double baseCost = product.costPrice ?? 0.0;
    if ((product.unit == 'piece' && saleUnit == 'قطعة') ||
        (product.unit == 'meter' && saleUnit == 'متر')) {
      return baseCost;
    }
    Map<String, double> unitCosts = const {};
    try {
      unitCosts = product.getUnitCostsMap();
    } catch (_) {}
    final double? stored = unitCosts[saleUnit];
    if (stored != null && stored > 0) {
      return stored;
    }
    // 📐 أي وحدة أساس (لا القطعة وحدها): كلفة الأساس × المعامل التراكمي.
    //    كان «كيس» مادة أساسها «كغم» يُكلَّف بكلفة كيلو واحد فيتضخّم ربحه.
    final double? byFactor = UnitCostMath.costOf(
        baseUnit: product.unit, unit: saleUnit, baseCost: baseCost,
        hierarchy: product.unitHierarchy, lengthPerUnit: product.lengthPerUnit);
    if (byFactor != null) return byFactor;
    if (product.unit == 'meter' && saleUnit == 'لفة') {
      final double lengthPerUnit = product.lengthPerUnit ?? 1.0;
      return baseCost * lengthPerUnit;
    }
    if (product.unit == 'piece' &&
        product.unitHierarchy != null &&
        product.unitHierarchy!.isNotEmpty) {
      try {
        final List<dynamic> hierarchy =
            jsonDecode(product.unitHierarchy!) as List<dynamic>;
        double multiplier = 1.0;
        for (final level in hierarchy) {
          final String unitName =
              (level['unit_name'] ?? level['name'] ?? '').toString();
          final double qty = (level['quantity'] is num)
              ? (level['quantity'] as num).toDouble()
              : double.tryParse(level['quantity'].toString()) ?? 1.0;
          multiplier *= qty;
          if (unitName == saleUnit) {
            return baseCost * multiplier;
          }
        }
      } catch (e) {
        debugPrint('خطأ في حساب التكلفة الهيراركية: $e');
      }
    }
    return baseCost;
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // 1. Validation Logic
  // ═══════════════════════════════════════════════════════════════════════════

  InvoiceValidationResult validateInvoiceData(InvoiceInputData data) {
    // 💵 الفحص على المبالغ كما ستُحفظ: دنانير صحيحة (الشاشة والحفظ والاختبار سواء)
    data = IqdNormalize.invoiceInput(data);
    // 0. Check for Customer Name (Mandatory)
    if (data.customerName.trim().isEmpty) {
      return InvoiceValidationResult(isValid: false, errorMessage: 'اسم العميل مطلوب');
    }

    // 1. Check for complete items
    final completeItems = data.invoiceItems.where(_isInvoiceItemComplete).toList();
    final incompleteItems = data.invoiceItems.where((item) => 
      item.productName.isNotEmpty && !_isInvoiceItemComplete(item)
    ).toList();
    
    // 🛡️ سطر فيه اسم مادة وناقص (كمية/سعر/نوع بيع) يمنع الحفظ — حتى مع وجود أسطر
    //    مكتملة. كان يُسقَط بصمت: يراه المستخدم في الفاتورة، والمحفوظ (والدين) بدونه.
    if (incompleteItems.isNotEmpty) {
      final problems = <String>[];
      for (final item in incompleteItems) {
        final itemProblems = <String>[];
        final hasQty = (item.quantityIndividual != null && item.quantityIndividual! > 0) ||
                       (item.quantityLargeUnit != null && item.quantityLargeUnit! > 0);
        if (!hasQty) itemProblems.add('الكمية');
        if (item.appliedPrice <= 0 && !item.isGift) itemProblems.add('السعر');
        if (item.saleType == null || item.saleType!.isEmpty) itemProblems.add('نوع البيع');
        if (itemProblems.isEmpty) itemProblems.add('المبلغ');
        problems.add('${item.productName}: ينقص ${itemProblems.join('، ')}');
      }
      return InvoiceValidationResult(
        isValid: false,
        errorMessage: 'أصناف غير مكتملة — أكملها أو احذف سطرها قبل الحفظ:\n'
            '${problems.take(3).join('\n')}${problems.length > 3 ? '\n... و${problems.length - 3} أصناف أخرى' : ''}',
      );
    }

    if (completeItems.isEmpty) {
      return InvoiceValidationResult(isValid: false, errorMessage: 'لا يمكن حفظ فاتورة بدون أصناف. أضف صنفاً واحداً على الأقل مع الكمية والسعر ونوع البيع.');
    }
    
    // 2. Calculate Total
    double calculatedTotal = 0.0;
    for (final item in completeItems) {
      // Assuming itemTotal is already calculated correctly in the UI/Model
      // But we can re-verify if needed, logic in mixin re-verified it.
      calculatedTotal += item.itemTotal;
    }
    
    // 3. Discount Check
    if (data.discount < 0) {
      return InvoiceValidationResult(isValid: false, errorMessage: 'الخصم لا يمكن أن يكون سالباً');
    }
    if (data.discount >= calculatedTotal) {
      return InvoiceValidationResult(isValid: false, errorMessage: 'الخصم لا يمكن أن يساوي أو يتجاوز الإجمالي');
    }
    
    // 4. Loading Fee Check
    if (data.loadingFee < 0) {
      return InvoiceValidationResult(isValid: false, errorMessage: 'أجور التحميل لا يمكن أن تكون سالبة');
    }
    
    // 5. Paid Amount Check
    final finalTotal = (calculatedTotal + data.loadingFee) - data.discount;
    
    if (data.paidAmount < 0) {
      return InvoiceValidationResult(isValid: false, errorMessage: 'المبلغ المدفوع لا يمكن أن يكون سالباً');
    }
    if (data.paidAmount > finalTotal + 0.01) {
      return InvoiceValidationResult(isValid: false, errorMessage: 'المبلغ المدفوع لا يمكن أن يتجاوز الإجمالي');
    }
    
    // 🔒 New Condition: Prevent reducing invoice total below paid amount (for edits)
    if (data.invoiceToManage != null && data.invoiceToManage!.id != null) {
      if (finalTotal < data.paidAmount - 0.01) {
        return InvoiceValidationResult(
          isValid: false, 
          errorMessage: 'لا يمكن أن يكون إجمالي الفاتورة (${formatNumber(finalTotal)}) أقل من المبلغ المسدد (${formatNumber(data.paidAmount)}). يرجى تقليل المبلغ المسدد أولاً.',
        );
      }
    }
    
    // 6. Payment Type Check
    if (data.paymentType == 'نقد' && (data.paidAmount - finalTotal).abs() > 0.01) {
      return InvoiceValidationResult(isValid: false, errorMessage: 'في حالة الدفع النقدي، يجب أن يساوي المبلغ المدفوع الإجمالي');
    }
    
    return InvoiceValidationResult(isValid: true);
  }

  Future<InvoiceValidationResult> validateDebtChangeWontCauseNegativeBalance(InvoiceInputData data) async {
    data = IqdNormalize.invoiceInput(data); // 💵
    // Only for existing invoices (edits)
    if (data.invoiceToManage == null || data.invoiceToManage!.id == null) {
      return InvoiceValidationResult(isValid: true);
    }
    
    final oldInvoiceFromDb = await _db.getInvoiceById(data.invoiceToManage!.id!);
    if (oldInvoiceFromDb == null) return InvoiceValidationResult(isValid: true); // Should not happen
    
    final oldInvoice = oldInvoiceFromDb;

    if (oldInvoice.paymentType != 'دين') {
      return InvoiceValidationResult(isValid: true);
    }
    
    final oldCustomerId = oldInvoice.customerId;
    if (oldCustomerId == null) {
      return InvoiceValidationResult(isValid: true);
    }
    
    final oldCustomer = await _db.getCustomerById(oldCustomerId);
    if (oldCustomer == null) {
      return InvoiceValidationResult(isValid: true);
    }
    
    final currentCustomerDebt = oldCustomer.currentTotalDebt;
    
    // 🛡️ الدين القديم = ما هو مسجّل فعلاً في المعاملات، لا ما تفترضه الفاتورة.
    // (كانت الحسبة السابقة تفترض تطابقهما — وهو بالضبط ما قد يكون منحرفاً)
    final oldRemaining = await InvoiceDebtReconciler.recordedContribution(
      await _db.database,
      oldInvoice.id!,
      oldCustomerId,
    );
    
    // Calculate New Total
    final completeItems = data.invoiceItems.where(_isInvoiceItemComplete).toList();
    double calculatedTotal = completeItems.fold(0.0, (sum, item) => sum + item.itemTotal);
    final newTotal = (calculatedTotal + data.loadingFee) - data.discount;
    final newPaid = data.paidAmount;
    
    // Check Customer Change
    final newCustomerName = data.customerName.trim();
    final oldCustomerName = oldInvoice.customerName.trim();
    // 🛡️ «نفس العميل» = اسم الفاتورة المحفوظ أو اسمه الحالي في بطاقته. بعد تغيير اسم
    // العميل تبقى فواتيره القديمة بالاسم القديم، فكتابة اسمه الجديد كانت تُعدّ «تغيير عميل»
    // فيُرفض الحفظ بحجة رصيد سالب للعميل نفسه (التعذيب متعدد الأجهزة 2026-11-11).
    // نفس مفتاح الحفظ (saveInvoice): بلا أي فراغات، وبلا فرق حالة الأحرف
    String nameKey(String n) => n.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    final isCustomerChanged = nameKey(newCustomerName) != nameKey(oldCustomerName) &&
                              nameKey(newCustomerName) != nameKey(oldCustomer.name);
    
    double debtChange = 0.0;
    
    // Case 1: Change to Cash
    if (data.paymentType == 'نقد') {
      debtChange = -oldRemaining;
    }
    // Case 2: Customer Changed (Debt Invoice)
    else if (data.paymentType == 'دين' && isCustomerChanged) {
      debtChange = -oldRemaining; // All old debt removed from *old* customer
    }
    // Case 3: Edit Debt Invoice (Same Customer)
    else if (data.paymentType == 'دين') {
      final newRemaining = newTotal - newPaid;
      debtChange = newRemaining - oldRemaining;
    }
    
    final expectedNewBalance = currentCustomerDebt + debtChange;
    
    // 🛡️ يُمنع التعديل فقط إذا كان هو نفسه يُنقص رصيد العميل إلى ما دون الصفر.
    // عميل رصيده سالب أصلاً (له رصيد دائن، مثلاً بعد تحويل معاملة إلى تسديد) كان
    // يُمنع من أي تعديل على فواتيره — حتى تغيير التاريخ أو زيادة الكمية.
    // (وُجد في اختبار التحمّل: تعديل التاريخ وحده رُفض 5 مرات لهذا السبب)
    if (debtChange < -0.01 && expectedNewBalance < -0.01) {
      final debtToDeduct = formatNumber(-debtChange);
      String reason = '';
      String solution = '';
      
      if (isCustomerChanged) {
        reason = 'تم تغيير اسم العميل، وسيُخصم الدين من العميل القديم "${oldCustomer.name}".';
        solution = 'تأكد من أن العميل القديم لديه رصيد كافٍ، أو عدّل المعاملات أولاً.';
      } else if (data.paymentType == 'نقد') {
        reason = 'تم تحويل الفاتورة من دين إلى نقد.';
        solution = 'راجع معاملات العميل أو أبقِ الفاتورة بالدين.';
      } else {
        reason = 'تم تسديد جزء من هذه الفاتورة من سجل الديون.';
        solution = 'راجع معاملات العميل أو عدّل المبلغ المسدد.';
      }
      
      return InvoiceValidationResult(
        isValid: false,
        errorMessage: 'لا يمكن إتمام هذا التعديل!\n\n'
            'رصيد العميل "${oldCustomer.name}" الحالي: ${formatNumber(currentCustomerDebt)}\n'
            'المبلغ الذي سيُخصم: $debtToDeduct\n'
            'الرصيد المتوقع: ${formatNumber(expectedNewBalance)} (سالب!)\n\n'
            'السبب: $reason\n'
            'الحل: $solution',
      );
    }
    
    return InvoiceValidationResult(isValid: true);
  }


  // ═══════════════════════════════════════════════════════════════════════════
  // 2. Main Save Function
  // ═══════════════════════════════════════════════════════════════════════════

  Future<InvoiceSaveResult> saveInvoice(InvoiceInputData data) async {
    // 💵 الخصم والأجور والمسدد لأقرب دينار، والنصف لصالح المحل (الأسطر مقرَّبة
    //    في InvoiceItem). كل ما بعده — الفحص والحارس والحفظ — على هذه المبالغ.
    data = IqdNormalize.invoiceInput(data);
    // 🛡️ حماية الفواتير المستوردة من التعديل
    if (!data.isNewInvoice && data.invoiceToManage != null && !data.invoiceToManage!.isCreatedByMe) {
      return InvoiceSaveResult(
        success: false, 
        errorMessage: 'عذراً، لا يمكن تعديل الفواتير المستوردة لأنها أنشئت بواسطة جهاز آخر.'
      );
    }

    // 🛡️ فاتورة من نسخة احتياطية مستعادة والجهاز لم يلحق بالبقية بعد: قد تكون
    // نسختها المعروضة قديمة (DatabaseService.isRestoredRecordLocked)
    if (!data.isNewInvoice &&
        data.invoiceToManage?.id != null &&
        await _db.isRestoredRecordLocked('invoices', data.invoiceToManage!.id!)) {
      return InvoiceSaveResult(
          success: false, errorMessage: RestoredRecordLockedException.message);
    }

    // 🛡️ فاتورة محذوفة حذفاً منطقياً (معلّقة أُلغيت، أو حذف وصل بالمزامنة) لا يُحفظ فوقها:
    //    الحفظ لا يمسّ عمود الحذف، فكانت تصير «محفوظة» وهي محذوفة — لا دين يُسجَّل لها
    //    ولا مواد تُخصم، ولا تظهر إلا في قائمة التعديل.
    if (!data.isNewInvoice &&
        data.invoiceToManage?.id != null &&
        await _isInvoiceDeleted(data.invoiceToManage!.id!)) {
      return InvoiceSaveResult(
        success: false,
        errorMessage: 'هذه الفاتورة محذوفة، فلا يُحفظ تعديل عليها. أنشئ فاتورة جديدة إن أردت بيع موادها.',
      );
    }

    // 🔒 تثبيت الإدخالات: لا فاتورة جديدة ولا تعديل بتاريخ داخل فترة مثبّتة
    //    (يُفحص التاريخ الجديد والتاريخ الأصلي للفاتورة المعدّلة)
    try {
      await PeriodLock.assertOpen(data.selectedDate);
      final orig = data.invoiceToManage?.invoiceDate;
      if (!data.isNewInvoice && orig != null) await PeriodLock.assertOpen(orig);
    } catch (e) {
      return InvoiceSaveResult(success: false, errorMessage: e.toString());
    }

    // ↩️ فاتورة عليها مرتجع مبيعات مُرحَّل: لا يتغيّر عميلها ولا تُنقص مادة تحت ما أُرجع منها
    //    (وإلا عادت البضاعة للمخزن مرتين ونزل دين العميل مرتين) — lib/erp/sales/invoice_returns.dart
    if (!data.isNewInvoice && data.invoiceToManage?.id != null) {
      try {
        final d = await _db.database;
        final lines = await InvoiceReturns.baseOfLines(d, [
          for (final it in data.invoiceItems.where(_isInvoiceItemComplete))
            (
              syncUuid: it.productSyncUuid,
              name: it.productName,
              large: it.quantityLargeUnit,
              single: it.quantityIndividual,
              per: it.unitsInLargeUnit,
            ),
        ]);
        final why = await InvoiceReturns.editBlockReason(
          d,
          data.invoiceToManage!.id!,
          newBase: lines.base,
          names: lines.names,
          // نفس قاعدة الاسم في الحفظ (بلا فراغات ولا فرق حالة): «أحمد  علي» ليس عميلاً آخر
          customerChanged: _nameKey(data.customerName) != _nameKey(data.invoiceToManage!.customerName),
        );
        if (why != null) return InvoiceSaveResult(success: false, errorMessage: why);
      } catch (e) {
        debugPrint('تحذير: فحص مرتجعات الفاتورة: $e');
      }
    }

    // Re-run standard validation to be safe
    final validation = validateInvoiceData(data);
    if (!validation.isValid) {
      return InvoiceSaveResult(success: false, errorMessage: validation.errorMessage);
    }
    
    // Re-run debt validation
    final debtValidation = await validateDebtChangeWontCauseNegativeBalance(data);
    if (!debtValidation.isValid) {
      return InvoiceSaveResult(success: false, errorMessage: debtValidation.errorMessage);
    }

    // 🛡️ Pre-save guard
    final completeItems = data.invoiceItems.where(_isInvoiceItemComplete).toList();
    final double preCalculatedTotal = completeItems.fold(0.0, (sum, item) => sum + item.itemTotal);
    final double preTotalAmount = (preCalculatedTotal + data.loadingFee) - data.discount;

    final preSaveReport = await _db.financialIntegrityGuard.guardPreSaveInvoice(
      data: data,
      completeItems: completeItems,
      calculatedTotal: preCalculatedTotal,
      totalAmount: preTotalAmount,
    );
    if (!preSaveReport.canProceed) {
      final errorMsg = preSaveReport.failures.map((f) => f.errorMessage).join('; ');
      return InvoiceSaveResult(success: false, errorMessage: 'فشل فحص السلامة المالية: $errorMsg');
    }

    // 🛡️ Smart audit for edits
    if (!data.isNewInvoice && data.invoiceToManage != null) {
      try {
        await _db.financialIntegrityGuard.smartAuditInvoiceChange(
          oldInvoice: data.invoiceToManage!,
          newData: data,
        );
      } catch (_) {}
    }

    try {
      if (!data.isNewInvoice && data.invoiceToManage?.id == null) {
        throw Exception('خطأ فادح: محاولة تعديل فاتورة بدون معرّف (ID).');
      }

      Invoice? savedInvoice;

      // 📸 Save Snapshot (Before Edit)
      final currentUser = AuthService().currentUser;
      final currentUserName = currentUser?.username ?? 'System';

      if (!data.isNewInvoice && data.invoiceToManage?.id != null) {
        try {
          final hasSnapshots = await _db.hasInvoiceBeenModified(data.invoiceToManage!.id!);
          if (!hasSnapshots) {
            await _db.saveInvoiceSnapshot(
              invoiceId: data.invoiceToManage!.id!,
              snapshotType: 'original',
              notes: 'النسخة الأصلية قبل أي تعديل',
              createdBy: currentUserName,
            );
          }
          await _db.saveInvoiceSnapshot(
            invoiceId: data.invoiceToManage!.id!,
            snapshotType: 'before_edit',
            notes: 'قبل التعديل',
            createdBy: currentUserName,
          );
        } catch (e) {
          debugPrint('تحذير: فشل حفظ نسخة الفاتورة: $e');
        }
      }

      // ✏️ أحداث التعديل: كلفة محرك الترحيل تحتاج نسبة ربح المواد بلا كلفة
      double editAdHoc = 0.10;
      int? editEventId;
      if (!data.isNewInvoice) {
        try {
          editAdHoc = (await SettingsManager.getAppSettings()).defaultAdHocProfitPercentage / 100.0;
        } catch (_) {}
      }

      // 🖥️ صندوق هذه الحاسبة ومخزنها: يُختم بهما كل فاتورة جديدة منها (كفاتورة الكاشير)،
      // فيُرحَّل مقبوضها إلى صندوق الحاسبة لا الرئيسي، وتُخصم كميتها من مخزنها.
      // والفاتورة المعلّقة تُختم حين تُحفظ (يُقبض مالها حينها). التعديل لا يغيّر ختماً
      // موجوداً (مال الفاتورة قُبض يوم إنشائها في صندوقها).
      final deviceStamp = (data.isNewInvoice || data.invoiceToManage?.status == 'معلقة')
          ? await DeviceDefaults.current()
          : null;

      // 🏁 Start Transaction
      await (await _db.database).transaction((txn) async {
        Customer? customer;
        // اسم/هاتف الفاتورة المحفوظة قد يختلفان عمّا كُتب (عميل تغيّر اسمه أو هاتفه)
        String? resolvedName;
        String? resolvedPhone;
        var phoneFromCustomer = false;
        if (data.customerName.trim().isNotEmpty) {
          String? normalizedPhone;
          if (data.customerPhone.trim().isNotEmpty) {
            normalizedPhone = _normalizePhoneNumber(data.customerPhone.trim());
          }

          final normalizedName = data.customerName.trim().replaceAll(' ', '');
          String nameKey(String s) => s.replaceAll(RegExp(r'\s+'), '').toLowerCase();

          // 🛡️ قاعدة سجل الديون: الاسم (بتجاهل المسافات) يحدد الحساب — لا يُنشأ
          // حسابان بالاسم نفسه أبداً. الهاتف لا يفرّق بين الحسابات:
          //   • للعميل هاتف وكُتب غيره ⇒ الفاتورة لحسابه ويبقى هاتفه كما هو
          //     (الفاتورة تحفظ الرقم المكتوب عليها).
          //   • ليس للعميل هاتف وكُتب رقم ⇒ يُضاف الرقم إلى بطاقته.
          //   • لم يُكتب رقم ⇒ الفاتورة لحسابه وهاتفه يبقى.
          // كان البحث بالاسم + الهاتف معاً، فاسم موجود مع رقم مختلف (أو بلا رقم)
          // يُنشئ حساباً ثانياً بالاسم نفسه ويقسم دينه على حسابين.

          // 👤 تعديل فاتورة لعميلها نفسه ⇒ بالمعرّف لا بالاسم: الاسم المكتوب هو اسم الفاتورة
          // المحفوظ (وقت البيع) أو اسم العميل الحالي في بطاقته. هكذا لا يغيّر تغييرُ اسم العميل
          // ولا وجودُ حساب مكرر قديم بالاسم نفسه صاحبَ الدين. اسم غيرهما = عميل آخر (أو جديد).
          final old = data.invoiceToManage;
          if (!data.isNewInvoice && old != null && old.customerId != null) {
            final byId = await txn.query('customers',
                where: 'id = ? AND COALESCE(is_deleted, 0) = 0', whereArgs: [old.customerId], limit: 1);
            if (byId.isNotEmpty) {
              final current = Customer.fromMap(byId.first);
              final typed = nameKey(data.customerName);
              if (typed == nameKey(old.customerName) || typed == nameKey(current.name)) {
                customer = current;
              }
            }
          }

          if (customer == null) {
            final candidates = await txn.rawQuery(
              "SELECT * FROM customers WHERE REPLACE(name, ' ', '') = ? AND COALESCE(is_deleted, 0) = 0 ORDER BY id",
              [normalizedName],
            );
            if (candidates.isNotEmpty) {
              // أكثر من حساب بالاسم نفسه = تكرار قديم لم يُدمج بعد (شاشة «دمج
              // الحسابات المكررة»): نختار صاحب الهاتف نفسه إن وُجد، وإلا الأقدم.
              Map<String, Object?> picked = candidates.first;
              if (normalizedPhone != null && normalizedPhone.isNotEmpty) {
                for (final m in candidates) {
                  final p = (m['phone'] as String?)?.trim() ?? '';
                  if (p.isNotEmpty && _normalizePhoneNumber(p) == normalizedPhone) {
                    picked = m;
                    break;
                  }
                }
              }
              customer = Customer.fromMap(picked);
            }
          }

          final found = customer;
          if (found != null) {
            resolvedName = found.name;
            final cardPhone = (found.phone ?? '').trim();
            if (cardPhone.isEmpty && normalizedPhone != null && normalizedPhone.isNotEmpty) {
              // ليس للعميل هاتف: يُضاف الرقم المكتوب إلى بطاقته
              try {
                await txn.update(
                  'customers',
                  {'phone': normalizedPhone, 'last_modified_at': DateTime.now().toIso8601String()},
                  where: 'id = ?',
                  whereArgs: [found.id],
                );
                customer = found.copyWith(phone: normalizedPhone);
              } on DatabaseException catch (e) {
                // قيد UNIQUE(name, phone) القديم مع حساب مكرر لم يُدمج بعد: يبقى بلا هاتف
                if (!e.isUniqueConstraintError()) rethrow;
              }
            }
            if (normalizedPhone == null && !data.isNewInvoice) {
              // تعديل فاتورة بلا هاتف مكتوب: يُعرض هاتف العميل عليها
              resolvedPhone = found.phone;
              phoneFromCustomer = true;
            }
          } else {
            customer = Customer(
              id: null,
              name: CustomerNameClean.clean(data.customerName), // 🧹 بلا مسافات زائدة
              phone: normalizedPhone,
              address: data.customerAddress.trim(),
              createdAt: DateTime.now(),
              lastModifiedAt: DateTime.now(),
              currentTotalDebt: 0.0,
              syncUuid: const Uuid().v4(),
            );
            final insertedId = await txn.insert('customers', customer.toMap());
            customer = customer.copyWith(id: insertedId);
          }
        }

        // 🛡️ استخدام القيم المحسوبة مسبقاً من pre-save guard
        final double currentTotalAmount = preCalculatedTotal;
        final double totalAmount = preTotalAmount;

        double paid = data.paidAmount;
        if (data.invoiceToManage != null && data.paymentType == 'نقد') {
          paid = totalAmount;
        }

        if (data.discount >= currentTotalAmount) {
          throw Exception(
              'نسبة الخصم خاطئة! (الخصم: ${formatNumber(data.discount)} الإجمالي: ${formatNumber(currentTotalAmount)})');
        }

        String newStatus = 'محفوظة';
        String? normalizedPhoneForInvoice;
        if (data.customerPhone.trim().isNotEmpty) {
          normalizedPhoneForInvoice = _normalizePhoneNumber(data.customerPhone.trim());
        }

        final currentUser = AuthService().currentUser;
        
        int? nextSeq = data.invoiceToManage?.monthlySequenceNumber;
        String? invoiceNumberStr = data.invoiceToManage?.invoiceNumber;
        int? invoiceYear = data.invoiceToManage?.invoiceYear;
        int? invoiceMonth = data.invoiceToManage?.invoiceMonth;
        String? creatorDeviceIdStr = data.invoiceToManage?.creatorDeviceId;

        if (data.isNewInvoice) {
          final deviceIdNum = await InvoiceSettingsService.getInvoiceDeviceId();
          creatorDeviceIdStr = deviceIdNum.toString();
          invoiceYear = data.selectedDate.year;
          invoiceMonth = data.selectedDate.month;
          
          // 🔢 أول رقم غير مستعمل في القاعدة كلها — لا في فواتير هذا الجهاز وحدها
          // (فواتير جهاز آخر على «رقم الجهاز» نفسه كانت تصطدم: UNIQUE invoice_number)
          final n = await InvoiceNumbering.next(txn,
              deviceNum: deviceIdNum, year: invoiceYear, month: invoiceMonth);
          nextSeq = n.seq;
          invoiceNumberStr = n.number;
        }

        Invoice invoice = Invoice(
          id: data.invoiceToManage?.id,
          customerName: resolvedName ?? CustomerNameClean.clean(data.customerName),
          customerPhone: phoneFromCustomer
              ? ((resolvedPhone ?? '').trim().isEmpty ? null : _normalizePhoneNumber(resolvedPhone!.trim()))
              : normalizedPhoneForInvoice,
          customerAddress: data.customerAddress,
          installerName: (data.installerName == null || data.installerName!.isEmpty)
              ? null
              : data.installerName,
          invoiceDate: data.selectedDate,
          paymentType: data.paymentType,
          totalAmount: totalAmount,
          discount: data.discount,
          amountPaidOnInvoice: paid,
          loadingFee: data.loadingFee,
          createdAt: data.invoiceToManage?.createdAt ?? DateTime.now(),
          lastModifiedAt: DateTime.now(),
          customerId: customer?.id,
          status: newStatus,
          isLocked: false,
          // 👷 معدل نقاط المؤسس يُحفظ مع الفاتورة (يُزامَن معها)؛ بلا مؤسس = صفر
          pointsRate: (data.installerName == null || data.installerName!.trim().isEmpty) ? 0.0 : data.pointsRate,
          createdByUserId: data.invoiceToManage?.createdByUserId ?? currentUser?.id,
          createdByUsername: data.invoiceToManage?.createdByUsername ?? currentUser?.username,
          invoiceUuid: data.invoiceToManage?.invoiceUuid,
          creatorDeviceId: creatorDeviceIdStr,
          version: data.invoiceToManage?.version ?? 1,
          monthlySequenceNumber: nextSeq,
          invoiceNumber: invoiceNumberStr,
          invoiceYear: invoiceYear,
          invoiceMonth: invoiceMonth,
          isCreatedByMe: data.invoiceToManage?.isCreatedByMe ?? true,
        );

        int invoiceId;
        final invoiceMap = invoice.toMap();
        // 🛡️ النسخة تُبنى على الأكبر بين نسخة الشاشة ونسخة الصف: التسوية أو
        // تعديل سابق قد يكونان رفعاها، والبناء على نسخة الشاشة وحدها يعيد
        // رقماً سبق رفعه فتتجاهل الأجهزة الأخرى هذا التعديل.
        int? baseVersion = data.invoiceToManage?.version;
        final existingId = data.invoiceToManage?.id;
        if (!data.isNewInvoice && existingId != null) {
          final vr = await txn.query('invoices',
              columns: ['version'], where: 'id = ?', whereArgs: [existingId], limit: 1);
          final dbVersion =
              vr.isEmpty ? null : (vr.first['version'] as num?)?.toInt();
          if (dbVersion != null &&
              (baseVersion == null || dbVersion > baseVersion)) {
            baseVersion = dbVersion;
          }
        }
        await DatabaseService.stampInvoiceForSync(
          invoiceMap,
          isNew: data.isNewInvoice,
          currentVersion: baseVersion,
        );
        // ملاحظة: ربط المعاملة بـ invoice_uuid صار من مسؤولية
        // InvoiceDebtReconciler الذي يقرأه من صف الفاتورة مباشرة.

        // ✏️ حال الفاتورة قبل هذا التعديل (قبل تحديث رأسها وبنودها)
        InvoiceMoneyState? editBefore;
        if (!data.isNewInvoice && existingId != null) {
          try {
            editBefore = await InvoiceEditEvents.capture(txn, existingId,
                costOf: (d, id) => PostingEngine.invoiceCostOf(d, id, editAdHoc));
          } catch (e) {
            debugPrint('⚠️ حدث التعديل (قبل): $e');
          }
        }

        if (data.isNewInvoice) {
          // سبقنا جهاز آخر بالرقم نفسه في اللحظة نفسها؟ يُعاد الترقيم تلقائياً
          invoiceId = await InvoiceNumbering.insertNew(txn, invoiceMap);
          invoice = Invoice.fromMap(invoiceMap).copyWith(id: invoiceId);
          if (deviceStamp != null) await DeviceDefaults.stampInvoiceIn(txn, invoiceId, deviceStamp);
        } else {
          invoiceId = data.invoiceToManage!.id!;
          await txn.update('invoices', invoiceMap,
              where: 'id = ?', whereArgs: [invoiceId]);
          invoice = Invoice.fromMap(invoiceMap).copyWith(id: invoiceId);
          if (deviceStamp != null) await DeviceDefaults.stampInvoiceIn(txn, invoiceId, deviceStamp);
        }

        // ═══════════════════════════════════════════════════════════════════════════
        // Protect Items
        // ═══════════════════════════════════════════════════════════════════════════
        final products = await txn.rawQuery('SELECT * FROM products');
        final productMap = <String, Map<String, dynamic>>{};
        for (var productData in products) {
          final productName = productData['name'] as String?;
          if (productName != null) {
            productMap[productName] = productData;
          }
        }
        final resolver = _ProductResolver(products, legacyByName: productMap);

        final List<Map<String, dynamic>> itemsToInsert = [];
        for (var item in data.invoiceItems) {
          if (_isInvoiceItemComplete(item)) {
            // 📦 مادة السطر بمعرّفها أولاً، ثم بالاسم بين غير المحذوفة. كان بالاسم وحده
            //    ومن كل المواد: مادة محذوفة باسم مادة حية تأخذ الربط، فيُخصم مخزونها هي
            //    (المخزون يتبع product_sync_uuid) وتُحسب كلفتها هي.
            final productData = resolver.resolve(item.productId, item.productName);
            Product matchedProduct;

            if (productData != null) {
              matchedProduct = Product.fromMap(productData);
            } else {
              matchedProduct = Product(
                name: '',
                unit: '',
                unitPrice: 0.0,
                price1: 0.0,
                createdAt: DateTime.now(),
                lastModifiedAt: DateTime.now(),
              );
            }

            final actualCostPrice = calculateActualCostPrice(
                matchedProduct,
                item.saleType ?? 'قطعة',
                item.quantityIndividual ?? item.quantityLargeUnit ?? 0);

            final invoiceItem = item.copyWith(
              invoiceId: invoiceId,
              actualCostPrice: actualCostPrice,
              productSyncUuid: matchedProduct.syncUuid, // 🔥 الربط الذري
            );

            var itemMap = invoiceItem.toMap();
            itemMap.remove('id');
            itemsToInsert.add(itemMap);
          }
        }

        if (!data.isNewInvoice && itemsToInsert.isEmpty) {
          throw Exception('لا يمكن حفظ الفاتورة بدون أصناف مكتملة. تأكد من إدخال اسم المنتج والكمية والسعر ونوع البيع.');
        }

        // 🛡️ الضمان يُثبَّت على السطر الآن: الفاتورة الجديدة والمعلّقة حين تُحفظ تُحسب
        //    كل سطورها؛ وفي التعديل يبقى السطر القديم بضمانه ويُحسب الجديد فقط.
        await ItemWarranty.stampLines(
          txn,
          itemsToInsert,
          data.selectedDate,
          previous: data.isNewInvoice ? const [] : await ItemWarranty.previousLines(txn, invoiceId),
          fresh: data.isNewInvoice || data.invoiceToManage?.status == 'معلقة',
        );

        // 📦 المخزون: حذف البنود القديمة وإدراج الجديدة يعيد حساب الكمية
        //    تلقائياً (دفتر المخزون — مشغّلات SQLite). كان هنا «إرجاع القديم ثم
        //    خصم الجديد» بكود التطبيق فوق مشغّلين يفعلان الشيء نفسه: ضعف الفرق
        //    لبنود القطعة/المتر.
        // ✏️ تعديل فاتورة محفوظة: ما زاد «إضافة» وما نقص «مرتجع» (سجل توضيحي
        //    فقط — الأثر المالي والمخزني يحسبه الحارس والمشغّلات أدناه مرة واحدة)
        String? editSummary;
        if (!data.isNewInvoice) {
          try {
            final oldItems = await txn.query('invoice_items',
                columns: ['product_name', 'sale_type', 'quantity_individual', 'quantity_large_unit', 'item_total'],
                where: 'invoice_id = ?', whereArgs: [invoiceId]);
            editSummary = await InvoiceEditLog.record(
              txn,
              invoiceId: invoiceId,
              oldItems: oldItems,
              newItems: itemsToInsert,
              editedBy: AuthService().currentUser?.username,
            );
          } catch (e) {
            debugPrint('⚠️ سجل تعديل الفاتورة تعذّر (لا يؤثر على الحفظ): $e');
          }
        }

        // ✏️ القلم = المرتجع في الكلفة (EditCostKeeper): كلفة يوم البيع لما بقي ولما رجع، والمتوسط
        //    يُعدَّل بالكمية الراجعة قبل أن تعود للرصيد. الجديدة والمعلّقة: كما كانت.
        var keptCosts = const <String, ({double base, double value})>{};
        var avgReturned = const <int>{};
        List<Map<String, Object?>>? oldForDocs; // 📄 مستندات المرتجع/الإضافة (InvoiceEditStockDocs)
        if (!data.isNewInvoice && data.invoiceToManage?.status != 'معلقة') {
          try {
            oldForDocs = await InvoiceEditStockDocs.readOld(txn, invoiceId);
          } catch (e) {
            debugPrint('⚠️ مستندات التعديل: $e');
          }
          keptCosts = await EditCostKeeper.oldCosts(txn, invoiceId);
          avgReturned = await EditCostKeeper.returnToAverage(txn, old: keptCosts, newItems: itemsToInsert);
        }

        await txn.delete('invoice_items', where: 'invoice_id = ?', whereArgs: [invoiceId]);

        // 📦 FIFO: كلفة كل سطر من أقدم الكميات الباقية (الرصيد هنا بعد إرجاع البنود القديمة)
        final fifoTouched = await FifoCost.applyToSaleLines(txn, itemsToInsert);
        if (keptCosts.isNotEmpty) {
          await EditCostKeeper.keepSoldCost(txn, old: keptCosts, newItems: itemsToInsert);
          // المادة التي رجع منها شيء: متوسطها عُدّل أعلاه كمرتجع المبيعات، لا يُعاد من طبقات FIFO
          fifoTouched.removeAll(avgReturned);
        }
        // 📄 «مرتجع مبيعات (تعديل)» و«إضافة على فاتورة»: وصف فقط (لا مخزون ولا دين ولا قيد)،
        //    وفشلهما لا يُفشل الحفظ — كسجل التعديل.
        if (oldForDocs != null) {
          try {
            await InvoiceEditStockDocs.record(
              txn,
              invoiceId: invoiceId,
              oldItems: oldForDocs,
              newItems: itemsToInsert,
              keptValue: {for (final e in keptCosts.entries) e.key: e.value.value},
              editedBy: AuthService().currentUser?.username,
            );
          } catch (e) {
            debugPrint('⚠️ مستندات التعديل: $e');
          }
        }

        // 2. Insert new items (stock follows automatically)
        final batch = txn.batch();
        int savedItemsCount = 0;
        for (var itemMap in itemsToInsert) {
          batch.insert('invoice_items', itemMap);
          savedItemsCount++;
        }
        await batch.commit(noResult: true);
        // 📦 FIFO: كلفة المادة الآن = قيمة الباقي ÷ الرصيد
        if (fifoTouched.isNotEmpty) await FifoCost.refreshProducts(txn, fifoTouched);


        if (savedItemsCount == 0 && !data.isNewInvoice) {
          throw Exception('فشل حفظ أصناف الفاتورة. يرجى المحاولة مرة أخرى.');
        }

        // ═══════════════════════════════════════════════════════════════════════════
        // 🛡️ الحارس المحاسبي — قاعدة واحدة تحل محل الحالات الخمس السابقة
        // ═══════════════════════════════════════════════════════════════════════════
        //
        // مساهمة الفاتورة في الدين = الإجمالي − المسدد (لفواتير الدين)، وصفر للنقد.
        //
        // كان هنا خمس حالات منفصلة (نقد←دين، دين←نقد، تغيير العميل، تعديل فاتورة
        // دين، فاتورة جديدة) يختار بينها الكود بالنظر إلى
        // data.invoiceToManage.paymentType — وهو كائن من ذاكرة الشاشة قد يكون
        // قديماً. وكانت الحالة 2 تراكمية: تضيف الدين كاملاً في كل مرة تدخلها،
        // فضغطتا حفظ متتاليتان كانتا تضاعفان دين العميل.
        //
        // البديل دالة واحدة تقرأ الفاتورة من قاعدة البيانات (لا من الذاكرة)
        // وهي إدمبوتنت: تشغيلها مرة أو عشر مرات يعطي النتيجة نفسها.
        await InvoiceDebtReconciler.reconcileInvoice(
          txn,
          invoiceId,
          createMissing: true,
          reason: data.isNewInvoice
              ? 'دين فاتورة جديدة'
              : (editSummary == null ? 'تعديل فاتورة' : 'تعديل فاتورة: $editSummary'),
        );

        // ✏️ حدث التعديل بتاريخ اليوم — في المعاملة نفسها: يُحفظ مع التعديل أو لا شيء.
        //    فشله لا يُفشل الحفظ: تبقى الفاتورة على السلوك القديم (كلها بتاريخها).
        if (editBefore != null) {
          try {
            final editAfter = await InvoiceEditEvents.capture(txn, invoiceId,
                costOf: (d, id) => PostingEngine.invoiceCostOf(d, id, editAdHoc));
            if (editAfter != null) {
              editEventId = await InvoiceEditEvents.record(
                txn,
                invoiceId: invoiceId,
                before: editBefore,
                after: editAfter,
                user: AuthService().currentUser?.username,
                summary: editSummary,
              );
            }
          } catch (e) {
            debugPrint('⚠️ حدث التعديل: $e');
          }
        }

        final maps = await txn
            .query('invoices', where: 'id = ?', whereArgs: [invoiceId]);
        savedInvoice = Invoice.fromMap(maps.first);
      });

      // 🛡️ Post-save guard
      if (savedInvoice != null) {
        try {
          await _db.financialIntegrityGuard.guardPostSaveInvoice(
            savedInvoice: savedInvoice!,
            originalData: data,
            expectedItemsCount: completeItems.length,
            expectedItems: completeItems,
          );
        } catch (guardError) {
          debugPrint('⚠️ Post-save guard error (non-blocking): $guardError');
        }
      }

      // ═══════════════════════════════════════════════════════════════════════════
      // Helper: Audit Log
      // ═══════════════════════════════════════════════════════════════════════════
      try {
        if (savedInvoice != null) {
           final double totalAmount = savedInvoice!.totalAmount;
          final double discountVal = savedInvoice!.discount;
          final double paidVal = savedInvoice!.amountPaidOnInvoice;
          final int? customerId = savedInvoice!.customerId;
          
          // Invoice Log
          await _db.insertAuditLog(
            operationType: data.isNewInvoice ? 'invoice_create' : 'invoice_update',
            entityType: 'invoice',
            entityId: savedInvoice!.id!,
            oldValues: data.isNewInvoice ? null : jsonEncode({
              'total_amount': data.invoiceToManage?.totalAmount,
              'discount': data.invoiceToManage?.discount,
              'payment_type': data.invoiceToManage?.paymentType,
              'paid_amount': data.invoiceToManage?.amountPaidOnInvoice,
              'customer_id': data.invoiceToManage?.customerId,
            }),
            newValues: jsonEncode({
              'total_amount': totalAmount,
              'discount': discountVal,
              'payment_type': data.paymentType,
              'paid_amount': paidVal,
              'customer_id': customerId,
              'customer_name': data.customerName,
              'items_count': data.invoiceItems.where((i) => _isInvoiceItemComplete(i)).length,
            }),
            notes: data.isNewInvoice 
              ? 'إنشاء فاتورة جديدة' 
              : 'تعديل فاتورة - الإجمالي: $totalAmount، الخصم: $discountVal، المدفوع: $paidVal',
          );
          
          if (customerId != null) {
            await _db.insertAuditLog(
              operationType: data.isNewInvoice ? 'invoice_create' : 'invoice_update',
              entityType: 'customer',
              entityId: customerId,
              oldValues: data.isNewInvoice ? null : jsonEncode({
                'invoice_id': savedInvoice!.id,
                'total_amount': data.invoiceToManage?.totalAmount,
                'payment_type': data.invoiceToManage?.paymentType,
              }),
              newValues: jsonEncode({
                'invoice_id': savedInvoice!.id,
                'total_amount': totalAmount,
                'discount': discountVal,
                'payment_type': data.paymentType,
                'paid_amount': paidVal,
              }),
              notes: data.isNewInvoice 
                ? 'فاتورة جديدة رقم ${savedInvoice!.id} بقيمة $totalAmount' 
                : 'تعديل فاتورة رقم ${savedInvoice!.id}',
            );
          }
          
          // 🧬 فاتورة جديدة: لا نسخة عند الإنشاء — الفاتورة نفسها هي نسختها الأصلية حتى
          //    أول تعديل، وعندها تُحفظ «الأصلية» قبل التعديل (أعلاه). وفّر نسخة لكل فاتورة.
          if (!data.isNewInvoice) {
            try {
              await _db.saveInvoiceSnapshot(
                invoiceId: savedInvoice!.id!,
                snapshotType: 'after_edit',
                notes: 'بعد التعديل - الإجمالي: $totalAmount',
                createdBy: currentUserName,
              );
            } catch (_) {
              // فشل حفظ اللقطة لا يُفشل حفظ الفاتورة (اللقطة للسجل فقط)
            }
          }
        }
      } catch (auditError) {
        // Ignore
      }

      await _storage.delete(key: draftKey ?? SeatService.key('temp_invoice_data'));

      // Smart Search Training
      if (savedInvoice != null && savedInvoice!.id != null) {
        try {
          await SmartSearchService.instance.trainOnNewInvoice(savedInvoice!.id!);
        } catch (e) {
          debugPrint('⚠️ Smart Search training error (non-blocking): $e');
        }
        // 🧠 علاقات مستويات الأسعار — في الخلفية، لا ينتظرها الحفظ
        final sid = savedInvoice!.id!;
        SmartPricingService().recordInvoicePriceLevels(sid).catchError((e) {
          debugPrint('⚠️ Price-level learning error (non-blocking): $e');
        });
      }
      
      SmartSearchService.instance.forceNewSession();
      // 🛍️ طلب زبون مفتوح ربما صار هذه الفاتورة: مزامنة بعد ثوانٍ تفك حجزه (لا تنتظر الحفظ)
      SalesAgentService.afterInvoiceSaved();

      return InvoiceSaveResult(success: true, invoice: savedInvoice, editEventId: editEventId);

    } catch (e, stack) {
      debugPrint("Save Error: $e \n $stack");
       return InvoiceSaveResult(success: false, errorMessage: e.toString());
    }
  }
}

/// 📦 مادة سطر الفاتورة عند الحفظ: بالمعرّف (غير محذوفة) ← بالاسم بين غير المحذوفة ←
/// بالاسم كما كان (مواد قديمة/محذوفة، للتوافق). دالة صافية — مختبرة في
/// test/controllers/invoice_product_resolver_test.dart.
class _ProductResolver {
  _ProductResolver(List<Map<String, Object?>> rows, {required Map<String, Map<String, dynamic>> legacyByName})
      : _legacy = legacyByName {
    for (final r in rows) {
      if (((r['is_deleted'] as num?) ?? 0) != 0) continue;
      final id = (r['id'] as num?)?.toInt();
      if (id != null) _byId[id] = r;
      final name = r['name'] as String?;
      if (name != null) _byName.putIfAbsent(name, () => r);
    }
  }

  final _byId = <int, Map<String, Object?>>{};
  final _byName = <String, Map<String, Object?>>{};
  final Map<String, Map<String, dynamic>> _legacy;

  Map<String, dynamic>? resolve(int? productId, String name) =>
      (productId != null ? _byId[productId] : null) ?? _byName[name] ?? _legacy[name];
}

/// للاختبار فقط: نفس قاعدة اختيار المادة عند الحفظ.
Map<String, dynamic>? resolveInvoiceLineProductForTest(List<Map<String, Object?>> rows, int? productId, String name) {
  final legacy = <String, Map<String, dynamic>>{};
  for (final r in rows) {
    final n = r['name'] as String?;
    if (n != null) legacy[n] = r;
  }
  return _ProductResolver(rows, legacyByName: legacy).resolve(productId, name);
}
