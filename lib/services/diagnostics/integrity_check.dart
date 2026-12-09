// lib/services/diagnostics/integrity_check.dart
//
// 🩺 فحص PRAGMA quick_check على ملف القاعدة في Isolate مستقل — مشروط بالمنصة:
// على ويندوز/أندرويد يستعمل sqlite3 (FFI)، وعلى الويب لا شيء (لا ملف ولا FFI في المتصفح).
// الاستيراد المشروط يُبقي package:sqlite3 خارج بناء الويب، وإلا فشل `flutter build web`.
export 'integrity_check_stub.dart' if (dart.library.ffi) 'integrity_check_io.dart';
