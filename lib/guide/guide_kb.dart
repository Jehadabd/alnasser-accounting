// lib/guide/guide_kb.dart
//
// 📘 خريطة معرفة «مساعد الناصر» (assets/guide/guide_kb.json، يبنيها tool/guide/build_guide_kb.mjs
//    من كود البرنامج) + البحث المحلي فيها.
//
// البحث المحلي (بلا إنترنت ولا كلفة): تطبيع العربية (الهمزات، التاء المربوطة، التشكيل…)،
// إزالة كلمات السؤال العامة (كيف، أين، أريد…) والسوابق (ال، و، ب، ل…)، ثم نقاط لكل موضوع:
// العنوان وكلماته المفتاحية أثقل من الشرح. إن كان الأول واضحاً أُجيب محلياً،
// وإلا يُسأل النموذج على الخادم مع أرقام أقرب المواضيع.

import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

class GuideTopic {
  const GuideTopic({
    required this.id,
    required this.title,
    required this.area,
    required this.text,
    required this.keys,
    required this.path,
    this.steps = const [],
    this.focus,
    this.perm,
  });

  factory GuideTopic.fromJson(Map<String, dynamic> j) => GuideTopic(
        id: '${j['id']}',
        title: '${j['title'] ?? ''}',
        area: '${j['area'] ?? ''}',
        text: '${j['text'] ?? ''}',
        keys: [for (final k in (j['keys'] as List? ?? const [])) '$k'],
        path: [for (final p in (j['path'] as List? ?? const [])) '$p'],
        steps: [for (final p in (j['steps'] as List? ?? const [])) '$p'],
        focus: j['focus'] as String?,
        perm: j['perm'] as String?,
      );

  final String id;
  final String title;
  final String area;
  final String text;
  final List<String> keys;

  /// أهداف تُضغط بالترتيب (home:… ثم tile:… …).
  final List<String> path;

  /// خطوات بعد [path] يضغطها المستخدم بنفسه (لا إطار عليها): «صفحة العميل (اضغط اسم العميل)».
  final List<String> steps;

  /// هدف يُؤشَّر عليه في النهاية دون ضغطه.
  final String? focus;
  final String? perm;

  /// «الرئيسية ← المخزون ← المواد».
  String get breadcrumb => ['الرئيسية', ...path.map(targetLabel), ...steps].join(' ← ');

  /// هل يحتاج المسار شيئاً غير زر «مساعد الناصر» نفسه؟
  bool get navigable => path.isNotEmpty && !(path.length == 1 && path.first == 'ui:مساعد الناصر');
}

/// الاسم الظاهر للهدف: «tile:المواد» ← «المواد».
String targetLabel(String target) {
  final i = target.indexOf(':');
  return i < 0 ? target : target.substring(i + 1);
}

class GuideHit {
  const GuideHit(this.topic, this.score);
  final GuideTopic topic;
  final double score;
}

class GuideKb {
  GuideKb(this.version, this.topics) : _index = [for (final t in topics) _Indexed(t)];

  final String version;
  final List<GuideTopic> topics;
  final List<_Indexed> _index;

  static const asset = 'assets/guide/guide_kb.json';
  static GuideKb? _cached;

  static Future<GuideKb> load() async => _cached ??= GuideKb.parse(await rootBundle.loadString(asset));

  factory GuideKb.parse(String json) {
    final j = jsonDecode(json) as Map<String, dynamic>;
    return GuideKb('${j['v']}', [for (final t in (j['topics'] as List)) GuideTopic.fromJson(t as Map<String, dynamic>)]);
  }

  GuideTopic? byId(String? id) {
    if (id == null) return null;
    for (final t in topics) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// أقرب المواضيع للسؤال، الأعلى أولاً.
  List<GuideHit> search(String question, {int limit = 5}) {
    final q = guideTokens(question);
    if (q.isEmpty) return const [];
    final nq = ' ${normalizeArabic(question)} ';
    final hits = <GuideHit>[];
    for (final ix in _index) {
      var s = 0.0;
      for (final k in ix.keys) {
        if (k.isNotEmpty && nq.contains(' $k ')) s += 4.0 + 2.0 * k.split(' ').length;
      }
      for (final w in q) {
        if (_matchAny(w, ix.title)) {
          s += 3;
        } else if (_matchAny(w, ix.keyWords)) {
          s += 2.5;
        } else if (_matchAny(w, ix.area)) {
          s += 1;
        } else if (_matchAny(w, ix.text)) {
          s += 0.8;
        }
      }
      // الشروح المكتوبة يدوياً (فيها كلمات مفتاحية) أوضح من أسماء الأزرار وحدها
      if (s > 0 && ix.topic.keys.isNotEmpty) s += 0.5;
      if (s > 0) hits.add(GuideHit(ix.topic, s));
    }
    hits.sort((a, b) => b.score.compareTo(a.score));
    return hits.take(limit).toList();
  }

  /// الجواب المحلي كافٍ: الأول قوي وأوضح بفارق من الثاني.
  static bool confident(List<GuideHit> hits) {
    if (hits.isEmpty) return false;
    final first = hits.first.score;
    final second = hits.length > 1 ? hits[1].score : 0.0;
    return first >= 7 && first >= second * 1.35;
  }
}

class _Indexed {
  _Indexed(this.topic)
      : title = guideTokens(topic.title).toSet(),
        area = guideTokens(topic.area).toSet(),
        text = guideTokens(topic.text).toSet(),
        keyWords = topic.keys.expand(guideTokens).toSet(),
        keys = topic.keys.map(normalizeArabic).toList();

