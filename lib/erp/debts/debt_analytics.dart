// lib/erp/debts/debt_analytics.dart
//
// 📈 تحليلات الديون (للقراءة فقط — لا تغيّر أي رصيد):
//   • أعمار الديون: توزيع رصيد كل عميل/مورد على فترات حسب عمر الدين،
//     بطريقة «الأقدم يُسدَّد أولاً» (FIFO) كما يفعل الإداري.
//   • الفواتير غير المسددة: الجزء المتبقي من كل فاتورة آجلة بنفس الطريقة.
//   • نسب التحصيل: ما حُصّل من المستحق خلال فترة.
//
// الضمان: مجموع فترات كل عميل = رصيده بالضبط (يُفحص في الكود).

import 'package:flutter/foundation.dart' show visibleForTesting;
import '../../accounting/ledger.dart';
import '../erp_common.dart';

class _OpenDebit {
  _OpenDebit(this.date, this.amount, this.invoiceId);
  final DateTime date;
  double amount;
  final int? invoiceId;
}

class AgingRow {
  AgingRow({
    required this.partyId,
    required this.name,
    required this.phone,
    required this.balance,
    required this.buckets,
    required this.credit,
    this.oldestDate,
  });
  final int partyId;
  final String name;
  final String? phone;
  final double balance;

  /// مبالغ كل فترة (الأحدث أولاً).
  final List<double> buckets;

  /// رصيد دائن (دفعة مقدمة) إن وُجد.
  final double credit;
  final DateTime? oldestDate;
}

class OpenInvoice {
  OpenInvoice({
    required this.invoiceId,
    required this.customerId,
    required this.customerName,
    required this.date,
    required this.debtAmount,
    required this.remaining,
    this.invoiceNumber,
  });
  final int invoiceId;

  /// الرقم المطبوع على الفاتورة (المعرّف الداخلي إن لم يوجد).
  final String? invoiceNumber;
  String get label => (invoiceNumber ?? '').trim().isEmpty ? '#$invoiceId' : invoiceNumber!.trim();
  final int customerId;
  final String customerName;
  final DateTime date;
  final double debtAmount;
  final double remaining;
  int get ageDays => DateTime.now().difference(date).inDays;
}

/// تصنيف حركة دين عميل لأغراض «نسبة التحصيل».
enum CollectionMove { charge, collect, bounce, other }

class CollectionRow {
  CollectionRow({
    required this.customerId,
    required this.name,
    required this.opening,
    required this.charged,
    required this.collected,
    required this.other,
    required this.closing,
  });
  final int customerId;
  final String name;
  final double opening;

  /// ما استُحق خلال الفترة (فواتير آجلة/ديون يدوية).
  final double charged;

  /// المحصّل فعلاً: تسديدات نقد/شيك وتحويل آجل إلى نقد (صافية من الشيكات الراجعة).
  final double collected;

  /// تخفيضات ليست تحصيلاً: خصم، مرتجع، تعديل فاتورة، تسوية.
  final double other;
  final double closing;

  /// أساس النسبة = الرصيد المدين أول الفترة + المستحق − التخفيضات غير النقدية.
  double get base {
    final b = (opening > 0 ? opening : 0.0) + charged - other;
    return b > kMoneyEpsilon ? b : 0;
  }

  /// نسبة التحصيل %، أو null حين لا يوجد ما يُحصَّل.
  double? get ratio => base <= 0 ? null : collected / base * 100;
}

class _FifoResult {
  _FifoResult(this.open, this.creditPool);
  final List<_OpenDebit> open;
  final double creditPool;
}

