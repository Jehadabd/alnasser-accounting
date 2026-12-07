// test/sync_harness/seats_test.dart
//
// 🖥️ اختبار الشاشات: حاسبة واحدة، قاعدة بيانات واحدة، و11 شاشة تعمل عليها في الوقت نفسه.
// كل شاشة = عملية ويندوز مستقلة (seat_host_N_test.dart) برقم شاشة خاص واتصال SQLite خاص بالملف
// نفسه، كنوافذ «الشاشات المتعددة» الحقيقية؛ هذا الملف هو المنسّق (seat_link.dart)، وكلها تنفّذ
// كود التطبيق نفسه (لا واجهات):
//
//   شاشات 1–4  (فواتير): كل شاشة فاتورة واحدة تنقلها بين أسماء العملاء جولةً بعد جولة، ومع كل
//              نقل 1–3 تعديلات ثم حفظ، وأحياناً حفظ ثانٍ، وكثيراً «إرجاع بالعكس» ثم حفظ.
//              المجموع SCENARIOS (100,000) مقسوم على الشاشات (25,000 لكل فاتورة، مختلفة القرعة).
//   شاشات 5–8  (عملاء): كل شاشة تنشئ ربع العملاء، ولكل عميل 10 فواتير يُعدَّل كل منها مرتين،
//              ثم الكاشير (نقد ودين)، وصولات القبض، المعاملات اليدوية وتعديلها، مرتجع المبيعات،
//              حذف فاتورة، تعديل اسم العميل — وتجارب «العميل مفتوح في شاشة أخرى».
//   شاشة 9     (المخزون): سندات إدخال وإخراج وبضاعة أول المدة وإلغاؤها، مخزنان والتحويل بينهما،
//              التصنيع (نموذج + عمليات)، الجرد الفعلي (جلسة ← معدود ← اعتماد)، تعديل الكميات، مواد جديدة.
//   شاشة 10    (المحاسبة): صندوقان ورصيد افتتاحي (والثاني مرفوض)، سندات قبض وصرف ومصروف وإيراد
//              وتحويل وحذفها، سند مركّب، قيود يومية وحذفها، حساب جديد في الشجرة، سعر صرف الدولار،
//              أصل ثابت وإهلاك شهري، جرد صندوق، معاينة وإقفال وإعادة فتح سنة سابقة.
//   شاشة 11    (الموردون): موردون ورصيد افتتاحي، فواتير شراء مؤكدة ومسودة وتعديلها وإلغاؤها،
//              دفعات، مرتجعات مشتريات، مورد بالدولار.
//
// 🔒 حجز اسم العميل: كل شاشة فاتورة/كاشير تحجز الاسم عند كتابته، وتتحقق منه قبل الحفظ، وتحرره
//    بعده (InvoiceCustomerClaim). الاختبار يتابع من يحجز ماذا ويحكم: حجز نجح والاسم محجوز في شاشة
//    أخرى طوال المدة = خطأ؛ رُفض ولا أحد يحجزه = خطأ. وتجارب مقصودة: شاشة تحجز ثم أخرى تحاول.
//    وقفل العميل نفسه (المورد قيد الاستخدام) يرفض الحفظ المتزامن على العميل نفسه: يُعدّ ويُتأكد
//    أنه لم يغيّر شيئاً.
//
// المرجع: نموذج مستقل (دين كل عميل، كمية كل مادة، كميات المخزنين، أرصدة صناديق المحاسبة) يتغير
// مع كل عملية نجحت. وكل CHECK_EVERY سيناريو تتوقف الشاشات كلها (كإغلاق الحساب آخر اليوم) ويُفحص:
// النموذج مع القاعدة، الفحص العميق، الدفتر، ثوابت المحاسبة والمال، كشوف العملاء، أرقام مستندات
// مكررة، أقفال متروكة، أرصدة سالبة، أخطاء غير ممسوكة — ثم مطابقة المخزون وإعادة تقييم الدولار.
//
// الاستئناف: كل CHECKPOINT_EVERY سيناريو نسخة متسقة من القاعدة + النموذج (والشاشات متوقفة).
// الناتج: test_results\seats\ — summary.txt، progress.txt، perf.csv، debt_book.db
// التشغيل: claude_test_marathon.bat
// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:alnaser/utils/iqd.dart';
import 'package:flutter_test/flutter_test.dart';

import 'seat_link.dart';

const _seedArg = int.fromEnvironment('SEED');
const _scenarios = int.fromEnvironment('SCENARIOS', defaultValue: 100000);
const _invoiceSeats = int.fromEnvironment('INVOICE_SEATS', defaultValue: 4);
const _customerSeats = int.fromEnvironment('CUSTOMER_SEATS', defaultValue: 4);
const _customers = int.fromEnvironment('CUSTOMERS', defaultValue: 100);
const _invPerCust = int.fromEnvironment('INV_PER_CUST', defaultValue: 10);
const _editsPerInv = int.fromEnvironment('EDITS_PER_INV', defaultValue: 2);
const _checkEvery = int.fromEnvironment('CHECK_EVERY', defaultValue: 2000);
const _checkpointEvery = int.fromEnvironment('CHECKPOINT_EVERY', defaultValue: 10000);
/// شاشات المخزون والمحاسبة والموردين، وإضافات شاشات العملاء: عملية لكل PACE سيناريو فاتورة.
const _pace = int.fromEnvironment('PACE', defaultValue: 20);
const _resume = bool.fromEnvironment('RESUME');
const _fromApp = bool.fromEnvironment('FROM_APP');
const _hours = int.fromEnvironment('HOURS', defaultValue: 240);
const _cacheMb = int.fromEnvironment('CACHE_MB', defaultValue: 512);
/// كل شاشة فواتير تبدأ فاتورة جديدة كل INV_ROTATE سيناريو (الحصة 25,000 لا تتغيّر).
/// السبب: حفظ الفاتورة في البرنامج يقرأ سجل تعديلاتها كاملاً، فالفاتورة بعشرة آلاف نسخة
/// تجعل كل حفظ أبطأ بعشرين ضعفاً (perf.csv للتشغيل الكامل 2026-12-05: 160ms ← 5049ms).
/// متجر حقيقي لا تصل فيه فاتورة إلى هذا، والاختبار يتحقق من كل حفظ بما في ذاكرته لا بالسجل.
const _invRotate = int.fromEnvironment('INV_ROTATE', defaultValue: 500);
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

int get _seatCount => _invoiceSeats + _customerSeats + 3;
int get _invSeat => _invoiceSeats + _customerSeats + 1;
int get _acctSeat => _invoiceSeats + _customerSeats + 2;
int get _supSeat => _invoiceSeats + _customerSeats + 3;
String _sn(int n) => 'S$n';

String _nameKey(Object? n) => '$n'.replaceAll(RegExp(r'\s+'), '').toLowerCase();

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
bool _isLock(String e) =>
    e.contains('قيد الاستخدام') || e.contains('قفل العميل') || e.contains('database is locked') || e.contains('SQLITE_BUSY');

// ═══════════════════════════ شاشة الفاتورة (القواعد من create_invoice_screen) ═══════════════════════════

class _Line {
  _Line(this.prod, this.qty, this.price, {this.large = false});
  final int prod;
  double qty;
  double price;
  bool large;
  double get total => Iqd.up(qty * price);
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

  _Screen copy() {
    final s = _Screen(name, ptype, [for (final l in items) l.copy()]);
    s.discount = discount;
    s.fee = fee;
    s.paid = paid;
    s.inv = inv;
    return s;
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
    final s = _Screen(j['name'] as String, j['ptype'] as String, [for (final x in (j['items'] as List)) _Line.fromJson(x as Map)]);
    s.discount = _dd(j['discount']);
    s.fee = _dd(j['fee']);
    s.paid = _dd(j['paid']);
    s.inv = j['inv'] as String?;
    return s;
  }
}

class _Inv {
  _Inv(this.owner, this.ptype, this.total, this.paid, this.base);
  String owner;
  String ptype;
  double total;
  double paid;
  Map<int, double> base;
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

/// من يحجز اسماً: «شاشة/خانة»، منذ أي حدث، وهل بدأ تحريره.
class _Hold {
  _Hold(this.who, this.since);
  final String who;
  final int since;
  int? releasing;
}

/// بوابة الإيقاف: عند الفحص الدوري تتوقف كل الشاشات بين عملية وأخرى.
class _Gate {
  bool closed = false;
  Completer<void> _open = Completer<void>()..complete();
  int parked = 0;
  int active = 0;
  Future<void> pass() async {
    while (closed) {
      parked++;
      try {
        await _open.future;
      } finally {
        parked--;
      }
    }
  }

  void close() {
    closed = true;
    _open = Completer<void>();
  }

  void open() {
    closed = false;
    if (!_open.isCompleted) _open.complete();
  }
}

// ═══════════════════════════ النموذج (الحقيقة) ═══════════════════════════

class _Model {
  int scenarios = 0, saves = 0, ops = 0, marker = 0, elapsedSec = 0, seenErrors = 0, problemCount = 0;
  bool custReady = false;
  final List<String> plannedNames = [];
  final List<String> custs = [];
  final Map<String, String> names = {};
  final Map<String, String> baseNames = {};
  final Map<String, String> custSeat = {};
  final Map<String, double> exp = {};
  final Map<int, double> stock = {};
  final Map<int, int> carton = {};
  final Map<int, String> prodUuid = {};
  final List<int> prods = [];
  final Map<String, _Inv> invs = {};
  final Map<String, _Screen> screens = {};
  final Map<String, Map<String, Object?>> seat = {};
  final Map<String, int> stats = {};
  final List<String> problems = [];
  final Set<String> notes = {};

  Map<String, Object?> st(String s) => seat.putIfAbsent(s, () => <String, Object?>{});

  Map<String, Object?> toJson() => {
        'scenarios': scenarios,
        'saves': saves,
        'ops': ops,
        'marker': marker,
        'elapsedSec': elapsedSec,
        'seenErrors': seenErrors,
        'problemCount': problemCount,
        'custReady': custReady,
        'plannedNames': plannedNames,
        'custs': custs,
        'names': names,
        'baseNames': baseNames,
        'custSeat': custSeat,
        'exp': exp,
        'stock': {for (final e in stock.entries) '${e.key}': e.value},
        'carton': {for (final e in carton.entries) '${e.key}': e.value},
        'prodUuid': {for (final e in prodUuid.entries) '${e.key}': e.value},
        'prods': prods,
        'invs': {for (final e in invs.entries) e.key: e.value.toJson()},
        'screens': {for (final e in screens.entries) e.key: e.value.toJson()},
        'seat': seat,
        'stats': stats,
        'problems': problems,
        'notes': notes.toList(),
      };

  static _Model fromJson(Map j) {
    Map<String, Object?> mo(Object? x) => (x as Map).cast<String, Object?>();
    int n(String k) => (j[k] as num).toInt();
    final m = _Model()
      ..scenarios = n('scenarios')
      ..saves = n('saves')
      ..ops = n('ops')
      ..marker = n('marker')
      ..elapsedSec = n('elapsedSec')
      ..seenErrors = n('seenErrors')
      ..problemCount = n('problemCount')
      ..custReady = j['custReady'] == true;
    m.plannedNames.addAll((j['plannedNames'] as List).cast<String>());
    m.custs.addAll((j['custs'] as List).cast<String>());
    m.names.addAll(mo(j['names']).cast<String, String>());
    m.baseNames.addAll(mo(j['baseNames']).cast<String, String>());
    m.custSeat.addAll(mo(j['custSeat']).cast<String, String>());
    mo(j['exp']).forEach((k, v) => m.exp[k] = _dd(v));
    mo(j['stock']).forEach((k, v) => m.stock[int.parse(k)] = _dd(v));
    mo(j['carton']).forEach((k, v) => m.carton[int.parse(k)] = (v as num).toInt());
    mo(j['prodUuid']).forEach((k, v) => m.prodUuid[int.parse(k)] = v as String);
    m.prods.addAll([for (final x in (j['prods'] as List)) (x as num).toInt()]);
    mo(j['invs']).forEach((k, v) => m.invs[k] = _Inv.fromJson(v as Map));
    mo(j['screens']).forEach((k, v) => m.screens[k] = _Screen.fromJson(v as Map));
    mo(j['seat']).forEach((k, v) => m.seat[k] = jsonDecode(jsonEncode(v)) as Map<String, Object?>);
    mo(j['stats']).forEach((k, v) => m.stats[k] = (v as num).toInt());
    m.problems.addAll((j['problems'] as List).cast<String>());
    m.notes.addAll((j['notes'] as List).cast<String>());
    return m;
  }
}

// ═══════════════════════════ التشغيل ═══════════════════════════

class _Run {
  _Run(this.hub, this.m, this.out, this.seed);
  final SeatHub hub;
  final _Model m;
  final Directory out;
  final int seed;
  final gate = _Gate();
  final holds = <String, _Hold>{};
  final slotKey = <String, String>{};
  int ev = 0;

  /// حجوزات/تحريرات في الطريق (أُرسلت ولم تعد) لكل اسم، وعدّاد كل حركة عليه. الحكم على
  /// حجز «لا أحد يحجز الاسم» يصح فقط إن لم تتحرك أي شاشة أخرى على الاسم طوال انتظاره:
  /// حجز شاشة أخرى أُرسل قبله وعاد بعده يكون قد نفذ في القاعدة أولاً.
  final pend = <String, Map<String, int>>{};
  final touch = <String, int>{};
  void _begin(String key, String me) {
    final p = pend.putIfAbsent(key, () => <String, int>{});
    p[me] = (p[me] ?? 0) + 1;
    touch[key] = (touch[key] ?? 0) + 1;
  }

  void _end(String key, String me) {
    final p = pend[key];
    if (p != null) {
      final n = (p[me] ?? 1) - 1;
      if (n <= 0) {
        p.remove(me);
      } else {
        p[me] = n;
      }
      if (p.isEmpty) pend.remove(key);
    }
    touch[key] = (touch[key] ?? 0) + 1;
  }

