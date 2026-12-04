// test/sync_harness/marathon_test.dart
//
// 🏃 الماراثون: اختبار التطبيق كاملاً على محل واحد بلا مزامنة، بكود البرنامج نفسه (لا واجهات).
//
//   المرحلة الأولى — 100 عميل، لكل عميل 10 فواتير، وكل فاتورة تُعدَّل مرتين بمسار زر «حفظ»
//     في شاشة الفاتورة: الكمية، السعر، قطعة ⇄ كرتون، إضافة صنف وحذفه، الخصم، أجور النقل، المسدد،
//     نقد ⇄ دين، نقل الفاتورة لعميل آخر، تعديل اسم العميل في بطاقته.
//   المرحلة الثانية — فاتورة واحدة تمر على الأسماء المئة جولةً بعد جولة: كل سيناريو ينقلها إلى
//     اسم جديد ومعه تعديل (1–3 تعديلات) ثم حفظ، وأحياناً حفظ ثانٍ، وكثيراً «الإرجاع بالعكس» ثم حفظ.
//     100,000 سيناريو افتراضياً.
//   وبين السيناريوهات (في المرحلتين) يعمل باقي البرنامج: سندات قبض وصرف ومصروف وإيراد وتحويل بين
//     الصناديق وحذفها، بيع الكاشير نقداً وديناً، إدخال البضاعة (فواتير شراء مؤكدة ومسودة وتعديلها
//     وإلغاؤها ودفعات الموردين ومرتجعات المشتريات)، وصل القبض المركّب، معاملات يدوية وتعديلها
//     ورفض ما يجعل الرصيد سالباً، مرتجع المبيعات، تعديل المخزون، قيود يدوية وحذفها، جرد الصندوق،
//     إنشاء فاتورة وحذفها، مطابقة المخزون، إعادة تقييم الدولار.
//
// المرجع («الحقيقة»): نموذج مستقل في هذا الملف يحسب ما يجب أن يكون — دين كل عميل، كمية كل مادة،
// رصيد الصندوق حول كل سند ووصل — ويُقارن بالبرنامج بعد كل عملية. وكل [CHECK_EVERY] سيناريو:
// الفحص العميق، الدفتر (ترحيل مرتين، الميزان، ذمم كل عميل = سجل ديونه)، ثوابت المحاسبة، ثوابت
// المال، سلسلة أرصدة كشف كل عميل، المخزون، وقياس سرعة الحفظ (perf.csv).
//
// الاستئناف: كل [CHECKPOINT_EVERY] سيناريو تُحفظ نسخة متسقة من القاعدة + النموذج. إن انقطع
// التشغيل (كهرباء، إعادة تشغيل الحاسوب) يكمل التشغيل التالي بـ RESUME=true من آخر نقطة بالضبط
// (القرعة مشتقة من رقم السيناريو، فالاستئناف يعيد ما كان سيحدث حرفياً).
//
// الناتج: test_results\marathon\ — summary.txt، progress.txt، perf.csv، debt_book.db
// التشغيل: claude_test_marathon.bat
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:alnaser/utils/iqd.dart';
import 'package:flutter_test/flutter_test.dart';

import 'harness.dart';

const _seedArg = int.fromEnvironment('SEED');
const _customers = int.fromEnvironment('CUSTOMERS', defaultValue: 100);
const _invPerCust = int.fromEnvironment('INV_PER_CUST', defaultValue: 10);
const _editsPerInv = int.fromEnvironment('EDITS_PER_INV', defaultValue: 2);
const _scenarios = int.fromEnvironment('SCENARIOS', defaultValue: 100000);
/// ⚡ مسارات متوازية: كل مسار ملف اختبار مستقل (marathon_laneN_test.dart) بقاعدته وقرعته وعملية
/// منفصلة على نواة من المعالج، ويأخذ SCENARIOS ÷ LANES من سيناريوهات الفاتورة الواحدة.
const _lanes = int.fromEnvironment('LANES', defaultValue: 1);
/// ⚡ ذاكرة SQLite لكل مسار (ميغابايت): ذاكرة الصفحات وقراءة الملف من الذاكرة (mmap).
const _cacheMb = int.fromEnvironment('CACHE_MB', defaultValue: 1024);
const _mmapMb = int.fromEnvironment('MMAP_MB', defaultValue: 1024);
const _worldEvery = int.fromEnvironment('WORLD_EVERY', defaultValue: 10);
const _checkEvery = int.fromEnvironment('CHECK_EVERY', defaultValue: 1000);
const _checkpointEvery = int.fromEnvironment('CHECKPOINT_EVERY', defaultValue: 2000);
const _resume = bool.fromEnvironment('RESUME');
/// نسخة من قاعدة البرنامج يبدأ منها التشغيل الجديد (يضعها claude_test_marathon.bat والبرنامج مغلق).
/// فارغ = يبدأ من قاعدة جديدة فارغة.
const _sourceDb = String.fromEnvironment('SOURCE_DB');
const _hours = int.fromEnvironment('HOURS', defaultValue: 240);
const _keepProblems = 400;

const _cartons = [12, 24, 10, 6, 20, 50, 30, 8, 15, 40, 36, 48];

const _first = [
  'أحمد', 'محمد', 'علي', 'حسين', 'حسن', 'عمر', 'خالد', 'يوسف', 'إبراهيم', 'مصطفى', //
  'كريم', 'سامر', 'ماجد', 'رائد', 'ليث', 'زيد', 'حيدر', 'عباس', 'قاسم', 'جاسم',
];
const _family = [
  'الجبوري', 'العبيدي', 'الدليمي', 'التميمي', 'الزبيدي', //
  'الخزرجي', 'الربيعي', 'الساعدي', 'الكعبي', 'الشمري',
];

/// مفتاح مطابقة الاسم كما في التطبيق: بلا مسافات وبلا فرق حالة الأحرف.
String _nameKey(Object? n) => '$n'.replaceAll(RegExp(r'\s+'), '').toLowerCase();

/// أسماء فريدة (حتى بعد حذف المسافات)، تتخطى ما في القاعدة أصلاً [taken].
List<String> _customerNames(int n, Set<String> taken) {
  final out = <String>[];
  final per = _first.length * _family.length;
  for (var i = 0; out.length < n; i++) {
    final f = _first[i % _first.length];
    final g = _family[(i ~/ _first.length) % _family.length];
    final k = i ~/ per;
    final name = k == 0 ? '$f $g' : '$f $g $k';
    if (taken.contains(_nameKey(name)) || taken.contains(_nameKey('$name (معدّل)'))) continue;
    out.add(name);
  }
  return out;
}

/// اسم لا يطابق شيئاً في [taken]: الأصل، وإلا «الأصل (2)»، «الأصل (3)»…
String _freeName(String base, Set<String> taken) {
  var name = base;
  for (var k = 2; taken.contains(_nameKey(name)); k++) {
    name = '$base ($k)';
  }
  taken.add(_nameKey(name));
  return name;
}

int _mix(int seed, int n) => (seed * 1000003 + n * 7919 + 17) & 0x7fffffff;

double _dd(Object? v) => (v as num?)?.toDouble() ?? 0.0;

// ═══════════════════════════ شاشة الفاتورة (القواعد من create_invoice_screen) ═══════════════════════════

class _Line {
  _Line(this.prod, this.qty, this.price, {this.large = false});
  final int prod;
  double qty;
  double price; // للقطعة، أو للكرتون إن كان [large]
  bool large;
  double get total => Iqd.up(qty * price); // InvoiceItem: السطر لأقرب دينار
  _Line copy() => _Line(prod, qty, price, large: large);
  Map<String, Object?> toArg() => {'prodId': prod, 'qty': qty, 'price': price, if (large) 'large': true};
  Map<String, Object?> toJson() => {'p': prod, 'q': qty, 'r': price, 'l': large};
  static _Line fromJson(Map j) => _Line((j['p'] as num).toInt(), _dd(j['q']), _dd(j['r']), large: j['l'] == true);
}

class _Screen {
  _Screen(this.name, this.ptype, this.items);
  String name;
  String ptype;
  List<_Line> items;
  double discount = 0;
  double fee = 0;
  double paid = 0;
  String? inv;
  bool get existing => inv != null;

  double r2(double v) => (v * 100).roundToDouble() / 100;
  double get itemsTotal => items.fold(0.0, (s, l) => s + l.total);

  void guardDiscount() {
    final cur = itemsTotal + fee;
    final maxDiscount = (cur / 2) - 1;
    if (discount > maxDiscount) discount = r2(maxDiscount > 0 ? maxDiscount : 0.0);
    if (discount < 0) discount = 0;
    if (existing && ptype == 'نقد') paid = r2(cur - discount);
  }

  void updatePaidIfCash() {
    if (ptype == 'نقد') {
      guardDiscount();
      paid = r2(max(0.0, itemsTotal + fee - discount));
    }
  }

  void recalc() {
    if (ptype == 'نقد') paid = r2(itemsTotal + fee - discount);
  }

  void toCash() {
    ptype = 'نقد';
    updatePaidIfCash();
  }

  void toCredit() {
    ptype = 'دين';
    paid = 0;
  }

  void setDiscount(double v) {
    discount = v;
    if (existing && ptype == 'نقد') paid = r2(itemsTotal - discount);
    guardDiscount();
    updatePaidIfCash();
  }

  void setFee(double v) {
    fee = v;
    guardDiscount();
    updatePaidIfCash();
  }

  Map<String, Object?> toJson() => {
        'name': name,
        'ptype': ptype,
        'items': [for (final l in items) l.toJson()],
        'discount': discount,
        'fee': fee,
        'paid': paid,
        'inv': inv,
      };

  static _Screen fromJson(Map j) {
    final s = _Screen(j['name'] as String, j['ptype'] as String,
        [for (final x in (j['items'] as List)) _Line.fromJson(x as Map)]);
    s.discount = _dd(j['discount']);
    s.fee = _dd(j['fee']);
    s.paid = _dd(j['paid']);
    s.inv = j['inv'] as String?;
    return s;
  }
}

/// ما كانت عليه الشاشة وأسماء البطاقات قبل السيناريو (لـ«الإرجاع بالعكس»)
class _Snap {
  _Snap(_Screen s, Map<String, String> names)
      : items = [for (final l in s.items) l.copy()],
        discount = s.discount,
        fee = s.fee,
        paid = s.paid,
        ptype = s.ptype,
        name = s.name,
        names = Map.of(names);
  final List<_Line> items;
  final double discount, fee, paid;
  final String ptype, name;
  final Map<String, String> names;
}

/// فاتورة بيع محفوظة كما يجب أن تكون: صاحبها، نوعها، إجماليها، مسددها، وما تُخرجه من المخزن.
class _Inv {
  _Inv(this.owner, this.ptype, this.total, this.paid, this.base);
  String owner;
  String ptype;
  double total;
  double paid;
  Map<int, double> base; // مادة ← كمية بالوحدة الأساسية
  double get contrib => ptype == 'دين' ? max(0.0, total - paid) : 0.0;

