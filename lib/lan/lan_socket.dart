// lib/lan/lan_socket.dart
//
// 🔌 قناة WebSocket واحدة للطرفية — على الحاسبة/الأندرويد (dart:io) وعلى المتصفح (آيفون).
//
// الفرق الوحيد: dart:io يرسل رمز الربط والترخيص في ترويسات الاتصال، والمتصفح لا يستطيع
// إرسال ترويسات لـ WebSocket — فيرسلها في أول رسالة {"auth": {...}} بعد الاتصال
// (انظر LanDatabaseServer: «اتصال من متصفح»). بقية البروتوكول واحد.

export 'lan_socket_io.dart' if (dart.library.js_interop) 'lan_socket_web.dart';
