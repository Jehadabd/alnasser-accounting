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

// ignore_for_file: avoid_print

import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';

const _keys = ['stock', 'avg', 'stockValue', 'inventory', 'cogs', 'netSales', 'cash', 'debt'];
const _names = {
  'stock': 'الرصيد',
  'avg': 'متوسط الكلفة',
  'stockValue': 'قيمة المخزون (الرصيد×المتوسط)',
  'inventory': 'حساب المخزون في الدفتر',
  'cogs': 'كلفة المبيعات',
  'netSales': 'صافي المبيعات (المبيعات − المردودات)',
  'cash': 'الصناديق',
  'debt': 'دين العميل',
};

Future<Map> _run({required bool viaPen, required bool cash, int penQty = 2, int penPrice = 3000, int seed = 0}) async {
  final h = Harness(seed: seed != 0 ? seed : (viaPen ? (cash ? 4 : 3) : (cash ? 2 : 1)));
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
    Map<String, Object?> inv(int qty, [String? uuid, int price = 3000]) => {
          if (uuid != null) 'inv': uuid,
          'name': name,
          'items': [
            {'prodId': pid, 'qty': qty, 'price': price}
          ],
          'discount': 0,
          'fee': 0,
          'paid': cash ? qty * price : 0,
          'ptype': ptype,
        };
    final s1 = await op('scen', 'invSave', inv(4));
    expect(s1['ok'], isTrue, reason: 'بيع 4: ${s1['err']}');
    final invUuid = s1['uuid'] as String;

    final p2 = await d.call('avcoPurchase', {'prod': prod, 'qty': 10, 'price': 2000}) as Map;
    expect((p2['cost'] as num).toDouble(), closeTo(1625, 0.01), reason: 'المتوسط بعد الشراء الثاني');

    if (viaPen) {
      final s2 = await op('scen', 'invSave', inv(penQty, invUuid, penPrice));
      expect(s2['ok'], isTrue, reason: 'القلم 4←$penQty: ${s2['err']}');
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
    final st = Map<String, Object?>.from(await op('seat', 'cmpState', {'prod': pid, 'cust': cust, 'inv': invUuid}));
    st['netSales'] = (st['sales'] as num) - (st['salesReturns'] as num);
    st['docs'] = (await op('seat', 'editDocs', {'inv': invUuid}))['docs'];
    return st;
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
        ..writeln('التصنيف (معلومة لا شرط): المبيعات/مردودات المبيعات — المرتجع ${_f(ret['sales'])}/${_f(ret['salesReturns'])} — '
            'القلم ${_f(pen['sales'])}/${_f(pen['salesReturns'])}')
        ..writeln('أسطر الفاتورة (كمية×كلفة): المرتجع ${ret['invLines']} — القلم ${pen['invLines']}')
        ..writeln('حساب المخزون = قيمة المخزون؟ المرتجع ${_f((ret['inventory'] as num) - (ret['stockValue'] as num))} فرق — '
            'القلم ${_f((pen['inventory'] as num) - (pen['stockValue'] as num))} فرق');
      print(rows);
      for (final r in [ret, pen]) {
        final gap = ((r['inventory'] as num) - (r['stockValue'] as num)).abs();
        if (gap > 0.5) diffs.add('${identical(r, ret) ? 'المرتجع' : 'القلم'}: حساب المخزون لا يساوي قيمة المخزون (فرق ${_f(gap)})');
      }
      // 📄 القلم أنشأ «مرتجع مبيعات (تعديل)» واحداً: قطعتان، كلفتهما يوم البيع، قيمتهما بالبيع
      final docs = (pen['docs'] as List).cast<Map>();
      print('📄 مستندات القلم: $docs — مستندات زر المرتجع (لا يُنشئ مستند تعديل): ${ret['docs']}');
      if (docs.length != 1 || docs.first['kind'] != 'return') {
        diffs.add('القلم: المتوقع مستند مرتجع واحد، والموجود $docs');
      } else {
        final d = docs.first;
        if (((d['qty'] as num) - 2).abs() > 1e-6) diffs.add('مستند المرتجع: الكمية ${d['qty']} والمتوقع 2');
        if (((d['cost'] as num) - 2000).abs() > 0.02) diffs.add('مستند المرتجع: الكلفة ${d['cost']} والمتوقع 2000');
        if (((d['sale'] as num) - 6000).abs() > 0.02) diffs.add('مستند المرتجع: القيمة ${d['sale']} والمتوقع 6000');
        // كمية المستند = ما عاد إلى المخزون (16 قبل التعديل)
        if (((pen['stock'] as num) - 16 - (d['qty'] as num)).abs() > 1e-6) {
          diffs.add('مستند المرتجع ${d['qty']} لا يطابق ما عاد للمخزون ${(pen['stock'] as num) - 16}');
        }
      }
      if ((ret['docs'] as List).isNotEmpty) diffs.add('زر المرتجع أنشأ مستند تعديل: ${ret['docs']}');
      expect(diffs, isEmpty, reason: 'القلم لا يطابق المرتجع');
    }, timeout: const Timeout(Duration(minutes: 10)));
  }

  // ✏️ القلم وحده: ما لم يُرجع يبقى بكلفة يوم البيع، والزيادة وحدها بكلفة اليوم (1625)
  for (final c in [
    (qty: 4, price: 3500, cogs: 4000.0, what: 'تعديل السعر وحده: الكلفة تبقى 4 × 1000', doc: null),
    (qty: 6, price: 3000, cogs: 4 * 1000.0 + 2 * 1625, what: 'زيادة 4←6: الزائد وحده بكلفة اليوم',
        doc: (kind: 'addition', qty: 2.0, cost: 2 * 1625.0, sale: 6000.0)),
  ]) {
    test('القلم: ${c.what}', () async {
      final st = await _run(viaPen: true, cash: false, penQty: c.qty, penPrice: c.price, seed: 10 + c.qty);
      print('\n✏️ ${c.what}: كلفة المبيعات ${_f(st['cogs'])} — المتوقع ${_f(c.cogs)} — أسطر ${st['invLines']} — '
          'المتوسط ${_f(st['avg'])} — حساب المخزون ${_f(st['inventory'])} وقيمته ${_f(st['stockValue'])}');
      expect((st['cogs'] as num).toDouble(), closeTo(c.cogs, 0.02), reason: 'كلفة المبيعات');
      expect((st['avg'] as num).toDouble(), closeTo(1625, 0.01), reason: 'البيع لا يغيّر المتوسط');
      expect(((st['inventory'] as num) - (st['stockValue'] as num)).abs(), lessThan(0.5), reason: 'حساب المخزون = قيمة المخزون');
      // 📄 تعديل السعر وحده لا مستند بضاعة؛ الزيادة «إضافة على فاتورة» واحدة بالشريحة الزائدة
      final docs = (st['docs'] as List).cast<Map>();
      print('📄 مستندات: $docs');
      final want = c.doc;
      if (want == null) {
        expect(docs, isEmpty, reason: 'تعديل السعر وحده لا يُنشئ مستند بضاعة');
      } else {
        expect(docs.length, 1, reason: 'مستند إضافة واحد');
        final d = docs.first;
        expect(d['kind'], want.kind);
        expect((d['qty'] as num).toDouble(), closeTo(want.qty, 1e-6), reason: 'كمية المستند');
        expect((d['cost'] as num).toDouble(), closeTo(want.cost, 0.02), reason: 'كلفة الشريحة الزائدة');
        expect((d['sale'] as num).toDouble(), closeTo(want.sale, 0.02), reason: 'قيمة الإضافة بالبيع');
        // كمية المستند = ما خرج من المخزون (16 قبل التعديل)
        expect(16 - (st['stock'] as num).toDouble(), closeTo(want.qty, 1e-6), reason: 'المستند = حركة المخزون');
      }
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}