  Map<String, Object?> toJson() => {
        'o': owner,
        't': ptype,
        'a': total,
        'p': paid,
        'b': {for (final e in base.entries) '${e.key}': e.value},
      };
  static _Inv fromJson(Map j) => _Inv(j['o'] as String, j['t'] as String, _dd(j['a']), _dd(j['p']),
      {for (final e in (j['b'] as Map).entries) int.parse('${e.key}'): _dd(e.value)});
}

// ═══════════════════════════ النموذج (الحقيقة) — يُحفظ في نقطة الحفظ ═══════════════════════════

class _Model {
  int scenario = 0; // آخر سيناريو اكتمل في المرحلة الثانية
  bool phaseADone = false;
  int saves = 0, worldOps = 0, marker = 0, elapsedSec = 0, seenErrors = 0;
  final List<String> custs = [];
  final Map<String, String> names = {}; // عميل ← اسمه الآن
  final Map<String, String> baseNames = {};
  final Map<String, double> exp = {}; // عميل ← دينه المتوقع
  final Map<int, double> stock = {}; // مادة ← كميتها المتوقعة
  final Map<int, int> carton = {};
  final Map<int, String> prodUuid = {};
  final List<int> prods = [];
  final Map<String, _Inv> invs = {}; // فواتير البيع المتابَعة (المرحلة الأولى + الواحدة + المؤقتة)
  _Screen? main;
  String? mainNo;
  final Map<String, int> visits = {}; // كم مرة صارت الفاتورة الواحدة لكل عميل
  final List<int> boxes = [];
  int capital = 0, drawings = 0, otherIncome = 0;
  final List<int> expenseAccs = [];
  final List<int> journalAccs = [];
  final List<Map<String, Object?>> vouchers = [];
  final Map<String, Map<String, Object?>> mtx = {}; // معاملة يدوية ← {cust, amount}
  final List<Map<String, Object?>> posDebt = [];
  final List<Map<String, Object?>> sups = [];
  final List<Map<String, Object?>> pinvs = [];
  final List<int> journal = [];
  final Map<String, int> stats = {};
  final List<String> problems = [];
  int problemCount = 0;
  final Set<String> notes = {};

  Map<String, Object?> toJson() => {
        'scenario': scenario,
        'phaseADone': phaseADone,
        'saves': saves,
        'worldOps': worldOps,
        'marker': marker,
        'elapsedSec': elapsedSec,
        'seenErrors': seenErrors,
        'custs': custs,
        'names': names,
        'baseNames': baseNames,
        'exp': exp,
        'stock': {for (final e in stock.entries) '${e.key}': e.value},
        'carton': {for (final e in carton.entries) '${e.key}': e.value},
        'prodUuid': {for (final e in prodUuid.entries) '${e.key}': e.value},
        'prods': prods,
        'invs': {for (final e in invs.entries) e.key: e.value.toJson()},
        'main': main?.toJson(),
        'mainNo': mainNo,
        'visits': visits,
        'boxes': boxes,
        'capital': capital,
        'drawings': drawings,
        'otherIncome': otherIncome,
        'expenseAccs': expenseAccs,
        'journalAccs': journalAccs,
        'vouchers': vouchers,
        'mtx': mtx,
        'posDebt': posDebt,
        'sups': sups,
        'pinvs': pinvs,
        'journal': journal,
        'stats': stats,
        'problems': problems,
        'problemCount': problemCount,
        'notes': notes.toList(),
      };

  static _Model fromJson(Map j) {
    Map<String, Object?> mo(Object? x) => (x as Map).cast<String, Object?>();
    List<Map<String, Object?>> lm(Object? x) => [for (final e in (x as List)) mo(e)];
    final m = _Model()
      ..scenario = (j['scenario'] as num).toInt()
      ..phaseADone = j['phaseADone'] == true
      ..saves = (j['saves'] as num).toInt()
      ..worldOps = (j['worldOps'] as num).toInt()
      ..marker = (j['marker'] as num).toInt()
      ..elapsedSec = (j['elapsedSec'] as num).toInt()
      ..seenErrors = (j['seenErrors'] as num).toInt()
      ..capital = (j['capital'] as num).toInt()
      ..drawings = (j['drawings'] as num).toInt()
      ..otherIncome = (j['otherIncome'] as num).toInt()
      ..problemCount = (j['problemCount'] as num).toInt()
      ..mainNo = j['mainNo'] as String?;
    m.custs.addAll((j['custs'] as List).cast<String>());
    m.names.addAll(mo(j['names']).cast<String, String>());
    m.baseNames.addAll(mo(j['baseNames']).cast<String, String>());
    mo(j['exp']).forEach((k, v) => m.exp[k] = _dd(v));
    mo(j['stock']).forEach((k, v) => m.stock[int.parse(k)] = _dd(v));
    mo(j['carton']).forEach((k, v) => m.carton[int.parse(k)] = (v as num).toInt());
    mo(j['prodUuid']).forEach((k, v) => m.prodUuid[int.parse(k)] = v as String);
    m.prods.addAll([for (final x in (j['prods'] as List)) (x as num).toInt()]);
    mo(j['invs']).forEach((k, v) => m.invs[k] = _Inv.fromJson(v as Map));
    if (j['main'] != null) m.main = _Screen.fromJson(j['main'] as Map);
    mo(j['visits']).forEach((k, v) => m.visits[k] = (v as num).toInt());
    m.boxes.addAll([for (final x in (j['boxes'] as List)) (x as num).toInt()]);
    m.expenseAccs.addAll([for (final x in (j['expenseAccs'] as List)) (x as num).toInt()]);
    m.journalAccs.addAll([for (final x in (j['journalAccs'] as List)) (x as num).toInt()]);
    m.vouchers.addAll(lm(j['vouchers']));
    mo(j['mtx']).forEach((k, v) => m.mtx[k] = mo(v));
    m.posDebt.addAll(lm(j['posDebt']));
    m.sups.addAll(lm(j['sups']));
    m.pinvs.addAll(lm(j['pinvs']));
    m.journal.addAll([for (final x in (j['journal'] as List)) (x as num).toInt()]);
    mo(j['stats']).forEach((k, v) => m.stats[k] = (v as num).toInt());
    m.problems.addAll((j['problems'] as List).cast<String>());
    m.notes.addAll((j['notes'] as List).cast<String>());
    return m;
  }
}

void main() => marathon();

