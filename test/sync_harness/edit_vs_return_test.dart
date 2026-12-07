// test/sync_harness/edit_vs_return_test.dart
//
// ⚖️ القلم مقابل «مرتجع من هذه الفاتورة» (طلب المالك 2026-12-07): إرجاع الكمية نفسها من
// فاتورة متطابقة بالطريقتين يجب أن يترك البرنامج في الحال نفسها تماماً:
//   الرصيد، متوسط الكلفة، حساب المخزون في الدفتر (= الرصيد × المتوسط)، كلفة المبيعات،
//   المبيعات، الصناديق، ودين العميل.
//
// السيناريو (متوسط مرجّح): شراء 10 بـ1000 ← بيع 4 بـ3000 ← شراء 10 بـ2000 (المتوسط 1625)
// ← إرجاع 2. الصحيح محاسبياً (كمرتجع Odoo): القطعتان تعودان بكلفة يوم بيعهما 1000،
// فالمتوسط (16×1625 + 2×1000) ÷ 18 = 1555.56، وحساب المخزون 28,000 = 18 × 1555.56.
// يُشغَّل مرتين: فاتورة آجلة (المرتجع من الدين) وفاتورة نقدية (المرتجع من الصندوق).
// كل طريقة على جهاز مستقل بقاعدة جديدة.

import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';

const _keys = ['stock', 'avg', 'stockValue', 'inventory', 'cogs', 'sales', 'cash', 'debt'];
const _names = {
  'stock': 'الرصيد',
  'avg': 'متوسط الكلفة',
  'stockValue': 'قيمة المخزون (الرصيد×المتوسط)',
  'inventory': 'حساب المخزون في الدفتر',
  'cogs': 'كلفة المبيعات',
  'sales': 'المبيعات',
  'cash': 'الصناديق',
  'debt': 'دين العميل',
};

Future<Map> _run({required bool viaPen, required bool cash}) async {
  final h = Harness(seed: viaPen ? (cash ? 4 : 3) : (cash ? 2 : 1));
  try {
    await h.spawn('D', prefs: const {}, online: false);
    final d = h.d('D');
    Future<Map> op(String group, String name, Map<String, Object?> a) async =>
        (await d.call(group, {'op': name, 'args': a}, const Duration(minutes: 2))) as Map;

    const name = 'عميل المقارنة';
    final cust = await d.call('addCustomer', {'name': name}) as String?;
    final prod = await d.call('addProduct', {'name': 'مادة المقارنة', 'stock': 0}) as String?;
    expect(cust, isNotNull);
    expect(prod, isNotNull);
    final ids = (await op('scen', 'prodIds', {}))['rows'] as List;
    final pid = (ids.firstWhere((r) => r['uuid'] == prod) as Map)['id'] as int;

    final p1 = await d.call('avcoPurchase', {'prod': prod, 'qty': 10, 'price': 1000}) as Map;
    expect((p1['cost'] as num).toDouble(), 1000, reason: 'كلفة الشراء الأول');

    final ptype = cash ? 'نقد' : 'دين';
    Map<String, Object?> inv(int qty, [String? uuid]) => {
          if (uuid != null) 'inv': uuid,
          'name': name,
          'items': [
            {'prodId': pid, 'qty': qty, 'price': 3000}
          ],
          'discount': 0,
          'fee': 0,
          'paid': cash ? qty * 3000 : 0,
          'ptype': ptype,
        };
    final s1 = await op('scen', 'invSave', inv(4));
    expect(s1['ok'], isTrue, reason: 'بيع 4: ${s1['err']}');
    final invUuid = s1['uuid'] as String;

    final p2 = await d.call('avcoPurchase', {'prod': prod, 'qty': 10, 'price': 2000}) as Map;
    expect((p2['cost'] as num).toDouble(), closeTo(1625, 0.01), reason: 'المتوسط بعد الشراء الثاني');

    if (viaPen) {
      final s2 = await op('scen', 'invSave', inv(2, invUuid));
      expect(s2['ok'], isTrue, reason: 'القلم 4←2: ${s2['err']}');
    } else {
      final r = await d.call('salesReturn', {
        'cust': cust,
        'inv': invUuid,
        'items': [
          {'prod': prod, 'qty': 2, 'price': 3000}
        ],
        'mode': cash ? 'cash' : 'credit',
      }) as Map;
      expect(r['ok'], isTrue, reason: 'مرتجع 2: ${r['err']}');
    }
    return await op('seat', 'cmpState', {'prod': pid, 'cust': cust, 'inv': invUuid});
  } finally {
    await h.dispose();
  }
}

String _f(Object? v) => v is num ? v.toStringAsFixed(2) : '$v';

void main() {
  for (final cash in [false, true]) {
    final kind = cash ? 'فاتورة نقدية' : 'فاتورة آجلة';
    test('القلم = المرتجع: $kind', () async {
      final ret = await _run(viaPen: false, cash: cash);
      final pen = await _run(viaPen: true, cash: cash);
      final rows = StringBuffer('\n⚖️ $kind — إرجاع 2 من 4 (بيعت بكلفة 1000، المتوسط الآن 1625)\n')
        ..writeln('${'البند'.padRight(32)}  ${'المرتجع'.padLeft(12)}  ${'القلم'.padLeft(12)}');
      final diffs = <String>[];
      for (final k in _keys) {
        final a = (ret[k] as num).toDouble(), b = (pen[k] as num).toDouble();
        final same = (a - b).abs() < 0.02;
        rows.writeln('${_names[k]!.padRight(32)}  ${_f(a).padLeft(12)}  ${_f(b).padLeft(12)}${same ? '' : '   ✗'}');
        if (!same) diffs.add('${_names[k]}: المرتجع ${_f(a)} والقلم ${_f(b)}');
      }
      rows
        ..writeln('أسطر الفاتورة (كمية×كلفة): المرتجع ${ret['invLines']} — القلم ${pen['invLines']}')
        ..writeln('حساب المخزون = قيمة المخزون؟ المرتجع ${_f((ret['inventory'] as num) - (ret['stockValue'] as num))} فرق — '
            'القلم ${_f((pen['inventory'] as num) - (pen['stockValue'] as num))} فرق');
      print(rows);
      for (final r in [ret, pen]) {
        final gap = ((r['inventory'] as num) - (r['stockValue'] as num)).abs();
        if (gap > 0.5) diffs.add('${identical(r, ret) ? 'المرتجع' : 'القلم'}: حساب المخزون لا يساوي قيمة المخزون (فرق ${_f(gap)})');
      }
      expect(diffs, isEmpty, reason: 'القلم لا يطابق المرتجع');
    }, timeout: const Timeout(Duration(minutes: 10)));
  }
}
