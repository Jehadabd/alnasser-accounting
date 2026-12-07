// flutter test test/widgets/keyboard_nav_test.dart
import 'package:alnaser/widgets/keyboard_nav.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final navKey = GlobalKey<NavigatorState>();

  Widget app(Widget home) => MaterialApp(
        navigatorKey: navKey,
        builder: (context, child) => KeyboardNav(navigatorKey: navKey, child: child!),
        home: home,
      );

  testWidgets('↓/↑ في خانة سطر واحد تنقل بين الخانات، وفي خانة متعددة الأسطر لا', (t) async {
    final a = FocusNode(), b = FocusNode(), c = FocusNode(), save = FocusNode();
    final notes = TextEditingController(text: 'سطر أول\nسطر ثانٍ');
    await t.pumpWidget(app(Scaffold(
      body: Column(children: [
        TextField(focusNode: a),
        TextField(focusNode: b),
        TextField(focusNode: c, controller: notes, maxLines: 4),
        ElevatedButton(focusNode: save, onPressed: () {}, child: const Text('حفظ')),
      ]),
    )));
    a.requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    expect(b.hasFocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pump();
    expect(a.hasFocus, isTrue);
    // متعددة الأسطر (الملاحظات): المؤشر في آخر النص ⇒ ↑ يصعد سطراً داخلها ولا يخرج…
    c.requestFocus();
    await t.pump();
    notes.selection = TextSelection.collapsed(offset: notes.text.length);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pump();
    expect(c.hasFocus, isTrue);
    // …و↓ والمؤشر في آخر النص ⇒ زر الحفظ
    notes.selection = TextSelection.collapsed(offset: notes.text.length);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    expect(save.hasFocus, isTrue);
  });

  testWidgets('Esc داخل خانة يخرج منها أولاً، والثانية ترجع للشاشة السابقة', (t) async {
    final f = FocusNode();
    await t.pumpWidget(app(Builder(
      builder: (ctx) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () => Navigator.of(ctx).push(MaterialPageRoute(
              builder: (_) => Scaffold(body: TextField(focusNode: f, autofocus: true)),
            )),
            child: const Text('افتح'),
          ),
        ),
      ),
    )));
    await t.tap(find.text('افتح'));
    await t.pumpAndSettle();
    expect(f.hasFocus, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(f.hasFocus, isFalse);
    expect(find.byType(TextField), findsOneWidget); // ما زلنا في الشاشة
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNothing); // رجعنا
    expect(find.text('افتح'), findsOneWidget);
  });

  testWidgets('Esc في نافذة لها ملاحها الخاص يرجع خطوة داخلها، لا يغلقها كلها', (t) async {
    final inner = GlobalKey<NavigatorState>();
    await t.pumpWidget(app(Scaffold(
      body: Navigator(
        key: inner,
        onGenerateRoute: (_) => MaterialPageRoute(builder: (_) => const Scaffold(body: Text('سجل الديون'))),
      ),
    )));
    inner.currentState!.push(MaterialPageRoute(builder: (_) => Scaffold(body: ElevatedButton(onPressed: () {}, child: const Text('تسديد')))));
    await t.pumpAndSettle();
    expect(find.text('تسديد'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text('تسديد'), findsNothing);
    expect(find.text('سجل الديون'), findsOneWidget); // ما زلنا في النافذة
  });

  testWidgets('إطار لوحة المفاتيح: على الزر نعم، وعلى خانة الكتابة لا (لها إطار تركيزها)', (t) async {
    final field = FocusNode(), button = FocusNode();
    await t.pumpWidget(app(Scaffold(
      body: Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(width: 200, child: TextField(focusNode: field)),
          ElevatedButton(focusNode: button, onPressed: () {}, child: const Text('حفظ')),
        ]),
      ),
    )));
    final ring = find.descendant(of: find.byType(FocusRingOverlay), matching: find.byType(AnimatedPositioned));
    await t.sendKeyEvent(LogicalKeyboardKey.tab); // آخر ما استُعمل: لوحة المفاتيح
    button.requestFocus();
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(ring, findsOneWidget, reason: 'الزر يأخذ الإطار');
    field.requestFocus();
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(ring, findsNothing, reason: 'خانة الكتابة لا يُرسم فوقها إطار ثانٍ');
    await t.pump(const Duration(seconds: 1));
  });
}