class DebtAnalytics {
  /// FIFO على حركات طرف واحد مرتبة زمنياً.
  static _FifoResult _fifo(List<Map<String, Object?>> txs, {String amountKey = 'amount_changed'}) {
    final queue = <_OpenDebit>[];
    var pool = 0.0;
    for (final t in txs) {
      var amt = d0(t[amountKey]);
      final date = parseDate(t['transaction_date']);
      if (amt > 0) {
        if (pool > 0) {
          final use = amt < pool ? amt : pool;
          pool -= use;
          amt -= use;
        }
        if (amt > kMoneyEpsilon) queue.add(_OpenDebit(date, amt, t['invoice_id'] as int?));
      } else if (amt < 0) {
        var pay = -amt;
        while (pay > kMoneyEpsilon && queue.isNotEmpty) {
          final head = queue.first;
          if (head.amount <= pay + 1e-9) {
            pay -= head.amount;
            queue.removeAt(0);
          } else {
            head.amount -= pay;
            pay = 0;
          }
        }
        if (pay > kMoneyEpsilon) pool += pay;
      }
    }
    return _FifoResult(queue, pool);
  }

  /// 🧾 مثل [_fifo] لكن الحركة السالبة المربوطة بفاتورة (تعديل فاتورة بالتخفيض، مرتجع منها…)
  /// تُطبَّق على تلك الفاتورة نفسها أولاً، وما زاد يذهب للأقدم — كمطابقة الفواتير في أنظمة ERP.
  /// كانت تُخصم من أقدم فاتورة فيظهر المتبقي على فاتورة غير التي خُفِّضت. المجموع لا يتغير.
  static _FifoResult _fifoByInvoice(List<Map<String, Object?>> txs) {
    final queue = <_OpenDebit>[];
    var pool = 0.0;
    for (final t in txs) {
      var amt = d0(t['amount_changed']);
      final inv = t['invoice_id'] as int?;
      if (amt > 0) {
        if (pool > 0) {
          final use = amt < pool ? amt : pool;
          pool -= use;
          amt -= use;
        }
        if (amt > kMoneyEpsilon) queue.add(_OpenDebit(parseDate(t['transaction_date']), amt, inv));
        continue;
      }
      if (amt >= 0) continue;
      var pay = -amt;
      if (inv != null) {
        for (final d in queue.where((d) => d.invoiceId == inv).toList()) {
          if (pay <= kMoneyEpsilon) break;
          if (d.amount <= pay + 1e-9) {
            pay -= d.amount;
            queue.remove(d);
          } else {
            d.amount -= pay;
            pay = 0;
          }
        }
      }
      while (pay > kMoneyEpsilon && queue.isNotEmpty) {
        final head = queue.first;
        if (head.amount <= pay + 1e-9) {
          pay -= head.amount;
          queue.removeAt(0);
        } else {
          head.amount -= pay;
          pay = 0;
        }
      }
      if (pay > kMoneyEpsilon) pool += pay;
    }
    return _FifoResult(queue, pool);
  }

  /// للاختبار: المتبقي لكل فاتورة بعد المطابقة.
  @visibleForTesting
  static Map<int, double> openByInvoiceForTest(List<Map<String, Object?>> txs) {
    final out = <int, double>{};
    for (final d in _fifoByInvoice(txs).open) {
      if (d.invoiceId != null) out[d.invoiceId!] = (out[d.invoiceId!] ?? 0) + d.amount;
    }
    return out;
  }

  /// أعمار ديون العملاء. [periodDays] طول الفترة، [periods] عددها (الأخيرة مفتوحة).
  Future<List<AgingRow>> customerAging({
    DateTime? asOf,
    int periodDays = 30,
    int periods = 4,
    int? groupId,
  }) async {
    final db = await erpDb();
    final at = asOf ?? DateTime.now();
    final rows = await db.rawQuery('''
      SELECT t.customer_id AS pid, t.transaction_date, t.amount_changed, t.invoice_id
      FROM transactions t JOIN customers c ON c.id = t.customer_id
      ${groupId == null ? '' : 'JOIN customer_ext x ON x.customer_id = c.id AND x.group_id = $groupId'}
      WHERE COALESCE(t.is_deleted, 0) = 0 AND COALESCE(c.is_deleted, 0) = 0
        AND t.transaction_date < ?
      ORDER BY t.customer_id, t.transaction_date, t.id
    ''', [isoDayAfter(at)]);
    final names = <int, List<String?>>{};
    for (final c in await db.rawQuery('SELECT id, name, phone FROM customers')) {
      names[c['id'] as int] = [c['name'] as String?, c['phone'] as String?];
    }
    return _aging(rows, names, at, periodDays, periods);
  }