/// [lane] = 0: التشغيل الواحد (test_results\marathon). [lane] ≥ 1: مسار من المسارات المتوازية
/// (test_results\marathon_laneN) بقرعة مختلفة وجزء من السيناريوهات.
void marathon({int lane = 0}) {
  final scenarios = lane == 0 ? _scenarios : (_scenarios / max(1, _lanes)).ceil();
  final seedNow = (_seedArg != 0 ? _seedArg : DateTime.now().microsecondsSinceEpoch % 1000000 + 1) + lane * 7777;
  test(
      'الماراثون${lane == 0 ? '' : ' — المسار $lane'}: $_customers عميل × $_invPerCust فواتير × $_editsPerInv تعديل، '
      'وفاتورة واحدة بين الأسماء: $scenarios سيناريو، وباقي البرنامج بينها', () async {
    final sep = Platform.pathSeparator;
    final out = Directory('test_results${sep}${lane == 0 ? 'marathon' : 'marathon_lane$lane'}').absolute..createSync(recursive: true);
    final ckDir = Directory('${out.path}${sep}checkpoint');
    final ckOld = Directory('${out.path}${sep}checkpoint_old');
    final progress = File('${out.path}${sep}progress.txt');
    final perf = File('${out.path}${sep}perf.csv');
    final dbOut = File('${out.path}${sep}debt_book.db');
    final summaryFile = File('${out.path}${sep}summary.txt');

    // ── استئناف أو بداية جديدة ──
    Directory? from;
    if (_resume) {
      for (final d in [ckDir, ckOld]) {
        if (File('${d.path}${sep}state.json').existsSync() && File('${d.path}${sep}debt_book.db').existsSync()) {
          from = d;
          break;
        }
      }
      if (from == null) print('⚠️ RESUME: لا نقطة حفظ — يبدأ من جديد');
    }
    late _Model m;
    late int seed;
    Map<String, Object>? resumePrefs;
    Map<String, String>? resumeSecure;
    if (from != null) {
      final j = jsonDecode(File('${from.path}${sep}state.json').readAsStringSync()) as Map;
      seed = (j['seed'] as num).toInt();
      m = _Model.fromJson(j['model'] as Map);
      resumePrefs = {
        for (final e in (j['prefs'] as Map).entries)
          '${e.key}': e.value is List ? List<String>.from(e.value as List) : e.value as Object
      };
      resumeSecure = (j['secure'] as Map).cast<String, String>();
      print('↻ استئناف من السيناريو ${m.scenario} — seed=$seed');
    } else {
      seed = seedNow;
      m = _Model();
      for (final d in [ckDir, ckOld]) {
        if (d.existsSync()) d.deleteSync(recursive: true);
      }
      for (final f in [progress, perf, dbOut, summaryFile]) {
        if (f.existsSync()) f.deleteSync();
      }
      perf.writeAsStringSync('scenario,minutes,saves,avg_save_ms,max_save_ms,snapshots,transactions,journal_lines,invoices\n');
    }
    print('🎲 seed=$seed');

    final h = Harness(seed: seed);
    final sw = Stopwatch()..start();
    final startSec = m.elapsedSec;
    int elapsed() => startSec + sw.elapsed.inSeconds;
    var rnd = Random(_mix(seed, -1));
    var winSaves = 0, winMs = 0, winMax = 0;
    var failed = true;
    String? fatal;
    Map<String, Object?>? finalHistory;
    const dev = 'S1';

    void count(String k) => m.stats[k] = (m.stats[k] ?? 0) + 1;
    void bad(String p) {
      m.problemCount++;
      if (m.problems.length < _keepProblems) m.problems.add(p);
      print('✗ $p');
    }

    bool near(Object? a, Object? b, [double tol = 0.011]) => (_dd(a) - _dd(b)).abs() <= tol;
    T pick<T>(List<T> xs) => xs[rnd.nextInt(xs.length)];
    String mk() => 'م${++m.marker}';

    try {
      // ── الجهاز: محل واحد بلا مزامنة ──
      if (from != null) {
        final dir = Directory('${out.path}${sep}device_r${DateTime.now().millisecondsSinceEpoch}')..createSync(recursive: true);
        File('${from.path}${sep}debt_book.db').copySync('${dir.path}${sep}debt_book.db');
        await h.spawn(dev, dir: dir.path, prefs: resumePrefs, secure: resumeSecure, online: false);
      } else {
        final devDir = Directory('${out.path}${sep}device');
        if (devDir.existsSync()) devDir.deleteSync(recursive: true);
        for (final d in out.listSync().whereType<Directory>().where((x) => x.path.contains('device_r'))) {
          d.deleteSync(recursive: true);
        }
        if (_sourceDb.isNotEmpty) {
          // 📥 البداية من قاعدة البرنامج: النسخة (ومعها ملفا WAL/SHM إن وُجدا) تُنقل إلى مجلد
          // الجهاز الوهمي ثم تُحذف النسخة الوسيطة — قاعدة البرنامج نفسها لا تُفتح ولا تُلمس.
          final src = File(_sourceDb);
          if (!src.existsSync()) throw StateError('SOURCE_DB غير موجودة: $_sourceDb');
          devDir.createSync(recursive: true);
          for (final ext in const ['', '-wal', '-shm']) {
            final f = File('$_sourceDb$ext');
            if (!f.existsSync()) continue;
            f.copySync('${devDir.path}${sep}debt_book.db$ext'); // النسخة الوسيطة يحذفها ملف التشغيل بعد الانتهاء
          }
          m.notes.add('بدأ التشغيل من نسخة من قاعدة البرنامج (أُخذت والبرنامج مغلق)');
        }
        await h.spawn(dev, dir: devDir.path, prefs: const {}, online: false);
      }

      Future<Map<String, Object?>> call(String group, String op, [Map<String, Object?> a = const {}, int minutes = 20]) async {
        final r = await h.d(dev).call(group, {'op': op, 'args': a}, Duration(minutes: minutes));
        if (r is Map) return r.cast<String, Object?>();
        return {'ok': true, 'value': r};
      }

      Future<Map<String, Object?>> scen(String op, [Map<String, Object?> a = const {}]) => call('scen', op, a);
      Future<Map<String, Object?>> rest(String op, [Map<String, Object?> a = const {}]) => call('rest', op, a);
      Future<Map<String, Object?>> acct(String op, [Map<String, Object?> a = const {}]) => call('acct', op, a);
      Future<Map<String, Object?>> mara(String op, [Map<String, Object?> a = const {}]) => call('mara', op, a);

      final tn = await call('mara', 'tune', {'cacheMb': _cacheMb, 'mmapMb': _mmapMb});
      if (tn['ok'] != true) {
        m.notes.add('تعذّر تكبير ذاكرة SQLite: ${tn['err']}');
      } else {
        print('⚡ ذاكرة SQLite: cache_size=${tn['cache']} mmap_size=${tn['mmap']}');
      }

      String? ownerOf(String name) {
        for (final e in m.names.entries) {
          if (e.value == name.trim()) return e.key;
        }
        return null;
      }

      double payable(String c) =>
          (m.exp[c] ?? 0) - m.invs.values.where((i) => i.owner == c).fold(0.0, (s, i) => s + i.contrib);

      Future<void> checkCust(String c, String lbl) async {
        final r = await scen('custByUuid', {'cust': c});
        if (r['exists'] != true) {
          bad('$lbl: العميل «${m.names[c]}» اختفى');
          return;
        }
        if (!near(r['debt'], r['txsum'])) bad('$lbl: «${r['name']}» دينه ${r['debt']} ≠ مجموع معاملاته ${r['txsum']}');
        final want = m.exp[c] ?? 0.0;
        if (!near(r['debt'], want)) {
          bad('$lbl: «${r['name']}» دينه ${r['debt']} والمتوقع $want');
          m.exp[c] = _dd(r['debt']); // يُعتمد ما في البرنامج حتى لا يتكرر الخطأ نفسه في كل فحص
        }
      }

      Future<void> checkStock(String lbl) async {
        final st = await mara('stockAll');
        for (final p in m.prods) {
          final got = st['$p'];
          final want = m.stock[p] ?? 0.0;
          if (got == null) {
            bad('$lbl: المادة $p اختفت');
          } else if (!near(got, want, 0.001)) {
            bad('$lbl: كمية المادة $p = $got والمتوقع $want');
            m.stock[p] = _dd(got);
          }
        }
      }

      Future<Map<int, double>?> boxBal(String lbl) async {
        final r = await acct('boxBalances');
        if (r.containsKey('ok')) {
          bad('$lbl: تعذّرت قراءة أرصدة الصناديق (${r['err']})');
          return null;
        }
        return {for (final e in r.entries) int.parse(e.key): _dd(e.value)};
      }

      // ═══════════════════════ حفظ الفاتورة (مسار زر «حفظ») ═══════════════════════

      double expTotal(_Screen s) => s.itemsTotal + Iqd.up(s.fee) - Iqd.down(s.discount);

      Map<int, double> baseOf(_Screen s) {
        final b = <int, double>{};
        for (final l in s.items) {
          b[l.prod] = (b[l.prod] ?? 0) + (l.large ? l.qty * m.carton[l.prod]! : l.qty);
        }
        return b;
      }

      /// قاعدة validateDebtChangeWontCauseNegativeBalance: true = يجب الرفض، false = يجب القبول،
      /// null = على الحد (فرق تقريب الدينار) فلا يُحكم.
      bool? debtRule(_Screen s, _Inv? prev) {
        if (prev == null || prev.ptype != 'دين') return false;
        final oldRem = prev.contrib;
        final changed = ownerOf(s.name) != prev.owner;
        final double change;
        if (s.ptype == 'نقد' || changed) {
          change = -oldRem;
        } else {
          change = (expTotal(s) - s.paid) - oldRem;
        }
        if (change >= -0.01) return false;
        final nb = (m.exp[prev.owner] ?? 0) + change;
        if (nb < -2) return true;
        if (nb > 2) return false;
        return null;
      }

      final screens = <_Screen>[]; // كل الشاشات المفتوحة (لتحديث الاسم بعد تعديله في البطاقة)

      Future<bool> renameCust(String c, String to, String lbl) async {
        final r = await h.d(dev).call('renameCustomer', {'cust': c, 'name': to});
        if (r is Map && r['ok'] == true) {
          final old = m.names[c]!;
          for (final s in [...screens, if (m.main != null) m.main!]) {
            if (s.name == old) s.name = to; // الشاشة تعرض اسم بطاقته
          }
          m.names[c] = to;
          count('تعديل اسم العميل في بطاقته');
          return true;
        }
        bad('$lbl: تعذّر تعديل اسم العميل إلى «$to» (${r is Map ? r['err'] : r})');
        return false;
      }

      Future<bool> save(_Screen s, String lbl) async {
        m.saves++;
        final prev = s.inv == null ? null : m.invs[s.inv];
        final rule = debtRule(s, prev);
        final wantOwner = ownerOf(s.name);
        if (wantOwner == null) {
          bad('$lbl: اسم الشاشة «${s.name}» لا يطابق أي عميل (خطأ في الاختبار)');
          return false;
        }
        final t0 = Stopwatch()..start();
        final r = await scen('invSave', {
          if (s.inv != null) 'inv': s.inv,
          'name': s.name,
          'items': [for (final l in s.items) l.toArg()],
          'discount': s.discount,
          'fee': s.fee,
          'paid': s.paid,
          'ptype': s.ptype,
        });
        final ms = t0.elapsedMilliseconds;
        winSaves++;
        winMs += ms;
        if (ms > winMax) winMax = ms;

        if (r['ok'] != true) {
          final stage = '${r['stage']}';
          final err = '${r['err']}'.split('\n').first;
          count('رُفض الحفظ ($stage)');
          if (stage == 'save' || stage == 'exception' || stage == 'load') {
            bad('$lbl: فشل الحفظ بعد اجتياز كل الفحوص ($stage): $err');
          }
          if (stage == 'debt') {
            if (rule == false) {
              bad('$lbl: رُفض الحفظ بحجة رصيد سالب ورصيد «${m.names[prev?.owner]}» لا يصير سالباً '
                  '(دينه ${m.exp[prev?.owner]}): $err');
            } else {
              count('رفض صحيح: حفظ يجعل رصيد العميل سالباً');
            }
          }
          if (prev != null) {
            final now = await scen('invInfo', {'inv': s.inv});
            final owner = (now['cust'] as Map?)?['uuid'];
            if (!near(now['total'], prev.total, 0.02) || !near(now['paid'], prev.paid, 0.02) || '${now['ptype']}' != prev.ptype || owner != prev.owner) {
              bad('$lbl: حفظ مرفوض غيّر الفاتورة (الآن ${now['total']}/${now['paid']}/${now['ptype']} للعميل $owner)');
            }
            await checkCust(prev.owner, '$lbl (بعد حفظ مرفوض)');
          }
          return false;
        }
        if (rule == true) {
          bad('$lbl: قُبل حفظ يجعل رصيد «${m.names[prev!.owner]}» سالباً (دينه ${m.exp[prev!.owner]})');
        }

        final fee = Iqd.up(s.fee);
        final disc = Iqd.down(s.discount);
        final lines = s.itemsTotal;
        final total = lines + fee - disc;
        final t = _dd(r['total']), paid = _dd(r['paid']);
        if (r['ptype'] != s.ptype) bad('$lbl: نوع الدفع المحفوظ ${r['ptype']} والشاشة ${s.ptype}');
        if (!near(r['discount'], disc)) bad('$lbl: الخصم المحفوظ ${r['discount']} والمتوقع $disc');
        if (!near(r['fee'], fee)) bad('$lbl: أجور النقل المحفوظة ${r['fee']} والمتوقع $fee');
        if (!near(t, total, 0.02)) bad('$lbl: الإجمالي $t والمتوقع $total (أسطر $lines + نقل $fee − خصم $disc)');
        if (s.ptype == 'نقد') {
          if (!near(paid, t)) bad('$lbl: فاتورة نقدية مسددها $paid وإجماليها $t');
        } else {
          if (paid < -0.001 || paid > t + 0.001) bad('$lbl: فاتورة دين مسددها $paid خارج [0، $t]');
          final want = min(Iqd.down(s.paid), t);
          if ((paid - want).abs() > 1.001) bad('$lbl: المسدد المحفوظ $paid والمكتوب ${s.paid}');
        }
        final remaining = s.ptype == 'نقد' ? 0.0 : t - paid;
        if (!near(r['linked'], remaining)) bad('$lbl: معاملات الفاتورة في سجل الديون ${r['linked']} والمتبقي $remaining');

        // الأسطر والمخزون: الكمية بالوحدة الأساسية كما يجب (الكرتون × معامله)
        final savedItems = (r['items'] as List).cast<Map>();
        if (savedItems.length != s.items.length) bad('$lbl: حُفظ ${savedItems.length} سطراً والشاشة ${s.items.length}');
        final savedBase = <int, double>{};
        for (final x in savedItems) {
          final pid = (x['prodId'] as num?)?.toInt();
          if (pid != null) savedBase[pid] = (savedBase[pid] ?? 0) + _dd(x['base']);
        }
        final wantBase = baseOf(s);
        for (final p in {...wantBase.keys, ...savedBase.keys}) {
          if (!near(savedBase[p], wantBase[p], 0.001)) {
            bad('$lbl: المادة $p بالوحدة الأساسية ${savedBase[p] ?? 0} والمتوقع ${wantBase[p] ?? 0}');
          }
        }
        if (savedItems.any((x) => _dd(x['qtyL']) > 0)) count('حفظ فيه سطر كرتون');

        // صاحب الفاتورة = الاسم المكتوب
        final c = (r['cust'] as Map?)?.cast<String, Object?>();
        var newOwner = wantOwner;
        if (c == null) {
          bad('$lbl: الفاتورة بلا عميل');
        } else if ('${c['uuid']}' != wantOwner) {
          bad('$lbl: الفاتورة صارت للعميل «${c['name']}» والاسم المكتوب «${s.name}»');
          newOwner = '${c['uuid']}';
          if (!m.exp.containsKey(newOwner)) m.exp[newOwner] = 0; // عميل وُلد بالخطأ
        }

        // سند تعديل الفاتورة النقدية (نقد ⇐ نقد بفرق ≥ نصف دينار)
        final bf = (r['before'] as Map?)?.cast<String, Object?>();
        if (bf != null) {
          final delta = t - _dd(bf['total']);
          final want = bf['payment'] == 'نقد' && r['ptype'] == 'نقد' && delta.abs() >= 0.5;
          final v = (r['voucher'] as Map?)?.cast<String, Object?>();
          if (want != (v != null)) {
            bad('$lbl: سند تعديل الفاتورة ${v == null ? 'لم يُنشأ' : 'أُنشئ'} (قبل ${bf['payment']} ${bf['total']}، بعد ${r['ptype']} $t)');
          } else if (v != null) {
            if (!near(v['amount'], delta.abs())) bad('$lbl: سند التعديل ${v['amount']} والفرق ${delta.abs()}');
            count('سند تعديل فاتورة نقدية ${delta < 0 ? '(رد)' : '(قبض)'}');
          }
        }

        // ── النموذج ──
        final inv = _Inv(newOwner, '${r['ptype']}', t, paid, savedBase);
        if (prev != null) m.exp[prev.owner] = (m.exp[prev.owner] ?? 0) - prev.contrib;
        m.exp[newOwner] = (m.exp[newOwner] ?? 0) + inv.contrib;
        for (final p in {...?prev?.base.keys, ...inv.base.keys}) {
          m.stock[p] = (m.stock[p] ?? 0) + (prev?.base[p] ?? 0) - (inv.base[p] ?? 0);
        }
        final uuid = r['uuid'] as String;
        m.invs[uuid] = inv;
        count('حفظ ${prev == null ? 'فاتورة جديدة' : 'تعديل'} ${inv.ptype}');
        if (prev != null && prev.owner != newOwner) count('نقل فاتورة إلى عميل آخر');

        // الشاشة بعد الحفظ تعرض ما حُفظ
        s.inv = uuid;
        s.ptype = inv.ptype;
        s.discount = _dd(r['discount']);
        s.fee = _dd(r['fee']);
        s.paid = paid;
        if (c != null) s.name = '${c['name']}';

        await checkCust(newOwner, lbl);
        if (prev != null && prev.owner != newOwner) await checkCust(prev.owner, lbl);
        return true;
      }

      // ═══════════════════════ تعديلات الشاشة ═══════════════════════

      _Line newLine() {
        final p = pick(m.prods);
        final large = rnd.nextDouble() < 0.25;
        return large
            ? _Line(p, pick([1.0, 2.0, 3.0]), pick([12000.0, 24000.0, 18000.5, 9999.0]), large: true)
            : _Line(p, pick([1.0, 2.0, 3.0, 0.5, 10.0, 2.5]), pick([1000.0, 2500.0, 750.0, 1250.0, 333.5]));
      }

      _Screen newScreen(String cust) {
        final s = _Screen(m.names[cust]!, rnd.nextDouble() < 0.6 ? 'دين' : 'نقد', [for (var k = 1 + rnd.nextInt(3); k > 0; k--) newLine()]);
        if (rnd.nextDouble() < 0.3) s.fee = pick([2500.0, 5000.0, 250.0]);
        if (rnd.nextDouble() < 0.3) s.discount = pick([500.0, 1250.0, 99.5]);
        s.guardDiscount();
        if (s.ptype == 'نقد') {
          s.updatePaidIfCash();
        } else {
          s.paid = s.r2(pick([0.0, 0.0, expTotal(s) / 2, 1000.0]).clamp(0, expTotal(s)).toDouble());
        }
        return s;
      }

      const editOps = ['rename', 'qty', 'price', 'saleType', 'add', 'remove', 'discount', 'fee', 'paid', 'cash', 'credit'];
      const editWeights = [3, 12, 9, 9, 6, 6, 8, 5, 8, 10, 10];
      String randomEdit() {
        var x = rnd.nextInt(editWeights.reduce((a, b) => a + b));
        for (var k = 0; k < editOps.length; k++) {
          if (x < editWeights[k]) return editOps[k];
          x -= editWeights[k];
        }
        return 'qty';
      }

      Future<void> apply(_Screen s, String op, String lbl) async {
        switch (op) {
          case 'rename':
            final cur = ownerOf(s.name);
            if (cur == null) return;
            final base = m.baseNames[cur]!;
            await renameCust(cur, m.names[cur] == base ? '$base (معدّل)' : base, lbl);
          case 'qty':
            final l = pick(s.items);
            l.qty = l.large ? pick([1.0, 2.0, 4.0, 5.0]) : pick([1.0, 4.0, 0.5, 7.0, 12.0, 3.0]);
            s.recalc();
          case 'price':
            final l = pick(s.items);
            l.price = l.large ? pick([15000.0, 30000.0, 20000.5, 8000.0]) : pick([1500.0, 800.0, 2000.0, 333.5, 50.0]);
            s.recalc();
          case 'saleType':
            final l = pick(s.items);
            final per = m.carton[l.prod]!;
            if (l.large) {
              l.large = false;
              l.price = Iqd.up(l.price / per);
            } else {
              l.large = true;
              l.price = Iqd.up(l.price * per);
              l.qty = max(1.0, l.qty.roundToDouble());
            }
            count('تغيير نوع البيع ${l.large ? 'إلى كرتون' : 'إلى قطعة'}');
            s.recalc();
          case 'add':
            s.items.add(newLine());
            s.recalc();
          case 'remove':
            if (s.items.length > 1) s.items.removeAt(rnd.nextInt(s.items.length));
            s.recalc();
          case 'discount':
            s.setDiscount(pick([0.0, 500.0, 1250.0, 99.5, s.itemsTotal / 3, s.itemsTotal]));
          case 'fee':
            s.setFee(pick([0.0, 5000.0, 2500.5, 250.0]));
          case 'paid':
            if (s.ptype == 'دين') {
              final rem = s.itemsTotal + s.fee - s.discount;
              s.paid = s.r2(pick([0.0, rem / 2, rem, rem + 1000, 1000.4, rem - 0.5]).clamp(0, double.infinity).toDouble());
            }
          case 'cash':
            s.toCash();
          case 'credit':
            s.toCredit();
          case 'name':
            final cur = ownerOf(s.name);
            final to = pick(m.custs.where((c) => c != cur).toList());
            s.name = m.names[to]!;
        }
      }

      // ═══════════════════════ باقي البرنامج (بين السيناريوهات) ═══════════════════════

      Future<void> wVoucher(String lbl) async {
        final bal = await boxBal(lbl);
        if (bal == null) return;
        var kind = pick(const ['receipt', 'income', 'payment', 'expense', 'transfer', 'payment', 'expense']);
        final box = pick(m.boxes);
        final amount = pick([1000.0, 2500.0, 5000.0, 12000.0, 25000.0, 75000.0, 150000.0]);
        if ((kind == 'payment' || kind == 'expense' || kind == 'transfer') && (bal[box] ?? 0) < amount) kind = 'receipt';
        int? acc;
        int? toBox;
        switch (kind) {
          case 'receipt':
            acc = m.capital;
          case 'income':
            acc = m.otherIncome;
          case 'payment':
            acc = m.drawings;
          case 'expense':
            acc = pick(m.expenseAccs);
          case 'transfer':
            toBox = pick(m.boxes.where((b) => b != box).toList());
        }
        final r = await acct('voucher', {'type': kind, 'amount': amount, 'box': box, 'toBox': toBox, 'acc': acc});
        if (r['ok'] != true) {
          bad('$lbl: رُفض سند $kind سليم بـ$amount (${r['err']})');
          return;
        }
        if (!near(r['amount'], amount)) bad('$lbl: سند $kind حُفظ بـ${r['amount']} والمكتوب $amount');
        final want = Map.of(bal);
        final sign = (kind == 'receipt' || kind == 'income') ? 1 : -1;
        want[box] = (want[box] ?? 0) + sign * amount;
        if (toBox != null) want[toBox] = (want[toBox] ?? 0) + amount;
        final after = await boxBal(lbl);
        if (after != null) {
          for (final b in m.boxes) {
            if (!near(after[b], want[b])) bad('$lbl: بعد سند $kind بـ$amount الصندوق $b = ${after[b]} والمتوقع ${want[b]}');
          }
        }
        m.vouchers.add({'id': r['id'], 'type': kind, 'box': box, 'toBox': toBox, 'amount': amount, 'del': false});
        count('سند: $kind');
      }

      Future<void> wVoucherDelete(String lbl) async {
        final live = m.vouchers.where((v) => v['del'] != true).toList();
        if (live.isEmpty) return wVoucher(lbl);
        final v = pick(live);
        final bal = await boxBal(lbl);
        if (bal == null) return;
        final kind = v['type'] as String, box = (v['box'] as num).toInt(), amount = _dd(v['amount']);
        final toBox = (v['toBox'] as num?)?.toInt();
        final want = Map.of(bal);
        final sign = (kind == 'receipt' || kind == 'income') ? -1 : 1; // الحذف يعكس الأثر
        want[box] = (want[box] ?? 0) + sign * amount;
        if (toBox != null) want[toBox] = (want[toBox] ?? 0) - amount;
        if (want.values.any((x) => x < -0.01)) return; // لا نحذف ما يجعل صندوقاً سالباً
        final r = await acct('voucherDelete', {'id': v['id']});
        if (r['ok'] != true) {
          bad('$lbl: رُفض حذف سند $kind (${r['err']})');
          return;
        }
        v['del'] = true;
        final after = await boxBal(lbl);
        if (after != null) {
          for (final b in m.boxes) {
            if (!near(after[b], want[b])) bad('$lbl: بعد حذف سند $kind بـ$amount الصندوق $b = ${after[b]} والمتوقع ${want[b]}');
          }
        }
        count('حذف سند: $kind');
      }

      Future<void> wPos(String lbl) async {
        final c = rnd.nextDouble() < 0.85 ? pick(m.custs) : null;
        final items = <Map<String, Object?>>[
          for (var k = 1 + rnd.nextInt(3); k > 0; k--)
            {'prod': m.prodUuid[pick(m.prods)], 'qty': (1 + rnd.nextInt(6)).toDouble(), 'price': pick([250.0, 1000.0, 1500.0, 2750.0, 5000.0])}
        ];
        final raw = items.fold(0.0, (s, x) => s + _dd(x['qty']) * _dd(x['price']));
        final discount = rnd.nextDouble() < 0.3 ? (raw * 0.05).floorToDouble() : 0.0;
        final total = raw - discount;
        final credit = c != null && rnd.nextDouble() < 0.6;
        final paid = credit ? pick([0.0, (total / 2).floorToDouble(), total]) : total;
        final r = await rest('pos', {'cust': c, 'items': items, 'ptype': credit ? 'دين' : 'نقد', 'discount': discount, 'paid': paid});
        if (r['ok'] != true) {
          bad('$lbl: رُفض بيع كاشير سليم (${r['err']})');
          return;
        }
        if (!near(r['total'], total)) bad('$lbl: إجمالي فاتورة الكاشير ${r['total']} والمتوقع $total');
        if (!near(r['paid'], paid)) bad('$lbl: مسدد فاتورة الكاشير ${r['paid']} والمتوقع $paid');
        if (!near(r['discount'], discount)) bad('$lbl: خصم فاتورة الكاشير ${r['discount']} والمتوقع $discount');
        if (c != null && r['cust'] != c) bad('$lbl: فاتورة الكاشير على عميل آخر ${r['cust']}');
        final idOf = {for (final e in m.prodUuid.entries) e.value: e.key};
        for (final x in items) {
          final p = idOf[x['prod']]!;
          m.stock[p] = (m.stock[p] ?? 0) - _dd(x['qty']);
        }
        if (c != null && credit) {
          m.exp[c] = (m.exp[c] ?? 0) + (total - paid);
          m.posDebt.add({'uuid': r['uuid'], 'cust': c, 'items': items, 'ret': <String, Object?>{}});
        }
        count(credit ? 'كاشير دين' : (c == null ? 'كاشير نقد بلا عميل' : 'كاشير نقد'));
        if (c != null) await checkCust(c, lbl);
      }

      Future<void> wSalesReturn(String lbl) async {
        if (m.posDebt.isEmpty) return wPos(lbl);
        final e = pick(m.posDebt);
        final c = e['cust'] as String;
        final line = pick((e['items'] as List).cast<Map>());
        final prod = line['prod'] as String;
        final sold = (e['items'] as List).cast<Map>().where((x) => x['prod'] == prod).fold(0.0, (a, x) => a + _dd(x['qty']));
        final ret = (e['ret'] as Map).cast<String, Object?>();
        final left = sold - _dd(ret[prod]);
        final price = _dd(line['price']);
        if (left < 1 || payable(c) < price) return;
        final r = await rest('sret', {'cust': c, 'inv': e['uuid'], 'prod': prod, 'qty': 1.0, 'price': price, 'marker': mk()});
        if (r['ok'] != true) {
          bad('$lbl: رُفض مرتجع مبيعات سليم (${r['err']})');
          return;
        }
        if (!near(r['total'], price)) bad('$lbl: إجمالي مرتجع المبيعات ${r['total']} والمتوقع $price');
        ret[prod] = _dd(ret[prod]) + 1;
        e['ret'] = ret;
        m.exp[c] = (m.exp[c] ?? 0) - price;
        final idOf = {for (final x in m.prodUuid.entries) x.value: x.key};
        m.stock[idOf[prod]!] = (m.stock[idOf[prod]!] ?? 0) + 1;
        count('مرتجع مبيعات');
        await checkCust(c, lbl);
      }

      Future<void> wManualTx(String lbl) async {
        final c = pick(m.custs);
        final pay = payable(c);
        final double amount;
        if (pay >= 2000 && rnd.nextDouble() < 0.4) {
          amount = -(pay * pick([0.25, 0.5, 1.0])).floorToDouble();
        } else {
          amount = pick([5000.0, 12500.0, 250000.0, 75000.0, 3000.0, 40000.0]);
        }
        if (amount.abs() < 1) return;
        String? u;
        try {
          u = await h.d(dev).call('addTx', {'cust': c, 'amount': amount, 'marker': mk()}) as String?;
        } catch (e) {
          bad('$lbl: رُفضت معاملة يدوية سليمة ($amount): $e');
          return;
        }
        if (u == null) {
          bad('$lbl: لم تُحفظ المعاملة اليدوية ($amount)');
          return;
        }
        m.mtx[u] = {'cust': c, 'amount': amount};
        m.exp[c] = (m.exp[c] ?? 0) + amount;
        count(amount >= 0 ? 'معاملة يدوية: دين' : 'معاملة يدوية: تسديد');
        await checkCust(c, lbl);
      }

      Future<void> wTxEdit(String lbl) async {
        if (m.mtx.isEmpty) return wManualTx(lbl);
        final u = pick(m.mtx.keys.toList());
        final t = m.mtx[u]!;
        final c = t['cust'] as String;
        final a = _dd(t['amount']);
        final row = await scen('txRow', {'tx': u});
        if (row['exists'] != true) {
          bad('$lbl: المعاملة اليدوية $u اختفت');
          m.mtx.remove(u);
          return;
        }
        final pay = payable(c);
        final kind = pick(const ['up', 'down', 'down', 'overpay']);
        double a2;
        switch (kind) {
          case 'up': // يزيد الدين (أو ينقص التسديد)
            a2 = a >= 0 ? a + pick([1000.0, 5000.0]) : (a / 2).ceilToDouble();
          case 'down': // ينقص الدين (أو يزيد التسديد) في حدود ما يمكن تسديده
            final room = min(pay, a >= 0 ? a - 1000 : pay).floorToDouble();
            if (room < 1000) return;
            a2 = a - (room * pick([0.3, 0.6, 1.0])).floorToDouble();
            if (a2.abs() < 1) a2 = a - 1000;
          default: // تسديد أكبر من الرصيد كله ⇒ يجب أن يُرفض
            a2 = -((m.exp[c] ?? 0) - a + 5000);
        }
        if ((a2 - a).abs() < 1 || a2.abs() < 1) return;
        final nb = (m.exp[c] ?? 0) - a + a2;
        final mustRefuse = a2 < a && nb < -0.5;
        final r = await scen('txEdit', {'tx': u, 'amount': a2, 'note': '${row['note'] ?? ''}', 'date': '${row['date']}'});
        if (r['ok'] == true) {
          if (mustRefuse) bad('$lbl: قُبل تعديل معاملة يجعل رصيد «${m.names[c]}» $nb');
          if (!near(r['amount'], a2)) bad('$lbl: المعاملة حُفظت بـ${r['amount']} والمكتوب $a2');
          m.exp[c] = (m.exp[c] ?? 0) - a + _dd(r['amount']);
          t['amount'] = _dd(r['amount']);
          count('تعديل معاملة يدوية ($kind)');
        } else {
          if (r['stage'] == 'load') {
            bad('$lbl: ${r['err']}');
            return;
          }
          if (!mustRefuse) bad('$lbl: رُفض تعديل معاملة مسموح ($a ← $a2، الرصيد يصير $nb): ${r['err']}');
          if (!near(r['amount'], a)) bad('$lbl: تعديل مرفوض غيّر المعاملة إلى ${r['amount']}');
          count('رفض صحيح: تعديل معاملة يجعل الرصيد سالباً');
        }
        await checkCust(c, lbl);
      }

      Future<void> wReceipt(String lbl) async {
        final pool = m.custs.where((c) => payable(c) >= 2000).toList()..shuffle(rnd);
        if (pool.isEmpty) return wManualTx(lbl);
        final lines = <Map<String, Object?>>[];
        final want = <String, double>{};
        var cash = 0.0;
        for (final c in pool.take(1 + rnd.nextInt(4))) {
          final p = payable(c);
          final amount = (p * pick([0.25, 0.5, 1.0])).floorToDouble();
          final disc = rnd.nextDouble() < 0.25 ? min(250.0, (p - amount).floorToDouble()) : 0.0;
          if (amount < 1) continue;
          lines.add({'cust': c, 'amount': amount, 'discount': disc});
          want[c] = amount + disc;
          cash += amount;
        }
        if (lines.isEmpty) return;
        final bal = await boxBal(lbl);
        final r = await rest('creceipt', {'lines': lines, 'currency': 'IQD', 'fx': 1.0, 'marker': mk()});
        if (r['ok'] != true) {
          bad('$lbl: رُفض وصل قبض مركّب سليم (${r['err']})');
          return;
        }
        if ((r['errors'] as List?)?.isNotEmpty == true) bad('$lbl: أخطاء أسطر الوصل: ${r['errors']}');
        if (!near(r['total'], cash)) bad('$lbl: إجمالي الوصل ${r['total']} والمتوقع $cash');
        for (final l in ((r['lines'] as List?) ?? const []).cast<Map>()) {
          final c = l['cust'] as String;
          final w = want[c] ?? 0;
          if (!near(_dd(l['before']) - _dd(l['after']), w)) {
            bad('$lbl: سطر الوصل «${m.names[c]}» أنقص ${_dd(l['before']) - _dd(l['after'])} والمتوقع $w');
          }
        }
        for (final e in want.entries) {
          m.exp[e.key] = (m.exp[e.key] ?? 0) - e.value;
        }
        if (bal != null) {
          final after = await boxBal(lbl);
          if (after != null) {
            final got = after.values.fold(0.0, (s, x) => s + x) - bal.values.fold(0.0, (s, x) => s + x);
            if (!near(got, cash)) bad('$lbl: وصل قبض نقدي بـ$cash زاد الصناديق بـ$got');
          }
        }
        count('وصل قبض مركّب (${lines.length} عملاء)');
        for (final c in want.keys) {
          await checkCust(c, lbl);
        }
      }

      List<Map<String, Object?>> pItems() => [
            for (var k = 1 + rnd.nextInt(3); k > 0; k--)
              {'prod': m.prodUuid[pick(m.prods)], 'qty': (1 + rnd.nextInt(50)).toDouble(), 'price': pick([250.0, 500.0, 800.0, 1200.0, 3000.0])}
          ];

      Map<String, Object?> qtyOf(List<Map<String, Object?>> items) {
        final idOf = {for (final e in m.prodUuid.entries) e.value: e.key};
        final q = <String, Object?>{};
        for (final x in items) {
          final k = '${idOf[x['prod']]}';
          q[k] = _dd(q[k]) + _dd(x['qty']);
        }
        return q;
      }

      void moveStock(Map items, int sign) {
        for (final e in items.entries) {
          final p = int.parse('${e.key}');
          m.stock[p] = (m.stock[p] ?? 0) + sign * _dd(e.value);
        }
      }

      bool hasReturns(Map<String, Object?> pi) => ((pi['ret'] as Map?) ?? const {}).values.any((v) => _dd(v) > 0);

      Future<void> wPurchase(String lbl) async {
        final iqd = m.sups.where((s) => s['cur'] == 'IQD').toList();
        final s = pick(iqd);
        final sid = (s['id'] as num).toInt();
        final open = m.pinvs.where((p) => p['sup'] == sid && p['cancelled'] != true).toList();
        final w = rnd.nextDouble();
        if (w < 0.45 || open.isEmpty) {
          // 📦 إدخال بضاعة: فاتورة شراء جديدة
          final items = pItems();
          final raw = items.fold(0.0, (a, x) => a + _dd(x['qty']) * _dd(x['price']));
          final status = rnd.nextDouble() < 0.8 ? 'confirmed' : 'draft';
          final paid = pick([0.0, (raw / 2).floorToDouble(), raw]);
          final number = 'P-${mk()}';
          final r = await rest('supBuy', {'sup': sid, 'number': number, 'currency': 'IQD', 'status': status, 'items': items, 'paid': paid});
          if (r['ok'] != true) {
            bad('$lbl: رُفضت فاتورة شراء سليمة (${r['err']})');
            return;
          }
          if (!near(r['total'], raw)) bad('$lbl: إجمالي فاتورة الشراء ${r['total']} والمتوقع $raw');
          if (!near(r['paid'], paid)) bad('$lbl: مدفوع فاتورة الشراء ${r['paid']} والمتوقع $paid');
          final q = qtyOf(items);
          m.pinvs.add({'id': r['id'], 'sup': sid, 'status': status, 'cancelled': false, 'items': q, 'ret': <String, Object?>{}});
          if (status == 'confirmed') moveStock(q, 1);
          count('إدخال بضاعة: فاتورة شراء ${status == 'confirmed' ? 'مؤكدة' : 'مسودة'}');
        } else if (w < 0.60) {
          final pi = pick(open);
          if (hasReturns(pi)) return;
          final items = pItems();
          final raw = items.fold(0.0, (a, x) => a + _dd(x['qty']) * _dd(x['price']));
          final status = rnd.nextDouble() < 0.85 ? 'confirmed' : 'draft';
          final paid = pick([0.0, (raw / 2).floorToDouble(), raw]);
          final r = await rest('supEdit', {'id': pi['id'], 'status': status, 'items': items, 'paid': paid});
          if (r['ok'] != true) {
            bad('$lbl: رُفض تعديل فاتورة شراء سليم (${r['err']})');
            return;
          }
          if (!near(r['total'], raw)) bad('$lbl: إجمالي فاتورة الشراء بعد التعديل ${r['total']} والمتوقع $raw');
          if (pi['status'] == 'confirmed') moveStock(pi['items'] as Map, -1);
          final q = qtyOf(items);
          pi['status'] = status;
          pi['items'] = q;
          if (status == 'confirmed') moveStock(q, 1);
          count('تعديل فاتورة شراء');
        } else if (w < 0.66) {
          final pi = pick(open);
          if (hasReturns(pi)) return;
          final r = await rest('supCancel', {'id': pi['id']});
          if (r['ok'] != true) {
            bad('$lbl: رُفض إلغاء فاتورة شراء سليم (${r['err']})');
            return;
          }
          if (pi['status'] == 'confirmed') moveStock(pi['items'] as Map, -1);
          pi['cancelled'] = true;
          count('إلغاء فاتورة شراء');
        } else if (w < 0.85) {
          // دفعة للمورد بما لا يتجاوز رصيده
          final st = await rest('supState');
          final rows = ((st['value'] as List?) ?? const []).cast<Map>();
          final row = rows.where((x) => x['id'] == sid).toList();
          final bal = row.isEmpty ? 0.0 : _dd(row.first['iqd']);
          if (bal < 1000) return;
          final amount = (bal * pick([0.3, 0.5, 1.0])).floorToDouble();
          final r = await rest('supPay', {'sup': sid, 'amount': amount, 'currency': 'IQD', 'marker': mk()});
          if (r['ok'] != true || r['id'] == null) {
            bad('$lbl: رُفضت دفعة مورد سليمة بـ$amount (${r['err']})');
            return;
          }
          if (!near(r['amount'], amount)) bad('$lbl: دفعة المورد حُفظت بـ${r['amount']} والمكتوب $amount');
          count('دفعة مورد');
        } else {
          // مرتجع مشتريات من فاتورة مؤكدة
          final conf = open.where((p) => p['status'] == 'confirmed').toList();
          if (conf.isEmpty) return;
          final pi = pick(conf);
          final items = (pi['items'] as Map).cast<String, Object?>();
          final ret = ((pi['ret'] as Map?) ?? <String, Object?>{}).cast<String, Object?>();
          final pid = pick(items.keys.toList());
          final left = _dd(items[pid]) - _dd(ret[pid]);
          if (left < 1) return;
          final qty = min(left, (1 + rnd.nextInt(3)).toDouble());
          final price = pick([250.0, 500.0, 1000.0]);
          final r = await rest('supRet', {
            'sup': sid,
            'inv': pi['id'],
            'currency': 'IQD',
            'mode': 'debt',
            'cash': 0.0,
            'items': [
              {'prod': m.prodUuid[int.parse(pid)], 'qty': qty, 'price': price}
            ],
          });
          if (r['ok'] != true) {
            bad('$lbl: رُفض مرتجع مشتريات سليم (${r['err']})');
            return;
          }
          if (!near(r['total'], qty * price)) bad('$lbl: إجمالي مرتجع المشتريات ${r['total']} والمتوقع ${qty * price}');
          ret[pid] = _dd(ret[pid]) + qty;
          pi['ret'] = ret;
          m.stock[int.parse(pid)] = (m.stock[int.parse(pid)] ?? 0) - qty;
          count('مرتجع مشتريات');
        }
      }

      Future<void> wAdjust(String lbl) async {
        final p = pick(m.prods);
        final delta = pick([5.0, -3.0, 12.0, -1.0, 100.0]);
        try {
          await h.d(dev).call('adjustStock', {'prod': m.prodUuid[p], 'delta': delta});
        } catch (e) {
          bad('$lbl: رُفض تعديل المخزون ($delta): $e');
          return;
        }
        m.stock[p] = (m.stock[p] ?? 0) + delta;
        count('تعديل مخزون');
      }

      Future<void> wJournal(String lbl) async {
        if (m.journal.isNotEmpty && rnd.nextDouble() < 0.3) {
          final id = m.journal.removeAt(rnd.nextInt(m.journal.length));
          final r = await acct('manualDelete', {'id': id});
          if (r['ok'] != true) bad('$lbl: رُفض حذف قيد يدوي ($id): ${r['err']}');
          count('حذف قيد يدوي');
          return;
        }
        final a1 = pick(m.journalAccs);
        final a2 = pick(m.journalAccs.where((x) => x != a1).toList());
        final v = pick([1000.0, 7500.0, 25000.0]);
        final r = await acct('manual', {
          'lines': [
            {'acc': a1, 'debit': v, 'credit': 0.0},
            {'acc': a2, 'debit': 0.0, 'credit': v},
          ]
        });
        if (r['ok'] != true) {
          bad('$lbl: رُفض قيد يدوي متوازن (${r['err']})');
          return;
        }
        m.journal.add((r['id'] as num).toInt());
        count('قيد يدوي');
      }

      Future<void> wCashCount(String lbl) async {
        final bal = await boxBal(lbl);
        if (bal == null) return;
        final box = pick(m.boxes);
        final expected = bal[box] ?? 0;
        final counted = expected - pick([0.0, 500.0, 1000.0]);
        final r = await acct('cashCount', {'box': box, 'expected': expected, 'counted': counted});
        if (r['ok'] != true) {
          bad('$lbl: رُفض جرد الصندوق (${r['err']})');
          return;
        }
        final rv = await acct('cashReview', {'id': r['id']});
        if (rv['ok'] != true) bad('$lbl: رُفضت مراجعة جرد الصندوق (${rv['err']})');
        count('جرد صندوق');
      }

      Future<void> wDeleteInvoice(String lbl) async {
        // فاتورة تُنشأ ثم تُحذف: الدين والمخزون يعودان كما كانا
        final c = pick(m.custs);
        final s = newScreen(c);
        screens.add(s);
        final ok = await save(s, '$lbl: فاتورة للحذف');
        screens.remove(s);
        if (!ok || s.inv == null) return;
        final inv = m.invs[s.inv]!;
        final r = await h.d(dev).call('deleteInvoice', {'inv': s.inv});
        if (r is! Map || r['ok'] != true) {
          bad('$lbl: رُفض حذف فاتورة (${r is Map ? r['err'] : r})');
          return;
        }
        m.exp[inv.owner] = (m.exp[inv.owner] ?? 0) - inv.contrib;
        for (final e in inv.base.entries) {
          m.stock[e.key] = (m.stock[e.key] ?? 0) + e.value;
        }
        m.invs.remove(s.inv);
        count('حذف فاتورة ${inv.ptype}');
        await checkCust(inv.owner, lbl);
      }

      const worldKinds = ['voucher', 'voucherDelete', 'pos', 'sret', 'manual', 'txEdit', 'receipt', 'purchase', 'adjust', 'journal', 'cashCount', 'deleteInvoice'];
      const worldWeights = [20, 4, 18, 4, 9, 6, 9, 14, 4, 4, 2, 3];

      Future<void> world(String lbl) async {
        var x = rnd.nextInt(worldWeights.reduce((a, b) => a + b));
        var kind = worldKinds.first;
        for (var k = 0; k < worldKinds.length; k++) {
          if (x < worldWeights[k]) {
            kind = worldKinds[k];
            break;
          }
          x -= worldWeights[k];
        }
        m.worldOps++;
        final l = '$lbl [$kind]';
        switch (kind) {
          case 'voucher':
            await wVoucher(l);
          case 'voucherDelete':
            await wVoucherDelete(l);
          case 'pos':
            await wPos(l);
          case 'sret':
            await wSalesReturn(l);
          case 'manual':
            await wManualTx(l);
          case 'txEdit':
            await wTxEdit(l);
          case 'receipt':
            await wReceipt(l);
          case 'purchase':
            await wPurchase(l);
          case 'adjust':
            await wAdjust(l);
          case 'journal':
            await wJournal(l);
          case 'cashCount':
            await wCashCount(l);
          case 'deleteInvoice':
            await wDeleteInvoice(l);
        }
      }

      // ═══════════════════════ الفحوص الدورية ═══════════════════════

      Future<void> align(String lbl) async {
        final r = await call('mara', 'alignPost', const {}, 60);
        if (r['ok'] != true) {
          bad('$lbl: مطابقة المخزون فشلت (${r['err']})');
          return;
        }
        if (r['skipped'] == true) {
          count('مطابقة المخزون: لا فرق');
          return;
        }
        final after = (r['after'] as Map).cast<String, Object?>();
        if (_dd(after['diff']).abs() >= 1) {
          bad('$lbl: بعد مطابقة المخزون بقي فرق ${after['diff']} (القيمة ${after['stock']}، الدفتر ${after['ledger']})');
        }
        if (r['staleAccepted'] == true) bad('$lbl: مطابقة المخزون قبلت فرقاً قديماً من معاينة سابقة');
        count('مطابقة المخزون: قيد بالفرق');
      }

      Future<void> fxCycle(String lbl, double rate) async {
        final r = await call('mara', 'fxCycle', {'rate': rate}, 30);
        if (r['ok'] != true) {
          bad('$lbl: إعادة تقييم الدولار فشلت (${r['err']})');
          return;
        }
        if (!near(r['total'], r['want'], 1.0)) bad('$lbl: قيد إعادة التقييم ${r['total']} ومجموع المعاينة ${r['want']}');
        if (!near(r['total2'], r['total'], 1.0)) bad('$lbl: إعادة التشغيل في اليوم نفسه غيّرت المجموع ${r['total']} ← ${r['total2']}');
        if (((r['todayEntries'] as num?) ?? 0) > 1) bad('$lbl: ${r['todayEntries']} قيود إعادة تقييم لليوم نفسه (يجب أن يستبدل)');
        count('إعادة تقييم الدولار (${r['rows']} بند)');
      }

      Future<void> deep(String lbl) async {
        final t0 = Stopwatch()..start();
        final ca = await mara('custAll');
        for (final c in m.custs) {
          final x = (ca[c] as Map?)?.cast<String, Object?>();
          if (x == null || x['del'] == 1) {
            bad('$lbl: العميل «${m.names[c]}» غير موجود');
            continue;
          }
          if (!near(x['debt'], x['txsum'])) bad('$lbl: «${x['name']}» دينه ${x['debt']} ≠ مجموع معاملاته ${x['txsum']}');
          if (x['name'] != m.names[c]) bad('$lbl: اسم العميل «${x['name']}» والمتوقع «${m.names[c]}»');
          final want = m.exp[c] ?? 0.0;
          if (!near(x['debt'], want)) {
            bad('$lbl: «${x['name']}» دينه ${x['debt']} والمتوقع $want');
            m.exp[c] = _dd(x['debt']);
          }
        }
        final ours = {for (final c in m.custs) _nameKey(m.names[c]), for (final c in m.custs) _nameKey(m.baseNames[c])};
        final mine = m.custs.toSet();
        var others = 0;
        for (final e in ca.entries) {
          if (mine.contains(e.key)) continue;
          final x = (e.value as Map).cast<String, Object?>();
          if (x['del'] == 1) continue;
          if (ours.contains(_nameKey(x['name']))) {
            bad('$lbl: عميل مكرر وُلد بالخطأ «${x['name']}» (دينه ${x['debt']})');
          } else {
            others++;
          }
        }
        if (others > 0) m.notes.add('عملاء في القاعدة لم ينشئهم الاختبار (كانوا فيها قبله أو أنشأها الكاشير): $others');
        final cc = await call('scen', 'chainCheck', {'custs': m.custs}, 60);
        for (final p in ((cc['problems'] as List?) ?? const []).take(10)) {
          bad('$lbl كشف الحساب: $p');
        }
        await checkStock(lbl);
        final dc = await h.d(dev).call('deepCheck', {}, const Duration(minutes: 60));
        if (dc is Map && ((dc['errors'] as num?) ?? 0) > 0) {
          bad('$lbl الفحص العميق: ${'${dc['text']}'.split('\n').take(8).join(' | ')}');
        }
        final lc = await h.d(dev).call('ledgerCheck', {}, const Duration(minutes: 60));
        if (lc is Map) {
          for (final p in ((lc['problems'] as List?) ?? const []).take(10)) {
            bad('$lbl الدفتر: $p');
          }
        }
        final ai = await call('acct', 'acctInvariants', const {}, 60);
        for (final p in ((ai['problems'] as List?) ?? const []).take(10)) {
          bad('$lbl ثوابت المحاسبة: $p');
        }
        for (final n in ((ai['notes'] as List?) ?? const [])) {
          m.notes.add('$n');
        }
        final ri = await call('rest', 'invariants', const {}, 60);
        for (final p in ((ri['value'] as List?) ?? const []).take(10)) {
          bad('$lbl ثوابت المال: $p');
        }
        final errs = await h.deviceErrors();
        for (final e in errs.skip(m.seenErrors).take(5)) {
          bad('$lbl خطأ غير ممسوك في البرنامج: $e');
        }
        m.seenErrors = errs.length;
        count('فحص دوري شامل');
        print('🔬 $lbl — الفحص الشامل ${t0.elapsed.inSeconds} ث');
      }

      Future<void> perfLine(int sc) async {
        final n = await mara('counts');
        final avg = winSaves == 0 ? 0 : (winMs / winSaves).round();
        perf.writeAsStringSync(
            '$sc,${(elapsed() / 60).toStringAsFixed(1)},$winSaves,$avg,$winMax,${n['snapshots']},${n['transactions']},${n['lines']},${n['invoices']}\n',
            mode: FileMode.append);
        if (avg > 3000) m.notes.add('الحفظ يبطؤ مع طول سجل الفاتورة: متوسط ${avg}ms عند السيناريو $sc (${n['snapshots']} نسخة سجل)');
        winSaves = 0;
        winMs = 0;
        winMax = 0;
      }

      Future<void> checkpoint() async {
        final tmp = Directory('${out.path}${sep}checkpoint_new');
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        tmp.createSync(recursive: true);
        final r = await call('mara', 'checkpoint', {'path': '${tmp.path}${sep}debt_book.db'}, 60);
        if (r['ok'] != true) {
          m.notes.add('تعذّرت نقطة حفظ: ${r['err']}');
          return;
        }
        m.elapsedSec = elapsed();
        File('${tmp.path}${sep}state.json')
            .writeAsStringSync(jsonEncode({'seed': seed, 'prefs': r['prefs'], 'secure': r['secure'], 'model': m.toJson()}));
        if (ckOld.existsSync()) ckOld.deleteSync(recursive: true);
        if (ckDir.existsSync()) ckDir.renameSync(ckOld.path);
        tmp.renameSync(ckDir.path);
        print('💾 نقطة حفظ عند السيناريو ${m.scenario}');
      }

      void progressLine(String phase) {
        final line = '$phase — حفظ ${m.saves} — عمليات أخرى ${m.worldOps} — مشاكل ${m.problemCount} — '
            '${(elapsed() / 3600).toStringAsFixed(1)} ساعة';
        progress.writeAsStringSync(line);
        print('⏳ $line');
      }

      // ═══════════════════════ التجهيز ═══════════════════════

      if (from == null) {
        final st = await acct('setup');
        if (st.containsKey('err')) throw StateError('فشل تجهيز المحاسبة: ${st['err']}');
        m.boxes.addAll([for (final b in (st['boxes'] as List)) (b as num).toInt()]);
        final accs = ((await mara('accounts'))['value'] as List).cast<Map>();
        int key(String k) => (accs.firstWhere((a) => a['key'] == k, orElse: () => {'id': 0})['id'] as num).toInt();
        m.capital = key('capital');
        m.drawings = key('owner_drawings');
        m.otherIncome = key('other_income');
        m.expenseAccs.addAll([for (final a in accs) if (a['type'] == 'expense' && '${a['key']}'.isEmpty) (a['id'] as num).toInt()]);
        m.journalAccs.addAll([...m.expenseAccs, m.capital, m.drawings, m.otherIncome]);
        if (m.boxes.length < 2 || m.capital == 0 || m.drawings == 0 || m.otherIncome == 0 || m.expenseAccs.isEmpty) {
          throw StateError('فشل التجهيز: صناديق ${m.boxes} رأس مال ${m.capital} مسحوبات ${m.drawings} إيرادات ${m.otherIncome} مصاريف ${m.expenseAccs}');
        }

        // المواد: أسماء لا تتكرر مع ما في القاعدة (إن بدأ من قاعدة البرنامج)
        final before = ((await scen('prodIds'))['rows'] as List).cast<Map>();
        final takenP = {for (final r in before) _nameKey(r['name'])};
        final made = <String, int>{}; // uuid ← رقم المادة
        for (var i = 0; i < _cartons.length; i++) {
          final name = _freeName('مادة الماراثون ${i + 1}', takenP);
          final u = await h.d(dev).call('addProduct', {'name': name, 'stock': 1000000, 'carton': _cartons[i]});
          if (u is String) made[u] = i;
        }
        final rows = ((await scen('prodIds'))['rows'] as List).cast<Map>();
        for (final r in rows) {
          final i = made[r['uuid']];
          if (i == null) continue;
          final id = (r['id'] as num).toInt();
          m.prods.add(id);
          m.carton[id] = _cartons[i];
          m.prodUuid[id] = r['uuid'] as String;
          m.stock[id] = _dd(r['stock']);
        }
        if (m.prods.length != _cartons.length) throw StateError('فشل التجهيز: ${m.prods.length} مادة');

        final existing = await mara('custAll');
        final takenC = {for (final v in existing.values) if (v is Map) _nameKey(v['name'])};
        if (existing.isNotEmpty) m.notes.add('في القاعدة قبل التشغيل ${existing.length} عميل — لم يُلمس أي منهم');
        for (final name in _customerNames(_customers, takenC)) {
          final u = await h.addCustomer(dev, name);
          if (u == null) throw StateError('فشل إنشاء العميل $name');
          m.custs.add(u);
          m.names[u] = name;
          m.baseNames[u] = name;
          m.exp[u] = 0;
        }
        for (var i = 1; i <= 3; i++) {
          final r = await rest('supAdd', {'name': 'مورد الماراثون $i — $seed', 'currency': 'IQD'});
          if (r['ok'] != true) throw StateError('فشل إنشاء مورد: ${r['err']}');
          m.sups.add({'id': r['id'], 'cur': 'IQD'});
        }
        final usd = await rest('supAdd', {'name': 'مورد الماراثون بالدولار — $seed', 'currency': 'USD'});
        if (usd['ok'] != true) throw StateError('فشل إنشاء مورد الدولار: ${usd['err']}');
        m.sups.add({'id': usd['id'], 'cur': 'USD'});
        // رأس مال في كل صندوق ليعمل الصرف والتحويل من البداية
        for (final b in m.boxes) {
          final r = await acct('voucher', {'type': 'receipt', 'amount': 5000000.0, 'box': b, 'acc': m.capital});
          if (r['ok'] != true) throw StateError('فشل سند رأس المال: ${r['err']}');
          m.vouchers.add({'id': r['id'], 'type': 'receipt', 'box': b, 'toBox': null, 'amount': 5000000.0, 'del': true}); // لا يُحذف
        }
        await deep('بعد التجهيز');
      }

      // ═══════════════════════ المرحلة الأولى: 100 عميل × 10 فواتير × تعديلان ═══════════════════════

      if (!m.phaseADone) {
        rnd = Random(_mix(seed, -2));
        final created = <_Screen>[];
        var n = 0;
        for (var ci = 0; ci < m.custs.length; ci++) {
          final c = m.custs[ci];
          for (var k = 1; k <= _invPerCust; k++) {
            var s = newScreen(c);
            screens.add(s);
            var ok = await save(s, 'أ: العميل ${ci + 1} فاتورة $k');
            if (!ok) {
              screens.remove(s);
              s = _Screen(m.names[c]!, 'دين', [newLine()]); // محاولة ثانية بفاتورة بسيطة
              screens.add(s);
              ok = await save(s, 'أ: العميل ${ci + 1} فاتورة $k (إعادة)');
            }
            if (!ok) {
              bad('أ: تعذّر إنشاء فاتورة $k للعميل ${ci + 1}');
              screens.remove(s);
              continue;
            }
            created.add(s);
            if (++n % _worldEvery == 0) await world('أ: بعد الفاتورة $n');
          }
          if ((ci + 1) % 10 == 0) progressLine('المرحلة الأولى: إنشاء ${ci + 1}/${m.custs.length} عميل');
        }
        final queue = <_Screen>[for (final s in created) for (var e = 0; e < _editsPerInv; e++) s]..shuffle(rnd);
        var q = 0;
        final edits = <_Screen, int>{};
        for (final s in queue) {
          final e = edits[s] = (edits[s] ?? 0) + 1;
          final steps = <String>[];
          if (rnd.nextDouble() < 0.15) {
            await apply(s, 'name', 'أ');
            steps.add('نقل');
          }
          for (var k = 1 + rnd.nextInt(3); k > 0; k--) {
            final op = randomEdit();
            steps.add(op);
            await apply(s, op, 'أ: تعديل $e ${steps.join('›')}');
          }
          await save(s, 'أ: تعديل $e للفاتورة ${s.inv} ${steps.join('›')}›حفظ');
          if (++q % _worldEvery == 0) await world('أ: بعد التعديل $q');
          if (q % 200 == 0) progressLine('المرحلة الأولى: تعديل $q/${queue.length}');
        }
        screens.clear(); // فواتير المرحلة الأولى تبقى محفوظة في النموذج (m.invs) وثابتة بعدها
        await deep('بعد المرحلة الأولى');
        await align('بعد المرحلة الأولى');
        // 💵 مشتريات بالدولار (للتقييم)
        final usdSup = (m.sups.firstWhere((s) => s['cur'] == 'USD')['id'] as num).toInt();
        for (var i = 0; i < 3; i++) {
          final items = [
            {'prod': m.prodUuid[pick(m.prods)], 'qty': 10.0, 'price': pick([2.5, 12.75, 40.0])}
          ];
          final r = await rest('supBuy', {'sup': usdSup, 'number': 'U-${mk()}', 'currency': 'USD', 'status': 'confirmed', 'items': items, 'paid': 0.0});
          if (r['ok'] != true) {
            bad('شراء بالدولار رُفض (${r['err']})');
            continue;
          }
          final qd = qtyOf(items);
          m.pinvs.add({'id': r['id'], 'sup': usdSup, 'status': 'confirmed', 'cancelled': false, 'items': qd, 'ret': <String, Object?>{}}); // مورد الدولار لا يُختار في wPurchase
          moveStock(qd, 1);
        }
        await fxCycle('بعد المرحلة الأولى', 1310);
        m.phaseADone = true;
        await perfLine(0);
        await checkpoint();
      }

      // ═══════════════════════ المرحلة الثانية: فاتورة واحدة بين الأسماء ═══════════════════════

      final orders = <int, List<String>>{};
      List<String> order(int round) {
        final o = orders[round];
        if (o != null) return o;
        orders.removeWhere((k, _) => k < round - 1);
        return orders[round] = [...m.custs]..shuffle(Random(_mix(seed, 1000000000 + round)));
      }

      if (m.main == null) {
        rnd = Random(_mix(seed, 0));
        final first = order(0).first;
        final s = _Screen(m.names[first]!, 'دين', [newLine(), newLine()]);
        if (!await save(s, 'ب: إنشاء الفاتورة الواحدة')) throw StateError('لم تُحفظ الفاتورة الواحدة');
        m.main = s;
        m.visits[first] = 1;
        final no = await h.d(dev).call('sqlRaw', {'sql': "SELECT invoice_number AS n FROM invoices WHERE invoice_uuid = '${s.inv}'"});
        if (no is List && no.isNotEmpty) m.mainNo = '${(no.first as Map)['n'] ?? ''}';
      }

      const rates = [1310.0, 1325.0, 1290.0, 1305.0, 1340.0];
      final nc = m.custs.length;
      for (var sc = m.scenario + 1; sc <= scenarios; sc++) {
        rnd = Random(_mix(seed, sc));
        final s = m.main!;
        final round = (sc - 1) ~/ nc;
        final ord = order(round);
        final cur = ownerOf(s.name);
        var target = ord[(sc - 1) % nc];
        if (target == cur) target = ord[sc % nc];
        final snap = _Snap(s, m.names);
        final steps = <String>['نقل'];
        s.name = m.names[target]!;
        for (var k = 1 + rnd.nextInt(3); k > 0; k--) {
          final op = randomEdit();
          steps.add(op);
          await apply(s, op, 'ب$sc ${steps.join('›')}');
        }
        final before = m.invs[s.inv]?.owner;
        await save(s, 'ب$sc ${steps.join('›')}›حفظ');
        final after = m.invs[s.inv]?.owner;
        if (after != null && after != before) m.visits[after] = (m.visits[after] ?? 0) + 1;
        if (rnd.nextDouble() < 0.2) {
          final op = randomEdit();
          steps.add('حفظ›$op');
          await apply(s, op, 'ب$sc ${steps.join('›')}');
          await save(s, 'ب$sc ${steps.join('›')}›حفظ');
        }
        if (rnd.nextDouble() < 0.35) {
          // ↩️ الإرجاع بالعكس: البطاقات والشاشة كما كانت قبل السيناريو، ثم حفظ
          for (final e in snap.names.entries) {
            if (m.names[e.key] != e.value) await renameCust(e.key, e.value, 'ب$sc إرجاع الاسم');
          }
          s.items = [for (final l in snap.items) l.copy()];
          s.discount = snap.discount;
          s.fee = snap.fee;
          s.ptype = snap.ptype;
          s.paid = snap.paid;
          s.name = snap.name;
          s.recalc();
          count('إرجاع بالعكس');
          final b2 = m.invs[s.inv]?.owner;
          await save(s, 'ب$sc ${steps.join('›')}›حفظ›إرجاع›حفظ');
          final a2 = m.invs[s.inv]?.owner;
          if (a2 != null && a2 != b2) m.visits[a2] = (m.visits[a2] ?? 0) + 1;
        }
        if (sc % _worldEvery == 0) await world('ب$sc');
        m.scenario = sc;
        if (sc % 50 == 0) progressLine('المرحلة الثانية: $sc/$scenarios سيناريو');
        if (sc % _checkEvery == 0 || sc == scenarios) {
          await deep('بعد السيناريو $sc');
          await fxCycle('بعد السيناريو $sc', rates[(sc ~/ _checkEvery) % rates.length]);
          await perfLine(sc);
        }
        if (sc % _checkpointEvery == 0 && sc != scenarios) {
          await align('بعد السيناريو $sc');
          await checkpoint();
        }
      }

      // ═══════════════════════ النهاية ═══════════════════════
      await align('النهاية');
      await deep('النهاية');
      finalHistory = await call('scen', 'invHistory', {'inv': m.main!.inv}, 240);
      if (((finalHistory['unknown'] as num?) ?? 0) > 0) {
        bad('سجل تعديلات الفاتورة الواحدة: ${finalHistory['unknown']} نسخة لا تُبنى بدقة (تظهر «غير معروفة»)');
      }
      final minV = m.custs.map((c) => m.visits[c] ?? 0).reduce(min);
      if (scenarios >= m.custs.length * 2 && minV == 0) bad('الفاتورة الواحدة لم تمر على كل الأسماء');
      await h.d(dev).call('shutdown', {'copyTo': dbOut.path}, const Duration(minutes: 30));
      if (!dbOut.existsSync()) bad('لم تُكتب نسخة القاعدة ${dbOut.path}');
      failed = m.problemCount > 0;
    } catch (e, st) {
      fatal = '$e\n${'$st'.split('\n').take(12).join('\n')}';
      bad('توقف الاختبار: $e');
    } finally {
      final keys = m.stats.keys.toList()..sort();
      final vis = [for (final c in m.custs) m.visits[c] ?? 0];
      final s = StringBuffer()
        ..writeln('الماراثون${lane == 0 ? '' : ' — المسار $lane من $_lanes'} — seed=$seed — ${failed ? 'FAIL' : 'PASS'} — ${(elapsed() / 3600).toStringAsFixed(2)} ساعة')
        ..writeln('العملاء: ${m.custs.length} — فواتير المرحلة الأولى: ${m.custs.length * _invPerCust} × $_editsPerInv تعديل')
        ..writeln('الفاتورة الواحدة ${m.mainNo ?? '؟'}: ${m.scenario}/$scenarios سيناريو — '
            'مرت على الأسماء: أقل ${vis.isEmpty ? 0 : vis.reduce(min)} وأكثر ${vis.isEmpty ? 0 : vis.reduce(max)} مرة لكل اسم')
        ..writeln('حفظ فواتير: ${m.saves} — عمليات باقي البرنامج: ${m.worldOps}')
        ..writeln(finalHistory == null
            ? 'سجل التعديلات: لم يُقرأ'
            : 'سجل التعديلات: ${finalHistory['snapshots']} نسخة (غير معروفة ${finalHistory['unknown']}) — '
                'أحداث ${finalHistory['events']} — سندات تعديل ${finalHistory['vouchers']}')
        ..writeln('القاعدة: ${dbOut.existsSync() ? dbOut.path : 'لم تُكتب'}')
        ..writeln('سرعة الحفظ: perf.csv')
        ..writeln(fatal == null ? '' : 'هنا وقع خطأ — توقف الاختبار:\n$fatal\n(أعد التشغيل بـ claude_test_marathon.bat resume للإكمال من آخر نقطة حفظ)')
        ..writeln('مشاكل: ${m.problemCount}${m.problemCount > m.problems.length ? ' (أول ${m.problems.length})' : ''}')
        ..writeAll(m.problems.map((p) => '  ✗ $p\n'))
        ..writeln('ملاحظات (ليست أخطاء):')
        ..writeAll(m.notes.map((p) => '  ℹ️ $p\n'))
        ..writeln('العمليات:')
        ..writeAll(keys.map((k) => '  $k: ${m.stats[k]}\n'));
      summaryFile.writeAsStringSync(s.toString());
      print(s);
      await h.dispose();
    }
    expect(m.problems, isEmpty);
  }, timeout: const Timeout(Duration(hours: _hours)));
}
