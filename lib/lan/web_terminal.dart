// lib/lan/web_terminal.dart
//
// 🌐 البرنامج في متصفح الآيفون (أو أي متصفح) على شبكة المحل — جانب المتصفح.
//
// الصفحة تُفتح من حاسبة السيرفر نفسها (http://<عنوانها>:47800). عند الإقلاع:
//   1) هل هذه الصفحة من حاسبة المحل؟ (GET /info يرد {"app":"alnaser"}) — وإلا فهي نسخة
//      الويب السحابية المعتادة (قاعدة في المتصفح + مزامنة) ولا يتغير شيء.
//   2) رمز الجهاز المحفوظ في المتصفح؟ لا ⇒ شاشة الربط (الرمز من شاشة الحاسبة أو من QR).
//   3) اتصال بقاعدة الحاسبة عبر WebSocket ⇒ كل البرنامج يعمل على قاعدة المحل مباشرة
//      (مثل أي طرفية): لا قاعدة في المتصفح، ولا مزامنة منه.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb, debugPrint, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common/sqlite_api.dart' show DatabaseFactory;

import '../services/license_service.dart';
import 'lan_bootstrap.dart' show LanRuntime;
import 'lan_client.dart';
import 'lan_codec.dart';
import 'lan_settings.dart';
import 'web_page.dart';

enum WebTerminalKind { notLan, connected, needsPair, failed }

class WebTerminalStart {
  const WebTerminalStart(this.kind, {this.message = '', this.code = '', this.factory});
  final WebTerminalKind kind;
  final String message;

  /// رمز الربط من الرابط (QR) إن وُجد.
  final String code;
  final DatabaseFactory? factory;
}

class WebTerminal {
  WebTerminal._();

  /// يعمل البرنامج الآن على قاعدة حاسبة المحل من المتصفح.
  static bool active = false;

  static const _kToken = 'lan_web_token_v1';
  static const _kName = 'lan_web_name_v1';

  static Uri get _base => Uri.base;
  static int get _port => _base.hasPort ? _base.port : (_base.scheme == 'https' ? 443 : 80);
  static Uri _url(String path) => Uri(scheme: _base.scheme, host: _base.host, port: _port, path: path);

  /// هل الصفحة من حاسبة المحل؟
  static Future<Map<String, dynamic>?> _probe() async {
    try {
      final r = await http.get(_url('/info')).timeout(const Duration(seconds: 3));
      if (r.statusCode != 200) return null;
      final m = jsonDecode(utf8.decode(r.bodyBytes));
      return m is Map<String, dynamic> && m['app'] == 'alnaser' ? m : null;
    } catch (_) {
      return null;
    }
  }

  static Future<WebTerminalStart> start() async {
    if (!kIsWeb) return const WebTerminalStart(WebTerminalKind.notLan);
    final info = await _probe();
    if (info == null) return const WebTerminalStart(WebTerminalKind.notLan);
    final code = (_base.queryParameters['pair'] ?? '').trim();
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_kToken) ?? '';
    if (token.isEmpty) return WebTerminalStart(WebTerminalKind.needsPair, code: code);
    clearPairFromUrl();

    final name = prefs.getString(_kName) ?? browserDeviceLabel();
    final conn = LanClientConnection(
      host: _base.host,
      port: _port,
      secret: '',
      webToken: token,
      clientName: name,
      connectTimeout: const Duration(seconds: 8),
    );
    try {
      await conn.connect();
    } on LanConnectionException catch (e) {
      if (e.message == lanWebUnpairedMessage) {
        await prefs.remove(_kToken); // أُلغي ربطه من الحاسبة ⇒ ربط من جديد
        return WebTerminalStart(WebTerminalKind.needsPair, code: code, message: e.message);
      }
      return WebTerminalStart(WebTerminalKind.failed, message: e.message);
    } catch (e) {
      return const WebTerminalStart(WebTerminalKind.failed,
          message: 'تعذّر الاتصال بحاسبة المحل — تأكد أن البرنامج مفتوح عليها وأن الجهاز على شبكة المحل');
    }
    active = true;
    LanRuntime.client = conn;
    AppNetworkMode.current = LanSettings(
      mode: LanMode.client,
      host: _base.host,
      port: _port,
      serverName: '${info['name'] ?? ''}',
      clientName: name,
    );
    // حاسبة المحل هي من تتحقق من الأجهزة المتصلة بها
    LicenseService.gatedByLanServer = true;
    debugPrint('🌐 [WebTerminal] متصل بحاسبة المحل ${_base.host}:$_port');
    return WebTerminalStart(WebTerminalKind.connected, factory: createLanDatabaseFactory(conn));
  }

  /// ربط هذا المتصفح بالحاسبة برمز من شاشتها. يرمي رسالة مفهومة عند الفشل.
  static Future<void> pair(String code, String name) async {
    final c = code.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (c.length != 8) throw const WebPairException('الرمز 8 أحرف وأرقام — انسخه كما يظهر في شاشة الحاسبة');
    final http.Response r;
    try {
      r = await http
          .post(_url('/web/pair'),
              headers: {'Content-Type': 'application/json'}, body: jsonEncode({'code': c, 'name': name.trim()}))
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      throw const WebPairException('تعذّر الوصول إلى حاسبة المحل — تأكد أن الجهاز على شبكة المحل');
    }
    Map<String, dynamic>? m;
    try {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (d is Map<String, dynamic>) m = d;
    } catch (_) {}
    if (r.statusCode != 200 || m == null || '${m['token'] ?? ''}'.isEmpty) {
      throw WebPairException('${m?['error'] ?? 'رفضت الحاسبة الربط'}');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kToken, '${m['token']}');
    await prefs.setString(_kName, name.trim().isEmpty ? browserDeviceLabel() : name.trim());
  }

  @visibleForTesting
  static String normalizeCode(String code) => code.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
}