  /// أعمار ديون الموردين بعملة (ما علينا لهم).
  Future<List<AgingRow>> supplierAging({
    DateTime? asOf,
    int periodDays = 30,
    int periods = 4,
    String currency = 'IQD',
  }) async {
    final db = await erpDb();
    final at = asOf ?? DateTime.now();
    final rows = await db.rawQuery('''
      SELECT supplier_id AS pid, transaction_date, amount_changed, invoice_id
      FROM supplier_transactions
      WHERE COALESCE(is_deleted, 0) = 0 AND currency = ? AND transaction_date < ?
      ORDER BY supplier_id, transaction_date, id
    ''', [currency, isoDayAfter(at)]);
    final names = <int, List<String?>>{};
    for (final c in await db.rawQuery('SELECT id, name, phone FROM suppliers')) {
      names[c['id'] as int] = [c['name'] as String?, c['phone'] as String?];
    }
    return _aging(rows, names, at, periodDays, periods);
  }

  List<AgingRow> _aging(List<Map<String, Object?>> rows, Map<int, List<String?>> names, DateTime at,
      int periodDays, int periods) {
    final byParty = <int, List<Map<String, Object?>>>{};
    for (final r in rows) {
      byParty.putIfAbsent(r['pid'] as int, () => []).add(r);
    }
    final out = <AgingRow>[];
    final today = DateTime(at.year, at.month, at.day);
    byParty.forEach((pid, txs) {
      final res = _fifo(txs);
      final buckets = List<double>.filled(periods, 0);
      DateTime? oldest;
      var openSum = 0.0;
      for (final d in res.open) {
        final day = DateTime(d.date.year, d.date.month, d.date.day);
        final age = today.difference(day).inDays;
        // الأيام 0..30 ← الفترة الأولى، 31..60 ← الثانية…
        var idx = age <= 0 ? 0 : (age - 1) ~/ periodDays;
        if (idx >= periods) idx = periods - 1;
        buckets[idx] += d.amount;
        openSum += d.amount;
        if (oldest == null || d.date.isBefore(oldest)) oldest = d.date;
      }
      final balance = roundMoney(openSum - res.creditPool);
      // فحص الضمان: الفترات − الرصيد الدائن = مجموع الحركات
      final txSum = txs.fold<double>(0, (s, t) => s + d0(t['amount_changed']));
      assert((balance - txSum).abs() < 0.05, 'aging mismatch for $pid');
      if (balance.abs() < kMoneyEpsilon && openSum < kMoneyEpsilon) return;
      out.add(AgingRow(
        partyId: pid,
        name: names[pid]?[0] ?? '#$pid',
        phone: names[pid]?[1],
        balance: roundMoney(txSum),
        buckets: buckets.map(roundMoney).toList(),
        credit: roundMoney(res.creditPool),
        oldestDate: oldest,
      ));
    });
    out.sort((a, b) => b.balance.compareTo(a.balance));
    return out;
  }

