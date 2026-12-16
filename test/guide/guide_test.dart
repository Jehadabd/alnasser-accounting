// ✨ مساعد الناصر: الخريطة والبحث المحلي، الشرح الحي (أرني الطريق / انتقل الآن)، وطلب الخادم.

import 'dart:convert';
import 'dart:io';

import 'package:alnaser/guide/guide_coach.dart';
import 'package:alnaser/guide/guide_kb.dart';
import 'package:alnaser/guide/guide_service.dart';
import 'package:alnaser/guide/guide_sheet.dart';
import 'package:alnaser/guide/guide_targets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _kb = GuideKb.parse(File('assets/guide/guide_kb.json').readAsStringSync());

GuideTopic _topic(String title) => _kb.topics.firstWhere((t) => t.title == title);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('📘 الخريطة والبحث المحلي', () {
    test('الخريطة محدّثة مع الكود (نفس ما يبنيه tool/guide/build_guide_kb.mjs)', () async {
      final r = await Process.run('node', ['tool/guide/build_guide_kb.mjs', '--check']);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    }, skip: Process.runSync('where', ['node'], runInShell: true).exitCode != 0 ? 'node غير مثبت' : false);

    test('أسئلة المستخدم بالعامية والفصحى تصل للشرح الصحيح', () {
      String first(String q) => _kb.search(q).first.topic.title;
      expect(first('كيف أدخل إلى المواد'), 'الوصول إلى المواد');
      expect(first('ما هي كلفة القطعة في إدخال البضاعة'), 'كلفة القطعة');
      expect(first('شنو الكمية الافتتاحية؟'), 'الكمية الافتتاحية');
      expect(first('وين الإيصالات بالكاشير'), 'إيصالات الكاشير');
      expect(first('كيف أضيف موظف'), 'إضافة موظف وصلاحياته');
      expect(first('كيف أرجع فاتورة'), 'تعديل فاتورة أو إرجاعها');
      // داخل الشاشات والشروح اليدوية
      expect(first('كيف أسحب أموال من رأس المال'), 'سحب المالك (مسحوبات من رأس المال)');
      expect(first('كيف أضيف دين'), 'إضافة دين أو تسديد لعميل');
      expect(first('كيف أضيف موعد مطالبة بالسداد'), 'إضافة موعد مطالبة بالسداد وضبطه');
      expect(first('أين الرقم الضريبي'), 'الرقم الضريبي');
      expect(first('ما هو فحص السلامة المالية'), 'فحص السلامة المالية للعميل');
    });

    test('الخريطة تغطي ما داخل الشاشات، والخطوات بعد الأزرار تظهر في الطريق', () {
      expect(_kb.topics.length, greaterThan(2000));
      final t = _topic('فحص السلامة المالية للعميل');
      expect(t.path, ['home:سجل الديون']);
      expect(t.steps, ['صفحة العميل (اضغط اسم العميل)']);
      expect(t.breadcrumb, 'الرئيسية ← سجل الديون ← صفحة العميل (اضغط اسم العميل)');
    });

    test('الجواب المحلي يكفي للسؤال الواضح، والسؤال الغامض أو خارج البرنامج يذهب للنموذج', () {
      expect(GuideKb.confident(_kb.search('ما هي الكمية الافتتاحية')), isTrue);
      expect(GuideKb.confident(_kb.search('اكتب لي قصيدة عن البحر')), isFalse);
      expect(_kb.search('كيف ماذا اين'), isEmpty);
    });

    test('التطبيع: الهمزات والتاء المربوطة والتشكيل والأرقام الهندية', () {
      expect(normalizeArabic('إِدْخَال بَضَاعَةٌ ١٢'), 'ادخال بضاعه 12');
      expect(guideTokens('وبالمواد والكمية'), ['مواد', 'كميه']);
    });

    test('كل هدف ui: في الخريطة موجود في كود البرنامج كـ GuideTarget', () {
      final code = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .map((f) => f.readAsStringSync())
          .join('\n');
      final ui = {
        for (final t in _kb.topics) ...[...t.path, if (t.focus != null) t.focus!].where((p) => p.startsWith('ui:'))
      };
      expect(ui, isNotEmpty);
      for (final id in ui) {
        expect(code.contains("id: '$id'"), isTrue, reason: 'لا يوجد GuideTarget(id: \'$id\')');
      }
      // ومسارات الأقسام والإعدادات تبدأ بزر في الرئيسية
      for (final t in _kb.topics) {
        expect(t.path.first, matches(RegExp(r'^(home|ui):')), reason: t.title);
      }
    });
  });

  group('🔴 الشرح الحي', () {
    setUp(() {
      GuideCoach.tick = const Duration(milliseconds: 20);
      GuideCoach.findTimeout = const Duration(milliseconds: 400);
    });

    testWidgets('انتقل الآن: يضغط الأزرار بالترتيب كما يضغطها المستخدم، ثم يؤشّر على الحقل مع الشرح', (t) async {
      final nav = await _app(t);
      final topic = _fake(path: ['home:المخزون', 'tile:المواد'], focus: 'field:الكلفة');
      final run = GuideCoach.instance.start(topic, GuideMode.go);
      await _settle(t);
      expect(find.text('شاشة المواد'), findsOneWidget);
      expect(find.byKey(const ValueKey('guideBubble')), findsOneWidget);
      expect(find.textContaining('شرح تجريبي'), findsOneWidget);
      expect(GuideCoach.instance.rect, isNotNull);
      await t.tap(find.text('فهمت'));
      await _settle(t);
      await run;
      expect(GuideCoach.instance.active, isFalse);
      expect(nav.currentState!.canPop(), isTrue);
    });

    testWidgets('أرني الطريق: إطار على الزر الأول، ولا ينتقل حتى يضغطه المستخدم بيده', (t) async {
      await _app(t);
      GuideCoach.instance.start(_fake(path: ['home:المخزون', 'tile:المواد']), GuideMode.tour);
      await _settle(t);
      expect(GuideCoach.instance.target, 'home:المخزون');
      expect(find.textContaining('اضغط «المخزون»'), findsOneWidget);
      expect(find.text('شاشة المخزون'), findsNothing);
      await t.tap(find.text('زر المخزون'));
      await _settle(t);
      expect(find.text('شاشة المخزون'), findsOneWidget);
      expect(GuideCoach.instance.target, 'tile:المواد');
      await t.tap(find.text('زر المواد'));
      await _settle(t);
      expect(find.text('شاشة المواد'), findsOneWidget);
      expect(find.textContaining('وصلت'), findsOneWidget);
      await _end(t);
    });

    testWidgets('يرجع إلى الرئيسية بإغلاق الشاشات العادية، لكنه لا يغلق شاشة تحمي عملاً غير محفوظ', (t) async {
      final nav = await _app(t);
      nav.currentState!.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('شاشة عادية'))));
      await _settle(t);
      GuideCoach.instance.start(_fake(path: ['home:المخزون']), GuideMode.go);
      await _settle(t);
      expect(find.text('شاشة المخزون'), findsOneWidget, reason: 'أُغلقت الشاشة العادية ثم ضُغط الزر');

      await _end(t);
      nav.currentState!.popUntil((r) => r.isFirst);
      nav.currentState!.push(MaterialPageRoute(
          builder: (_) => const PopScope(canPop: false, child: Scaffold(body: Text('فاتورة غير محفوظة')))));
      await _settle(t);
      GuideCoach.instance.start(_fake(path: ['home:المخزون']), GuideMode.go);
      await _settle(t);
      expect(find.text('فاتورة غير محفوظة'), findsOneWidget);
      expect(find.textContaining('أغلق الشاشة المفتوحة أولاً'), findsOneWidget);
      await _end(t);
    });

    testWidgets('خطوات بعد الأزرار: يصل بالإطار ثم يقول الباقي بالكلمات وينتظر «فهمت»', (t) async {
      await _app(t);
      final run = GuideCoach.instance.start(
          const GuideTopic(
              id: 'kS',
              title: 'فحص السلامة',
              area: '',
              text: 'يقارن الرصيد',
              keys: [],
              path: ['home:المخزون'],
              steps: ['صفحة العميل (اضغط اسم العميل)', 'خيارات إضافية']),
          GuideMode.go);
      await _settle(t);
      expect(find.text('شاشة المخزون'), findsOneWidget);
      expect(find.textContaining('① صفحة العميل (اضغط اسم العميل)'), findsOneWidget);
      expect(find.textContaining('② خيارات إضافية'), findsOneWidget);
      expect(GuideCoach.instance.active, isTrue, reason: 'يبقى حتى يضغط المستخدم «فهمت»');
      await t.tap(find.text('فهمت'));
      await _settle(t);
      await run;
      expect(GuideCoach.instance.active, isFalse);
    });

    testWidgets('زر غير موجود (لا صلاحية أو غير مفعّل): يقول ذلك ولا يفتح شيئاً', (t) async {
      await _app(t);
      GuideCoach.instance.start(_fake(path: ['home:المحاسبة']), GuideMode.go);
      await t.pump(const Duration(milliseconds: 600));
      await _settle(t);
      expect(find.textContaining('لم أجد «المحاسبة»'), findsOneWidget);
      await _end(t);
    });

    testWidgets('الصلاحية: انتقل الآن يستدعي فحص الزر نفسه، فإن رفض لا تُفتح الشاشة', (t) async {
      await _app(t, allowMaterials: false);
      GuideCoach.instance.start(_fake(path: ['home:المخزون', 'tile:المواد']), GuideMode.go);
      await _settle(t);
      expect(find.text('شاشة المواد'), findsNothing);
      expect(find.text('لا تملك الصلاحية'), findsOneWidget);
      await _end(t);
    });
  });

  group('☁️ طلب الخادم', () {
    GuideService svc(MockClient c) =>
        GuideService(client: c, serverUrl: () async => 'https://srv.example', license: () => 'LIC');

    test('يرسل السؤال وأرقام المواضيع والنسخة بترخيص البرنامج فقط، ويحفظ الجواب على الجهاز', () async {
      final id = _topic('كلفة القطعة').id;
      final sent = <http.Request>[];
      final s = svc(MockClient((r) async {
        sent.add(r);
        return http.Response(jsonEncode({'answer': 'الكلفة هي…', 'topic': id}), 200, headers: {'content-type': 'application/json; charset=utf-8'});
      }));
      final a = await s.ask(_kb, '  ما هي الكلفة؟ ', hints: [id]);
      expect(a.text, 'الكلفة هي…');
      expect(a.topic?.title, 'كلفة القطعة');
      expect(sent.single.url.toString(), 'https://srv.example/api/v1/guide');
      expect(sent.single.headers['authorization'], 'License LIC');
      expect(jsonDecode(sent.single.body), {'q': 'ما هي الكلفة؟', 'hints': [id], 'kb': _kb.version});
      final again = await s.ask(_kb, 'ما هى الكلفه؟');
      expect(again.cached, isTrue);
      expect(sent, hasLength(1));
    });

    test('موضوع غير موجود في الخريطة يُهمل؛ «مشغول» يعيد مدة الانتظار؛ والسؤال الطويل يُرفض قبل الإرسال', () async {
      final s1 = svc(MockClient((_) async => http.Response(jsonEncode({'answer': 'x', 'topic': 'kXXXXXX'}), 200)));
      expect((await s1.ask(_kb, 'سؤال')).topic, isNull);
      final s2 = svc(MockClient((_) async => http.Response(jsonEncode({'error': 'busy', 'message': 'مشغول', 'retryAfter': 20}), 503,
          headers: {'content-type': 'application/json; charset=utf-8'})));
      await expectLater(
          s2.ask(_kb, 'سؤال آخر'),
          throwsA(isA<GuideException>()
              .having((e) => e.busy, 'busy', isTrue)
              .having((e) => e.retryAfter, 'retryAfter', const Duration(seconds: 20))));
      var called = false;
      final s3 = svc(MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      }));
      await expectLater(s3.ask(_kb, 'ا' * 301), throwsA(isA<GuideException>()));
      expect(called, isFalse);
    });

    testWidgets('النافذة: السؤال الواضح يُجاب محلياً بلا خادم، والغامض يسأل النموذج', (t) async {
      var calls = 0;
      final s = svc(MockClient((_) async {
        calls++;
        return http.Response(jsonEncode({'answer': 'أنا مساعد لبرنامج الناصر فقط'}), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }));
      await t.pumpWidget(MaterialApp(home: Scaffold(body: GuideSheet(kb: _kb, service: s))));
      await t.enterText(find.byKey(const ValueKey('guideQuestion')), 'ما هي الكمية الافتتاحية');
      await t.tap(find.byKey(const ValueKey('guideSend')));
      await t.pumpAndSettle();
      expect(find.text('الكمية الافتتاحية'), findsWidgets);
      expect(find.text('أرني الطريق'), findsWidgets);
      expect(calls, 0);

      await t.enterText(find.byKey(const ValueKey('guideQuestion')), 'اكتب لي قصيدة');
      await t.tap(find.byKey(const ValueKey('guideSend')));
      await t.pumpAndSettle();
      expect(calls, 1);
      expect(find.byKey(const ValueKey('guideAnswer')), findsOneWidget);
    });
  });
}