class WebPairException implements Exception {
  const WebPairException(this.message);
  final String message;
  @override
  String toString() => message;
}

// ───────────────────────── الشاشات ─────────────────────────

const _ink = Color(0xFF0F172A);
const _muted = Color(0xFF64748B);
const _brand = Color(0xFF0F3460);
const _accent = Color(0xFF2563EB);

Widget _shell(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'الناصر',
      locale: const Locale('ar'),
      theme: ThemeData(fontFamily: 'Cairo', colorSchemeSeed: _accent, useMaterial3: true),
      builder: (context, c) => Directionality(textDirection: TextDirection.rtl, child: c!),
      home: Scaffold(
        body: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF0F3460), Color(0xFF16213E)],
            ),
          ),
          child: SafeArea(child: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(20), child: child))),
        ),
      ),
    );

Widget _card({required Widget child}) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Container(
        padding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(24),
          boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 30, offset: Offset(0, 12))],
        ),
        child: child,
      ),
    );

/// 🔗 ربط المتصفح بحاسبة المحل (مرة واحدة).
class WebPairApp extends StatelessWidget {
  const WebPairApp({super.key, this.code = '', this.note = ''});
  final String code;
  final String note;
  @override
  Widget build(BuildContext context) => _shell(_PairCard(code: code, note: note));
}

class _PairCard extends StatefulWidget {
  const _PairCard({required this.code, required this.note});
  final String code;
  final String note;
  @override
  State<_PairCard> createState() => _PairCardState();
}

class _PairCardState extends State<_PairCard> {
  late final _code = TextEditingController(text: widget.code);
  late final _name = TextEditingController(text: browserDeviceLabel());
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // رمز في الرابط (من QR): يُربط مباشرة بلا كتابة
    if (WebTerminal.normalizeCode(widget.code).length == 8) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _pair());
    }
  }

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _pair() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await WebTerminal.pair(_code.text, _name.text);
      clearPairFromUrl();
      reloadPage();
    } on WebPairException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    }
  }

  InputDecoration _dec(String label, IconData icon) => InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon),
        filled: true,
        fillColor: const Color(0xFFF8FAFC),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: _accent, width: 1.5)),
      );

  @override
  Widget build(BuildContext context) {
    return _card(
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Center(
          child: Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [_brand, _accent]),
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Icon(Icons.phonelink_lock_rounded, color: Colors.white, size: 32),
          ),
        ),
        const SizedBox(height: 14),
        const Text('ربط هذا الجهاز بحاسبة المحل',
            textAlign: TextAlign.center, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: _ink)),
        const SizedBox(height: 6),
        const Text('في الحاسبة: إعداد الشبكة ← الآيفون والمتصفح ← «ربط جهاز»، ثم امسح الرمز بالكاميرا أو اكتبه هنا.',
            textAlign: TextAlign.center, style: TextStyle(color: _muted, height: 1.6)),
        if (widget.note.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(widget.note, textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFB45309), fontWeight: FontWeight.w600)),
        ],
        const SizedBox(height: 18),
        TextField(
          controller: _code,
          textAlign: TextAlign.center,
          textCapitalization: TextCapitalization.characters,
          autocorrect: false,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: 4),
          decoration: _dec('رمز الربط', Icons.key_rounded),
          onSubmitted: (_) => _pair(),
        ),
        const SizedBox(height: 12),
        TextField(controller: _name, decoration: _dec('اسم هذا الجهاز (مثلاً: آيفون جهاد)', Icons.badge_rounded)),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          child: _error == null
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!,
                      textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFDC2626), fontWeight: FontWeight.w700)),
                ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: 52,
          child: FilledButton.icon(
            onPressed: _busy ? null : _pair,
            style: FilledButton.styleFrom(
              backgroundColor: _accent,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                : const Icon(Icons.link_rounded),
            label: Text(_busy ? 'يربط…' : 'ربط', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
        ),
      ]),
    );
  }
}

/// تعذّر الاتصال بحاسبة المحل من المتصفح.
class WebTerminalErrorApp extends StatefulWidget {
  const WebTerminalErrorApp({super.key, required this.message});
  final String message;
  @override
  State<WebTerminalErrorApp> createState() => _WebTerminalErrorAppState();
}

class _WebTerminalErrorAppState extends State<WebTerminalErrorApp> {
  Timer? _t;
  int _left = 10;

  @override
  void initState() {
    super.initState();
    // 🔁 يعيد المحاولة وحده كل 10 ثوانٍ (الحاسبة قد تكون تُفتح الآن)
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_left <= 1) {
        reloadPage();
        return;
      }
      setState(() => _left--);
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _shell(_card(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.wifi_off_rounded, size: 52, color: Color(0xFFDC2626)),
          const SizedBox(height: 12),
          const Text('تعذّر الاتصال بحاسبة المحل',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900, color: _ink)),
          const SizedBox(height: 8),
          Text(widget.message, textAlign: TextAlign.center, style: const TextStyle(color: _muted, height: 1.6)),
          const SizedBox(height: 16),
          Text('إعادة المحاولة بعد $_left ثوانٍ…', style: const TextStyle(color: _muted, fontSize: 12.5)),
          const SizedBox(height: 10),
          FilledButton.icon(onPressed: reloadPage, icon: const Icon(Icons.refresh_rounded), label: const Text('أعد المحاولة الآن')),
        ]),
      ));
}