  /// الفواتير الآجلة التي لم تُسدَّد بالكامل (FIFO على حركات كل عميل).
  Future<List<OpenInvoice>> openInvoices({int? customerId}) async {
    final db = await erpDb();
    final rows = await db.rawQuery('''
      SELECT t.customer_id AS pid, t.transaction_date, t.amount_changed, t.invoice_id, c.name
      FROM transactions t JOIN customers c ON c.id = t.customer_id
      WHERE COALESCE(t.is_deleted, 0) = 0 AND COALESCE(c.is_deleted, 0) = 0
        ${customerId == null ? '' : 'AND t.customer_id = $customerId'}
      ORDER BY t.customer_id, t.transaction_date, t.id
    ''');
    final byParty = <int, List<Map<String, Object?>>>{};
    final names = <int, String>{};
    for (final r in rows) {
      final pid = r['pid'] as int;
      byParty.putIfAbsent(pid, () => []).add(r);
      names[pid] = (r['name'] as String?) ?? '';
    }
    // المبلغ الآجل لكل فاتورة = صافي معاملاتها (الآجل وتعديلاتها بالزيادة والنقص) — فلا يُعدّ
    // تخفيض الفاتورة بتعديلها «تسديداً» في عمود المسدد
    final original = <int, double>{};
    for (final r in rows) {
      final inv = r['invoice_id'] as int?;
      if (inv != null) original[inv] = (original[inv] ?? 0) + d0(r['amount_changed']);
    }
    final out = <OpenInvoice>[];
    byParty.forEach((pid, txs) {
      final res = _fifoByInvoice(txs);
      final remainingByInvoice = <int, double>{};
      final dateByInvoice = <int, DateTime>{};
      for (final d in res.open) {
        if (d.invoiceId == null) continue;
        remainingByInvoice[d.invoiceId!] = (remainingByInvoice[d.invoiceId!] ?? 0) + d.amount;
        dateByInvoice.putIfAbsent(d.invoiceId!, () => d.date);
      }
      remainingByInvoice.forEach((inv, rem) {
        if (rem < kMoneyEpsilon) return;
        out.add(OpenInvoice(
          invoiceId: inv,
          customerId: pid,
          customerName: names[pid] ?? '',
          date: dateByInvoice[inv]!,
          debtAmount: roundMoney((original[inv] ?? rem) < rem ? rem : (original[inv] ?? rem)),
          remaining: roundMoney(rem),
        ));
      });
    });
    out.sort((a, b) => a.date.compareTo(b.date));
    // الرقم المطبوع لكل فاتورة (كان يُعرض المعرّف الداخلي)
    final numbers = <int, String>{};
    final ids = [for (final o in out) o.invoiceId];
    for (var i = 0; i < ids.length; i += 500) {
      final chunk = ids.sublist(i, i + 500 > ids.length ? ids.length : i + 500);
      for (final r in await db.rawQuery(
          'SELECT id, invoice_number FROM invoices WHERE id IN (${List.filled(chunk.length, '?').join(',')})', chunk)) {
        numbers[r['id'] as int] = '${r['invoice_number'] ?? ''}';
      }
    }
    return [
      for (final o in out)
        OpenInvoice(
          invoiceId: o.invoiceId,
          customerId: o.customerId,
          customerName: o.customerName,
          date: o.date,
          debtAmount: o.debtAmount,
          remaining: o.remaining,
          invoiceNumber: numbers[o.invoiceId],
        ),
    ];
  }

  /// أنواع معاملات «تسديد» (الحالية والموروثة من دفتر الديون القديم).
  static const paymentTypes = {'manual_payment', 'payment', 'تسديد', 'debt_payment', 'Debt_Paid'};

  /// يصنّف حركة واحدة. المحصّل = تسديد نقد/شيك ليس مرتجعاً، أو تحويل فاتورة
  /// آجلة إلى نقد (سند قبض). الشيك الراجع يُنقص المحصّل. كل تخفيض آخر
  /// (خصم/مرتجع/تعديل فاتورة/تسوية) ليس تحصيلاً.
  static CollectionMove classify({
    required String? type,
    required String? kind,
    required double amount,
    required bool isReturn,
  }) {
    if (kind == 'cheque_bounce') return CollectionMove.bounce;
    if (amount > 0) return CollectionMove.charge;
    if (isReturn || kind == 'sales_return' || type == 'return_payment') return CollectionMove.other;
    if (type == 'invoice_payment_type_change') return CollectionMove.collect;
    if (paymentTypes.contains(type) && (kind == null || kind == 'cash' || kind == 'cheque')) {
      return CollectionMove.collect;
    }
    return CollectionMove.other;
  }

  Future<List<Map<String, Object?>>> _periodMoves(DateTime from, DateTime to) async {
    final db = await erpDb();
    return db.rawQuery('''
      SELECT t.customer_id AS pid, t.transaction_type AS ty, t.amount_changed AS amt, x.kind AS k,
        EXISTS (SELECT 1 FROM returns rr WHERE rr.transaction_id = t.id) AS r
      FROM transactions t JOIN customers c ON c.id = t.customer_id
      LEFT JOIN customer_tx_ext x ON x.transaction_uuid = t.transaction_uuid
      WHERE COALESCE(t.is_deleted, 0) = 0 AND COALESCE(c.is_deleted, 0) = 0
        AND t.transaction_date >= ? AND t.transaction_date < ?
    ''', [isoDay(from), isoDayAfter(to)]);
  }

