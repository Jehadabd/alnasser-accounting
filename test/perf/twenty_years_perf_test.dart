// test/perf/twenty_years_perf_test.dart
//
// ⏱️ حارس السرعة: «محل 20 سنة» (≈438 ألف فاتورة، 1.5 مليون بند، 2.1 مليون سطر قيد،
// 876 ألف سطر تدقيق) يُفتح بكود البرنامج نفسه (DatabaseService)، وتُقاس العمليات
// اليومية بكود البرنامج نفسه، مع تسجيل كل استعلام SQL وزمنه وخطة تنفيذه.
//
// يفشل إن تجاوزت عملية حدّها، أو إن نفّذ التشغيل أو عملية يومية استعلاماً واحداً
// أبطأ من 150ms — ويطبع الاستعلام وخطته (SCAN = مرور على الجدول كله).
//
// القاعدة: test_results/perf/big20.db (يولّدها tool/perf/gen_big_shop.py). تُنسخ
// إلى مجلد مؤقت قبل الاختبار، فالأصل لا يتغير.
// التشغيل: .\claude_perf_20y.bat   أو   flutter test test\perf\twenty_years_perf_test.dart

import 'dart:io';

import 'package:alnaser/services/database/business/financial_deep_check.dart';
import 'package:alnaser/services/database_service.dart';
import 'package:alnaser/services/debt_reminders.dart';
import 'package:alnaser/services/database/core/log_archive.dart';
import 'package:alnaser/services/due_alerts.dart';
import 'package:alnaser/services/supplier_report_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common/src/mixin/factory.dart' show buildDatabaseFactory;
import 'package:sqflite_common/src/mixin/import_mixin.dart' show SqfliteInvokeHandler;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../sync_harness/fake_platforms.dart' show FakePathProvider;

/// حدود زمنية (ملّي ثانية). القاعدة: لا شيء يتكرر يمرّ على التاريخ كله.
const _budgets = <String, int>{
  'فتح القاعدة (تشغيل عادي)': 1500,
  'تعديل الفواتير: الصفحة الأولى': 150,
  'تعديل الفواتير: بحث برقم كامل': 200,
  'تعديل الفواتير: بحث بجزء من الرقم': 250,
  'تعديل الفواتير: بحث باسم الزبون': 300,
  'تعديل الفواتير: تسويات الصفحة': 100,
  'سجل الديون: الصفحة الأولى': 200,
  'سجل الديون: بحث بالاسم': 200,
  'كشف زبون: معاملاته': 150,
  'لقطات فاتورة (سجلها)': 100,
  'بحث المواد': 150,
  'مطالبات اليوم': 500,
  'تنبيهات الاستحقاق': 500,
  'الفحص العميق السريع (بلا تغيير)': 1500,
  'تقرير مورد (كل المدة)': 4000,
  'سجل تدقيق فاتورة قديمة (من الأرشيف)': 300,
};

/// استعلام واحد أبطأ من هذا في التشغيل أو العمليات اليومية = فشل.
const _slowStatementMs = 150;

class _Stmt {
  _Stmt(this.op, this.sql, this.args, this.ms);
  final String op;
  final String sql;
  final List<Object?> args;
  final double ms;
}

