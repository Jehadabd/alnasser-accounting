// test/services/log_archive_test.dart
// 🗄️ أرشيف السجلات: الأقدم من السنة الماضية يخرج من القاعدة الحية إلى ملف بجانبها،
// لا يضيع سطر في أي لحظة انقطاع، لا يتكرر، والقراءة ترى كل التاريخ.

import 'dart:io';

import 'package:alnaser/services/database/core/log_archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  late Directory dir;
  late Database main;
  late String arch;
  final now = DateTime(2026, 6, 1);

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('logarch_');
    arch = '${dir.path}${Platform.pathSeparator}arch.db';
    main = await openDatabase('${dir.path}${Platform.pathSeparator}main.db', singleInstance: false);
    await main.execute('''CREATE TABLE financial_audit_log (id INTEGER PRIMARY KEY AUTOINCREMENT,
        operation_type TEXT NOT NULL, entity_type TEXT NOT NULL, entity_id INTEGER NOT NULL,
        old_values TEXT, new_values TEXT, notes TEXT, created_at TEXT NOT NULL)''');
    await main.execute('''CREATE TABLE fin_black_box (id INTEGER PRIMARY KEY AUTOINCREMENT, at TEXT NOT NULL,
        kind TEXT NOT NULL, customer_id INTEGER, invoice_id INTEGER, tx_uuid TEXT, tx_type TEXT, tx_date TEXT,
        old_value REAL, new_value REAL, tx_sum REAL, note TEXT)''');
    // 2023 و 2024 قديمة (تُنقل)، 2025 و 2026 تبقى (السنة الماضية + هذه)
    // دفعة واحدة في معاملة (10,000 إدراج منفرد على القرص يتجاوز مهلة الاختبار في ويندوز)
    final batch = main.batch();
    for (final y in [2023, 2024, 2025, 2026]) {
      for (var k = 0; k < 2500; k++) {
        batch.insert('financial_audit_log', {
          'operation_type': 'invoice_create',
          'entity_type': 'invoice',
          'entity_id': y * 10000 + k,
          'new_values': '{"y":$y}',
          'created_at': DateTime(y, 3, 1).add(Duration(minutes: k)).toIso8601String(),
        });
      }
      batch.insert('fin_black_box', {
        'at': '$y-02-01T10:00:00',
        'kind': 'debt',
        'customer_id': 7,
        'old_value': 0.0,
        'new_value': y.toDouble(),
      });
    }
    await batch.commit(noResult: true);
  });
  tearDown(() async {
    await main.close();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<int> count(Database d, String t, [String where = '1=1']) async =>
      ((await d.rawQuery('SELECT COUNT(*) AS n FROM $t WHERE $where')).first['n'] as num).toInt();

  test('الأقدم من السنة الماضية يُنقل كاملاً، والحديث يبقى', () async {
    final n = await LogArchive.moveOld(main, now: now, archivePath: arch);
    expect(n, 5000 + 2);
    expect(await count(main, 'financial_audit_log'), 5000);
    expect(await count(main, 'financial_audit_log', "created_at < '2025-01-01'"), 0);
    expect(await count(main, 'fin_black_box'), 2);
    final a = await openDatabase(arch, readOnly: true, singleInstance: false);
    expect(await count(a, 'financial_audit_log'), 5000);
    expect(await count(a, 'fin_black_box'), 2);
    await a.close();
    // مرة ثانية: لا شيء جديد
    expect(await LogArchive.moveOld(main, now: now, archivePath: arch), 0);
  });

  test('القراءة ترى كل التاريخ (الحية + الأرشيف) بلا تكرار', () async {
    await LogArchive.moveOld(main, now: now, archivePath: arch);
    const w = "entity_type = 'invoice' AND entity_id = ?";
    final live = await main.query('financial_audit_log', where: w, whereArgs: [20230005]);
    expect(live, isEmpty);
    final old = await LogArchive.read('financial_audit_log', where: w, whereArgs: [20230005], archivePath: arch);
    expect(old.single['new_values'], '{"y":2023}');
    expect(old.single['id'], isNotNull, reason: 'المعرّف الأصلي');
    final bb = await LogArchive.read('fin_black_box',
        where: 'customer_id = ?', whereArgs: [7], orderBy: 'orig_id DESC', archivePath: arch);
    final liveBb = await main.query('fin_black_box', where: 'customer_id = ?', whereArgs: [7]);
    expect(LogArchive.merge(liveBb, bb, 'at').length, 4);
  });

  test('انقطاع بين النسخ والحذف: لا ضياع ولا تكرار', () async {
    await LogArchive.moveOld(main, now: now, archivePath: arch);
    // كأن الكهرباء انقطعت بعد النسخ وقبل الحذف: السطر عاد للحية بالمعرّف والوقت نفسيهما
    final a = await openDatabase(arch, readOnly: true, singleInstance: false);
    final one = (await a.query('financial_audit_log', limit: 1)).first;
    await a.close();
    await main.insert('financial_audit_log', {
      'id': one['orig_id'],
      'operation_type': one['operation_type'],
      'entity_type': one['entity_type'],
      'entity_id': one['entity_id'],
      'new_values': one['new_values'],
      'created_at': one['created_at'],
    });
    // القراءة المدمجة لا تكرّره
    final live = await main.query('financial_audit_log', where: 'id = ?', whereArgs: [one['orig_id']]);
    final old = await LogArchive.read('financial_audit_log', where: 'entity_id = ?', whereArgs: [one['entity_id']], archivePath: arch);
    expect(LogArchive.merge(live, old, 'created_at').length, 1);
    // النقل التالي يكمل: يُحذف من الحية ولا يتكرر في الأرشيف
    expect(await LogArchive.moveOld(main, now: now, archivePath: arch), 1);
    final b = await openDatabase(arch, readOnly: true, singleInstance: false);
    expect(await count(b, 'financial_audit_log'), 5000);
    await b.close();
  });

  test('معرّف أُعيد استعماله (بعد استعادة نسخة قديمة) بوقت مختلف: السطران محفوظان', () async {
    await LogArchive.moveOld(main, now: now, archivePath: arch);
    await main.insert('financial_audit_log', {
      'id': 1,
      'operation_type': 'x',
      'entity_type': 'invoice',
      'entity_id': 1,
      'created_at': '2024-12-31T23:00:00.000',
    });
    expect(await LogArchive.moveOld(main, now: now, archivePath: arch), 1);
    final a = await openDatabase(arch, readOnly: true, singleInstance: false);
    expect(await count(a, 'financial_audit_log', 'orig_id = 1'), 2);
    await a.close();
  });

  test('استعادة نسخة فيها أرشيف: اتحاد مع الموجود، لا استبدال', () async {
    await LogArchive.moveOld(main, now: now, archivePath: arch);
    final bytes = File(arch).readAsBytesSync();
    final other = '${dir.path}${Platform.pathSeparator}other.db';
    final o = await openDatabase(other, singleInstance: false);
    await o.execute('CREATE TABLE financial_audit_log (arch_id INTEGER PRIMARY KEY AUTOINCREMENT, '
        'orig_id INTEGER NOT NULL, archived_on TEXT, operation_type TEXT, entity_type TEXT, entity_id INTEGER, '
        'old_values TEXT, new_values TEXT, notes TEXT, created_at TEXT)');
    await o.execute('CREATE UNIQUE INDEX ux_financial_audit_log_orig ON financial_audit_log(orig_id, created_at)');
    await o.insert('financial_audit_log',
        {'orig_id': 999999, 'operation_type': 'old', 'entity_type': 'invoice', 'entity_id': 5, 'created_at': '2019-01-01'});
    await o.close();
    final added = await LogArchive.mergeFromBackup(bytes, archivePath: other);
    expect(added, 5002);
    final o2 = await openDatabase(other, readOnly: true, singleInstance: false);
    expect(await count(o2, 'financial_audit_log'), 5001);
    expect(await count(o2, 'fin_black_box'), 2);
    await o2.close();
    expect(await LogArchive.mergeFromBackup(bytes, archivePath: other), 0, reason: 'مرة ثانية: لا تكرار');
  });
}