  static CollectionMove _classifyRow(Map<String, Object?> m) => classify(
        type: m['ty'] as String?,
        kind: m['k'] as String?,
        amount: d0(m['amt']),
        isReturn: d0(m['r']) != 0,
      );

  /// أثر حركة على «المحصّل»: موجب للتسديد، سالب للشيك الراجع، صفر لغيرهما.
  static double collectedEffect(CollectionMove move, double amount) {
    switch (move) {
      case CollectionMove.collect:
        return -amount;
      case CollectionMove.bounce:
        return -amount.abs();
      case CollectionMove.charge:
      case CollectionMove.other:
        return 0;
    }
  }

  /// إجمالي المحصّل فعلاً في فترة (نفس قاعدة [classify]).
  Future<double> collectedTotal({required DateTime from, required DateTime to}) async {
    var sum = 0.0;
    for (final m in await _periodMoves(from, to)) {
      sum += collectedEffect(_classifyRow(m), d0(m['amt']));
    }
    return roundMoney(sum);
  }

  /// نسب التحصيل لفترة.
  Future<List<CollectionRow>> collection({required DateTime from, required DateTime to}) async {
    final db = await erpDb();
    final bal = await db.rawQuery('''
      SELECT c.id, c.name,
        COALESCE(SUM(CASE WHEN t.transaction_date < ? THEN t.amount_changed ELSE 0 END), 0) AS opening,
        COALESCE(SUM(CASE WHEN t.transaction_date < ? THEN t.amount_changed ELSE 0 END), 0) AS closing
      FROM customers c JOIN transactions t ON t.customer_id = c.id AND COALESCE(t.is_deleted, 0) = 0
      WHERE COALESCE(c.is_deleted, 0) = 0
      GROUP BY c.id
    ''', [isoDay(from), isoDayAfter(to)]);
    final charged = <int, double>{}, collected = <int, double>{}, other = <int, double>{};
    void add(Map<int, double> m, int k, double v) => m[k] = (m[k] ?? 0) + v;
    for (final m in await _periodMoves(from, to)) {
      final pid = m['pid'] as int;
      final amt = d0(m['amt']);
      final move = _classifyRow(m);
      switch (move) {
        case CollectionMove.charge:
          add(charged, pid, amt);
          break;
        case CollectionMove.collect:
        case CollectionMove.bounce:
          add(collected, pid, collectedEffect(move, amt));
          break;
        case CollectionMove.other:
          add(other, pid, -amt);
          break;
      }
    }
    final out = <CollectionRow>[];
    for (final r in bal) {
      final id = r['id'] as int;
      final row = CollectionRow(
        customerId: id,
        name: (r['name'] as String?) ?? '',
        opening: roundMoney(d0(r['opening'])),
        charged: roundMoney(charged[id] ?? 0),
        collected: roundMoney(collected[id] ?? 0),
        other: roundMoney(other[id] ?? 0),
        closing: roundMoney(d0(r['closing'])),
      );
      if (row.opening.abs() < kMoneyEpsilon &&
          row.charged.abs() < kMoneyEpsilon &&
          row.collected.abs() < kMoneyEpsilon &&
          row.other.abs() < kMoneyEpsilon) {
        continue;
      }
      out.add(row);
    }
    out.sort((a, b) => b.closing.compareTo(a.closing));
    return out;
  }

  /// العملاء المتجاوزون لسقف الدين.
  Future<List<Map<String, Object?>>> overCreditLimit() async {
    final db = await erpDb();
    return db.rawQuery('''
      SELECT c.id, c.name, c.phone, c.current_total_debt AS balance, x.credit_limit
      FROM customers c JOIN customer_ext x ON x.customer_id = c.id
      WHERE COALESCE(c.is_deleted, 0) = 0 AND COALESCE(x.credit_limit, 0) > 0
        AND c.current_total_debt > x.credit_limit
      ORDER BY (c.current_total_debt - x.credit_limit) DESC
    ''');
  }
}
