// lib/services/database/core/log_archive.dart
//
// 🗄️ أرشيف السجلات — الطبقة الثانية من «سريع بعد 20 سنة».
//
// السجلات المحضة (لا تدخل في أي حساب مالي، تُقرأ للعرض فقط) تكبر أسرع من البيانات:
// سجل التدقيق المالي (financial_audit_log) والصندوق الأسود (fin_black_box). يبقى في
// القاعدة الحية ما هو من هذه السنة والسنة الماضية؛ الأقدم يُنقل إلى ملف مستقل بجانبها:
// debt_book_logs_archive.db. لا يُحذف أي سطر من الوجود.
//
// ما لا يُنقل أبداً (بيانات تدخل في الحساب أو تحميه): الفواتير وبنودها، المعاملات،
// القيود، أحداث التعديل (تُرحَّل بتاريخ التعديل)، اللقطات (تُبنى منها الكشوف)، وسجل
// القيود المحذوفة journal_history (سجل الدفتر غير القابل للمحو — يبقى مع الدفتر).
//
// الأمان:
//   • نسخ ثم تحقق ثم حذف: يُحذف من الحية فقط السطر الذي ثبت وجوده في الأرشيف
//     (المعرّف نفسه + الوقت نفسه). انقطاع الكهرباء في أي لحظة ⇒ السطر في الاثنين
//     (لا يضيع)، والتشغيل التالي يكمل بلا تكرار (فريد على المعرّف + الوقت).
//   • الكتابة في الأرشيف باتصال مستقل، والحذف من الحية دفعات صغيرة بينها مهلة:
//     الشاشات لا تنتظر. مرة كل 30 يوماً، بعد 3 دقائق من التشغيل، على الجهاز صاحب
//     القاعدة فقط (الطرفيات لا تملك قاعدة).
//   • القراءة (سجل الفاتورة، سجل النشاط، سجل التدقيق، الصندوق الأسود) تجمع الحية +
//     الأرشيف وتحذف المكرر — الشاشة ترى كل التاريخ كما كانت.
//   • النسخ الاحتياطي يضم الأرشيف حين يتغير، وعلى الأقل مرة كل 30 يوماً؛
//     والاستعادة تدمج أرشيف النسخة مع الموجود (اتحاد، لا استبدال).

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import 'database_config.dart';

class LogTable {
  const LogTable(this.name, this.timeCol, {this.extraIndex});
  final String name;
  final String timeCol;

  /// عمود يُبحث به في الأرشيف (غير الوقت).
  final String? extraIndex;
}

class LogArchive {
  LogArchive._();

  /// اسمه داخل حزمة النسخ الاحتياطي.
  static const fileName = 'debt_book_logs_archive.db';
  static const tables = <LogTable>[
    LogTable('financial_audit_log', 'created_at', extraIndex: 'entity_type, entity_id'),
    LogTable('fin_black_box', 'at', extraIndex: 'customer_id'),
  ];

  /// السنوات التي تبقى في القاعدة الحية (هذه + الماضية).
  static const keepYears = 2;
  static const _batch = 2000;
  static const _every = Duration(days: 30);
  static const _kLastRun = 'log_archive_last_run_ms';
  static const _kIncluded = 'log_archive_backup_fingerprint';
  static const _kIncludedAt = 'log_archive_backup_at_ms';

  static bool _running = false;
  static bool _scheduled = false;

  /// أول يوم يبقى في الحية: 1 كانون الثاني من السنة الماضية.
  static DateTime cutoffFor(DateTime now) => DateTime(now.year - (keepYears - 1), 1, 1);

  /// بجانب القاعدة وباسمها: debt_book.db ⇒ debt_book_logs_archive.db (والوضع التجريبي
  /// له أرشيفه، لا يختلط بالحقيقي).
  static Future<String?> path() async {
    if (kIsWeb) return null;
    final db = await DatabaseConfig.getDatabasePath();
    return p.join(p.dirname(db), '${p.basenameWithoutExtension(db)}_logs_archive.db');
  }

  // ─────────────────────────── النقل ───────────────────────────

