// أدوات بناء خريطة «مساعد الناصر»: node --test tool/guide

import assert from 'node:assert/strict';
import { test } from 'node:test';

import { build, mergeTopics, topicId } from './build_guide_kb.mjs';
import { callArgs, classesOf, literal, matchBrace, named } from './dart_source.mjs';
import { deepTopics, routeTable, screensCalled } from './screen_walk.mjs';
import { callerLabel, elementsOf, screenTitle, usable } from './ui_text.mjs';

test('قراءة Dart: الأقواس تتجاهل النصوص والتعليقات، والنص المتغيّر يُرفض', () => {
  const src = "f(a, ')', /* ) */ g(1), // )\n 'x')";
  assert.equal(matchBrace(src, 1), src.length - 1);
  assert.equal(callArgs('t(1, (2), 3) tail', 1), '1, (2), 3');
  assert.equal(literal("  'كلفة ' 'القطعة'"), 'كلفة القطعة');
  assert.equal(literal(`"سعر \\"خاص\\""`), 'سعر "خاص"');
  assert.equal(literal("'مرحباً $name'"), null, 'نص فيه متغيّر لا يُخمَّن');
  assert.equal(named("x, title: const Text('العنوان'), y", 'title'), 'العنوان');
  const cls = classesOf('class A extends StatelessWidget { void f() { if (x) { } } }\nclass _B extends State<A> { }');
  assert.deepEqual(cls.map((c) => [c.name, c.ext]), [['A', 'StatelessWidget'], ['_B', 'State<A>']]);
});

test('ما يراه المستخدم: الحقول وشروحها، المفاتيح، القوائم، دوال البناء، بلا رسائل الحالة', () => {
  const { els, notes } = elementsOf(`
    TextField(decoration: InputDecoration(labelText: 'سعر الجملة', hintText: 'السعر لتجار الجملة فقط'));
    SwitchListTile(title: const Text('طباعة تلقائية'), subtitle: const Text('تطبع الفاتورة بعد الحفظ مباشرة'));
    PopupMenuItem(value: 'x', child: Row(children: [Icon(Icons.a), Text('بضاعة العميل')]));
    _field(_tax, 'الرقم الضريبي', Icons.numbers);
    _MoreSection('الخصم والهدايا', Icons.card_giftcard, c);
    Text('جارٍ الحفظ…'); TextButton(child: Text('حفظ'));
    Text('هذه المادة خدمة — لا رصيد لها في المخزن ولا تدخل في الجرد أبداً.');
  `);
  const by = Object.fromEntries(els.map((e) => [e.title, e]));
  assert.equal(by['سعر الجملة'].help, 'السعر لتجار الجملة فقط');
  assert.equal(by['طباعة تلقائية'].kind, 'switch');
  assert.equal(by['طباعة تلقائية'].help, 'تطبع الفاتورة بعد الحفظ مباشرة');
  assert.equal(by['بضاعة العميل'].kind, 'menu');
  assert.equal(by['الرقم الضريبي'].kind, 'field');
  assert.equal(by['الخصم والهدايا'].kind, 'section');
  assert.equal(by['حفظ'], undefined, 'أزرار الحوار العامة لا تُشرح');
  assert.equal(els.some((e) => e.title.startsWith('جار')), false);
  assert.equal(notes.length, 1);
  assert.equal(usable('تعذّر تحميل التقرير'), false);
});

test('عنوان الشاشة: من AppBar أو الإطار، لا من حوار تأكيد؛ واسم الزر الذي يفتحها', () => {
  assert.equal(screenTitle("AlertDialog(title: Text('حذف؟')); Scaffold(appBar: AppBar(title: const Text('سجل الديون')))"), 'سجل الديون');
  assert.equal(screenTitle("SettingsScaffold(title: 'Google Drive', icon: x)"), 'Google Drive');
  assert.equal(screenTitle("AlertDialog(title: Text('تعذر فتح واتساب'))"), null);
  assert.equal(screenTitle("ErpDialog(title: 'تعديل رصيد مادة')", { dialog: true }), 'تعديل رصيد مادة');
  assert.equal(callerLabel("ListTile(title: Text('سجل التدقيق'), onTap: () => go(AuditScreen()))", 'AuditScreen'), 'سجل التدقيق');
});

