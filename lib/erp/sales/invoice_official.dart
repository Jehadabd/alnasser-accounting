// lib/erp/sales/invoice_official.dart
//
// 🧾 «بيانات رسمية» للفاتورة من «المزيد» في شاشة إنشاء الفاتورة:
//   • الرقم الضريبي للعميل — يُثبَّت على الفاتورة، ويُحفظ مع العميل ليُقترح في فواتيره التالية.
//   • رقم مرجع العميل (رقم طلب الشراء عند الشركات والدوائر) — عمود order_ref.
//   • ملاحظة تُطبع على الفاتورة — عمود notes2.
//   • تاريخ الاستحقاق (لفواتير الدين) — يُطبع، وتعرضه «المتأخرون عن السداد» إن تجاوزته الفاتورة.
//
// كلها في صف الفاتورة في invoice_extras (جدول محلي لا يمس الفاتورة ولا أرقامها ولا مزامنتها)،
// والحفظ يحدّث هذه الأعمدة فقط (لا يمسح المندوب وعمولته في الصف نفسه).
// تُطبع تحت جدول المواد فقط إن مُلئت — فلا يتغيّر شكل أي فاتورة لا تستعملها.

import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../erp_common.dart';

class InvoiceOfficial {
  const InvoiceOfficial({this.customerTax = '', this.customerRef = '', this.printNote = '', this.dueDate});

  static const empty = InvoiceOfficial();

  /// أطوال قصوى (تمنع لصق نص ضخم بالخطأ في حقل يُطبع).
  static const maxTax = 40, maxRef = 60, maxNote = 400;

  final String customerTax;
  final String customerRef;
  final String printNote;

  /// يوم الاستحقاق (بلا وقت). null = بلا استحقاق.
  final DateTime? dueDate;

  bool get isEmpty => customerTax.trim().isEmpty && customerRef.trim().isEmpty && printNote.trim().isEmpty && dueDate == null;

  /// عدد الحقول المملوءة (رقم على زر «المزيد»).
  int get filledCount => [customerTax, customerRef, printNote].where((s) => s.trim().isNotEmpty).length + (dueDate == null ? 0 : 1);

  InvoiceOfficial copyWith({String? customerTax, String? customerRef, String? printNote, DateTime? dueDate, bool clearDue = false}) =>
      InvoiceOfficial(
        customerTax: customerTax ?? this.customerTax,
        customerRef: customerRef ?? this.customerRef,
        printNote: printNote ?? this.printNote,
        dueDate: clearDue ? null : (dueDate ?? this.dueDate),
      );

  /// القيم كما تُحفظ: بلا مسافات زائدة، ضمن الأطوال، والاستحقاق يوماً فقط.
  InvoiceOfficial normalized() => InvoiceOfficial(
        customerTax: _clip(customerTax, maxTax),
        customerRef: _clip(customerRef, maxRef),
        printNote: _clip(printNote, maxNote),
        dueDate: dueDate == null ? null : DateTime(dueDate!.year, dueDate!.month, dueDate!.day),
      );

  static String _clip(String s, int max) {
    final t = s.trim();
    return t.length <= max ? t : t.substring(0, max);
  }

  // أرقام لاتينية بلا بيانات لغة (DateFormat بلغة يحتاج تهيئة قد لا تكون تمت)
  static String _ymd(DateTime d, String sep) =>
      '${d.year.toString().padLeft(4, '0')}$sep${d.month.toString().padLeft(2, '0')}$sep${d.day.toString().padLeft(2, '0')}';
  static String dayText(DateTime d) => _ymd(d, '/');
  static String _dayKey(DateTime d) => _ymd(d, '-');

  /// حقول التصميم (مفاتيح LayoutCatalog) — فارغة إن لم تُملأ.
  Map<String, String> get printFields => {
        'customerTax': customerTax.trim(),
        'customerRef': customerRef.trim(),
        'dueDate': dueDate == null ? '' : dayText(dueDate!),
        'invoiceNote': printNote.trim(),
        'officialInfo': lines().join('\n'),
      };

  /// ما يُطبع تحت جدول المواد: سطر لكل حقل مملوء.
  List<String> lines() {
    final n = normalized();
    return [
      if (n.customerTax.isNotEmpty) 'الرقم الضريبي للعميل: ${n.customerTax}',
      if (n.customerRef.isNotEmpty) 'رقم مرجع العميل: ${n.customerRef}',
      if (n.dueDate != null) 'تاريخ الاستحقاق: ${dayText(n.dueDate!)}',
      if (n.printNote.isNotEmpty) n.printNote,
    ];
  }

  factory InvoiceOfficial.fromRow(Map<String, Object?>? r) => r == null
      ? empty
      : InvoiceOfficial(
          customerTax: '${r['customer_tax'] ?? ''}',
          customerRef: '${r['order_ref'] ?? ''}',
          printNote: '${r['notes2'] ?? ''}',
          dueDate: DateTime.tryParse('${r['due_date'] ?? ''}'),
        );

  @override
  bool operator ==(Object other) =>
      other is InvoiceOfficial &&
      other.customerTax == customerTax &&
      other.customerRef == customerRef &&
      other.printNote == printNote &&
      other.dueDate == dueDate;

