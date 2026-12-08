// lib/services/diagnostics/background_integrity.dart
//
// 🩺 فحص سلامة ملف القاعدة (PRAGMA quick_check) — في الخلفية، مرة في الأسبوع.
//
// كان يعمل عند كل تشغيل وقبل ظهور البرنامج: يقرأ الملف كله (500 ميغابايت بعد
// اختبار المئة ألف) فيتأخر الفتح ثوانيَ، ونتيجته كانت تُطبع للمطوّر فقط.
// الآن: بعد دقيقتين من التشغيل، على اتصال قراءة فقط منفصل في Isolate مستقل —
// لا يوقف الواجهة ولا ينتظر خلفه أي استعلام للبرنامج (القاعدة بوضع WAL تسمح
// بقارئ موازٍ). النتيجة تُكتب في سجل الأخطاء، والتلف يُنبَّه عليه هناك.
// القرار والإصلاح كما كانا: «طبيب قاعدة البيانات» و«الفحص العميق» عند الطلب.

import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:get_storage/get_storage.dart';
import 'package:sqlite3/sqlite3.dart' as s3;

import '../error_log.dart';

class BackgroundIntegrity {
  BackgroundIntegrity._();

  static const _key = 'integrity_last_check_ms';
  static const _every = Duration(days: 7);
  static bool _scheduled = false;

  /// يُستدعى مرة بعد فتح القاعدة. لا ينتظر شيئاً.
  static void schedule(String dbPath, {Duration after = const Duration(minutes: 2)}) {
    if (kIsWeb || _scheduled) return;
    _scheduled = true;
    Timer(after, () => unawaited(_runIfDue(dbPath)));
  }

  static Future<void> _runIfDue(String dbPath) async {
    try {
      final box = GetStorage();
      final last = box.read<int>(_key);
      final now = DateTime.now().millisecondsSinceEpoch;
      if (last != null && now - last < _every.inMilliseconds) return;
      final result = await Isolate.run(() => _check(dbPath));
      await box.write(_key, now);
      if (result == 'ok') {
        ErrorLog.note('🩺 فحص سلامة ملف القاعدة (أسبوعي، في الخلفية): سليم');
      } else {
        ErrorLog.note('🩺 تحذير: فحص سلامة ملف القاعدة وجد مشكلة: $result — '
            'افتح «طبيب قاعدة البيانات» وخذ نسخة احتياطية الآن.');
      }
      debugPrint('🩺 quick_check: $result');
    } catch (e) {
      debugPrint('🩺 تعذّر فحص السلامة في الخلفية: $e');
    }
  }

  /// داخل الـ Isolate: اتصال قراءة فقط مستقل.
  static String _check(String path) {
    final db = s3.sqlite3.open(path, mode: s3.OpenMode.readOnly);
    try {
      db.execute('PRAGMA busy_timeout = 5000');
      final rows = db.select('PRAGMA quick_check');
      final msgs = [for (final r in rows) '${r.values.first}'];
      return msgs.length == 1 && msgs.first == 'ok' ? 'ok' : msgs.take(5).join(' | ');
    } finally {
      db.dispose();
    }
  }
}
