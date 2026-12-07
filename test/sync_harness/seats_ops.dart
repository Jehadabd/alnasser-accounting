// test/sync_harness/seats_ops.dart
//
// 🖥️ أفعال «اختبار الشاشات» (seats_test.dart) داخل عزلة الجهاز — كلها كود التطبيق نفسه:
//   • رقم الشاشة (SeatService.seat) قبل أول قفل، وحجز اسم العميل كما تفعل شاشة الفاتورة
//     (InvoiceCustomerClaim: يُحجز عند كتابة الاسم، ويُتحقق منه قبل الحفظ، ويُحرَّر بعده).
//   • زر المخزون: سندات إدخال/إخراج/بضاعة أول المدة وإلغاؤها، المخازن والتحويل بينها،
//     التصنيع (نموذج + عملية)، الجرد الفعلي (جلسة → معدود → اعتماد).
//   • المحاسبة: صندوق جديد، حساب جديد في الشجرة، سعر صرف.
//   • فحوص الشاشات المتعددة: أرقام مستندات مكررة، أقفال متروكة، أرصدة سالبة.
// كل فعل يعيد نتيجته أو {'ok': false, 'err': ...} ولا يرمي.

import 'package:alnaser/accounting/ledger.dart';
import 'package:alnaser/accounting/posting_engine.dart';
import 'package:alnaser/services/invoice_edit_stock_docs.dart';
import 'package:alnaser/accounting/vouchers_service.dart';
import 'package:alnaser/erp/currency_service.dart';
import 'package:alnaser/erp/inventory/stock_docs_service.dart';
import 'package:alnaser/models/transaction.dart';
import 'package:alnaser/org/org_service.dart';
import 'package:alnaser/providers/app_provider.dart';
import 'package:alnaser/services/database/business/invoice_customer_claim.dart';
import 'package:alnaser/services/database_service.dart';
import 'package:alnaser/services/seat_service.dart';

double _d(Object? v) => (v as num?)?.toDouble() ?? 0.0;
int _i(Object? v) => (v as num).toInt();

/// حجوزات أسماء العملاء المفتوحة في هذه الشاشة: خانة ← حجز (كل خانة = شاشة فاتورة مفتوحة)
final Map<String, InvoiceCustomerClaim> _claims = {};

Future<Object?> seatOp(String op, Map<String, Object?> a) async {
  try {
    return await _seatOp(op, a);
  } catch (e) {
    return {'ok': false, 'err': '$e'.split('\n').first};
  }
}

Future<String> _prodName(int id) async {
  final db = await DatabaseService().database;
  final r = await db.query('products', columns: ['name'], where: 'id = ?', whereArgs: [id], limit: 1);
  return r.isEmpty ? '#$id' : '${r.first['name']}';
}