  /// بعد [after] من التشغيل، إن مرّ 30 يوماً على آخر نقل. لا ينتظر شيئاً.
  static void schedule(Database main, {Duration after = const Duration(minutes: 3)}) {
    if (kIsWeb || _scheduled) return;
    _scheduled = true;
    Timer(after, () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final last = prefs.getInt(_kLastRun);
        final now = DateTime.now().millisecondsSinceEpoch;
        if (last != null && now - last < _every.inMilliseconds) return;
        final n = await moveOld(main);
        await prefs.setInt(_kLastRun, now);
        if (n > 0) debugPrint('🗄️ أرشيف السجلات: نُقل $n سطراً أقدم من ${cutoffFor(DateTime.now()).year}');
      } catch (e) {
        debugPrint('🗄️ أرشيف السجلات تعذّر (لا ضرر، يُعاد لاحقاً): $e');
      }
    });
  }

  static Future<Database> _openRw(String path) =>
      openDatabase(path, singleInstance: false, onConfigure: (d) async {
        try {
          await d.rawQuery('PRAGMA busy_timeout = 5000');
        } catch (_) {}
      });

  static Future<List<Map<String, Object?>>> _cols(DatabaseExecutor db, String table) =>
      db.rawQuery('PRAGMA table_info($table)');

  /// جدول الأرشيف: أعمدة الحية نفسها (عدا id) + orig_id + archived_on. عمود جديد في
  /// الحية يُضاف هنا تلقائياً.
  static Future<List<String>> _ensureArchiveTable(Database arch, DatabaseExecutor main, LogTable t) async {
    final mainCols = await _cols(main, t.name);
    if (mainCols.isEmpty) return const [];
    await arch.execute('CREATE TABLE IF NOT EXISTS ${t.name} ('
        'arch_id INTEGER PRIMARY KEY AUTOINCREMENT, orig_id INTEGER NOT NULL, archived_on TEXT)');
    final have = {for (final c in await _cols(arch, t.name)) '${c['name']}'};
    final names = <String>[];
    for (final c in mainCols) {
      final n = '${c['name']}';
      if (n == 'id') continue;
      names.add(n);
      if (!have.contains(n)) {
        final type = '${c['type'] ?? ''}'.trim();
        await arch.execute('ALTER TABLE ${t.name} ADD COLUMN "$n"${type.isEmpty ? '' : ' $type'}');
      }
    }
    await arch.execute('CREATE UNIQUE INDEX IF NOT EXISTS ux_${t.name}_orig ON ${t.name}(orig_id, ${t.timeCol})');
    await arch.execute('CREATE INDEX IF NOT EXISTS ix_${t.name}_time ON ${t.name}(${t.timeCol})');
    if (t.extraIndex != null) {
      await arch.execute('CREATE INDEX IF NOT EXISTS ix_${t.name}_k ON ${t.name}(${t.extraIndex})');
    }
    return names;
  }

  /// ينقل الأسطر الأقدم من [cutoffFor] إلى الأرشيف. يعيد عدد ما نُقل.
  /// [archivePath] للاختبار.
  static Future<int> moveOld(Database main, {DateTime? now, String? archivePath}) async {
    if (kIsWeb || _running) return 0;
    _running = true;
    final cutoff = cutoffFor(now ?? DateTime.now()).toIso8601String();
    final path = archivePath ?? await LogArchive.path();
    if (path == null) {
      _running = false;
      return 0;
    }
    Database? arch;
    var moved = 0;
    try {
      for (final t in tables) {
        final exists = (await main.rawQuery(
                "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [t.name]))
            .isNotEmpty;
        if (!exists) continue;
        final m = await main.rawQuery('SELECT MAX(id) AS m FROM ${t.name} WHERE ${t.timeCol} < ?', [cutoff]);
        final maxId = (m.first['m'] as num?)?.toInt();
        if (maxId == null) continue;
        arch ??= await _openRw(path);
        final cols = await _ensureArchiveTable(arch, main, t);
        if (cols.isEmpty) continue;
        var from = 0;
        while (true) {
          final rows = await main.query(t.name,
              where: 'id > ? AND id <= ? AND ${t.timeCol} < ?',
              whereArgs: [from, maxId, cutoff],
              orderBy: 'id',
              limit: _batch);
          if (rows.isEmpty) break;
          final stamp = DateTime.now().toIso8601String();
          // 1) نسخ (معاملة في الأرشيف)
          await arch.transaction((txn) async {
            final b = txn.batch();
            for (final r in rows) {
              b.insert(
                  t.name,
                  {
                    for (final c in cols) c: r[c],
                    'orig_id': r['id'],
                    'archived_on': stamp,
                  },
                  conflictAlgorithm: ConflictAlgorithm.ignore);
            }
            await b.commit(noResult: true);
          });
          // 2) تحقق: ما في الأرشيف فعلاً (المعرّف + الوقت)
          final ids = [for (final r in rows) (r['id'] as num).toInt()];
          final present = <String>{};
          for (var i = 0; i < ids.length; i += 500) {
            final part = ids.sublist(i, (i + 500).clamp(0, ids.length));
            final ph = List.filled(part.length, '?').join(',');
            for (final x in await arch.rawQuery(
                'SELECT orig_id, ${t.timeCol} AS tc FROM ${t.name} WHERE orig_id IN ($ph)', part)) {
              present.add('${x['orig_id']}|${x['tc']}');
            }
          }
          final ok = [
            for (final r in rows)
              if (present.contains('${r['id']}|${r[t.timeCol]}')) (r['id'] as num).toInt()
          ];
          // 3) حذف المتحقق منه فقط
          for (var i = 0; i < ok.length; i += 500) {
            final part = ok.sublist(i, (i + 500).clamp(0, ok.length));
            await main.delete(t.name,
                where: 'id IN (${List.filled(part.length, '?').join(',')})', whereArgs: part);
          }
          moved += ok.length;
          from = (rows.last['id'] as num).toInt();
          await Future<void>.delayed(const Duration(milliseconds: 15)); // الشاشات أولاً
        }
      }
    } finally {
      try {
        await arch?.close();
      } catch (_) {}
      _running = false;
    }
    return moved;
  }

  // ─────────────────────────── القراءة ───────────────────────────

  /// أسطر الأرشيف لجدول [table] بالشرط نفسه المستخدم على الحية. `id` = المعرّف
  /// الأصلي، فيُدمج مع الحية مباشرة. لا أرشيف ⇒ قائمة فارغة.
  static Future<List<Map<String, Object?>>> read(String table,
      {String? where, List<Object?>? whereArgs, String? orderBy, int? limit, String? archivePath}) async {
    if (kIsWeb) return const [];
    try {
      final path = archivePath ?? await LogArchive.path();
      if (path == null || !File(path).existsSync()) return const [];
      final db = await openDatabase(path, readOnly: true, singleInstance: false);
      try {
        final has = (await db.rawQuery(
                "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [table]))
            .isNotEmpty;
        if (!has) return const [];
        final rows = await db.query(table, where: where, whereArgs: whereArgs, orderBy: orderBy, limit: limit);
        return [
          for (final r in rows)
            {
              for (final e in r.entries)
                if (e.key != 'arch_id' && e.key != 'orig_id' && e.key != 'archived_on') e.key: e.value,
              'id': r['orig_id'],
              'archived': 1,
            }
        ];
      } finally {
        await db.close();
      }
    } catch (e) {
      debugPrint('🗄️ قراءة الأرشيف تعذّرت: $e');
      return const [];
    }
  }

  /// يدمج الحية + الأرشيف بلا تكرار (المعرّف + الوقت).
  static List<Map<String, Object?>> merge(
      List<Map<String, Object?>> live, List<Map<String, Object?>> archived, String timeCol) {
    if (archived.isEmpty) return live;
    final seen = <String>{for (final r in live) '${r['id']}|${r[timeCol]}'};
    return [
      ...live,
      for (final r in archived)
        if (seen.add('${r['id']}|${r[timeCol]}')) r,
    ];
  }

  // ─────────────────────────── النسخ الاحتياطي ───────────────────────────

  static Future<String?> _fingerprint(File f) async {
    final st = await f.stat();
    return '${st.size}:${st.modified.millisecondsSinceEpoch}';
  }

  /// محتوى الأرشيف إن وجب ضمّه للنسخة: تغيّر منذ آخر ضمّ، أو مرّ 30 يوماً. وإلا null.
  /// يُقرأ والنقل متوقف (لا نسخة نصف مكتوبة): أثناء النقل ⇒ null والنسخة التالية تضمّه.
  static Future<({File file, List<int> bytes})?> readForBackup() async {
    if (kIsWeb || _running) return null;
    final path = await LogArchive.path();
    if (path == null) return null;
    final f = File(path);
    if (!f.existsSync()) return null;
    final prefs = await SharedPreferences.getInstance();
    final fp = await _fingerprint(f);
    final at = prefs.getInt(_kIncludedAt) ?? 0;
    final stale = DateTime.now().millisecondsSinceEpoch - at > _every.inMilliseconds;
    if (!stale && prefs.getString(_kIncluded) == fp) return null;
    _running = true;
    try {
      return (file: f, bytes: await f.readAsBytes());
    } finally {
      _running = false;
    }
  }

  /// بعد بناء نسخة ضمّت الأرشيف.
  static Future<void> markIncluded(File f) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kIncluded, (await _fingerprint(f)) ?? '');
    await prefs.setInt(_kIncludedAt, DateTime.now().millisecondsSinceEpoch);
  }

  /// الاستعادة: أرشيف النسخة [bytes] يُدمج مع الأرشيف الموجود (اتحاد، لا استبدال).
  static Future<int> mergeFromBackup(List<int> bytes, {String? archivePath}) async {
    if (kIsWeb) return 0;
    final path = archivePath ?? await LogArchive.path();
    if (path == null) return 0;
    final tmp = File('$path.restore_${DateTime.now().millisecondsSinceEpoch}');
    await tmp.writeAsBytes(bytes, flush: true);
    Database? src;
    Database? dst;
    var n = 0;
    try {
      src = await openDatabase(tmp.path, readOnly: true, singleInstance: false);
      dst = await _openRw(path);
      for (final t in tables) {
        final has = (await src.rawQuery(
                "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [t.name]))
            .isNotEmpty;
        if (!has) continue;
        final srcCols = [for (final c in await _cols(src, t.name)) '${c['name']}'];
        await dst.execute('CREATE TABLE IF NOT EXISTS ${t.name} ('
            'arch_id INTEGER PRIMARY KEY AUTOINCREMENT, orig_id INTEGER NOT NULL, archived_on TEXT)');
        final have = {for (final c in await _cols(dst, t.name)) '${c['name']}'};
        for (final c in srcCols) {
          if (!have.contains(c)) await dst.execute('ALTER TABLE ${t.name} ADD COLUMN "$c"');
        }
        await dst.execute('CREATE UNIQUE INDEX IF NOT EXISTS ux_${t.name}_orig ON ${t.name}(orig_id, ${t.timeCol})');
        final copyCols = srcCols.where((c) => c != 'arch_id').toList();
        Future<int> rowsNow() async =>
            ((await dst!.rawQuery('SELECT COUNT(*) AS n FROM ${t.name}')).first['n'] as num).toInt();
        final before = await rowsNow();
        var last = 0;
        while (true) {
          final rows = await src.query(t.name, where: 'arch_id > ?', whereArgs: [last], orderBy: 'arch_id', limit: _batch);
          if (rows.isEmpty) break;
          await dst.transaction((txn) async {
            final b = txn.batch();
            for (final r in rows) {
              b.insert(t.name, {for (final c in copyCols) c: r[c]}, conflictAlgorithm: ConflictAlgorithm.ignore);
            }
            await b.commit(noResult: true);
          });
          last = (rows.last['arch_id'] as num).toInt();
        }
        n += await rowsNow() - before;
      }
    } finally {
      try {
        await src?.close();
      } catch (_) {}
      try {
        await dst?.close();
      } catch (_) {}
      try {
        await tmp.delete();
      } catch (_) {}
    }
    return n;
  }
}
