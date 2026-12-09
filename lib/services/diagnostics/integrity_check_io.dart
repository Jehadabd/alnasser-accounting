// lib/services/diagnostics/integrity_check_io.dart
// 🖥️ ويندوز/أندرويد: اتصال قراءة فقط مستقل داخل Isolate — لا يوقف الواجهة.

import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart' as s3;

Future<String> quickCheckFile(String path) => Isolate.run(() => _check(path));

String _check(String path) {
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
