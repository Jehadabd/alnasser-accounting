// lib/erp/inventory/internal_barcode_service.dart
//
// 🏷️ توليد باركود داخلي وحفظه في المادة (انظر InternalBarcode للصيغة).
// الحفظ عبر المسار المعتمد للمواد (DatabaseService.updateProduct) فيُرفع للفروع،
// ولا يلمس الكمية ولا الكلفة ولا الأسعار. لا يغيّر باركوداً موجوداً أبداً.

import '../../services/barcode/internal_barcode.dart';
import '../../services/database_service.dart';
import '../../services/invoice_settings_service.dart';
import '../activity/activity_log.dart';
import '../erp_common.dart';
import '../pos/scale_barcode.dart';

class InternalBarcodeService {
  InternalBarcodeService._();

  /// التوليد متسلسل داخل التطبيق: طلبان متزامنان لا يأخذان الرمز نفسه.
  static Future<void> _chain = Future.value();

  static Future<T> _serial<T>(Future<T> Function() f) {
    final run = _chain.then((_) => f());
    _chain = run.then((_) {}, onError: (_) {});
    return run;
  }

  /// رمز جديد حر (لا يُحفظ). للحقل في المحرر قبل حفظ المادة.
  static Future<String> generate() => _serial(_generate);

  static Future<String> _generate() async {
    final db = await erpDb();
    final s = await ScaleSettings.load();
    final dev = await InvoiceSettingsService.getInvoiceDeviceId();
    return InternalBarcode.next(db,
        slot: InternalBarcode.slotOf(dev), scalePrefix: s.prefix, pluLength: s.pluLength, valueLength: s.valueLength);
  }

  /// باركود المادة: الموجود كما هو، وإلا يُولَّد ويُحفظ فيها. null إن لم توجد المادة.
  static Future<String?> ensureFor(int productId) => _serial(() async {
        final dbs = DatabaseService();
        final p = await dbs.getProductById(productId);
        if (p == null || p.isDeleted) return null;
        final cur = (p.barcode ?? '').trim();
        if (cur.isNotEmpty) return cur;
        final code = await _generate();
        await dbs.updateProduct(p.copyWith(barcode: code, lastModifiedAt: DateTime.now()));
        ActivityLog.log('تعديل', 'المواد', 'باركود داخلي للمادة «${p.name}»: $code');
        return code;
      });
}