  bool _othersPending(String key, String me) => pend[key]?.keys.any((w) => w != me) ?? false;
  final custReady = Completer<void>();
  int readyCount = 0;
  int invoiceLeft = _invoiceSeats;
  int planLeft = _customerSeats;
  bool allDone = false;
  bool get stopAll => invoiceLeft <= 0 && planLeft <= 0;
  int winSaves = 0, winMs = 0, winMax = 0, winLock = 0;
  final sw = Stopwatch()..start();
  late final int startSec = m.elapsedSec;
  int elapsed() => startSec + sw.elapsed.inSeconds;
  String get sep => Platform.pathSeparator;
  File get progressFile => File('${out.path}${sep}progress.txt');
  File get perfFile => File('${out.path}${sep}perf.csv');
  Map<String, Object>? resumePrefs;

  void count(String k) => m.stats[k] = (m.stats[k] ?? 0) + 1;
  void bad(String p) {
    m.problemCount++;
    if (m.problems.length < _keepProblems) m.problems.add(p);
    print('✗ $p');
  }

  bool near(Object? a, Object? b, [double tol = 0.011]) => (_dd(a) - _dd(b)).abs() <= tol;
  Random rng(int seatNo, int step) => Random(_mix(seed, seatNo * 10000000 + step));
  String mk() => 'ش${++m.marker}';

  /// فعل على جهاز الشاشة [d] («S3») عبر الاتصال بعمليتها.
  Future<Object?> raw(String d, String op, Map<String, Object?> a, Duration t) => hub.call(int.parse(d.substring(1)), op, a, t);

  Future<Map<String, Object?>> call(String dev, String group, String op, [Map<String, Object?> a = const {}, int minutes = 20]) async {
    final r = await raw(dev, group, {'op': op, 'args': a}, Duration(minutes: minutes));
    if (r is Map) return r.cast<String, Object?>();
    return {'ok': true, 'value': r};
  }

  /// فعل جهاز مباشر (addTx، adjustStock…): يعيد {'ok','value'} أو {'ok': false,'err'} بدل الرمي.
  Future<Map<String, Object?>> dev(String d, String op, Map<String, Object?> a, [int minutes = 20]) async {
    try {
      final r = await raw(d, op, a, Duration(minutes: minutes));
      if (r is Map && r.containsKey('ok')) return r.cast<String, Object?>();
      return {'ok': true, 'value': r};
    } catch (e) {
      return {'ok': false, 'err': '$e'.split('\n').first};
    }
  }

  String? ownerOf(String name) {
    final k = _nameKey(name);
    for (final e in m.names.entries) {
      if (_nameKey(e.value) == k) return e.key;
    }
    return null;
  }

  double payable(String c) =>
      (m.exp[c] ?? 0) - m.invs.values.where((i) => i.owner == c).fold(0.0, (s, i) => s + i.contrib);

  // ═══════════════════════ 🔒 حجز اسم العميل ═══════════════════════

  Future<bool> claim(String seat, String slot, String name, String lbl) async {
    final me = '$seat/$slot';
    final key = _nameKey(name);
    final old = slotKey[me];
    final sent = ++ev;
    final atSend = holds[key];
    final oldHold = (old != null && old != key && holds[old]?.who == me) ? holds[old] : null;
    oldHold?.releasing ??= sent;
    final swap = old != null && old != key ? old : null;
    _begin(key, me);
    if (swap != null) _begin(swap, me);
    final othersAtSend = _othersPending(key, me);
    final t0 = touch[key];
    final r = await call(seat, 'seat', 'claim', {'slot': slot, 'name': name});
    ++ev;
    final quiet = !othersAtSend && touch[key] == t0;
    _end(key, me);
    if (swap != null) _end(swap, me);
    final now = holds[key];
    if (r['ok'] != true) {
      oldHold?.releasing = null;
      bad('$lbl: تعذّر حجز الاسم «$name»: ${r['err']}');
      return false;
    }
    final msg = r['msg'] as String?;
    final otherAtSend = atSend != null && atSend.who != me;
    final heldThrough = otherAtSend && identical(now, atSend) && atSend?.releasing == null;
    final freeThrough = quiet && !otherAtSend && (now == null || now.who == me);
    if (msg == null) {
      if (heldThrough) {
        bad('$lbl: حُجز اسم «$name» وهو محجوز في ${atSend?.who} — القفل لم يمنع شاشتين من العميل نفسه');
      } else {
        count(freeThrough ? 'حجز اسم عميل' : 'حجز اسم عميل (لحظة تحرير شاشة أخرى)');
      }
      if (oldHold != null && identical(holds[old], oldHold)) holds.remove(old);
      holds[key] = _Hold(me, ev);
      slotKey[me] = key;
      return true;
    }
    oldHold?.releasing = null;
    if (freeThrough) {
      bad('$lbl: رُفض حجز «$name» ولا شاشة تحجزه: ${msg.split('\n').first}');
    } else if (heldThrough) {
      count('رفض صحيح: اسم العميل مفتوح في شاشة أخرى');
    } else {
      count('رفض حجز لحظة تحرير شاشة أخرى');
    }
    return false;
  }

