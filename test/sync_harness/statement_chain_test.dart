// test/sync_harness/statement_chain_test.dart
//
// 🔗 كشف العميل على شاشة واحدة: معاملة تُضاف بتاريخ أقدم من سطر موجود (وصل قبض بتاريخ
// سابق، أو تسديد تُسقط ثانيته أجزاءها كما يكتبه وصل القبض) تنزل في منتصف الكشف. يجب أن
// يبقى «الرصيد قبل/بعد» لكل سطر = الرصيد قبله + مبلغه، بترتيب الكشف (التاريخ ثم الرقم).
// كشفه اختبار الشاشات (seats_test) في 2026-12-05: insertTransaction كان يفترض أن المعاملة
// الجديدة آخر سطر فلا يعيد السلسلة بعدها.

import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';

void main() {
  test('كشف العميل: معاملة بتاريخ أقدم لا تكسر «الرصيد قبل/بعد»', () async {
    final h = Harness(seed: 1);
    try {
      await h.spawn('D', prefs: const {}, online: false);
      final c = await h.d('D').call('addCustomer', {'name': 'عميل الكشف'}) as String?;
      expect(c, isNotNull);
      Future<Map> op(String group, String name, Map<String, Object?> a) async =>
          (await h.d('D').call(group, {'op': name, 'args': a}, const Duration(minutes: 2))) as Map;
      Future<void> tx(double amount, DateTime at, String note) async {
        final r = await op('seat', 'addTxAt', {'cust': c, 'amount': amount, 'date': at.toIso8601String(), 'note': note});
        expect(r['ok'], isTrue, reason: '$note: ${r['err']}');
      }

      final now = DateTime.now();
      await tx(100000, now.subtract(const Duration(days: 3)), 'دين قبل 3 أيام');
      await tx(50000, now.subtract(const Duration(days: 1)), 'دين أمس');
      await tx(20000, now, 'دين اليوم');
      // ⬅️ وصل قبض بتاريخ قبل يومين: ينزل بين الأول والثاني
      await tx(-30000, now.subtract(const Duration(days: 2)), 'تسديد بتاريخ سابق');
      // ⬅️ تسديد في الثانية نفسها بلا أجزائها (كما يكتبه وصل القبض): يسبق «دين اليوم»
      await tx(-5000, DateTime(now.year, now.month, now.day, now.hour, now.minute, now.second), 'تسديد بثانية مقطوعة');

      final cc = await op('scen', 'chainCheck', {
        'custs': [c]
      });
      expect(cc['problems'], isEmpty, reason: 'سلسلة كشف العميل منحرفة');
      final cu = await op('scen', 'custByUuid', {'cust': c});
      expect((cu['debt'] as num).toDouble(), 135000);
      expect((cu['txsum'] as num).toDouble(), 135000);
    } finally {
      await h.dispose();
    }
  });
}
