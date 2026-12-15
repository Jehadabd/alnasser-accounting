// test/sales_agent/sales_plan_tab_test.dart
//
// 💳 تبويب «الباقة» في البرنامج: يعرض ما يرسله الخادم — باقة سارية بالمتبقي، منتهية، ملغاة، أو بلا باقة —
// وتوزيع الرصيد يُرسل للخادم. بخادم وهمي (لا شبكة ولا ترخيص).

import 'dart:convert';

import 'package:alnaser/sales_agent/sales_agent_client.dart';
import 'package:alnaser/sales_agent/sales_agent_screen.dart';
import 'package:alnaser/sales_agent/sales_agent_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> _usage({Map<String, dynamic>? plan, String? stopped, List<Map<String, dynamic>> items = const []}) => {
      'plan': plan,
      if (stopped != null) 'stopped': stopped,
      'alloc': <String, dynamic>{},
      'waBonus': 0,
      'items': items,
      'telegram': {'linked': true},
    };

final _active = {
  'id': 'pro35',
  'label': 'الأعمال',
  'price': 35000,
  'ownKeys': false,
  'active': true,
  'start': DateTime(2026, 12, 1).millisecondsSinceEpoch,
  'until': DateTime(2026, 12, 31).millisecondsSinceEpoch,
  'cycleEnd': DateTime(2027, 1, 1).millisecondsSinceEpoch,
  'pages': 1,
  'waNumbers': 1,
  'weeklyReport': false,
};

final _items = [
  {'kind': 'wa', 'label': 'ردود واتساب', 'daily': false, 'metered': true, 'limit': 1500, 'base': 1500, 'used': 1200},
  {'kind': 'invoice', 'label': 'فواتير الموردين', 'daily': false, 'metered': true, 'limit': 100, 'base': 100, 'used': 100},
];

/// خادم وهمي: /usage بالرد المعطى، /whatsapp، و/plan/alloc يُسجَّل.
List<http.Request> _serve(Map<String, dynamic> usage) {
  final sent = <http.Request>[];
  SalesAgentService.clientForTest = () => SalesAgentClient(
        'https://agent.test',
        'LIC',
        client: MockClient((req) async {
          sent.add(req);
          final body = switch (req.url.path) {
            '/api/v1/usage' => usage,
            '/api/v1/whatsapp' => {'allowed': 1, 'channels': [], 'request': null},
            '/api/v1/plan/alloc' => {'ok': true},
            _ => {'error': 'not_found'},
          };
          return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json; charset=utf-8'});
        }),
      );
  return sent;
}

Future<void> _pump(WidgetTester t) async {
  t.view.physicalSize = const Size(1200, 3000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(const MaterialApp(home: Scaffold(body: SalesPlanTabForTest())));
  await t.pumpAndSettle();
}

void main() {
  tearDown(() => SalesAgentService.clientForTest = null);

  testWidgets('باقة سارية: اسمها، والمستعمل من كل بند، والبند المكتمل يقول إن الرد الآلي عليه متوقف', (t) async {
    _serve(_usage(plan: _active, items: _items));
    await _pump(t);
    expect(find.text('باقة الأعمال'), findsOneWidget);
    expect(find.text('1200 من 1500'), findsOneWidget);
    expect(find.text('100 من 100'), findsOneWidget);
    expect(find.textContaining('اكتمل: الرد الآلي على هذا البند متوقف'), findsOneWidget);
  });

  testWidgets('باقة منتهية: الموظف متوقف وإعداداتك محفوظة', (t) async {
    _serve(_usage(plan: {..._active, 'active': false}, items: _items));
    await _pump(t);
    expect(find.textContaining('انتهى الاشتراك: الموظف متوقف وإعداداتك محفوظة'), findsOneWidget);
  });

  testWidgets('باقة ملغاة: رسالة الإلغاء لا رسالة «لا باقة»', (t) async {
    _serve(_usage(stopped: 'أُلغيت باقة الموظف الذكي'));
    await _pump(t);
    expect(find.text('أُلغيت باقة الموظف الذكي'), findsOneWidget);
    expect(find.text('لا باقة مسجّلة للموظف الذكي'), findsNothing);
  });

  testWidgets('بلا باقة: يعمل بمفاتيح المحل', (t) async {
    _serve(_usage());
    await _pump(t);
    expect(find.text('لا باقة مسجّلة للموظف الذكي'), findsOneWidget);
  });

  testWidgets('توزيع الرصيد: تقليل الفواتير ثم الحفظ يُرسل للخادم', (t) async {
    final sent = _serve(_usage(plan: _active, items: _items));
    await _pump(t);
    final slider = find.byType(Slider).first;
    await t.drag(slider, const Offset(-2000, 0));
    await t.pumpAndSettle();
    await t.tap(find.text('حفظ التوزيع'));
    await t.pumpAndSettle();
    final put = sent.where((r) => r.url.path == '/api/v1/plan/alloc').toList();
    expect(put, hasLength(1));
    expect(jsonDecode(put.single.body), {'alloc': {'invoice': 0}});
  });
}