Future<Object?> _seatOp(String op, Map<String, Object?> a) async {
  switch (op) {
    case 'setSeat':
      // قبل أي قفل: معرّف الجهاز في الأقفال يُحسب مرة واحدة ويحمل رقم الشاشة (#sN)
      SeatService.seat = _i(a['seat']);
      SeatService.allowed = _i(a['allowed']);
      return {'ok': true, 'label': SeatService.label};

    case 'claim':
      // كتابة اسم العميل في شاشة فاتورة (أو التحقق منه قبل الحفظ): null = محجوز لهذه الشاشة
      final slot = a['slot'] as String;
      final c = _claims.putIfAbsent(slot, () => InvoiceCustomerClaim(DatabaseService().lockingService));
      final msg = await c.claim(a['name'] as String);
      return {'ok': true, 'msg': msg};

    case 'release':
      // حفظ الفاتورة أو إغلاق الشاشة
      final c = _claims.remove(a['slot'] as String);
      if (c != null) await c.release();
      return {'ok': true};

    case 'locks':
      // أقفال باقية في القاعدة (كل الشاشات متوقفة عند الفحص ⇒ يجب ألا يبقى قفل)
      final db = await DatabaseService().database;
      try {
        final r = await db.rawQuery(
            'SELECT resource_type AS t, resource_id AS id, locked_by_device_id AS who FROM resource_locks');
        return {'ok': true, 'n': r.length, 'rows': [for (final x in r.take(10)) '${x['t']} ${x['id']} @ ${x['who']}']};
      } catch (_) {
        return {'ok': true, 'n': 0, 'rows': const []};
      }

    case 'addTxAt':
      // معاملة يدوية بتاريخ محدد عبر مسار التطبيق نفسه (كوصل قبض بتاريخ سابق)
      final db = await DatabaseService().database;
      final cu = await db.query('customers', columns: ['id'], where: 'sync_uuid = ?', whereArgs: [a['cust']], limit: 1);
      if (cu.isEmpty) return {'ok': false, 'err': 'العميل غير موجود'};
      final amount = _d(a['amount']);
      await AppProvider().addTransaction(DebtTransaction(
        customerId: cu.first['id'] as int,
        amountChanged: amount,
        transactionType: amount >= 0 ? 'manual_debt' : 'manual_payment',
        transactionNote: a['note'] as String?,
        transactionDate: DateTime.parse(a['date'] as String),
      ));
      return {'ok': true};

    // ───────────────────────── زر المخزون ─────────────────────────
    case 'stockDoc':
      final lines = <StockDocLine>[];
      for (final l in (a['lines'] as List).cast<Map>()) {
        final pid = _i(l['prod']);
        lines.add(StockDocLine(productId: pid, name: await _prodName(pid), baseQty: _d(l['qty']), unitCost: _d(l['cost'])));
      }
      final id = await StockDocsService().create(
        docType: a['type'] as String,
        date: DateTime.now(),
        warehouseId: (a['wh'] as num?)?.toInt(),
        reason: 'اختبار الشاشات',
        lines: lines,
        adjustAvgCost: a['adjust'] == true,
      );
      return {'ok': true, 'id': id};

    case 'stockDocVoid':
      await StockDocsService().voidDoc(_i(a['id']), reason: 'اختبار', adjustAvgCost: a['adjust'] == true);
      return {'ok': true};

    case 'whSave':
      return {'ok': true, 'id': await OrgService().saveWarehouse(name: a['name'] as String)};

    case 'whQty':
      final rows = await OrgService().warehouseStock(_i(a['wh']));
      return {'ok': true, 'qty': {for (final r in rows) '${r['id']}': _d(r['qty'])}};

    case 'transfer':
      final id = await OrgService().createTransfer(
        fromWarehouseId: _i(a['from']),
        toWarehouseId: _i(a['to']),
        lines: [for (final l in (a['lines'] as List).cast<Map>()) TransferLine(_i(l['prod']), _d(l['qty']))],
        notes: 'اختبار الشاشات',
      );
      return {'ok': true, 'id': id};

    case 'mfgModel':
      final id = await StockDocsService().saveModel(
        name: a['name'] as String,
        productId: _i(a['prod']),
        outputQty: 1,
        components: [
          for (final c in (a['comps'] as List).cast<Map>()) {'product_id': _i(c['prod']), 'qty': _d(c['qty']), 'is_essential': 1}
        ],
        expenses: const [],
      );
      return {'ok': true, 'id': id};

    case 'produce':
      final id = await StockDocsService().produce(modelId: _i(a['model']), qty: _d(a['qty']), date: DateTime.now());
      return {'ok': true, 'id': id};

    case 'countCreate':
      return {'ok': true, 'id': await StockDocsService().createCount(warehouseId: (a['wh'] as num?)?.toInt())};

    case 'countItems':
      final rows = await StockDocsService().countItems(_i(a['id']));
      return {
        'ok': true,
        'items': [
          for (final r in rows) {'id': r['id'], 'prod': r['product_id'], 'system': _d(r['system_qty'])}
        ]
      };

    case 'countSet':
      await StockDocsService().setCounted(_i(a['item']), _d(a['qty']));
      return {'ok': true};

    case 'countApprove':
      return {'ok': true, 'doc': await StockDocsService().approveCount(_i(a['id']))};

    // ───────────────────────── المحاسبة ─────────────────────────
    case 'boxCreate':
      return {'ok': true, 'id': await VouchersService().createCashBox(a['name'] as String)};

    case 'accountAdd':
      // حساب فرعي جديد تحت أب حساب موجود (الشجرة): الرمز يقترحه التطبيق كما في الشاشة
      final db = await DatabaseService().database;
      final child = await db.query('accounts', columns: ['parent_id'], where: 'id = ?', whereArgs: [_i(a['sibling'])], limit: 1);
      final parentId = (child.first['parent_id'] as num).toInt();
      final parent = await Ledger().accountById(parentId);
      if (parent == null) return {'ok': false, 'err': 'الأب غير موجود'};
      final code = await Ledger().suggestChildCode(parent);
      final id = await Ledger().createAccount(code: code, name: a['name'] as String, parentId: parentId);
      return {'ok': true, 'id': id, 'code': code};

    case 'rateSet':
      await CurrencyService().setRate(a['code'] as String, _d(a['rate']), DateTime.now());
      return {'ok': true};

    // ───────────────────────── فحوص الشاشات المتعددة ─────────────────────────
    case 'dupNumbers':
      // كل شاشة تولّد رقم المستند (MAX + 1): تحت التزاحم يجب ألا يتكرر رقم أبداً
      final db = await DatabaseService().database;
      final out = <String>[];
      Future<void> dup(String what, String sql) async {
        try {
          final r = await db.rawQuery(sql);
          for (final x in r.take(5)) {
            out.add('$what مكرر: ${x['k']} (${x['n']} مرات)');
          }
        } catch (e) {
          out.add('تعذّر فحص $what: ${'$e'.split('\n').first}');
        }
      }

      await dup('رقم فاتورة بيع',
          'SELECT invoice_number AS k, COUNT(*) AS n FROM invoices WHERE COALESCE(is_deleted, 0) = 0 GROUP BY invoice_number HAVING n > 1');
      await dup('رقم سند', 'SELECT voucher_type || \' \' || voucher_number AS k, COUNT(*) AS n FROM vouchers GROUP BY voucher_type, voucher_number HAVING n > 1');
      await dup('رقم مستند مخزني', 'SELECT doc_type || \' \' || doc_no AS k, COUNT(*) AS n FROM stock_docs GROUP BY doc_type, doc_no HAVING n > 1');
      await dup('رقم تحويل مخزني', 'SELECT transfer_number AS k, COUNT(*) AS n FROM stock_transfers GROUP BY transfer_number HAVING n > 1');
      await dup('رقم جلسة جرد', 'SELECT count_no AS k, COUNT(*) AS n FROM stock_counts GROUP BY count_no HAVING n > 1');
      // قيد رقم 0 بلا أسطر = بصمة فاتورة آجلة بلا نقد ولا كلفة (posting_engine): ليس رقماً
      await dup('رقم قيد', '''
          SELECT entry_number AS k, COUNT(*) AS n FROM journal_entries e
          WHERE NOT (e.entry_number = 0 AND NOT EXISTS (SELECT 1 FROM journal_lines l WHERE l.entry_id = e.id))
          GROUP BY entry_number HAVING n > 1''');
      await dup('معرّف حركة مخزون',
          'SELECT movement_uuid AS k, COUNT(*) AS n FROM stock_movements GROUP BY movement_uuid HAVING n > 1');
      await dup('اسم عميل', '''
          SELECT LOWER(REPLACE(REPLACE(name, ' ', ''), char(9), '')) AS k, COUNT(*) AS n FROM customers
          WHERE COALESCE(is_deleted, 0) = 0 GROUP BY k HAVING n > 1''');
      return {'ok': true, 'problems': out};

    case 'cmpState':
      // ⚖️ مقارنة القلم بالمرتجع (edit_vs_return_test): بعد ترحيل الدفتر — المخزون والمتوسط
      //    وحساب المخزون وكلفة المبيعات والمبيعات والصناديق ودين العميل وكلفة أسطر الفاتورة
      final db = await DatabaseService().database;
      await PostingEngine().syncAll();
      Future<double> acc(String key) async {
        final id = await Ledger.systemAccountId(db, key);
        final r = await db.rawQuery(
            'SELECT COALESCE(SUM(debit), 0) - COALESCE(SUM(credit), 0) AS b FROM journal_lines WHERE account_id = ?', [id]);
        return _d(r.first['b']);
      }
      final pr = (await db.query('products', columns: ['stock_quantity', 'cost_price'], where: 'id = ?', whereArgs: [_i(a['prod'])])).first;
      final cu = (await db.query('customers', columns: ['current_total_debt'], where: 'sync_uuid = ?', whereArgs: [a['cust']])).first;
      final cash = await db.rawQuery('''
          SELECT COALESCE(SUM(debit), 0) - COALESCE(SUM(credit), 0) AS b FROM journal_lines
          WHERE account_id IN (SELECT account_id FROM cash_boxes WHERE account_id IS NOT NULL)''');
      final lines = await db.rawQuery('''
          SELECT ii.quantity_individual AS q, ii.actual_cost_price AS c FROM invoice_items ii
          JOIN invoices i ON i.id = ii.invoice_id WHERE i.invoice_uuid = ?''', [a['inv']]);
      final stock = _d(pr['stock_quantity']), avg = _d(pr['cost_price']);
      return {
        'ok': true,
        'stock': stock,
        'avg': avg,
        'stockValue': stock * avg,
        'inventory': await acc('inventory'),
        'cogs': await acc('cogs'),
        'sales': -(await acc('sales')),
        'salesReturns': await acc('sales_returns'),
        'cash': _d(cash.first['b']),
        'debt': _d(cu['current_total_debt']),
        'invLines': [for (final l in lines) '${_d(l['q'])}×${_d(l['c'])}'],
      };

    case 'editDocs':
      // 📄 مستندات التعديل بالقلم لفاتورة (InvoiceEditStockDocs)
      final db = await DatabaseService().database;
      final inv = await db.query('invoices', columns: ['id'], where: 'invoice_uuid = ?', whereArgs: [a['inv']], limit: 1);
      if (inv.isEmpty) return {'ok': false, 'err': 'الفاتورة غير موجودة'};
      final docs = await InvoiceEditStockDocs.forInvoice(db, inv.first['id'] as int);
      return {
        'ok': true,
        'docs': [
          for (final d in docs)
            {
              'kind': d['kind'],
              'no': d['doc_no'],
              'qty': _d(d['qty_total']),
              'cost': _d(d['cost_value']),
              'sale': _d(d['sale_value']),
              'lines': (d['lines'] as List).length,
            }
        ],
      };

    case 'negCustomers':
      final db = await DatabaseService().database;
      final r = await db.rawQuery(
          'SELECT name, current_total_debt AS d FROM customers WHERE COALESCE(is_deleted, 0) = 0 AND current_total_debt < -0.5');
      return {'ok': true, 'rows': [for (final x in r.take(10)) '${x['name']}: ${x['d']}'], 'n': r.length};
  }
  throw StateError('unknown seat op $op');
}