GuideTopic _fake({required List<String> path, String? focus}) => GuideTopic(
      id: 'kTEST', title: 'موضوع تجريبي', area: '', text: 'شرح تجريبي للحقل', keys: const [], path: path, focus: focus);

/// يوقف الشرح ويترك حلقاته تنتهي (لا مؤقتات معلّقة بعد التجربة).
Future<void> _end(WidgetTester t) async {
  GuideCoach.instance.stop();
  await t.pump(const Duration(milliseconds: 100));
  await t.pump(const Duration(milliseconds: 100));
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 40; i++) {
    await t.pump(const Duration(milliseconds: 30));
  }
}

/// برنامج مصغّر: الرئيسية ← المخزون ← المواد (فيها حقل الكلفة).
Future<GlobalKey<NavigatorState>> _app(WidgetTester t, {bool allowMaterials = true}) async {
  final nav = GlobalKey<NavigatorState>();
  void openMaterials(BuildContext c) {
    if (!allowMaterials) {
      ScaffoldMessenger.of(c).showSnackBar(const SnackBar(content: Text('لا تملك الصلاحية')));
      return;
    }
    Navigator.of(c).push(MaterialPageRoute(
        builder: (_) => const Scaffold(
            body: Column(children: [Text('شاشة المواد'), GuideTarget(id: 'field:الكلفة', child: SizedBox(width: 200, height: 40, child: TextField()))]))));
  }

  void openInventory(BuildContext c) => Navigator.of(c).push(MaterialPageRoute(
      builder: (c2) => Scaffold(
            body: Column(children: [
              const Text('شاشة المخزون'),
              Builder(
                builder: (c3) => GuideTarget(
                  id: 'tile:المواد',
                  onActivate: () => openMaterials(c3),
                  child: TextButton(onPressed: () => openMaterials(c3), child: const Text('زر المواد')),
                ),
              ),
            ]),
          )));

  await t.pumpWidget(MaterialApp(
    navigatorKey: nav,
    builder: (c, child) => GuideCoachHost(navigatorKey: nav, child: child!),
    home: Scaffold(
      body: Builder(
        builder: (c) => GuideTarget(
          id: 'home:المخزون',
          onActivate: () => openInventory(c),
          child: TextButton(onPressed: () => openInventory(c), child: const Text('زر المخزون')),
        ),
      ),
    ),
  ));
  await t.pump();
  return nav;
}