  final GuideTopic topic;
  final Set<String> title, area, text, keyWords;
  final List<String> keys;
}

bool _matchAny(String w, Set<String> words) {
  if (words.contains(w)) return true;
  if (w.length < 3) return false;
  for (final x in words) {
    if (x.length >= 3 && (x.startsWith(w) || w.startsWith(x))) return true;
  }
  return false;
}

final _tashkeel = RegExp('[ً-ٰٟـ]');
final _nonWord = RegExp(r'[^ء-ي0-9a-z٠-٩ ]');

/// تطبيع للمقارنة: بلا تشكيل ولا تطويل، الهمزات ألف، ة←ه، ى←ي، أرقام هندية←عربية.
String normalizeArabic(String s) {
  var t = s.toLowerCase().replaceAll(_tashkeel, '');
  const map = {'أ': 'ا', 'إ': 'ا', 'آ': 'ا', 'ٱ': 'ا', 'ة': 'ه', 'ى': 'ي', 'ؤ': 'و', 'ئ': 'ي'};
  map.forEach((a, b) => t = t.replaceAll(a, b));
  t = t.replaceAllMapped(RegExp('[٠-٩]'), (m) => '${m[0]!.codeUnitAt(0) - 0x0660}');
  return t.replaceAll(_nonWord, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// كلمات السؤال العامة التي لا تدل على موضوع.
const _stop = {
  'كيف', 'كيفيه', 'طريقه', 'اين', 'وين', 'شلون', 'شنو', 'ما', 'ماهي', 'ماهو', 'ماذا', 'هل', 'لماذا', 'ليش', 'متي',
  'هي', 'هو', 'في', 'من', 'الي', 'علي', 'عن', 'او', 'ثم', 'مع', 'هذا', 'هذه', 'ذلك', 'التي', 'الذي', 'كل', 'اي',
  'اريد', 'ابي', 'اقدر', 'استطيع', 'يمكن', 'يمكنني', 'ممكن', 'لو', 'سمحت', 'رجاء', 'اشرح', 'شرح', 'اعرف', 'معني',
  'ادخل', 'اذهب', 'اصل', 'افتح', 'اجد', 'القي', 'زر', 'شاشه', 'برنامج', 'الناصر', 'انا', 'لي', 'به', 'بها', 'فيه',
  'يعني', 'عندي', 'الان', 'لا', 'نعم', 'و',
};

/// كلمات السؤال بعد التطبيع وإزالة العامة والسوابق.
List<String> guideTokens(String s) {
  final out = <String>[];
  for (var w in normalizeArabic(s).split(' ')) {
    if (w.isEmpty || _stop.contains(w)) continue;
    w = _stem(w);
    if (w.length < 2 || _stop.contains(w)) continue;
    out.add(w);
  }
  return out;
}

String _stem(String w) {
  // «ال» وحروف الجر الملتصقة بها: «بالمواد» ← «مواد»
  for (final p in const ['وال', 'بال', 'لل', 'فال', 'كال', 'ال']) {
    if (w.startsWith(p) && w.length - p.length >= 2) return w.substring(p.length);
  }
  // واو أو فاء العطف قبلها: «وبالمواد» ← «بالمواد» ← «مواد» (مرة واحدة، ولا تُمس «وصل» و«فاتورة»)
  if (w.length > 4 && (w.startsWith('و') || w.startsWith('ف'))) {
    final rest = w.substring(1);
    for (final p in const ['بال', 'لل', 'كال']) {
      if (rest.startsWith(p) && rest.length - p.length >= 2) return rest.substring(p.length);
    }
  }
  return w;
}
