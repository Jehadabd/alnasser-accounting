// lib/lan/lan_socket_api.dart — الواجهة المشتركة لقناة الطرفية (انظر lan_socket.dart).

import 'dart:async';

abstract class LanSocket {
  /// الرسائل النصية الواردة. ينتهي عند إغلاق القناة.
  Stream<String> get messages;

  /// رمز الإغلاق (بعد انتهاء [messages]) — يحمل سبب رفض السيرفر.
  int? get closeCode;

  void send(String data);

  Future<void> close();
}

/// بيانات التعريف التي يرسلها الجهاز عند الاتصال.
class LanAuth {
  const LanAuth({
    required this.proto,
    required this.clientName,
    this.secret = '',
    this.licenseToken = '',
    this.webToken = '',
  });

  final int proto;
  final String clientName;
  final String secret;
  final String licenseToken;

  /// 🌐 رمز جهاز المتصفح (يُعطى عند ربطه بالسيرفر من شاشة «الآيفون والمتصفح»)
  final String webToken;

  Map<String, Object?> toJson() => {
        'proto': proto,
        'client': clientName,
        if (secret.isNotEmpty) 'key': secret,
        if (licenseToken.isNotEmpty) 'license': licenseToken,
        if (webToken.isNotEmpty) 'web': webToken,
      };
}