void main() {
  final src = File('test_results${Platform.pathSeparator}perf${Platform.pathSeparator}big20.db');

  test('محل 20 سنة: التشغيل والعمليات اليومية ضمن حدودها', () async {
    if (!src.existsSync()) {
      markTestSkipped('لا توجد test_results/perf/big20.db — شغّل .\\claude_perf_20y.bat');
      return;
    }
    final dir = Directory.systemTemp.createTempSync('perf20_');
    final dbPath = '${dir.path}${Platform.pathSeparator}debt_book.db';
    src.copySync(dbPath);

    sqfliteFfiInit();
    final ffi = databaseFactoryFfi as SqfliteInvokeHandler;
    final stmts = <_Stmt>[];
    var op = 'فتح القاعدة (أول مرة)';
    databaseFactory = buildDatabaseFactory(
      tag: 'perf20',
      invokeMethod: (String method, [Object? arguments]) async {
        final w = Stopwatch()..start();
        try {
          return await ffi.invokeMethod(method, arguments);
        } finally {
          final ms = w.elapsedMicroseconds / 1000.0;
          if (arguments is Map && arguments['sql'] is String) {
            stmts.add(_Stmt(op, arguments['sql'] as String,
                (arguments['arguments'] as List?)?.cast<Object?>() ?? const [], ms));
          } else if (method == 'batch' && arguments is Map) {
            stmts.add(_Stmt(op, '[batch ${(arguments['operations'] as List?)?.length ?? 0}]', const [], ms));
          }
        }
      },
    );
    PathProviderPlatform.instance = FakePathProvider(dir.path);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});

    final results = <String, int>{};
    Future<T> measure<T>(String name, Future<T> Function() f) async {
      op = name;
      final w = Stopwatch()..start();
      final r = await f();
      results[name] = w.elapsedMilliseconds;
      return r;
    }

    final svc = DatabaseService();
    await measure('فتح القاعدة (أول مرة)', () => svc.database); // ترقيات لمرة واحدة
    await svc.closeForReopen();
    final db = await measure('فتح القاعدة (تشغيل عادي)', () => svc.database);

    final page = await measure('تعديل الفواتير: الصفحة الأولى', () => svc.getInvoicesPaginated(limit: 50, offset: 0));
    final someNo = (await db.rawQuery(
            'SELECT invoice_number FROM invoices WHERE invoice_number IS NOT NULL ORDER BY id LIMIT 1 OFFSET 200000'))
        .first['invoice_number'] as String;
    final exact = await measure(
        'تعديل الفواتير: بحث برقم كامل', () => svc.getInvoicesPaginated(limit: 50, offset: 0, searchId: someNo));
    expect(exact.first.invoiceNumber, someNo, reason: 'الرقم المطابق تماماً أول نتيجة');
    await measure('تعديل الفواتير: بحث بجزء من الرقم',
        () => svc.getInvoicesPaginated(limit: 50, offset: 0, searchId: someNo.substring(0, someNo.length - 1)));
    await measure(
        'تعديل الفواتير: بحث باسم الزبون', () => svc.getInvoicesPaginated(limit: 50, offset: 0, searchName: 'زبون 1234'));
    await measure('تعديل الفواتير: تسويات الصفحة',
        () => svc.getInvoiceAdjustmentsMapForIds([for (final i in page) i.id!]));
    await measure('سجل الديون: الصفحة الأولى',
        () => svc.getCustomersForDebtRegisterPaginated(limit: 50, offset: 0, orderBy: 'current_total_debt DESC'));
    await measure('سجل الديون: بحث بالاسم',
        () => svc.getCustomersForDebtRegisterPaginated(limit: 50, offset: 0, searchQuery: 'زبون 777'));
    final busy = (await db.rawQuery(
            'SELECT customer_id AS c FROM transactions GROUP BY customer_id ORDER BY COUNT(*) DESC LIMIT 1'))
        .first['c'] as int;
    await measure('كشف زبون: معاملاته', () => svc.getCustomerTransactions(busy));
    await measure('لقطات فاتورة (سجلها)', () => svc.getInvoiceSnapshots(page.first.id!));
    await measure('بحث المواد', () => svc.searchProducts('مادة 123'));
    await measure('مطالبات اليوم', () => DebtReminders.dueToday());
    await measure('تنبيهات الاستحقاق', () => DueAlerts.load());
    await measure('الفحص العميق (الأول: كامل)', () => FinancialDeepCheck.runTracked(db));
    await measure('الفحص العميق السريع (بلا تغيير)', () => FinancialDeepCheck.runTracked(db));
    await measure('تقرير مورد (كل المدة)', () => SupplierReportService(db).build(1, to: DateTime.now()));
    // 🗄️ أول نقل لأرشيف السجلات على قاعدة 20 سنة (مرة واحدة، في الخلفية في البرنامج)
    final movedLogs = await measure('أرشيف السجلات: أول نقل (مرة واحدة، خلفية)', () => LogArchive.moveOld(db));
    await measure('سجل تدقيق فاتورة قديمة (من الأرشيف)', () => svc.getAuditLogForEntity('invoice', 1000));

    // ─── التقرير ───
    final b = StringBuffer('\n⏱️ محل 20 سنة — ${dir.path}\n');
    final over = <String>[];
    for (final e in results.entries) {
      final lim = _budgets[e.key];
      final bad = lim != null && e.value > lim;
      if (bad) over.add('${e.key}: ${e.value}ms > $lim');
      b.writeln('${bad ? '❌' : (lim == null ? 'ℹ️' : '✅')} ${e.key}: ${e.value}ms${lim != null ? ' (الحد $lim)' : ''}');
    }
    final hot = stmts.where((s) => s.op != 'فتح القاعدة (أول مرة)' && !s.op.startsWith('الفحص العميق (الأول')).toList();
    final slow = hot
        .where((s) => s.ms >= _slowStatementMs && !s.op.startsWith('تقرير مورد') && !s.op.startsWith('أرشيف السجلات'))
        .toList()
      ..sort((a, c) => c.ms.compareTo(a.ms));
    final all = [...stmts]..sort((a, c) => c.ms.compareTo(a.ms));
    b.writeln('\nأبطأ 15 استعلاماً (كل العمليات):');
    for (final s in all.take(15)) {
      b.writeln('  ${s.ms.toStringAsFixed(0).padLeft(6)}ms [${s.op}] ${_short(s.sql)}');
      b.writeln('         الخطة: ${await _plan(db, s)}');
    }
    b.writeln('\nالتشغيل: ${stmts.where((s) => s.op == 'فتح القاعدة (تشغيل عادي)').length} استعلاماً، '
        'مجموعها ${stmts.where((s) => s.op == 'فتح القاعدة (تشغيل عادي)').fold(0.0, (a, s) => a + s.ms).toStringAsFixed(0)}ms');
    b.writeln('أرشيف السجلات: نُقل $movedLogs سطراً إلى ملف الأرشيف');
    // ignore: avoid_print
    print(b);
    File('test_results${Platform.pathSeparator}perf${Platform.pathSeparator}last_report.txt')
        .writeAsStringSync(b.toString());

    expect(over, isEmpty, reason: 'عمليات تجاوزت حدودها:\n${over.join('\n')}');
    expect(slow.map((s) => '${s.ms.toStringAsFixed(0)}ms [${s.op}] ${_short(s.sql)}').toList(), isEmpty,
        reason: 'استعلامات أبطأ من ${_slowStatementMs}ms في التشغيل/العمليات اليومية (انظر الخطة في التقرير)');

    await svc.closeForReopen();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  }, timeout: const Timeout(Duration(minutes: 30)));
}

String _short(String sql) {
  final one = sql.replaceAll(RegExp(r'\s+'), ' ').trim();
  return one.length > 160 ? '${one.substring(0, 160)}…' : one;
}

Future<String> _plan(Database db, _Stmt s) async {
  if (s.sql.startsWith('[batch') || RegExp(r'^\s*(PRAGMA|CREATE|DROP|ALTER|BEGIN|COMMIT|ROLLBACK|ATTACH|DETACH)',
          caseSensitive: false)
      .hasMatch(s.sql)) {
    return '—';
  }
  try {
    final r = await db.rawQuery('EXPLAIN QUERY PLAN ${s.sql}', s.args);
    return r.map((x) => x['detail']).join(' / ');
  } catch (e) {
    return '(تعذّر: $e)';
  }
}
