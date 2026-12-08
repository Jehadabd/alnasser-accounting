// test/services/catch_up_index_test.dart
// ⏱️ التدارك عند كل تشغيل يقرأ الصفوف الناقصة فقط (فهرس جزئي بالشرط نفسه)،
// والنتيجة مطابقة لما كان: كل صف ناقص يُكمَل، والسليم لا يُلمس.

import 'package:alnaser/services/database/business/stock_ledger.dart';
import 'package:alnaser/services/database/core/catch_up_index.dart';
import 'package:alnaser/services/database/core/database_migrations.dart';
import 'package:alnaser/services/database_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Database db;

  setUp(() async {
    db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    await db.execute('CREATE TABLE customers (id INTEGER PRIMARY KEY, current_total_debt REAL, current_total_debt_cents INTEGER DEFAULT 0)');
    await db.execute('CREATE TABLE transactions (id INTEGER PRIMARY KEY, customer_id INTEGER, amount_changed REAL, amount_changed_cents INTEGER DEFAULT 0, '
        'balance_before_transaction REAL, balance_before_cents INTEGER DEFAULT 0, new_balance_after_transaction REAL, '
        'new_balance_after_cents INTEGER DEFAULT 0, sync_uuid TEXT, transaction_uuid TEXT)');
    await db.execute('CREATE TABLE invoices (id INTEGER PRIMARY KEY, total_amount REAL, total_amount_cents INTEGER DEFAULT 0, '
        'final_total REAL, final_total_cents INTEGER DEFAULT 0, discount REAL, discount_cents INTEGER DEFAULT 0, '
        'amount_paid_on_invoice REAL, amount_paid_cents INTEGER DEFAULT 0)');
    await db.execute('CREATE TABLE invoice_items (id INTEGER PRIMARY KEY, unit_price REAL, unit_price_cents INTEGER DEFAULT 0, '
        'cost_price REAL, cost_price_cents INTEGER DEFAULT 0, applied_price REAL, applied_price_cents INTEGER DEFAULT 0, '
        'item_total REAL, item_total_cents INTEGER DEFAULT 0, product_sync_uuid TEXT, product_id INTEGER, product_name TEXT)');
    await db.execute('CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT, sync_uuid TEXT, unit_price REAL, '
        'unit_price_cents INTEGER DEFAULT 0, cost_price REAL, cost_price_cents INTEGER DEFAULT 0)');
    await db.execute('CREATE TABLE suppliers (id INTEGER PRIMARY KEY, total_debt_iqd REAL, total_debt_iqd_cents INTEGER DEFAULT 0)');
  });
  tearDown(() => db.close());

  Future<String> plan(String sql) async =>
      (await db.rawQuery('EXPLAIN QUERY PLAN $sql')).map((r) => r['detail']).join(' / ');

  test('كل خطوة تدارك للفلس تقرأ فهرسها الجزئي لا الجدول كله', () async {
    for (final (table, set, where) in DatabaseMigrations.centsCatchUp) {
      expect(await CatchUpIndex.ensure(db, table, where), isTrue, reason: '$table: $where');
      final p = await plan('UPDATE $table SET $set WHERE $where');
      expect(p, contains(CatchUpIndex.nameFor(table, where)), reason: '$table WHERE $where ⇒ $p');
    }
  });

  test('النتيجة كما كانت: الناقص يُكمَل والسليم لا يُلمس', () async {
    await db.insert('invoice_items', {'id': 1, 'item_total': 1500.0, 'item_total_cents': 0}); // ناقص
    await db.insert('invoice_items', {'id': 2, 'item_total': 2000.0, 'item_total_cents': 200000}); // سليم
    await db.insert('transactions', {'id': 1, 'amount_changed': 0.0, 'balance_before_transaction': 0.0, 'new_balance_after_transaction': 0.0});
    await db.insert('transactions', {'id': 2, 'amount_changed': -250.5, 'balance_before_transaction': 1000.0, 'new_balance_after_transaction': 749.5});
    for (final (table, set, where) in DatabaseMigrations.centsCatchUp) {
      await CatchUpIndex.update(db, table, set, where);
    }
    final it = await db.query('invoice_items', orderBy: 'id');
    expect(it[0]['item_total_cents'], 150000);
    expect(it[1]['item_total_cents'], 200000);
    final tx = await db.query('transactions', orderBy: 'id');
    expect(tx[1]['amount_changed_cents'], -25050);
    expect(tx[1]['balance_before_cents'], 100000);
    expect(tx[1]['new_balance_after_cents'], 74950);
    expect(tx[0]['balance_before_cents'], 0, reason: 'رصيد صفر: فلسه صفر أصلاً');
    // صف رصيده صفر لم يعد في فهرس التدارك (لا يُعاد كتابته في كل تشغيل)
    final left = await db.rawQuery(
        'SELECT COUNT(*) AS n FROM transactions WHERE ${DatabaseMigrations.centsCatchUp[2].$3}');
    expect(left.first['n'], 0);
  });

  test('معرّف المادة في البنود القديمة وهوية المعاملات: عبر الفهرس الجزئي', () async {
    await CatchUpIndex.ensure(db, 'invoice_items', StockLedger.itemsMissingProductWhere);
    expect(await plan('UPDATE invoice_items SET product_sync_uuid = NULL WHERE ${StockLedger.itemsMissingProductWhere}'),
        contains(CatchUpIndex.nameFor('invoice_items', StockLedger.itemsMissingProductWhere)));
    await CatchUpIndex.ensure(db, 'transactions', DatabaseService.txLegacyUuidWhere);
    expect(await plan('SELECT id FROM transactions WHERE ${DatabaseService.txLegacyUuidWhere}'),
        contains(CatchUpIndex.nameFor('transactions', DatabaseService.txLegacyUuidWhere)));
    await CatchUpIndex.ensure(db, 'transactions', DatabaseService.txMissingUuidWhere);
    final p = await plan('SELECT t.id FROM transactions t CROSS JOIN customers c ON c.id = t.customer_id '
        "WHERE t.sync_uuid IS NULL OR t.sync_uuid = '' OR t.transaction_uuid IS NULL OR t.transaction_uuid = ''");
    expect(p, contains(CatchUpIndex.nameFor('transactions', DatabaseService.txMissingUuidWhere)));
  });
}
