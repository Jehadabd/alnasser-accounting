// lib/sales_agent/link_key.dart
//
// 🔗 رابط منشور → مفتاح ثابت «المنصة:المعرّف» — نفس منطق cloud/sales_agent/src/links.js حرفياً
// (اختبار test/sales_agent/link_key_test.dart يستعمل الأمثلة نفسها). المطابقة بالمعرّف لا بالنص
// الكامل: الرابط نفسه يأتي بمعاملات مختلفة (?igsh=) أو مختصراً (vm.tiktok.com).

/// المنصة من المفتاح: tiktok | instagram | facebook.
String linkPlatform(String key) => key.split(':').first.replaceAll('share', '').replaceAll('pfbid', '');

/// مفتاح من رابط كامل، أو null إن لم يكن رابط منشور معروفاً.
String? linkKeyOf(String raw) {
  final u = Uri.tryParse(raw.trim());
  if (u == null || !u.hasScheme || !u.scheme.startsWith('http')) return null;
  final host = u.host.toLowerCase().replaceFirst(RegExp(r'^(www|m|mobile|web)\.'), '');
  final path = u.path;
  RegExpMatch? m;
  if (host.endsWith('tiktok.com')) {
    m = RegExp(r'/(?:video|photo)/(\d{8,})').firstMatch(path) ?? RegExp(r'^/v/(\d{8,})').firstMatch(path);
    return m == null ? null : 'tiktok:${m.group(1)}';
  }
  if (host == 'instagram.com' || host == 'instagr.am') {
    m = RegExp(r'^/(?:[^/]+/)?(?:p|reel|reels|tv)/([A-Za-z0-9_-]{5,})').firstMatch(path);
    return m == null ? null : 'instagram:${m.group(1)}';
  }
  if (host == 'facebook.com' || host == 'fb.com') {
    m = RegExp(r'/(?:videos|reel|posts|permalink)/(?:[^/]*/)?(\d{6,})').firstMatch(path);
    if (m != null) return 'facebook:${m.group(1)}';
    for (final k in const ['v', 'story_fbid', 'fbid']) {
      final v = u.queryParameters[k] ?? '';
      if (RegExp(r'^\d{6,}$').hasMatch(v)) return 'facebook:$v';
    }
    // منشور حديث بلا معرّف رقمي (pfbid...): نفس مفتاح الخادم facebookpfbid
    final pf = RegExp(r'pfbid[0-9A-Za-z]{10,}').firstMatch(raw);
    if (pf != null) return 'facebookpfbid:${pf.group(0)}';
    m = RegExp(r'/share/[rvp]/([A-Za-z0-9]+)').firstMatch(path);
    return m == null ? null : 'facebookshare:${m.group(1)}';
  }
  return null;
}

/// رابط مختصر يحتاج فكّاً بطلب شبكة (vm.tiktok.com، fb.watch، facebook.com/share/...).
bool isShortLink(String raw) {
  final u = Uri.tryParse(raw.trim());
  if (u == null) return false;
  final h = u.host.toLowerCase();
  final k = linkKeyOf(raw);
  return h == 'vm.tiktok.com' || h == 'vt.tiktok.com' || h == 'fb.watch' || (k?.startsWith('facebookshare:') ?? false);
}
