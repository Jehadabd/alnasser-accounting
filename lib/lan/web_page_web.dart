// lib/lan/web_page_web.dart — المتصفح.
import 'package:web/web.dart' as web;

void reloadPage() => web.window.location.reload();

/// اسم مقترح للجهاز من نوعه: آيفون / آيباد / أندرويد / حاسبة.
String browserDeviceLabel() {
  final ua = web.window.navigator.userAgent.toLowerCase();
  if (ua.contains('iphone')) return 'آيفون';
  if (ua.contains('ipad') || (ua.contains('macintosh') && web.window.navigator.maxTouchPoints > 1)) return 'آيباد';
  if (ua.contains('android')) return 'أندرويد';
  return 'متصفح';
}

/// يحذف «?pair=…» من شريط العنوان: الرمز لمرة واحدة، ولا يبقى في سجل المتصفح.
void clearPairFromUrl() {
  try {
    final loc = web.window.location;
    if (loc.search.isEmpty) return;
    web.window.history.replaceState(null, '', '${loc.pathname}${loc.hash}');
  } catch (_) {}
}