test('المشي في الشاشات: أقصر طريق، الخطوات بالأسماء، والشاشة بلا اسم لا تُخترع', () => {
  const idx = new Map();
  const add = (name, ext, body) => {
    const c = { name, ext, body };
    idx.set(name, { ...c, file: `${name}.dart`, siblings: [c] });
  };
  add('HomeScreen', 'StatelessWidget', "{ AppBar(title: Text('الرئيسية')); TextField(labelText: 'بحث العملاء'); push(CustomerPage()); push(NamelessScreen()); }");
  add('CustomerPage', 'StatelessWidget', "{ AppBar(title: Text('صفحة العميل')); SwitchListTile(title: Text('مطالبة آلية'), subtitle: Text('ترسل كل شهر')); }");
  add('NamelessScreen', 'StatelessWidget', "{ TextField(labelText: 'حقل مخفي') }");
  assert.deepEqual(screensCalled(idx, 'x(); CustomerPage(); Foo();'), ['CustomerPage']);
  const seeds = [{ title: 'سجل الديون', area: 'سجل الديون', path: ['home:سجل الديون'], key: 'k', classes: ['HomeScreen'] }];
  const r = deepTopics(idx, seeds);
  const t = Object.fromEntries(r.topics.map((x) => [x.title, x]));
  assert.deepEqual(t['بحث العملاء'].steps, []);
  assert.deepEqual(t['مطالبة آلية'].steps, ['صفحة العميل']);
  assert.match(t['مطالبة آلية'].text, /ترسل كل شهر/);
  assert.equal(t['حقل مخفي'], undefined);
  assert.deepEqual(r.unnamed, ['NamelessScreen']);
  // اسم يدوي يحلّها
  const named2 = deepTopics(idx, seeds, { names: { NamelessScreen: 'شاشة مسمّاة' } });
  assert.deepEqual(named2.topics.find((x) => x.title === 'حقل مخفي').steps, ['شاشة مسمّاة']);
  assert.deepEqual([...routeTable("'/pos': (context) => const _G(child: POSScreen()),\n'/x': (c) => XPage()").entries()], [
    ['/pos', 'POSScreen'],
    ['/x', 'XPage'],
  ]);
});

test('الدمج: اليدوي يغني عن عنصر الشاشة الذي يغطيه، وأرقام المواضيع ثابتة وفريدة', () => {
  const auto = [
    { title: 'المواد', path: ['home:المخزون', 'tile:المواد'], text: 'كل المواد' },
    { title: 'فحص السلامة المالية', path: ['home:سجل الديون'], steps: ['صفحة العميل'], text: 'بند', auto: 'el' },
  ];
  const manual = [{ title: 'فحص السلامة للعميل', path: ['home:سجل الديون'], steps: ['صفحة العميل'], covers: ['فحص السلامة المالية'], text: 'يقارن الرصيد المسجل بالمحسوب من المعاملات' }];
  const out = mergeTopics(auto, manual);
  assert.deepEqual(out.map((t) => t.title), ['المواد', 'فحص السلامة للعميل']);
  assert.equal(topicId(auto[0]), topicId({ ...auto[0] }));
  assert.notEqual(topicId(auto[1]), topicId({ ...auto[1], title: 'آخر' }));
});

test('الخريطة الحقيقية: آلاف الشروح، أرقام فريدة، كل مسار يبدأ بزر ظاهر، وبلا أسماء أصناف برمجية', () => {
  const kb = build();
  assert.ok(kb.topics.length > 2000, `${kb.topics.length}`);
  assert.equal(new Set(kb.topics.map((t) => t.id)).size, kb.topics.length);
  for (const t of kb.topics) {
    assert.match(t.path[0], /^(home|ui):/, t.title);
    for (const s of t.steps ?? []) assert.doesNotMatch(s, /^[A-Z]\w+(Screen|Page|Dialog)$/, `${t.title}: ${s}`);
    assert.ok(t.text.length <= 1400, t.title);
  }
});