  @override
  int get hashCode => Object.hash(customerTax, customerRef, printNote, dueDate);
}

/// فاتورة تجاوزت تاريخ استحقاقها وعميلها ما زال عليه دين.
class PastDueInvoice {
  const PastDueInvoice({
    required this.invoiceId,
    required this.invoiceNumber,
    required this.customerId,
    required this.customerName,
    required this.dueDate,
    required this.invoiceTotal,
    required this.customerDebt,
  });
  final int invoiceId;
  final String invoiceNumber;
  final int? customerId;
  final String customerName;
  final DateTime dueDate;
  final double invoiceTotal;
  final double customerDebt;

  int daysLate(DateTime today) => DateTime(today.year, today.month, today.day).difference(dueDate).inDays;
}

class InvoiceOfficialStore {
  InvoiceOfficialStore({Future<DatabaseExecutor> Function()? db}) : _db = db ?? erpDb;
  final Future<DatabaseExecutor> Function() _db;

  Future<InvoiceOfficial> load(int invoiceId) async {
    final db = await _db();
    final r = await db.query('invoice_extras',
        columns: ['customer_tax', 'order_ref', 'notes2', 'due_date'], where: 'invoice_id = ?', whereArgs: [invoiceId], limit: 1);
    return InvoiceOfficial.fromRow(r.isEmpty ? null : r.first);
  }

  /// يحفظ البيانات الرسمية للفاتورة (أعمدتها فقط)، ويتذكر الرقم الضريبي للعميل إن كُتب.
  Future<void> save(int invoiceId, InvoiceOfficial value, {int? customerId}) async {
    final v = value.normalized();
    final db = await _db();
    String? nz(String s) => s.isEmpty ? null : s;
    final now = DateTime.now().toIso8601String();
    await db.rawInsert('''
      INSERT INTO invoice_extras(invoice_id, customer_tax, order_ref, notes2, due_date, updated_at)
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(invoice_id) DO UPDATE SET customer_tax = excluded.customer_tax, order_ref = excluded.order_ref,
        notes2 = excluded.notes2, due_date = excluded.due_date, updated_at = excluded.updated_at
    ''', [
      invoiceId,
      nz(v.customerTax),
      nz(v.customerRef),
      nz(v.printNote),
      v.dueDate == null ? null : InvoiceOfficial._dayKey(v.dueDate!),
      now,
    ]);
    if (customerId != null && v.customerTax.isNotEmpty) await rememberTax(customerId, v.customerTax, db: db);
  }

  /// الرقم الضريبي المحفوظ للعميل ('' إن لم يُحفظ).
  Future<String> taxOf(int customerId) async {
    final db = await _db();
    final r = await db.query('customer_tax_ids', columns: ['tax_no'], where: 'customer_id = ?', whereArgs: [customerId], limit: 1);
    return r.isEmpty ? '' : '${r.first['tax_no'] ?? ''}';
  }

  Future<void> rememberTax(int customerId, String taxNo, {DatabaseExecutor? db}) async {
    final t = InvoiceOfficial._clip(taxNo, InvoiceOfficial.maxTax);
    if (t.isEmpty) return;
    final d = db ?? await _db();
    await d.rawInsert('''
      INSERT INTO customer_tax_ids(customer_id, tax_no, updated_at) VALUES (?, ?, ?)
      ON CONFLICT(customer_id) DO UPDATE SET tax_no = excluded.tax_no, updated_at = excluded.updated_at
    ''', [customerId, t, DateTime.now().toIso8601String()]);
  }

  /// فواتير دين تجاوزت تاريخ استحقاقها وعميلها ما زال عليه دين، الأقدم أولاً.
  /// الدين على مستوى العميل (التسديد لا يُنسب لفاتورة بعينها)، فيُعرض رصيده الحالي معها.
  Future<List<PastDueInvoice>> pastDue({DateTime? today, int limit = 300}) async {
    final db = await _db();
    final t = today ?? DateTime.now();
    final rows = await db.rawQuery('''
      SELECT i.id, i.invoice_number, i.customer_id, i.customer_name, i.total_amount, x.due_date,
             COALESCE(c.current_total_debt, 0) AS debt
      FROM invoice_extras x
      JOIN invoices i ON i.id = x.invoice_id
      LEFT JOIN customers c ON c.id = i.customer_id
      WHERE x.due_date IS NOT NULL AND x.due_date < ? AND i.payment_type = 'دين'
        AND i.status = 'محفوظة' AND COALESCE(i.is_deleted, 0) = 0
        AND COALESCE(c.is_deleted, 0) = 0 AND COALESCE(c.current_total_debt, 0) > 0
      ORDER BY x.due_date, i.id
      LIMIT ?''', [InvoiceOfficial._dayKey(t), limit]);
    return [
      for (final r in rows)
        if (DateTime.tryParse('${r['due_date']}') case final due?)
          PastDueInvoice(
            invoiceId: (r['id'] as num).toInt(),
            invoiceNumber: '${r['invoice_number'] ?? r['id']}',
            customerId: (r['customer_id'] as num?)?.toInt(),
            customerName: '${r['customer_name'] ?? ''}',
            dueDate: due,
            invoiceTotal: d0(r['total_amount']),
            customerDebt: d0(r['debt']),
          ),
    ];
  }
}
