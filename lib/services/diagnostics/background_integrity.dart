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

import 'package:flutter/foundation.dart';
import 'package:get_storage/get_storage.dart';
import '../error_log.dart';
import 'integrity_check.dart'; // 🌐 مشروط: sqlite3 خارج بناء الويب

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
      final result = await quickCheckFile(dbPath);
      if (result == 'skipped') return;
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
}
