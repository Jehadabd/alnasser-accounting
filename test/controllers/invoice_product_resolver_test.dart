// test/controllers/invoice_product_resolver_test.dart
//
// 📦 اختيار مادة سطر الفاتورة عند الحفظ (InvoiceController) بكود البرنامج نفسه:
// المخزون يُخصم من المادة المختارة هنا، فاختيار مادة محذوفة بالاسم نفسه = خصم خاطئ.

import 'package:alnaser/controllers/invoice_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final rows = <Map<String, Object?>>[
    {'id': 1, 'name': 'شامبو', 'is_deleted': 0, 'sync_uuid': 'live'},
    {'id': 9, 'name': 'شامبو', 'is_deleted': 1, 'sync_uuid': 'dead'},
    {'id': 5, 'name': 'صابون قديم', 'is_deleted': 1, 'sync_uuid': 'old'},
    {'id': 7, 'name': 'معجون', 'is_deleted': 0, 'sync_uuid': 'paste'},
  ];

  String? uuid(int? id, String name) => resolveInvoiceLineProductForTest(rows, id, name)?['sync_uuid'] as String?;

  test('بالمعرّف أولاً حتى لو تغيّر الاسم', () {
    expect(uuid(7, 'معجون أسنان'), 'paste');
  });

  test('بالاسم: الحية تسبق المحذوفة ذات الاسم نفسه', () {
    expect(uuid(null, 'شامبو'), 'live');
  });

  test('معرّف مادة محذوفة لا يُعتمد — يُبحث بالاسم بين الحية', () {
    expect(uuid(9, 'شامبو'), 'live');
  });

  test('مادة محذوفة لا بديل حياً لها: كما كان (للتوافق مع الفواتير القديمة)', () {
    expect(uuid(null, 'صابون قديم'), 'old');
  });

  test('لا مادة ⇒ null (سطر حر)', () {
    expect(uuid(null, 'غير موجودة'), isNull);
  });
}