  Future<void> release(String seat, String slot) async {
    final me = '$seat/$slot';
    final key = slotKey[me];
    final hold = key == null ? null : holds[key];
    if (hold != null && hold.who == me) hold.releasing ??= ++ev;
    if (key != null) _begin(key, me);
    final r = await call(seat, 'seat', 'release', {'slot': slot});
    if (key != null) _end(key, me);
    if (r['ok'] != true) bad('$seat: تعذّر تحرير اسم: ${r['err']}');
    if (key != null && identical(holds[key], hold) && hold?.who == me) holds.remove(key);
    slotKey.remove(me);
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

  /// 'ok' | 'lock' (قفل العميل في شاشة أخرى — لم يتغير شيء) | 'refused'
  Future<String> save(String seat, _Screen s, String lbl) async {
    m.saves++;
    final prev = s.inv == null ? null : m.invs[s.inv];
    final wantOwner = ownerOf(s.name);
    if (wantOwner == null) {
      // الاسم قُرئ قبل أن تعدّله شاشة عملاء في بطاقته: صار اسماً لا عميل له (المستخدم في
      // الواقع إما يكتب الاسم الجديد أو يُنشئ عميلاً جديداً عن قصد). لا حفظ.
      final k = _nameKey(s.name);
      final known = m.baseNames.values.any((b) => _nameKey(b) == k || _nameKey('$b (معدّل)') == k);
      if (known) {
        count('لم يُحفظ: الاسم عُدّل في شاشة أخرى قبل الحفظ');
      } else {
        bad('$lbl: اسم الشاشة «${s.name}» لا يطابق أي عميل (خطأ في الاختبار)');
      }
      return 'refused';
    }
    Map<String, Object?> r = const {};
    for (var attempt = 1; attempt <= 3; attempt++) {
      final t0 = Stopwatch()..start();
      r = await call(seat, 'scen', 'invSave', {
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
      if (r['ok'] == true || !_isLock('${r['err']}')) break;
      winLock++;
      count('حفظ انتظر قفل العميل (شاشة أخرى تحفظ له)');
      await Future<void>.delayed(Duration(milliseconds: 150 * attempt));
    }

    if (r['ok'] != true) {
      final stage = '${r['stage']}';
      final err = '${r['err']}'.split('\n').first;
      final lock = _isLock(err);
      count(lock ? 'رفض حفظ: العميل مقفل في شاشة أخرى' : 'رُفض الحفظ ($stage)');
      if (!lock && (stage == 'save' || stage == 'exception' || stage == 'load')) {
        bad('$lbl: فشل الحفظ بعد اجتياز كل الفحوص ($stage): $err');
      }
      if (prev != null) {
        final now = await call(seat, 'scen', 'invInfo', {'inv': s.inv});
        final owner = (now['cust'] as Map?)?['uuid'];
        if (!near(now['total'], prev.total, 0.02) || !near(now['paid'], prev.paid, 0.02) || '${now['ptype']}' != prev.ptype || owner != prev.owner) {
          bad('$lbl: حفظ مرفوض${lock ? ' بقفل' : ''} غيّر الفاتورة (الآن ${now['total']}/${now['paid']}/${now['ptype']})');
        }
      }
      return lock ? 'lock' : 'refused';
    }

    final fee = Iqd.up(s.fee);
    final disc = Iqd.down(s.discount);
    final lines = s.itemsTotal;
    final total = lines + fee - disc;
    final t = _dd(r['total']), paid = _dd(r['paid']);
    if (r['ptype'] != s.ptype) bad('$lbl: نوع الدفع المحفوظ ${r['ptype']} والشاشة ${s.ptype}');
    if (!near(r['discount'], disc)) bad('$lbl: الخصم المحفوظ ${r['discount']} والمتوقع $disc');
    if (!near(r['fee'], fee)) bad('$lbl: أجور النقل المحفوظة ${r['fee']} والمتوقع $fee');
    if (!near(t, total, 0.02)) bad('$lbl: الإجمالي $t والمتوقع $total');
    if (s.ptype == 'نقد') {
      if (!near(paid, t)) bad('$lbl: فاتورة نقدية مسددها $paid وإجماليها $t');
    } else {
      if (paid < -0.001 || paid > t + 0.001) bad('$lbl: فاتورة دين مسددها $paid خارج [0، $t]');
      final want = min(Iqd.down(s.paid), t);
      if ((paid - want).abs() > 1.001) bad('$lbl: المسدد المحفوظ $paid والمكتوب ${s.paid}');
    }
    final remaining = s.ptype == 'نقد' ? 0.0 : t - paid;
    if (!near(r['linked'], remaining)) bad('$lbl: معاملات الفاتورة في سجل الديون ${r['linked']} والمتبقي $remaining');
    final savedItems = (r['items'] as List).cast<Map>();
    if (savedItems.length != s.items.length) bad('$lbl: حُفظ ${savedItems.length} سطراً والشاشة ${s.items.length}');
    final savedBase = <int, double>{};
    for (final x in savedItems) {
      final pid = (x['prodId'] as num?)?.toInt();
      if (pid != null) savedBase[pid] = (savedBase[pid] ?? 0) + _dd(x['base']);
    }
    final wantBase = baseOf(s);
    for (final p in {...wantBase.keys, ...savedBase.keys}) {
      if (!near(savedBase[p], wantBase[p], 0.001)) bad('$lbl: المادة $p بالوحدة الأساسية ${savedBase[p] ?? 0} والمتوقع ${wantBase[p] ?? 0}');
    }
    final c = (r['cust'] as Map?)?.cast<String, Object?>();
    var newOwner = wantOwner;
    if (c == null) {
      bad('$lbl: الفاتورة بلا عميل');
    } else if ('${c['uuid']}' != wantOwner) {
      bad('$lbl: الفاتورة صارت للعميل «${c['name']}» والاسم المكتوب «${s.name}»');
      newOwner = '${c['uuid']}';
      m.exp.putIfAbsent(newOwner, () => 0);
    }
    final bf = (r['before'] as Map?)?.cast<String, Object?>();
    if (bf != null) {
      final delta = t - _dd(bf['total']);
      final want = bf['payment'] == 'نقد' && r['ptype'] == 'نقد' && delta.abs() >= 0.5;
      final v = (r['voucher'] as Map?)?.cast<String, Object?>();
      if (want != (v != null)) {
        bad('$lbl: سند تعديل الفاتورة ${v == null ? 'لم يُنشأ' : 'أُنشئ'} (قبل ${bf['payment']} ${bf['total']}، بعد ${r['ptype']} $t)');
      } else if (v != null && !near(v['amount'], delta.abs())) {
        bad('$lbl: سند التعديل ${v['amount']} والفرق ${delta.abs()}');
      }
    }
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
    s.inv = uuid;
    s.ptype = inv.ptype;
    s.discount = _dd(r['discount']);
    s.fee = _dd(r['fee']);
    s.paid = paid;
    if (c != null) s.name = '${c['name']}';
    return 'ok';
  }

  /// كتابة الاسم (حجز) ← التحقق قبل الحفظ ← الحفظ ← التحرير، كما في الشاشة.
  Future<String> claimAndSave(String seat, String slot, _Screen s, String lbl) async {
    if (!await claim(seat, slot, s.name, '$lbl (تحقق قبل الحفظ)')) return 'claim';
    return save(seat, s, lbl);
  }

  // ═══════════════════════ تعديلات الشاشة ═══════════════════════

  _Line newLine(Random r) {
    final p = m.prods[r.nextInt(m.prods.length)];
    T pick<T>(List<T> xs) => xs[r.nextInt(xs.length)];
    return r.nextDouble() < 0.25
        ? _Line(p, pick([1.0, 2.0, 3.0]), pick([12000.0, 24000.0, 18000.5, 9999.0]), large: true)
        : _Line(p, pick([1.0, 2.0, 3.0, 0.5, 10.0, 2.5]), pick([1000.0, 2500.0, 750.0, 1250.0, 333.5]));
  }

  _Screen newScreen(String cust, Random r) {
    T pick<T>(List<T> xs) => xs[r.nextInt(xs.length)];
    final s = _Screen(m.names[cust]!, r.nextDouble() < 0.6 ? 'دين' : 'نقد', [for (var k = 1 + r.nextInt(3); k > 0; k--) newLine(r)]);
    if (r.nextDouble() < 0.3) s.fee = pick([2500.0, 5000.0, 250.0]);
    if (r.nextDouble() < 0.3) s.discount = pick([500.0, 1250.0, 99.5]);
    s.guardDiscount();
    if (s.ptype == 'نقد') {
      s.updatePaidIfCash();
    } else {
      s.paid = s.r2(pick([0.0, 0.0, expTotal(s) / 2, 1000.0]).clamp(0, expTotal(s)).toDouble());
    }
    return s;
  }

  static const editOps = ['qty', 'price', 'saleType', 'add', 'remove', 'discount', 'fee', 'paid', 'cash', 'credit'];
  static const editWeights = [12, 9, 9, 6, 6, 8, 5, 8, 10, 10];

  String randomEdit(Random r) {
    var x = r.nextInt(editWeights.reduce((a, b) => a + b));
    for (var k = 0; k < editOps.length; k++) {
      if (x < editWeights[k]) return editOps[k];
      x -= editWeights[k];
    }
    return 'qty';
  }

  void apply(_Screen s, String op, Random r) {
    T pick<T>(List<T> xs) => xs[r.nextInt(xs.length)];
    switch (op) {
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
        s.recalc();
      case 'add':
        s.items.add(newLine(r));
        s.recalc();
      case 'remove':
        if (s.items.length > 1) s.items.removeAt(r.nextInt(s.items.length));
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
    }
  }

  // ═══════════════════════ شاشات 1–4: الفاتورة الواحدة بين الأسماء ═══════════════════════

  Future<void> invoiceSeat(int no) async {
    final seat = _sn(no);
    final st = m.st(seat);
    final quota = (_scenarios / max(1, _invoiceSeats)).ceil();
    await custReady.future;
    final nc = m.custs.length;
    List<String> order(int round) => [...m.custs]..shuffle(Random(_mix(seed, no * 1000000 + round)));

    /// فاتورة جديدة لهذه الشاشة لأول اسم متاح (الجيل [gen]: 0 الأولى، ثم كل INV_ROTATE سيناريو).
    Future<void> openInvoice(int gen, int at) async {
      final r = gen == 0 ? rng(no, 0) : rng(no, 5000000 + gen);
      final old = m.screens[seat];
      for (final c in order(gen)) {
        final s = _Screen(m.names[c]!, 'دين', [newLine(r), newLine(r)]);
        final res = await claimAndSave(seat, 'inv', s, '$seat: إنشاء فاتورتها${gen == 0 ? '' : ' رقم ${gen + 1}'}');
        await release(seat, 'inv');
        if (res == 'ok') {
          if (old?.inv != null) st['done'] = [...((st['done'] as List?) ?? const []), old!.inv];
          m.screens[seat] = s;
          st['gen'] = gen;
          st['since'] = at;
          if (gen > 0) count('فاتورة جديدة للشاشة (كل $_invRotate سيناريو)');
          return;
        }
      }
      if (old != null) {
        // لم يتوفر اسم الآن: تكمل الشاشة على فاتورتها الحالية وتحاول لاحقاً
        st['since'] = at;
        count('فاتورة جديدة للشاشة تأجّلت: كل الأسماء مفتوحة في شاشات أخرى');
        return;
      }
      throw StateError('$seat لم تستطع إنشاء فاتورتها');
    }

    if (m.screens[seat] == null) {
      await openInvoice(0, 0);
      st['sc'] = 0;
    }
    var sc = (st['sc'] as num?)?.toInt() ?? 0;
    while (sc < quota) {
      await gate.pass();
      // 🔄 فاتورة جديدة كل INV_ROTATE سيناريو (والاستئناف من تشغيل قديم يبدّل فوراً)
      if (_invRotate > 0 && sc - ((st['since'] as num?)?.toInt() ?? 0) >= _invRotate) {
        await openInvoice(((st['gen'] as num?)?.toInt() ?? 0) + 1, sc);
      }
      final s = m.screens[seat]!;
      sc++;
      final r = rng(no, sc);
      final lbl = '$seat ف$sc';
      final ord = order((sc - 1) ~/ nc);
      final snap = s.copy();
      final snapOwner = m.invs[s.inv]?.owner;
      // ✍️ كتابة اسم العميل التالي: يُحجز؛ إن كان مفتوحاً في شاشة أخرى يُرفض فيُكتب التالي
      String? target;
      for (var k = 0; k < 4 && target == null; k++) {
        final c = ord[(sc - 1 + k) % nc];
        if (c == snapOwner) continue;
        if (await claim(seat, 'inv', m.names[c]!, '$lbl كتابة الاسم')) target = c;
      }
      if (target == null) {
        count('سيناريو بلا نقل: الأسماء التالية مفتوحة في شاشات أخرى');
        if (snapOwner == null || !await claim(seat, 'inv', m.names[snapOwner]!, lbl)) {
          await release(seat, 'inv');
          st['sc'] = sc;
          m.scenarios++;
          continue;
        }
        target = snapOwner;
      }
      s.name = m.names[target]!;
      final steps = <String>['نقل'];
      for (var k = 1 + r.nextInt(3); k > 0; k--) {
        final op = randomEdit(r);
        steps.add(op);
        apply(s, op, r);
      }
      final before = m.invs[s.inv]?.owner;
      await claimAndSave(seat, 'inv', s, '$lbl ${steps.join('›')}›حفظ');
      if (r.nextDouble() < 0.2) {
        final op = randomEdit(r);
        steps.add('حفظ›$op');
        apply(s, op, r);
        await claimAndSave(seat, 'inv', s, '$lbl ${steps.join('›')}›حفظ');
      }
      if (r.nextDouble() < 0.35 && snapOwner != null) {
        // ↩️ الإرجاع بالعكس: الشاشة كما كانت قبل السيناريو (باسم صاحبها الحالي) ثم حفظ
        final back = m.names[snapOwner]!;
        if (await claim(seat, 'inv', back, '$lbl إرجاع الاسم')) {
          s.items = [for (final l in snap.items) l.copy()];
          s.discount = snap.discount;
          s.fee = snap.fee;
          s.ptype = snap.ptype;
          s.paid = snap.paid;
          s.name = back;
          s.recalc();
          count('إرجاع بالعكس');
          await save(seat, s, '$lbl ${steps.join('›')}›حفظ›إرجاع›حفظ');
        } else {
          count('إرجاع بالعكس تعذّر: الاسم القديم مفتوح في شاشة أخرى');
        }
      }
      await release(seat, 'inv');
      final after = m.invs[s.inv]?.owner;
      if (after != null && after != before) {
        final v = (st['visits'] as Map?)?.cast<String, Object?>() ?? <String, Object?>{};
        v[after] = ((v[after] as num?) ?? 0) + 1;
        st['visits'] = v;
      }
      st['sc'] = sc;
      m.scenarios++;
    }
  }

  // ═══════════════════════ شاشات 5–8: العملاء وفواتيرهم وباقي العمل عليهم ═══════════════════════

  List<String> ownCusts(String seat) => [for (final c in m.custs) if (m.custSeat[c] == seat) c];

  Future<void> customerSeat(int no, int k) async {
    final seat = _sn(no);
    final st = m.st(seat);
    var step = (st['step'] as num?)?.toInt() ?? 0;
    Random next() => rng(no, ++step);
    // 1) العملاء
    if (!m.custReady) {
      final per = (m.plannedNames.length / _customerSeats).ceil();
      final mine = m.plannedNames.skip((k - 1) * per).take(per).toList();
      var made = (st['made'] as num?)?.toInt() ?? 0;
      for (var i = made; i < mine.length; i++) {
        await gate.pass();
        final r = await dev(seat, 'addCustomer', {'name': mine[i]});
        final u = r['value'];
        if (r['ok'] != true || u is! String) {
          bad('$seat: فشل إنشاء العميل «${mine[i]}»: ${r['err'] ?? u}');
          continue;
        }
        m.custs.add(u);
        m.names[u] = mine[i];
        m.baseNames[u] = mine[i];
        m.custSeat[u] = seat;
        m.exp[u] = 0;
        made = i + 1;
        st['made'] = made;
        count('إنشاء عميل');
      }
      if (st['readyMarked'] != true) {
        st['readyMarked'] = true;
        _markReady();
      }
    }
    await custReady.future;
    final own = ownCusts(seat);

    // 2) لكل عميل فواتير، ثم تعديلان لكل فاتورة (بترتيب عشوائي)، وبينها باقي العمل
    if (st['planDone'] != true) {
      final made = ((st['invs'] as List?) ?? const []).cast<String>().toList();
      final want = own.length * _invPerCust;
      var guard = 0;
      while (made.length < want && guard++ < want * 3) {
        await gate.pass();
        final r = next();
        final c = own[made.length ~/ _invPerCust];
        m.names[c] ??= m.baseNames[c]!;
        final s = newScreen(c, r);
        final res = await claimAndSave(seat, 'cust', s, '$seat: فاتورة ${made.length % _invPerCust + 1} للعميل «${m.names[c]}»');
        await release(seat, 'cust');
        if (res == 'ok' && s.inv != null) {
          made.add(s.inv!);
          m.screens['$seat:${s.inv}'] = s;
          st['invs'] = made;
        }
        if (made.length % 5 == 0) await extra(seat, no, next());
        st['step'] = step;
      }
      var queue = ((st['queue'] as List?) ?? const []).cast<String>().toList();
      if (st['queue'] == null) {
        queue = [for (final u in made) for (var e = 0; e < _editsPerInv; e++) u]..shuffle(next());
        st['queue'] = queue;
        st['qpos'] = 0;
      }
      var qpos = (st['qpos'] as num?)?.toInt() ?? 0;
      while (qpos < queue.length) {
        await gate.pass();
        final u = queue[qpos];
        final s = m.screens['$seat:$u'];
        final inv = m.invs[u];
        if (s != null && inv != null) {
          final r = next();
          s.name = m.names[inv.owner] ?? s.name; // فتح الفاتورة: اسم صاحبها الآن
          final steps = <String>[];
          if (r.nextDouble() < 0.15) {
            final to = m.custs[r.nextInt(m.custs.length)];
            s.name = m.names[to]!;
            steps.add('نقل');
          }
          for (var e = 1 + r.nextInt(3); e > 0; e--) {
            final op = randomEdit(r);
            steps.add(op);
            apply(s, op, r);
          }
          final res = await claimAndSave(seat, 'cust', s, '$seat: تعديل فاتورة ${steps.join('›')}›حفظ');
          await release(seat, 'cust');
          if (res == 'ok') count('تعديل فاتورة من شاشة العملاء');
          if (res != 'ok') {
            // لم تُحفظ (اسم محجوز أو قفل): الشاشة تُغلق بلا حفظ ⇒ تُعاد إلى ما حُفظ
            s.name = m.names[inv.owner] ?? s.name;
          }
        }
        qpos++;
        st['qpos'] = qpos;
        if (qpos % 4 == 0) await extra(seat, no, next());
        st['step'] = step;
      }
      st['planDone'] = true;
      for (final u in made) {
        m.screens.remove('$seat:$u');
      }
    }
    planLeft--;
    // 3) باقي العمل على عملائه حتى تنتهي شاشات الفواتير
    var ops = (st['ops'] as num?)?.toInt() ?? 0;
    while (await paced(ops)) {
      ops++;
      st['ops'] = ops;
      await extra(seat, no, next());
      st['step'] = step;
    }
  }

  void _markReady() {
    readyCount++;
    if (readyCount >= _customerSeats && !custReady.isCompleted) {
      m.custReady = true;
      custReady.complete();
    }
  }

  Future<bool> paced(int ops) async {
    while (true) {
      await gate.pass();
      if (stopAll) return false;
      if (ops <= 1 + m.scenarios ~/ _pace) return true;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  Future<void> extra(String seat, int no, Random r) async {
    m.ops++;
    final own = ownCusts(seat);
    if (own.isEmpty) return;
    const kinds = ['pos', 'pos', 'receipt', 'manual', 'manual', 'txEdit', 'sret', 'deleteInvoice', 'rename', 'probe', 'probeSame'];
    final kind = kinds[r.nextInt(kinds.length)];
    final lbl = '$seat [$kind]';
    T pick<T>(List<T> xs) => xs[r.nextInt(xs.length)];
    final st = m.st(seat);
    switch (kind) {
      case 'pos':
        // 🛒 الكاشير: يكتب اسم العميل (حجز) ثم يبيع
        final c = pick(own);
        if (!await claim(seat, 'pos', m.names[c]!, '$lbl كتابة الاسم')) {
          await release(seat, 'pos');
          return;
        }
        final items = <Map<String, Object?>>[
          for (var k = 1 + r.nextInt(3); k > 0; k--)
            {'prod': m.prodUuid[pick(m.prods)], 'qty': (1 + r.nextInt(6)).toDouble(), 'price': pick([250.0, 1000.0, 1500.0, 2750.0, 5000.0])}
        ];
        final raw = items.fold(0.0, (s, x) => s + _dd(x['qty']) * _dd(x['price']));
        final discount = r.nextDouble() < 0.3 ? (raw * 0.05).floorToDouble() : 0.0;
        final total = raw - discount;
        final credit = r.nextDouble() < 0.6;
        final paid = credit ? pick([0.0, (total / 2).floorToDouble(), total]) : total;
        final res = await call(seat, 'rest', 'pos', {'cust': c, 'items': items, 'ptype': credit ? 'دين' : 'نقد', 'discount': discount, 'paid': paid});
        await release(seat, 'pos');
        if (res['ok'] != true) {
          if (_isLock('${res['err']}')) {
            count('رفض كاشير: العميل مقفل في شاشة أخرى');
          } else {
            bad('$lbl: رُفض بيع كاشير سليم (${res['err']})');
          }
          return;
        }
        if (!near(res['total'], total)) bad('$lbl: إجمالي الكاشير ${res['total']} والمتوقع $total');
        if (!near(res['paid'], paid)) bad('$lbl: مسدد الكاشير ${res['paid']} والمتوقع $paid');
        if (res['cust'] != c) bad('$lbl: فاتورة الكاشير على عميل آخر ${res['cust']}');
        final idOf = {for (final e in m.prodUuid.entries) e.value: e.key};
        for (final x in items) {
          final p = idOf[x['prod']]!;
          m.stock[p] = (m.stock[p] ?? 0) - _dd(x['qty']);
        }
        if (credit) {
          m.exp[c] = (m.exp[c] ?? 0) + (total - paid);
          final pd = ((st['posDebt'] as List?) ?? const []).toList();
          pd.add({'uuid': res['uuid'], 'cust': c, 'items': items, 'ret': <String, Object?>{}});
          st['posDebt'] = pd;
        }
        count(credit ? 'كاشير دين' : 'كاشير نقد');
      case 'receipt':
        final pool = own.where((c) => payable(c) >= 2000).toList()..shuffle(r);
        if (pool.isEmpty) return extra(seat, no, Random(r.nextInt(1 << 30)));
        final lines = <Map<String, Object?>>[];
        final want = <String, double>{};
        for (final c in pool.take(1 + r.nextInt(3))) {
          final p = payable(c);
          final amount = (p * pick([0.25, 0.5, 1.0])).floorToDouble();
          if (amount < 1) continue;
          final disc = r.nextDouble() < 0.25 ? min(250.0, (p - amount).floorToDouble()) : 0.0;
          lines.add({'cust': c, 'amount': amount, 'discount': disc});
          want[c] = amount + disc;
        }
        if (lines.isEmpty) return;
        final res = await call(seat, 'rest', 'creceipt', {'lines': lines, 'currency': 'IQD', 'fx': 1.0, 'marker': mk()});
        if (res['ok'] != true) {
          if (_isLock('${res['err']}')) {
            count('رفض وصل قبض: عميل مقفل في شاشة أخرى');
            m.notes.add('وصل قبض مركّب رُفض كله بقفل عميل — إن تغيّر دين أحد عملائه فسيظهر في الفحص الدوري');
          } else {
            bad('$lbl: رُفض وصل قبض سليم (${res['err']})');
          }
          return;
        }
        final saved = {for (final l in ((res['lines'] as List?) ?? const []).cast<Map>()) '${l['cust']}'};
        for (final e in want.entries) {
          if (saved.contains(e.key)) {
            m.exp[e.key] = (m.exp[e.key] ?? 0) - e.value;
          } else {
            count('سطر وصل لم يُحفظ (قفل أو خطأ)');
          }
        }
        for (final e in ((res['errors'] as List?) ?? const [])) {
          if (!_isLock('$e')) bad('$lbl: خطأ سطر في الوصل: $e');
        }
        count('وصل قبض مركّب');
      case 'manual':
        final c = pick(own);
        final pay = payable(c);
        final amount = (pay >= 2000 && r.nextDouble() < 0.4)
            ? -(pay * pick([0.25, 0.5, 1.0])).floorToDouble()
            : pick([5000.0, 12500.0, 250000.0, 75000.0, 3000.0]);
        if (amount.abs() < 1) return;
        final res = await dev(seat, 'addTx', {'cust': c, 'amount': amount, 'marker': mk()});
        if (res['ok'] != true || res['value'] is! String) {
          if (_isLock('${res['err']}')) {
            count('رفض معاملة يدوية: العميل مقفل في شاشة أخرى');
          } else {
            bad('$lbl: رُفضت معاملة يدوية سليمة ($amount): ${res['err']}');
          }
          return;
        }
        final mtx = ((st['mtx'] as Map?) ?? const {}).cast<String, Object?>().map((k, v) => MapEntry(k, v));
        mtx[res['value'] as String] = {'cust': c, 'amount': amount};
        st['mtx'] = mtx;
        m.exp[c] = (m.exp[c] ?? 0) + amount;
        count(amount >= 0 ? 'معاملة يدوية: دين' : 'معاملة يدوية: تسديد');
      case 'txEdit':
        final mtx = ((st['mtx'] as Map?) ?? const {}).cast<String, Object?>();
        if (mtx.isEmpty) return;
        final u = pick(mtx.keys.toList());
        final t = (mtx[u] as Map).cast<String, Object?>();
        final c = t['cust'] as String;
        final a = _dd(t['amount']);
        final row = await call(seat, 'scen', 'txRow', {'tx': u});
        if (row['exists'] != true) return;
        final overpay = r.nextDouble() < 0.25;
        final double a2;
        if (overpay) {
          a2 = -((m.exp[c] ?? 0) - a + 10000000); // أكبر من أي فاتورة قد تُنقل إليه في اللحظة نفسها
        } else if (a >= 0) {
          a2 = a + pick([1000.0, 5000.0]);
        } else {
          a2 = (a / 2).ceilToDouble();
        }
        if ((a2 - a).abs() < 1 || a2.abs() < 1) return;
        final res = await call(seat, 'scen', 'txEdit', {'tx': u, 'amount': a2, 'note': '${row['note'] ?? ''}', 'date': '${row['date']}'});
        if (res['ok'] == true) {
          if (overpay) bad('$lbl: قُبل تعديل معاملة يجعل رصيد «${m.names[c]}» سالباً');
          m.exp[c] = (m.exp[c] ?? 0) - a + _dd(res['amount']);
          final nt = Map<String, Object?>.from(t)..['amount'] = _dd(res['amount']);
          final nm = Map<String, Object?>.from(mtx)..[u] = nt;
          st['mtx'] = nm;
          count('تعديل معاملة يدوية');
        } else if (_isLock('${res['err']}')) {
          count('رفض تعديل معاملة: العميل مقفل في شاشة أخرى');
        } else if (overpay) {
          count('رفض صحيح: تعديل معاملة يجعل الرصيد سالباً');
        } else {
          bad('$lbl: رُفض تعديل معاملة مسموح ($a ← $a2): ${res['err']}');
        }
      case 'sret':
        final pd = ((st['posDebt'] as List?) ?? const []).cast<Map>().toList();
        if (pd.isEmpty) return;
        final e = pd[r.nextInt(pd.length)].cast<String, Object?>();
        final c = e['cust'] as String;
        final line = pick((e['items'] as List).cast<Map>());
        final prod = line['prod'] as String;
        final sold = (e['items'] as List).cast<Map>().where((x) => x['prod'] == prod).fold(0.0, (s, x) => s + _dd(x['qty']));
        final ret = ((e['ret'] as Map?) ?? const {}).cast<String, Object?>().map((k, v) => MapEntry(k, v));
        final price = _dd(line['price']);
        if (sold - _dd(ret[prod]) < 1 || payable(c) < price) return;
        final res = await call(seat, 'rest', 'sret', {'cust': c, 'inv': e['uuid'], 'prod': prod, 'qty': 1.0, 'price': price, 'marker': mk()});
        if (res['ok'] != true) {
          if (_isLock('${res['err']}')) {
            count('رفض مرتجع: العميل مقفل في شاشة أخرى');
          } else {
            bad('$lbl: رُفض مرتجع مبيعات سليم (${res['err']})');
          }
          return;
        }
        if (!near(res['total'], price)) bad('$lbl: إجمالي المرتجع ${res['total']} والمتوقع $price');
        ret[prod] = _dd(ret[prod]) + 1;
        e['ret'] = ret;
        st['posDebt'] = pd;
        m.exp[c] = (m.exp[c] ?? 0) - price;
        final idOf = {for (final x in m.prodUuid.entries) x.value: x.key};
        m.stock[idOf[prod]!] = (m.stock[idOf[prod]!] ?? 0) + 1;
        count('مرتجع مبيعات');
      case 'deleteInvoice':
        final c = pick(own);
        final s = newScreen(c, r);
        final res = await claimAndSave(seat, 'del', s, '$lbl فاتورة للحذف');
        await release(seat, 'del');
        if (res != 'ok' || s.inv == null) return;
        final inv = m.invs[s.inv]!;
        final d = await dev(seat, 'deleteInvoice', {'inv': s.inv});
        if (d['ok'] != true) {
          if (_isLock('${d['err']}')) {
            count('رفض حذف فاتورة: العميل مقفل في شاشة أخرى');
            m.invs[s.inv!] = inv; // باقية
          } else {
            bad('$lbl: رُفض حذف فاتورة (${d['err']})');
          }
          return;
        }
        m.exp[inv.owner] = (m.exp[inv.owner] ?? 0) - inv.contrib;
        for (final e in inv.base.entries) {
          m.stock[e.key] = (m.stock[e.key] ?? 0) + e.value;
        }
        m.invs.remove(s.inv);
        count('حذف فاتورة');
      case 'rename':
        // تعديل اسم عميل في بطاقته — بعد حجز اسمه الحالي (لا تعدّله وهو مفتوح في فاتورة)
        final c = pick(own);
        final base = m.baseNames[c]!;
        final to = m.names[c] == base ? '$base (معدّل)' : base;
        if (!await claim(seat, 'ren', m.names[c]!, '$lbl حجز قبل التعديل')) {
          await release(seat, 'ren');
          return;
        }
        final res = await dev(seat, 'renameCustomer', {'cust': c, 'name': to});
        await release(seat, 'ren');
        if (res['ok'] == true) {
          m.names[c] = to;
          count('تعديل اسم عميل');
        } else if (!_isLock('${res['err']}')) {
          bad('$lbl: تعذّر تعديل الاسم إلى «$to» (${res['err']})');
        }
      case 'probe':
        // 🔒 مقصودة: هذه الشاشة تكتب اسم عميل، وشاشة عملاء أخرى تكتب الاسم نفسه ⇒ يجب أن تُمنع
        final c = pick(own);
        final name = m.names[c]!;
        final others = [for (var i = 1; i <= _customerSeats; i++) _sn(_invoiceSeats + i)]..remove(seat);
        if (others.isEmpty) return;
        final other = pick(others);
        if (!await claim(seat, 'probeA', name, '$lbl الشاشة الأولى')) {
          await release(seat, 'probeA');
          return;
        }
        final slotB = 'probeB_$seat'; // خانة خاصة بهذه التجربة في الشاشة الأخرى
        final second = await claim(other, slotB, name, '$lbl الشاشة الثانية (يجب أن تُمنع)');
        if (second) bad('$lbl: شاشتان فتحتا فاتورة للعميل «$name» في الوقت نفسه');
        await release(seat, 'probeA');
        await claim(other, slotB, name, '$lbl الشاشة الثانية بعد تحرير الأولى');
        await release(other, slotB);
        count('تجربة: العميل مفتوح في شاشة أخرى');
      case 'probeSame':
        // 🔒 مقصودة: فاتورتان مفتوحتان في الشاشة نفسها للعميل نفسه ⇒ الثانية تُمنع
        final c = pick(own);
        final name = m.names[c]!;
        if (!await claim(seat, 'probeA', name, '$lbl الفاتورة الأولى')) {
          await release(seat, 'probeA');
          return;
        }
        final second = await claim(seat, 'probeC', name, '$lbl الفاتورة الثانية (يجب أن تُمنع)');
        if (second) bad('$lbl: فاتورتان في الشاشة نفسها للعميل «$name»');
        await release(seat, 'probeC');
        await release(seat, 'probeA');
        count('تجربة: فاتورتان للعميل نفسه في الشاشة نفسها');
    }
  }

  // ═══════════════════════ شاشة 9: زر المخزون ═══════════════════════

  Future<void> inventorySeat() async {
    final no = _invSeat;
    final seat = _sn(no);
    final st = m.st(seat);
    var step = (st['step'] as num?)?.toInt() ?? 0;
    if (st['ready'] != true) {
      final taken = <String>{};
      final prods = ((await call(seat, 'scen', 'prodIds'))['rows'] as List).cast<Map>();
      taken.addAll(prods.map((p) => _nameKey(p['name'])));
      Future<int> newProd(String base, int stock) async {
        final name = _freeName(base, taken);
        final r = await dev(seat, 'addProduct', {'name': name, 'stock': stock, 'carton': 10});
        final u = r['value'];
        if (u is! String) throw StateError('$seat: فشل إنشاء المادة $name: ${r['err']}');
        final rows = ((await call(seat, 'scen', 'prodIds'))['rows'] as List).cast<Map>();
        final row = rows.firstWhere((x) => x['uuid'] == u);
        final id = (row['id'] as num).toInt();
        m.prodUuid[id] = u;
        m.carton[id] = 10;
        m.stock[id] = _dd(row['stock']);
        return id;
      }

      final made = await newProd('منتج مصنّع', 0);
      final c1 = await newProd('مادة أولية أ', 1000000);
      final c2 = await newProd('مادة أولية ب', 1000000);
      final w2 = await call(seat, 'seat', 'whSave', {'name': _freeName('مخزن الشاشات 2', taken)});
      final w3 = await call(seat, 'seat', 'whSave', {'name': _freeName('مخزن الشاشات 3', taken)});
      if (w2['ok'] != true || w3['ok'] != true) throw StateError('$seat: فشل إنشاء المخازن: ${w2['err'] ?? w3['err']}');
      final model = await call(seat, 'seat', 'mfgModel', {
        'name': _freeName('نموذج الشاشات', taken),
        'prod': made,
        'comps': [
          {'prod': c1, 'qty': 2.0},
          {'prod': c2, 'qty': 1.0},
        ],
      });
      if (model['ok'] != true) throw StateError('$seat: فشل نموذج التصنيع: ${model['err']}');
      st
        ..['made'] = made
        ..['c1'] = c1
        ..['c2'] = c2
        ..['w2'] = w2['id']
        ..['w3'] = w3['id']
        ..['model'] = model['id']
        ..['whq'] = <String, Object?>{'${w2['id']}': <String, Object?>{}, '${w3['id']}': <String, Object?>{}}
        ..['docs'] = <Object?>[]
        ..['ready'] = true;
    }
    final w2 = (st['w2'] as num).toInt(), w3 = (st['w3'] as num).toInt();
    var ops = (st['ops'] as num?)?.toInt() ?? 0;
    while (await paced(ops)) {
      ops++;
      st['ops'] = ops;
      final r = rng(no, ++step);
      st['step'] = step;
      m.ops++;
      await inventoryOp(seat, st, r, w2, w3);
    }
  }

  double whq(Map<String, Object?> st, int w, int p) => _dd(((st['whq'] as Map)['$w'] as Map)['$p']);
  void whqAdd(Map<String, Object?> st, int w, int p, double d) {
    final all = (st['whq'] as Map).cast<String, Object?>();
    final one = ((all['$w'] as Map?) ?? <String, Object?>{}).cast<String, Object?>().map((k, v) => MapEntry(k, v));
    one['$p'] = _dd(one['$p']) + d;
    all['$w'] = one;
    st['whq'] = all;
  }

  Future<void> inventoryOp(String seat, Map<String, Object?> st, Random r, int w2, int w3) async {
    T pick<T>(List<T> xs) => xs[r.nextInt(xs.length)];
    const kinds = ['in', 'opening', 'out', 'void', 'toW2', 'w2w3', 'w3w2', 'produce', 'count', 'adjust', 'newProd'];
    const weights = [12, 4, 10, 6, 10, 8, 5, 10, 5, 6, 2];
    var x = r.nextInt(weights.reduce((a, b) => a + b));
    var kind = kinds.first;
    for (var k = 0; k < kinds.length; k++) {
      if (x < weights[k]) {
        kind = kinds[k];
        break;
      }
      x -= weights[k];
    }
    final lbl = '$seat [$kind]';
    final docs = ((st['docs'] as List?) ?? const []).toList();
    switch (kind) {
      case 'in':
      case 'opening':
      case 'out':
        final p = pick(m.prods);
        final q = (1 + r.nextInt(40)).toDouble();
        final sign = kind == 'out' ? -1.0 : 1.0;
        final res = await call(seat, 'seat', 'stockDoc', {
          'type': kind,
          'lines': [
            {'prod': p, 'qty': sign * q, 'cost': pick([0.5, 250.0, 900.0])}
          ],
          'adjust': true,
        });
        if (res['ok'] != true) {
          bad('$lbl: رُفض سند مخزني سليم (${res['err']})');
          return;
        }
        m.stock[p] = (m.stock[p] ?? 0) + sign * q;
        docs.add({'id': res['id'], 'p': p, 'q': sign * q, 'void': false});
        st['docs'] = docs;
        count('سند مخزني: $kind');
      case 'void':
        final live = docs.where((x) => (x as Map)['void'] != true).toList();
        if (live.isEmpty) return;
        final d = (pick(live) as Map).cast<String, Object?>();
        final res = await call(seat, 'seat', 'stockDocVoid', {'id': d['id'], 'adjust': true});
        if (res['ok'] != true) {
          bad('$lbl: رُفض إلغاء سند مخزني (${res['err']})');
          return;
        }
        final p = (d['p'] as num).toInt();
        m.stock[p] = (m.stock[p] ?? 0) - _dd(d['q']);
        d['void'] = true;
        st['docs'] = docs;
        count('إلغاء سند مخزني');
      case 'toW2':
      case 'w2w3':
      case 'w3w2':
        final from = kind == 'toW2' ? 1 : (kind == 'w2w3' ? w2 : w3);
        final to = kind == 'toW2' ? w2 : (kind == 'w2w3' ? w3 : w2);
        final p = pick(m.prods);
        final have = kind == 'toW2' ? 1e9 : whq(st, from, p);
        final q = min(have, (1 + r.nextInt(20)).toDouble());
        if (q < 1) return;
        final before = await call(seat, 'seat', 'whQty', {'wh': to});
        final res = await call(seat, 'seat', 'transfer', {
          'from': kind == 'toW2' ? await mainWh(seat) : from,
          'to': to,
          'lines': [
            {'prod': p, 'qty': q}
          ],
        });
        if (res['ok'] != true) {
          bad('$lbl: رُفض تحويل بين المخازن (${res['err']})');
          return;
        }
        final after = await call(seat, 'seat', 'whQty', {'wh': to});
        final got = _dd((after['qty'] as Map?)?['$p']) - _dd((before['qty'] as Map?)?['$p']);
        if (!near(got, q, 0.001)) bad('$lbl: التحويل أدخل $got إلى المخزن $to والمتوقع $q');
        if (kind != 'toW2') whqAdd(st, from, p, -q);
        whqAdd(st, to, p, q);
        count('تحويل بين المخازن');
      case 'produce':
        final q = (1 + r.nextInt(5)).toDouble();
        final res = await call(seat, 'seat', 'produce', {'model': st['model'], 'qty': q});
        if (res['ok'] != true) {
          bad('$lbl: رُفضت عملية تصنيع (${res['err']})');
          return;
        }
        final made = (st['made'] as num).toInt(), c1 = (st['c1'] as num).toInt(), c2 = (st['c2'] as num).toInt();
        m.stock[made] = (m.stock[made] ?? 0) + q;
        m.stock[c1] = (m.stock[c1] ?? 0) - 2 * q;
        m.stock[c2] = (m.stock[c2] ?? 0) - q;
        count('تصنيع');
      case 'count':
        // 🧮 جرد فعلي لمخزن الشاشات 3 (لا يبيع منه أحد): المعدود ≠ الموجود ⇒ مستند تسوية بالفرق
        final cnt = await call(seat, 'seat', 'countCreate', {'wh': w3});
        if (cnt['ok'] != true) {
          bad('$lbl: رُفضت جلسة جرد (${cnt['err']})');
          return;
        }
        final items = ((await call(seat, 'seat', 'countItems', {'id': cnt['id']}))['items'] as List).cast<Map>();
        final withQty = items.where((i) => whq(st, w3, (i['prod'] as num).toInt()) >= 1).toList();
        final changes = <int, double>{};
        for (final it in withQty.take(2)) {
          final p = (it['prod'] as num).toInt();
          final sys = _dd(it['system']);
          if (!near(sys, whq(st, w3, p), 0.001)) bad('$lbl: كمية الجرد للمادة $p = $sys والمتوقع ${whq(st, w3, p)}');
          final counted = max(0.0, sys + pick([-1.0, 2.0, -3.0]));
          await call(seat, 'seat', 'countSet', {'item': it['id'], 'qty': counted});
          changes[p] = counted - whq(st, w3, p);
        }
        final ap = await call(seat, 'seat', 'countApprove', {'id': cnt['id']});
        if (ap['ok'] != true) {
          bad('$lbl: رُفض اعتماد الجرد (${ap['err']})');
          return;
        }
        final anyDiff = changes.values.any((d) => d.abs() > 1e-9);
        if (anyDiff && ap['doc'] == null) bad('$lbl: جرد بفروقات اعتُمد بلا مستند تسوية');
        for (final e in changes.entries) {
          m.stock[e.key] = (m.stock[e.key] ?? 0) + e.value;
          whqAdd(st, w3, e.key, e.value);
        }
        count('جرد فعلي معتمد');
      case 'adjust':
        final p = pick(m.prods);
        final d = pick([5.0, -3.0, 12.0, -1.0]);
        final res = await dev(seat, 'adjustStock', {'prod': m.prodUuid[p], 'delta': d});
        if (res['ok'] != true) {
          bad('$lbl: رُفض تعديل المخزون ($d): ${res['err']}');
          return;
        }
        m.stock[p] = (m.stock[p] ?? 0) + d;
        count('تعديل كمية مادة');
      case 'newProd':
        final taken = {for (final u in m.prodUuid.keys) '$u'};
        final name = 'مادة الشاشات ${taken.length + 1}-$seed';
        final res = await dev(seat, 'addProduct', {'name': name, 'stock': 500, 'carton': 6});
        final u = res['value'];
        if (u is! String) {
          bad('$lbl: فشل إنشاء مادة (${res['err']})');
          return;
        }
        final rows = ((await call(seat, 'scen', 'prodIds'))['rows'] as List).cast<Map>();
        final row = rows.firstWhere((x) => x['uuid'] == u);
        final id = (row['id'] as num).toInt();
        m.prodUuid[id] = u;
        m.carton[id] = 6;
        m.stock[id] = _dd(row['stock']);
        count('مادة جديدة');
    }
  }

  int? _mainWh;
  Future<int> mainWh(String seat) async {
    if (_mainWh != null) return _mainWh!;
    final r = await dev(seat, 'sqlRaw', {'sql': 'SELECT id FROM warehouses WHERE is_default = 1 ORDER BY id LIMIT 1'});
    final v = r['value'];
    _mainWh = (v is List && v.isNotEmpty) ? ((v.first as Map)['id'] as num).toInt() : 1;
    return _mainWh!;
  }

  // ═══════════════════════ شاشة 10: المحاسبة ═══════════════════════

  Future<void> accountingSeat() async {
    final no = _acctSeat;
    final seat = _sn(no);
    final st = m.st(seat);
    var step = (st['step'] as num?)?.toInt() ?? 0;
    if (st['ready'] != true) {
      final accs = ((await call(seat, 'mara', 'accounts'))['value'] as List).cast<Map>();
      int key(String k) => (accs.firstWhere((a) => a['key'] == k, orElse: () => {'id': 0})['id'] as num).toInt();
      final exp = [for (final a in accs) if (a['type'] == 'expense' && '${a['key']}'.isEmpty) (a['id'] as num).toInt()];
      final capital = key('capital'), drawings = key('owner_drawings'), income = key('other_income');
      if (capital == 0 || drawings == 0 || income == 0 || exp.isEmpty) throw StateError('$seat: حسابات ناقصة');
      final boxes = <int>[];
      final bal = <String, Object?>{};
      for (final n in ['صندوق المحاسبة أ', 'صندوق المحاسبة ب']) {
        final b = await call(seat, 'seat', 'boxCreate', {'name': '$n — $seed'});
        if (b['ok'] != true) throw StateError('$seat: فشل إنشاء صندوق: ${b['err']}');
        final id = (b['id'] as num).toInt();
        boxes.add(id);
        // 💰 رصيد افتتاحي للصندوق، والثاني يجب أن يُرفض
        final o = await call(seat, 'acct', 'voucher', {'type': 'opening', 'amount': 2000000.0, 'box': id, 'acc': null});
        if (o['ok'] != true) throw StateError('$seat: رُفض الرصيد الافتتاحي: ${o['err']}');
        bal['$id'] = 2000000.0;
        count('رصيد افتتاحي لصندوق');
        final o2 = await call(seat, 'acct', 'voucher', {'type': 'opening', 'amount': 5000.0, 'box': id, 'acc': null});
        if (o2['ok'] == true) {
          bad('$seat: قُبل رصيد افتتاحي ثانٍ للصندوق نفسه');
          bal['$id'] = 2005000.0;
        } else {
          count('رفض صحيح: رصيد افتتاحي ثانٍ');
        }
      }
      // 📅 السنة السابقة (فارغة): معاينة ثم إقفال بلا تثبيت ثم إعادة فتح
      final y = DateTime.now().year - 2;
      final pv = await call(seat, 'feat', 'fiscalPreviewNet', {'year': y});
      if (pv['ok'] != true) bad('$seat: تعذّرت معاينة إقفال سنة $y (${pv['err']})');
      final cl = await call(seat, 'feat', 'fiscalClose', {'year': y, 'lock': false});
      if (cl['ok'] == true) {
        final ro = await call(seat, 'feat', 'fiscalReopen', {'year': y});
        if (ro['ok'] != true) bad('$seat: تعذّرت إعادة فتح سنة $y (${ro['err']})');
        count('إقفال سنة وإعادة فتحها');
      } else {
        m.notes.add('إقفال سنة $y: ${cl['err']}');
      }
      st
        ..['boxes'] = boxes
        ..['bal'] = bal
        ..['capital'] = capital
        ..['drawings'] = drawings
        ..['income'] = income
        ..['exp'] = exp
        ..['vouchers'] = <Object?>[]
        ..['journal'] = <Object?>[]
        ..['assets'] = <Object?>[]
        ..['ready'] = true;
    }
    var ops = (st['ops'] as num?)?.toInt() ?? 0;
    while (await paced(ops)) {
      ops++;
      st['ops'] = ops;
      final r = rng(no, ++step);
      st['step'] = step;
      m.ops++;
      await accountingOp(seat, st, r);
    }
  }

  Future<Map<int, double>?> boxBal(String seat, String lbl) async {
    final r = await call(seat, 'acct', 'boxBalances');
    if (r.containsKey('ok')) {
      bad('$lbl: تعذّرت قراءة أرصدة الصناديق (${r['err']})');
      return null;
    }
    return {for (final e in r.entries) int.parse(e.key): _dd(e.value)};
  }

  Future<void> checkOwnBoxes(String seat, Map<String, Object?> st, String lbl) async {
    final got = await boxBal(seat, lbl);
    if (got == null) return;
    final bal = (st['bal'] as Map).cast<String, Object?>();
    for (final e in bal.entries) {
      final b = int.parse(e.key);
      if (!near(got[b], e.value)) {
        bad('$lbl: الصندوق $b = ${got[b]} والمتوقع ${e.value}');
        bal[e.key] = got[b] ?? 0.0;
      }
    }
    st['bal'] = bal;
  }

  Future<void> accountingOp(String seat, Map<String, Object?> st, Random r) async {
    T pick<T>(List<T> xs) => xs[r.nextInt(xs.length)];
    const kinds = ['voucher', 'voucher', 'voucher', 'vdel', 'compound', 'journal', 'account', 'rate', 'asset', 'dep', 'cashCount'];
    final kind = kinds[r.nextInt(kinds.length)];
    final lbl = '$seat [$kind]';
    final boxes = [for (final b in (st['boxes'] as List)) (b as num).toInt()];
    final bal = (st['bal'] as Map).cast<String, Object?>().map((k, v) => MapEntry(k, _dd(v)));
    final exp = [for (final b in (st['exp'] as List)) (b as num).toInt()];
    final vouchers = ((st['vouchers'] as List?) ?? const []).toList();
    switch (kind) {
      case 'voucher':
        var type = pick(const ['receipt', 'income', 'payment', 'expense', 'transfer', 'payment', 'expense']);
        final box = pick(boxes);
        final amount = pick([1000.0, 2500.0, 5000.0, 12000.0, 25000.0, 75000.0]);
        if (type != 'receipt' && type != 'income' && (bal['$box'] ?? 0) < amount) type = 'receipt';
        final acc = switch (type) {
          'receipt' => (st['capital'] as num).toInt(),
          'income' => (st['income'] as num).toInt(),
          'payment' => (st['drawings'] as num).toInt(),
          'expense' => pick(exp),
          _ => null,
        };
        final toBox = type == 'transfer' ? boxes.firstWhere((b) => b != box) : null;
        final res = await call(seat, 'acct', 'voucher', {'type': type, 'amount': amount, 'box': box, 'toBox': toBox, 'acc': acc});
        if (res['ok'] != true) {
          bad('$lbl: رُفض سند $type سليم بـ$amount (${res['err']})');
          return;
        }
        final sign = (type == 'receipt' || type == 'income') ? 1.0 : -1.0;
        bal['$box'] = (bal['$box'] ?? 0) + sign * amount;
        if (toBox != null) bal['$toBox'] = (bal['$toBox'] ?? 0) + amount;
        vouchers.add({'id': res['id'], 'type': type, 'box': box, 'toBox': toBox, 'amount': amount, 'del': false});
        st['vouchers'] = vouchers;
        st['bal'] = bal;
        count('سند: $type');
        await checkOwnBoxes(seat, st, lbl);
      case 'vdel':
        final live = vouchers.where((x) => (x as Map)['del'] != true).toList();
        if (live.isEmpty) return;
        final v = (pick(live) as Map).cast<String, Object?>();
        final type = v['type'] as String, box = (v['box'] as num).toInt(), amount = _dd(v['amount']);
        final toBox = (v['toBox'] as num?)?.toInt();
        final want = Map.of(bal);
        final sign = (type == 'receipt' || type == 'income') ? -1.0 : 1.0;
        want['$box'] = (want['$box'] ?? 0) + sign * amount;
        if (toBox != null) want['$toBox'] = (want['$toBox'] ?? 0) - amount;
        if (want.values.any((x) => x < -0.01)) return;
        final res = await call(seat, 'acct', 'voucherDelete', {'id': v['id']});
        if (res['ok'] != true) {
          bad('$lbl: رُفض حذف سند $type (${res['err']})');
          return;
        }
        v['del'] = true;
        st['vouchers'] = vouchers;
        st['bal'] = want;
        count('حذف سند');
        await checkOwnBoxes(seat, st, lbl);
      case 'compound':
        final v = pick([1500.0, 9000.0, 40000.0]);
        final res = await call(seat, 'feat', 'compound', {
          'lines': [
            {'acc': pick(exp), 'dr': v, 'cr': 0.0},
            {'acc': (st['capital'] as num).toInt(), 'dr': 0.0, 'cr': v},
          ]
        });
        if (res['ok'] != true) bad('$lbl: رُفض سند مركّب متوازن (${res['err']})');
        count('سند مركّب');
      case 'journal':
        final journal = ((st['journal'] as List?) ?? const []).toList();
        if (journal.isNotEmpty && r.nextDouble() < 0.3) {
          final id = journal.removeAt(r.nextInt(journal.length));
          final res = await call(seat, 'acct', 'manualDelete', {'id': id});
          if (res['ok'] != true) bad('$lbl: رُفض حذف قيد يدوي (${res['err']})');
          st['journal'] = journal;
          count('حذف قيد يدوي');
          return;
        }
        final a1 = pick(exp);
        final v = pick([1000.0, 7500.0, 25000.0]);
        final res = await call(seat, 'acct', 'manual', {
          'lines': [
            {'acc': a1, 'debit': v, 'credit': 0.0},
            {'acc': (st['drawings'] as num).toInt(), 'debit': 0.0, 'credit': v},
          ]
        });
        if (res['ok'] != true) {
          bad('$lbl: رُفض قيد يدوي متوازن (${res['err']})');
          return;
        }
        journal.add((res['id'] as num).toInt());
        st['journal'] = journal;
        count('قيد يدوي');
      case 'account':
        // 🌳 حساب مصروف جديد في الشجرة، ثم سند مصروف عليه
        final n = ((st['newAccs'] as num?) ?? 0).toInt() + 1;
        final res = await call(seat, 'seat', 'accountAdd', {'sibling': exp.first, 'name': 'مصروف الشاشات $n — $seed'});
        if (res['ok'] != true) {
          bad('$lbl: رُفض إنشاء حساب (${res['err']})');
          return;
        }
        st['newAccs'] = n;
        st['exp'] = [...exp, res['id']];
        count('حساب جديد في الشجرة');
      case 'rate':
        final res = await call(seat, 'seat', 'rateSet', {'code': 'USD', 'rate': pick([1300.0, 1310.0, 1325.0, 1340.0])});
        if (res['ok'] != true) bad('$lbl: رُفض سعر الصرف (${res['err']})');
        count('سعر صرف الدولار');
      case 'asset':
        // 🏭 أصل ثابت دُفع من صندوق المحاسبة: الصندوق ينقص بكلفته
        final assets = ((st['assets'] as List?) ?? const []).toList();
        if (assets.length >= 3) return;
        final box = pick(boxes);
        const cost = 300000.0;
        if ((bal['$box'] ?? 0) < cost) return;
        final res = await call(seat, 'acct', 'asset', {
          'name': 'أصل الشاشات ${assets.length + 1} — $seed',
          'cost': cost,
          'salvage': 0.0,
          'life': 60,
          'funding': 'box',
          'box': box,
        });
        if (res['ok'] != true) {
          bad('$lbl: رُفض أصل ثابت مدفوع من صندوق (${res['err']})');
          return;
        }
        assets.add(res['id']);
        st['assets'] = assets;
        bal['$box'] = (bal['$box'] ?? 0) - cost;
        st['bal'] = bal;
        count('أصل ثابت');
        await checkOwnBoxes(seat, st, lbl);
      case 'dep':
        // 📉 إهلاك شهري متسلسل من الشهر الأول للسنة حتى الشهر الحالي
        if (((st['assets'] as List?) ?? const []).isEmpty) return;
        final now = DateTime.now();
        var nextP = (st['depNext'] as String?) ?? '${now.year}-01';
        final parts = nextP.split('-');
        final y = int.parse(parts[0]), mo = int.parse(parts[1]);
        if (y > now.year || (y == now.year && mo > now.month)) return;
        final res = await call(seat, 'acct', 'depRun', {'period': nextP});
        if (res['ok'] != true) {
          m.notes.add('إهلاك $nextP: ${res['err']}');
        } else {
          count('إهلاك شهري');
        }
        final nm = mo == 12 ? DateTime(y + 1, 1) : DateTime(y, mo + 1);
        nextP = '${nm.year}-${nm.month.toString().padLeft(2, '0')}';
        st['depNext'] = nextP;
      case 'cashCount':
        // جرد صندوق مطابق (لا فرق ⇒ لا قيد): المسار كله يعمل ولا يغيّر الرصيد
        final box = pick(boxes);
        final res = await call(seat, 'acct', 'cashCount', {'box': box, 'expected': bal['$box'], 'counted': bal['$box']});
        if (res['ok'] != true) {
          bad('$lbl: رُفض جرد الصندوق (${res['err']})');
          return;
        }
        // مراجعة الجرد للمدير فقط في البرنامج — مستخدم الشاشة ليس مديراً ⇒ الرفض هو الصحيح
        final rv = await call(seat, 'acct', 'cashReview', {'id': res['id']});
        if (rv['ok'] == true) {
          count('مراجعة جرد صندوق');
        } else if ('${rv['err']}'.contains('للمدير')) {
          count('رفض صحيح: مراجعة الجرد للمدير فقط');
        } else {
          bad('$lbl: رُفضت مراجعة الجرد (${rv['err']})');
        }
        count('جرد صندوق');
        await checkOwnBoxes(seat, st, lbl);
    }
  }

  // ═══════════════════════ شاشة 11: الموردون ═══════════════════════

  Future<void> supplierSeat() async {
    final no = _supSeat;
    final seat = _sn(no);
    final st = m.st(seat);
    var step = (st['step'] as num?)?.toInt() ?? 0;
    if (st['ready'] != true) {
      final sups = <Object?>[];
      for (var i = 1; i <= 3; i++) {
        final r = await call(seat, 'rest', 'supAdd', {'name': 'مورد الشاشات $i — $seed', 'currency': 'IQD'});
        if (r['ok'] != true) throw StateError('$seat: فشل إنشاء مورد: ${r['err']}');
        sups.add({'id': r['id'], 'cur': 'IQD'});
        if (i == 1) {
          final o = await call(seat, 'rest', 'supOpen', {'sup': r['id'], 'amount': 250000.0, 'currency': 'IQD'});
          if (o['ok'] != true) bad('$seat: رُفض الرصيد الافتتاحي للمورد (${o['err']})');
          count('رصيد افتتاحي لمورد');
        }
      }
      final usd = await call(seat, 'rest', 'supAdd', {'name': 'مورد الشاشات بالدولار — $seed', 'currency': 'USD'});
      if (usd['ok'] != true) throw StateError('$seat: فشل مورد الدولار: ${usd['err']}');
      sups.add({'id': usd['id'], 'cur': 'USD'});
      st
        ..['sups'] = sups
        ..['pinvs'] = <Object?>[]
        ..['ready'] = true;
    }
    var ops = (st['ops'] as num?)?.toInt() ?? 0;
    while (await paced(ops)) {
      ops++;
      st['ops'] = ops;
      final r = rng(no, ++step);
      st['step'] = step;
      m.ops++;
      await supplierOp(seat, st, r);
    }
  }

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

  Future<void> supplierOp(String seat, Map<String, Object?> st, Random r) async {
    T pick<T>(List<T> xs) => xs[r.nextInt(xs.length)];
    final sups = ((st['sups'] as List).cast<Map>()).toList();
    final pinvs = ((st['pinvs'] as List?) ?? const []).toList();
    List<Map<String, Object?>> items(bool usd) => [
          for (var k = 1 + r.nextInt(3); k > 0; k--)
            {
              'prod': m.prodUuid[pick(m.prods)],
              'qty': (1 + r.nextInt(50)).toDouble(),
              'price': usd ? pick([2.0, 12.5, 40.0]) : pick([250.0, 500.0, 800.0, 1200.0, 3000.0])
            }
        ];
    final s = pick(sups);
    final sid = (s['id'] as num).toInt();
    final usd = s['cur'] == 'USD';
    final open = [for (final p in pinvs) if ((p as Map)['sup'] == sid && p['cancelled'] != true) p.cast<String, Object?>()];
    final w = r.nextDouble();
    final lbl = '$seat [مورد $sid]';
    bool hasRet(Map<String, Object?> pi) => ((pi['ret'] as Map?) ?? const {}).values.any((v) => _dd(v) > 0);
    if (w < 0.45 || open.isEmpty) {
      final it = items(usd);
      final raw = it.fold(0.0, (a, x) => a + _dd(x['qty']) * _dd(x['price']));
      final status = usd || r.nextDouble() < 0.8 ? 'confirmed' : 'draft';
      final paid = usd ? 0.0 : pick([0.0, (raw / 2).floorToDouble(), raw]);
      final res = await call(seat, 'rest', 'supBuy', {'sup': sid, 'number': 'P-${mk()}', 'currency': usd ? 'USD' : 'IQD', 'status': status, 'items': it, 'paid': paid});
      if (res['ok'] != true) {
        bad('$lbl: رُفضت فاتورة شراء سليمة (${res['err']})');
        return;
      }
      if (!usd && !near(res['total'], raw)) bad('$lbl: إجمالي فاتورة الشراء ${res['total']} والمتوقع $raw');
      final q = qtyOf(it);
      pinvs.add({'id': res['id'], 'sup': sid, 'status': status, 'cancelled': false, 'items': q, 'ret': <String, Object?>{}});
      if (status == 'confirmed') moveStock(q, 1);
      count('فاتورة شراء ${usd ? 'بالدولار' : status}');
    } else if (w < 0.6 && !usd) {
      final pi = pick(open);
      if (hasRet(pi)) return;
      final it = items(false);
      final raw = it.fold(0.0, (a, x) => a + _dd(x['qty']) * _dd(x['price']));
      final status = r.nextDouble() < 0.85 ? 'confirmed' : 'draft';
      final res = await call(seat, 'rest', 'supEdit', {'id': pi['id'], 'status': status, 'items': it, 'paid': 0.0});
      if (res['ok'] != true) {
        bad('$lbl: رُفض تعديل فاتورة شراء (${res['err']})');
        return;
      }
      if (!near(res['total'], raw)) bad('$lbl: إجمالي الشراء بعد التعديل ${res['total']} والمتوقع $raw');
      if (pi['status'] == 'confirmed') moveStock(pi['items'] as Map, -1);
      final q = qtyOf(it);
      pi['status'] = status;
      pi['items'] = q;
      if (status == 'confirmed') moveStock(q, 1);
      count('تعديل فاتورة شراء');
    } else if (w < 0.66 && !usd) {
      final pi = pick(open);
      if (hasRet(pi)) return;
      final res = await call(seat, 'rest', 'supCancel', {'id': pi['id']});
      if (res['ok'] != true) {
        bad('$lbl: رُفض إلغاء فاتورة شراء (${res['err']})');
        return;
      }
      if (pi['status'] == 'confirmed') moveStock(pi['items'] as Map, -1);
      pi['cancelled'] = true;
      count('إلغاء فاتورة شراء');
    } else if (w < 0.85 && !usd) {
      final stt = await call(seat, 'rest', 'supState');
      final rows = ((stt['value'] as List?) ?? const []).cast<Map>();
      final row = rows.where((x) => x['id'] == sid).toList();
      final bal = row.isEmpty ? 0.0 : _dd(row.first['iqd']);
      if (bal < 1000) return;
      final amount = (bal * pick([0.3, 0.5, 1.0])).floorToDouble();
      final res = await call(seat, 'rest', 'supPay', {'sup': sid, 'amount': amount, 'currency': 'IQD', 'marker': mk()});
      if (res['ok'] != true || res['id'] == null) {
        bad('$lbl: رُفضت دفعة مورد سليمة بـ$amount (${res['err']})');
        return;
      }
      count('دفعة مورد');
    } else if (!usd) {
      final conf = open.where((p) => p['status'] == 'confirmed').toList();
      if (conf.isEmpty) return;
      final pi = pick(conf);
      final its = (pi['items'] as Map).cast<String, Object?>();
      final ret = ((pi['ret'] as Map?) ?? const {}).cast<String, Object?>().map((k, v) => MapEntry(k, v));
      final pid = pick(its.keys.toList());
      final left = _dd(its[pid]) - _dd(ret[pid]);
      if (left < 1) return;
      final qty = min(left, (1 + r.nextInt(3)).toDouble());
      final price = pick([250.0, 500.0, 1000.0]);
      final res = await call(seat, 'rest', 'supRet', {
        'sup': sid,
        'inv': pi['id'],
        'currency': 'IQD',
        'mode': 'debt',
        'cash': 0.0,
        'items': [
          {'prod': m.prodUuid[int.parse(pid)], 'qty': qty, 'price': price}
        ],
      });
      if (res['ok'] != true) {
        bad('$lbl: رُفض مرتجع مشتريات (${res['err']})');
        return;
      }
      if (!near(res['total'], qty * price)) bad('$lbl: إجمالي مرتجع المشتريات ${res['total']} والمتوقع ${qty * price}');
      ret[pid] = _dd(ret[pid]) + qty;
      pi['ret'] = ret;
      m.stock[int.parse(pid)] = (m.stock[int.parse(pid)] ?? 0) - qty;
      count('مرتجع مشتريات');
    }
    st['pinvs'] = pinvs;
  }

  // ═══════════════════════ الإيقاف والفحص الشامل ═══════════════════════

  Future<void> checkerLoop() async {
    var next = (m.scenarios ~/ _checkEvery + 1) * _checkEvery;
    var nextCk = (m.scenarios ~/ _checkpointEvery + 1) * _checkpointEvery;
    var tick = 0;
    while (!allDone) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (++tick % 30 == 0) progressLine(); // كل نصف دقيقة
      if (m.scenarios >= next && !allDone) {
        final ck = m.scenarios >= nextCk;
        await barrier('عند ${m.scenarios} سيناريو', checkpointNow: ck);
        next = (m.scenarios ~/ _checkEvery + 1) * _checkEvery;
        if (ck) nextCk = (m.scenarios ~/ _checkpointEvery + 1) * _checkpointEvery;
      }
    }
  }

  Future<void> barrier(String lbl, {bool checkpointNow = false}) async {
    gate.close();
    final t0 = Stopwatch()..start();
    while (gate.parked < gate.active) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (t0.elapsed.inMinutes >= 30) {
        bad('$lbl: لم تتوقف كل الشاشات خلال 30 دقيقة (${gate.parked}/${gate.active}) — شاشة عالقة؟');
        break;
      }
    }
    try {
      progressLine('⏸️ الشاشات متوقفة للفحص الشامل ($lbl)');
      await deep(lbl);
      await align(lbl);
      await fxCycle(lbl);
      await perfLine();
      if (checkpointNow) await checkpoint();
      progressLine();
    } finally {
      gate.open();
    }
  }

  Future<void> deep(String lbl) async {
    const s1 = 'S1';
    final ca = await call(s1, 'mara', 'custAll', const {}, 30);
    final ours = {for (final c in m.custs) _nameKey(m.names[c]), for (final c in m.custs) _nameKey(m.baseNames[c])};
    final mine = m.custs.toSet();
    var others = 0;
    for (final c in m.custs) {
      final x = (ca[c] as Map?)?.cast<String, Object?>();
      if (x == null || x['del'] == 1) {
        bad('$lbl: العميل «${m.names[c]}» غير موجود');
        continue;
      }
      if (!near(x['debt'], x['txsum'])) bad('$lbl: «${x['name']}» دينه ${x['debt']} ≠ مجموع معاملاته ${x['txsum']}');
      if (_nameKey(x['name']) != _nameKey(m.names[c])) bad('$lbl: اسم العميل «${x['name']}» والمتوقع «${m.names[c]}»');
      final want = m.exp[c] ?? 0.0;
      if (!near(x['debt'], want)) {
        bad('$lbl: «${x['name']}» دينه ${x['debt']} والمتوقع $want');
        m.exp[c] = _dd(x['debt']);
      }
    }
    for (final e in ca.entries) {
      if (mine.contains(e.key) || e.value is! Map) continue;
      final x = (e.value as Map).cast<String, Object?>();
      if (x['del'] == 1) continue;
      if (ours.contains(_nameKey(x['name']))) {
        bad('$lbl: عميل مكرر وُلد بالخطأ «${x['name']}» (دينه ${x['debt']})');
      } else {
        others++;
      }
    }
    if (others > 0) m.notes.add('عملاء في القاعدة لم ينشئهم الاختبار: $others');
    final cc = await call(s1, 'scen', 'chainCheck', {'custs': m.custs}, 60);
    for (final p in ((cc['problems'] as List?) ?? const []).take(10)) {
      bad('$lbl كشف الحساب: $p');
    }
    final stk = await call(s1, 'mara', 'stockAll', const {}, 30);
    for (final e in m.stock.entries) {
      final got = stk['${e.key}'];
      if (got == null) {
        bad('$lbl: المادة ${e.key} اختفت');
      } else if (!near(got, e.value, 0.001)) {
        bad('$lbl: كمية المادة ${e.key} = $got والمتوقع ${e.value}');
        m.stock[e.key] = _dd(got);
      }
    }
    final inv = m.st(_sn(_invSeat));
    if (inv['ready'] == true) {
      for (final w in [(inv['w2'] as num).toInt(), (inv['w3'] as num).toInt()]) {
        final q = ((await call(s1, 'seat', 'whQty', {'wh': w}))['qty'] as Map?)?.cast<String, Object?>() ?? const {};
        final want = (((inv['whq'] as Map)['$w'] as Map?) ?? const {}).cast<String, Object?>();
        for (final p in {...want.keys, ...q.keys.where((k) => _dd(q[k]).abs() > 1e-9)}) {
          if (!near(q[p], want[p], 0.001)) bad('$lbl: المخزن $w المادة $p = ${_dd(q[p])} والمتوقع ${_dd(want[p])}');
        }
      }
    }
    final acc = m.st(_sn(_acctSeat));
    if (acc['ready'] == true) await checkOwnBoxes(s1, acc, '$lbl صناديق المحاسبة');
    final dc = await raw(s1, 'deepCheck', {}, const Duration(minutes: 60));
    if (dc is Map && ((dc['errors'] as num?) ?? 0) > 0) {
      bad('$lbl الفحص العميق: ${'${dc['text']}'.split('\n').take(8).join(' | ')}');
    }
    final lc = await raw(s1, 'ledgerCheck', {}, const Duration(minutes: 60));
    if (lc is Map) {
      for (final p in ((lc['problems'] as List?) ?? const []).take(10)) {
        bad('$lbl الدفتر: $p');
      }
    }
    final ai = await call(s1, 'acct', 'acctInvariants', const {}, 60);
    for (final p in ((ai['problems'] as List?) ?? const []).take(10)) {
      bad('$lbl ثوابت المحاسبة: $p');
    }
    for (final n in ((ai['notes'] as List?) ?? const [])) {
      m.notes.add('$n');
    }
    final ri = await call(s1, 'rest', 'invariants', const {}, 60);
    for (final p in ((ri['value'] as List?) ?? const []).take(10)) {
      bad('$lbl ثوابت المال: $p');
    }
    final dn = await call(s1, 'seat', 'dupNumbers', const {}, 30);
    for (final p in ((dn['problems'] as List?) ?? const [])) {
      bad('$lbl الشاشات المتعددة: $p');
    }
    final lk = await call(s1, 'seat', 'locks');
    if (((lk['n'] as num?) ?? 0) > 0) bad('$lbl: ${lk['n']} قفل باقٍ والشاشات كلها متوقفة: ${lk['rows']}');
    final ng = await call(s1, 'seat', 'negCustomers');
    if (((ng['n'] as num?) ?? 0) > 0) bad('$lbl: عملاء رصيدهم سالب: ${ng['rows']}');
    final errs = <String>[];
    for (var n = 1; n <= _seatCount; n++) {
      final e = await raw(_sn(n), 'errors', const {}, const Duration(minutes: 5));
      for (final x in (e as List? ?? const [])) {
        errs.add('${_sn(n)}: $x');
      }
    }
    for (final e in errs.skip(m.seenErrors).take(5)) {
      bad('$lbl خطأ غير ممسوك في البرنامج: $e');
    }
    m.seenErrors = errs.length;
    count('فحص دوري شامل');
  }

  Future<void> align(String lbl) async {
    final r = await call('S1', 'mara', 'alignPost', const {}, 60);
    if (r['ok'] != true) {
      bad('$lbl: مطابقة المخزون فشلت (${r['err']})');
      return;
    }
    if (r['skipped'] == true) return;
    final after = (r['after'] as Map).cast<String, Object?>();
    if (_dd(after['diff']).abs() >= 1) bad('$lbl: بعد مطابقة المخزون بقي فرق ${after['diff']}');
    if (r['staleAccepted'] == true) bad('$lbl: مطابقة المخزون قبلت فرقاً قديماً');
    count('مطابقة المخزون');
  }

  Future<void> fxCycle(String lbl) async {
    const rates = [1310.0, 1325.0, 1290.0, 1305.0, 1340.0];
    final r = await call('S1', 'mara', 'fxCycle', {'rate': rates[(m.scenarios ~/ max(1, _checkEvery)) % rates.length]}, 30);
    if (r['ok'] != true) {
      bad('$lbl: إعادة تقييم الدولار فشلت (${r['err']})');
      return;
    }
    if (!near(r['total'], r['want'], 1.0)) bad('$lbl: قيد إعادة التقييم ${r['total']} ومجموع المعاينة ${r['want']}');
    if (!near(r['total2'], r['total'], 1.0)) bad('$lbl: إعادة التقييم مرتين في اليوم غيّرت المجموع');
    if (((r['todayEntries'] as num?) ?? 0) > 1) bad('$lbl: ${r['todayEntries']} قيود إعادة تقييم لليوم نفسه');
    count('إعادة تقييم الدولار');
  }

  int winSleeps = 0;
  Future<void> perfLine() async {
    final n = await call('S1', 'mara', 'counts');
    final avg = winSaves == 0 ? 0 : (winMs / winSaves).round();
    perfFile.writeAsStringSync(
        '${m.scenarios},${(elapsed() / 60).toStringAsFixed(1)},$winSaves,$avg,$winMax,$winLock,${n['snapshots']},${n['transactions']},${n['lines']},${n['invoices']}\n',
        mode: FileMode.append);
    // نوم الحاسوب داخل النافذة يُحسب في زمن الحفظ (ساعة الحائط): لا يُعدّ بطئاً
    final slept = SleepWatch.sleeps.length != winSleeps;
    winSleeps = SleepWatch.sleeps.length;
    if (avg > 3000 && !slept) m.notes.add('الحفظ يبطؤ: متوسط ${avg}ms عند ${m.scenarios} سيناريو (${n['snapshots']} نسخة سجل)');
    winSaves = 0;
    winMs = 0;
    winMax = 0;
    winLock = 0;
  }

  Future<void> checkpoint() async {
    final tmp = Directory('${out.path}${sep}checkpoint_new');
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    tmp.createSync(recursive: true);
    final r = await call('S1', 'mara', 'checkpoint', {'path': '${tmp.path}${sep}debt_book.db'}, 60);
    if (r['ok'] != true) {
      m.notes.add('تعذّرت نقطة حفظ: ${r['err']}');
      return;
    }
    m.elapsedSec = elapsed();
    File('${tmp.path}${sep}state.json').writeAsStringSync(jsonEncode({'seed': seed, 'prefs': r['prefs'], 'model': m.toJson()}));
    final ck = Directory('${out.path}${sep}checkpoint');
    final old = Directory('${out.path}${sep}checkpoint_old');
    if (old.existsSync()) old.deleteSync(recursive: true);
    if (ck.existsSync()) ck.renameSync(old.path);
    tmp.renameSync(ck.path);
    print('💾 نقطة حفظ عند ${m.scenarios} سيناريو');
  }

  // ═══════════════════════ ⏳ العداد: النسبة والوقت المتبقي ═══════════════════════
  //
  // العمل كله = سيناريوهات الفواتير (شاشات 1–4) + خطة شاشات العملاء (إنشاء العميل + فواتيره
  // + تعديلاتها). شاشات المخزون والمحاسبة والموردين تعمل بإيقاع الفواتير فلا تُحسب وحدها.
  // الوقت المتبقي من سرعة آخر 15 دقيقة (لا من البداية): الحفظ يبطؤ مع طول سجل الفاتورة،
  // فالسرعة القديمة تَعِد بأقل من الحقيقة.

  final _samples = <List<int>>[]; // [ثانية، منجز]

  int get _planTotal => m.plannedNames.length * (1 + _invPerCust * (1 + _editsPerInv));

  int get _planDone {
    var n = m.custs.length;
    for (var k = 1; k <= _customerSeats; k++) {
      final st = m.st(_sn(_invoiceSeats + k));
      final invs = ((st['invs'] as List?) ?? const []).length;
      n += st['planDone'] == true ? invs * (1 + _editsPerInv) : invs + ((st['qpos'] as num?) ?? 0).toInt();
    }
    return min(n, _planTotal);
  }

  static String _hm(int sec) {
    final h = sec ~/ 3600, mi = (sec % 3600) ~/ 60;
    return h > 0 ? '$h س $mi د' : '$mi د';
  }

  void progressLine([String? phase]) {
    final total = _scenarios + _planTotal;
    final done = min(total, m.scenarios + _planDone);
    final pct = total == 0 ? 0.0 : done * 100 / total;
    final now = elapsed();
    _samples.add([now, done]);
    while (_samples.length > 2 && now - _samples.first[0] > 900) {
      _samples.removeAt(0);
    }
    final span = now - _samples.first[0];
    final got = done - _samples.first[1];
    final String eta;
    if (done >= total) {
      eta = 'بقي الفحص الأخير وسجل التعديلات';
    } else if (span < 120 || got <= 0) {
      eta = 'الوقت المتبقي يُحسب بعد دقيقتين من العمل…';
    } else {
      eta = 'متبقٍ تقريباً ${_hm(((total - done) * span / got).round())} (بسرعة آخر ${_hm(span)})';
    }
    const width = 30;
    final filled = (pct / 100 * width).floor().clamp(0, width).toInt();
    final bar = '${'█' * filled}${'░' * (width - filled)}';
    final stage = phase ??
        (!m.custReady
            ? 'إنشاء العملاء'
            : invoiceLeft > 0
                ? 'الشاشات تعمل'
                : planLeft > 0
                    ? 'إكمال فواتير العملاء'
                    : 'الفحص الأخير');
    final line = '[$bar] ${pct.toStringAsFixed(1)}% — $stage — مضى ${_hm(now)} — $eta\n'
        '    الفواتير: ${m.scenarios}/$_scenarios سيناريو — العملاء: $_planDone/$_planTotal — '
        'حفظ ${m.saves} — عمليات أخرى ${m.ops} — مشاكل ${m.problemCount}';
    try {
      progressFile.writeAsStringSync(line);
    } catch (_) {}
    print('⏳ $line');
  }

  // ═══════════════════════ الإقلاع والتشغيل ═══════════════════════

  Future<void> boot(Directory? from) async {
    final dbDir = Directory('${out.path}${sep}${from == null ? 'db' : 'db_r${DateTime.now().millisecondsSinceEpoch}'}');
    if (from == null) {
      if (dbDir.existsSync()) dbDir.deleteSync(recursive: true);
      dbDir.createSync(recursive: true);
      if (_fromApp) await copyAppDb(dbDir);
    } else {
      dbDir.createSync(recursive: true);
      File('${from.path}${sep}debt_book.db').copySync('${dbDir.path}${sep}debt_book.db');
    }
    // الشاشة الأولى تفتح القاعدة (وتجري أي هجرة) قبل الباقيات، كما في البرنامج
    for (var n = 1; n <= _seatCount; n++) {
      final s = _sn(n);
      await raw(s, 'boot', {'dir': dbDir.path, 'prefs': resumePrefs ?? const <String, Object>{}}, const Duration(minutes: 5));
      final r = await call(s, 'seat', 'setSeat', {'seat': n, 'allowed': _seatCount});
      if (r['ok'] != true) throw StateError('$s: تعذّر ضبط رقم الشاشة: ${r['err']}');
      final t = await call(s, 'mara', 'tune', {'cacheMb': _cacheMb, 'mmapMb': _cacheMb});
      if (t['ok'] != true) m.notes.add('$s: تعذّر تكبير ذاكرة SQLite: ${t['err']}');
    }
    print('🖥️ $_seatCount شاشة تعمل على القاعدة نفسها: ${dbDir.path}');
    if (from != null) return;

    // التجهيز المشترك (الشاشة الأولى): الحسابات، مواد البيع، أسماء العملاء المخطط لها
    final stp = await call('S1', 'acct', 'setup');
    if (stp.containsKey('err')) throw StateError('فشل تجهيز المحاسبة: ${stp['err']}');
    final before = ((await call('S1', 'scen', 'prodIds'))['rows'] as List).cast<Map>();
    final takenP = {for (final r in before) _nameKey(r['name'])};
    final made = <String, int>{};
    for (var i = 0; i < _cartons.length; i++) {
      final r = await dev('S1', 'addProduct', {'name': _freeName('مادة البيع ${i + 1}', takenP), 'stock': 1000000, 'carton': _cartons[i]});
      final u = r['value'];
      if (u is String) made[u] = i;
    }
    final rows = ((await call('S1', 'scen', 'prodIds'))['rows'] as List).cast<Map>();
    for (final r in rows) {
      final i = made[r['uuid']];
      if (i == null) continue;
      final id = (r['id'] as num).toInt();
      m.prods.add(id);
      m.carton[id] = _cartons[i];
      m.prodUuid[id] = r['uuid'] as String;
      m.stock[id] = _dd(r['stock']);
    }
    if (m.prods.length != _cartons.length) throw StateError('فشل التجهيز: ${m.prods.length} مادة بيع');
    final existing = await call('S1', 'mara', 'custAll');
    final takenC = {for (final v in existing.values) if (v is Map) _nameKey(v['name'])};
    if (existing.isNotEmpty) m.notes.add('في القاعدة قبل التشغيل ${existing.length} عميل — لم يُلمس أي منهم');
    m.plannedNames.addAll(_customerNames(_customers, takenC));
    perfFile.writeAsStringSync('scenarios,minutes,saves,avg_save_ms,max_save_ms,lock_waits,snapshots,transactions,journal_lines,invoices\n');
  }

  /// نسخة من قاعدة البرنامج (والبرنامج مغلق) — القاعدة نفسها لا تُفتح أبداً.
  Future<void> copyAppDb(Directory dbDir) async {
    if (Platform.isWindows) {
      final t = await Process.run('tasklist', ['/FI', 'IMAGENAME eq debt_book.exe']);
      if ('${t.stdout}'.toLowerCase().contains('debt_book.exe')) {
        throw StateError('البرنامج مفتوح — أغلقه ثم أعد التشغيل (نسخ قاعدته وهو يعمل قد يأخذ نسخة ناقصة)');
      }
    }
    final app = Platform.environment['APPDATA'];
    if (app == null) {
      m.notes.add('لا APPDATA — بدأ من قاعدة فارغة');
      return;
    }
    final src = '$app${sep}Alnaser${sep}AlnaserAccounting${sep}debt_book.db';
    if (!File(src).existsSync()) {
      m.notes.add('لا توجد قاعدة للبرنامج — بدأ من قاعدة فارغة');
      return;
    }
    for (final ext in const ['', '-wal', '-shm']) {
      final f = File('$src$ext');
      if (f.existsSync()) f.copySync('${dbDir.path}${sep}debt_book.db$ext');
    }
    m.notes.add('بدأ من نسخة من قاعدة البرنامج ($src) — القاعدة نفسها لم تُلمس');
    print('📥 نسخة من قاعدة البرنامج: $src');
  }

  Future<void> go() async {
    if (m.custReady) {
      readyCount = _customerSeats;
      custReady.complete();
    }
    Future<void> worker(String seat, Future<void> Function() body, {void Function()? onEnd}) async {
      gate.active++;
      try {
        await body();
      } catch (e, st) {
        bad('$seat توقفت: $e | ${'$st'.split('\n').take(4).join(' | ')}');
        if (e is TimeoutException) {
          m.notes.add('$seat توقفت بانتهاء المهلة: عمليتها الأخيرة قد تكتمل في القاعدة بعد ذلك دون أن يعرفها '
              'الاختبار، فقد تظهر بعدها فروق ديون/مخزون لعميلَي تلك العملية ليست خطأً في البرنامج');
        }
      } finally {
        gate.active--;
        onEnd?.call();
      }
    }

    final ws = <Future<void>>[];
    for (var i = 1; i <= _invoiceSeats; i++) {
      ws.add(worker(_sn(i), () => invoiceSeat(i), onEnd: () => invoiceLeft--));
    }
    for (var k = 1; k <= _customerSeats; k++) {
      final no = _invoiceSeats + k;
      ws.add(worker(_sn(no), () => customerSeat(no, k), onEnd: () {
        final st = m.st(_sn(no));
        if (st['planDone'] != true) planLeft--; // توقفت قبل خطتها
        if (st['readyMarked'] != true) {
          st['readyMarked'] = true; // توقفت قبل عملائها: لا تُعلّق شاشات الفواتير
          _markReady();
        }
      }));
    }
    ws.add(worker(_sn(_invSeat), inventorySeat));
    ws.add(worker(_sn(_acctSeat), accountingSeat));
    ws.add(worker(_sn(_supSeat), supplierSeat));
    final checker = checkerLoop();
    await Future.wait(ws);
    allDone = true;
    await checker;
  }
}

void main() {
  test('الشاشات: $_seatCount شاشة على قاعدة واحدة — $_scenarios سيناريو فواتير وباقي البرنامج معاً', () async {
    final sep = Platform.pathSeparator;
    final out = Directory('test_results${sep}seats').absolute..createSync(recursive: true);
    Directory? from;
    if (_resume) {
      for (final n in ['checkpoint', 'checkpoint_old']) {
        final d = Directory('${out.path}$sep$n');
        if (File('${d.path}${sep}state.json').existsSync() && File('${d.path}${sep}debt_book.db').existsSync()) {
          from = d;
          break;
        }
      }
      if (from == null) print('⚠️ RESUME: لا نقطة حفظ — يبدأ من جديد');
    }
    late _Model m;
    late int seed;
    Map<String, Object>? prefs;
    if (from != null) {
      final j = jsonDecode(File('${from.path}${sep}state.json').readAsStringSync()) as Map;
      seed = (j['seed'] as num).toInt();
      m = _Model.fromJson(j['model'] as Map);
      prefs = {
        for (final e in ((j['prefs'] as Map?) ?? const {}).entries)
          '${e.key}': e.value is List ? List<String>.from(e.value as List) : e.value as Object
      };
      print('↻ استئناف من ${m.scenarios} سيناريو — seed=$seed');
    } else {
      seed = _seedArg != 0 ? _seedArg : DateTime.now().microsecondsSinceEpoch % 1000000 + 1;
      m = _Model();
      for (final n in ['checkpoint', 'checkpoint_old', 'checkpoint_new']) {
        final d = Directory('${out.path}$sep$n');
        if (d.existsSync()) d.deleteSync(recursive: true);
      }
      for (final d in out.listSync().whereType<Directory>().where((x) => x.path.contains('db_r'))) {
        d.deleteSync(recursive: true);
      }
      for (final f in ['progress.txt', 'perf.csv', 'debt_book.db', 'summary.txt']) {
        final x = File('${out.path}$sep$f');
        if (x.existsSync()) x.deleteSync();
      }
    }
    print('🎲 seed=$seed');
    final hub = SeatHub();
    final run = _Run(hub, m, out, seed)..resumePrefs = prefs;
    final dbOut = File('${out.path}${sep}debt_book.db');
    String? fatal;
    final hist = <String>[];
    try {
      print('🔌 انتظار الشاشات الـ$_seatCount (كل شاشة عملية مستقلة)…');
      await hub.start(_seatCount);
      await run.boot(from);
      await run.go();
      // النهاية: فحص أخير، وسجل تعديلات كل فاتورة من فواتير الشاشات 1–4
      await run.barrier('النهاية');
      run.progressLine('100% — قراءة سجل تعديلات كل فواتير الشاشات 1–4 ثم نسخ القاعدة (قد يأخذ دقائق)');
      for (var i = 1; i <= _invoiceSeats; i++) {
        final st = m.st(_sn(i));
        final cur = m.screens[_sn(i)]?.inv;
        final all = <String>[...((st['done'] as List?) ?? const []).map((x) => '$x'), if (cur != null) cur];
        var snaps = 0, unknown = 0, longest = 0;
        for (final u in all) {
          final r = await run.call('S1', 'scen', 'invHistory', {'inv': u}, 600);
          final n = ((r['snapshots'] as num?) ?? 0).toInt(), x = ((r['unknown'] as num?) ?? 0).toInt();
          snaps += n;
          unknown += x;
          if (n > longest) longest = n;
          if (x > 0) run.bad('سجل تعديلات فاتورة ${_sn(i)} ($u): $x نسخة لا تُبنى بدقة');
        }
        hist.add('${_sn(i)}: ${all.length} فاتورة، $snaps نسخة، أطولها $longest (غير معروفة $unknown)');
      }
      // VACUUM INTO يرفض ملفاً موجوداً: نتيجة تشغيل سابق (الاستئناف لا يمسحها) تُنقل جانباً
      if (dbOut.existsSync()) {
        final prev = File('${out.path}${sep}debt_book_prev.db');
        if (prev.existsSync()) prev.deleteSync();
        dbOut.renameSync(prev.path);
      }
      await run.raw('S1', 'shutdown', {'copyTo': dbOut.path}, const Duration(minutes: 30));
    } catch (e, st) {
      fatal = '$e\n${'$st'.split('\n').take(12).join('\n')}';
      run.bad('توقف الاختبار: $e');
    } finally {
      final keys = m.stats.keys.toList()..sort();
      final failed = m.problemCount > 0;
      final visits = <int>[];
      for (var i = 1; i <= _invoiceSeats; i++) {
        final v = (m.st(_sn(i))['visits'] as Map?) ?? const {};
        visits.add(v.length);
      }
      final s = StringBuffer()
        ..writeln('اختبار الشاشات — seed=$seed — ${failed ? 'FAIL' : 'PASS'} — ${(run.elapsed() / 3600).toStringAsFixed(2)} ساعة')
        ..writeln('$_seatCount شاشة على قاعدة واحدة: $_invoiceSeats فواتير، $_customerSeats عملاء، مخزون، محاسبة، موردون')
        ..writeln('سيناريوهات الفواتير: ${m.scenarios}/$_scenarios — حفظ ${m.saves} — عمليات أخرى ${m.ops}')
        ..writeln('العملاء: ${m.custs.length} — عدد الأسماء التي مرت عليها فواتير كل شاشة: ${visits.join('، ')}')
        ..writeln(hist.isEmpty ? 'سجل التعديلات: لم يُقرأ' : 'سجل التعديلات: ${hist.join(' — ')}')
        ..writeln('القاعدة: ${dbOut.existsSync() ? dbOut.path : 'لم تُكتب'}')
        ..writeln('سرعة الحفظ وانتظار الأقفال: perf.csv')
        ..writeln(fatal == null ? '' : 'هنا وقع خطأ — توقف الاختبار:\n$fatal\n(للإكمال من آخر نقطة حفظ: .\\claude_test_marathon.bat resume)')
        ..writeln('مشاكل: ${m.problemCount}${m.problemCount > m.problems.length ? ' (أول ${m.problems.length})' : ''}')
        ..writeAll(m.problems.map((p) => '  ✗ $p\n'))
        ..writeln('ملاحظات (ليست أخطاء):')
        ..writeAll(SleepWatch.sleeps.map((p) => '  💤 $p\n'))
        ..writeAll(m.notes.map((p) => '  ℹ️ $p\n'))
        ..writeln('العمليات:')
        ..writeAll(keys.map((k) => '  $k: ${m.stats[k]}\n'));
      File('${out.path}${sep}summary.txt').writeAsStringSync(s.toString());
      print(s);
      await hub.close();
    }
    expect(m.problems, isEmpty);
  }, timeout: const Timeout(Duration(hours: _hours)));
}
