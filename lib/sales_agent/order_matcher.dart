// lib/sales_agent/order_matcher.dart
//
// 🔗 ربط طلبات الموظف الذكي بالفواتير، حتى يُفك حجز الكمية في الخادم مهما كانت طريقة كتابة الفاتورة.
//
// دورة الطلب (البرنامج هو الحَكَم، والخادم يتبعه):
//   new (مفتوح، كميته محجوزة في الخادم) ──فاتورة──▶ done (مربوط برقم الفاتورة، الحجز مفكوك)
//        └──رفض──▶ dismissed ──إرجاع للمفتوحة──▶ new
//   لا حذف للفواتير في البرنامج، بل إرجاع: الإرجاع يعيد البضاعة للمخزن بنفسه، فيبقى الطلب مغلقاً
//   ولا يُحجز من جديد (لو أُعيد حجزه لنقصت الكمية المعروضة للزبائن مرتين).
//
// طرق الربط بالفاتورة، من الأقوى:
//   1) «موافقة وإنشاء الفاتورة» (link_source = approve).
//   2) تلقائي عند كل مزامنة (auto): فاتورة محفوظة غير محذوفة، كُتبت بعد الطلب، فيها كل مواده بكميتها
//      أو أكثر (بالوحدة الأساسية، كما يحسبها دفتر المخزون)، ولنفس الزبون (الهاتف، أو الاسم المطبَّع إن لم
//      يتعارض الهاتفان)، وغير مربوطة بطلب آخر، وهي الوحيدة التي تحقق ذلك.
//   3) اقتراح فقط (suggested_invoice_id): الفاتورة تغطي المواد لكن الزبون مختلف أو غير مكتوب.
//      لا يُفك الحجز بالتخمين: بيع عادي في المحل لنفس المادة كان سيفك حجز زبون حقيقي.
//   4) يدوي (manual): زر «كتبت فاتورته يدوياً» يختار الفاتورة من قائمة، أو يغلق الطلب بلا رقم.
//
// تعديل فاتورة مربوطة أو إرجاع بعضها لا يغيّر الربط: بعد الربط الفاتورة هي الحقيقة والمخزون يتبعها.

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import 'order_invoice.dart';

/// فاتورة مرشّحة لطلب: كمياتها بالوحدة الأساسية لمواد الطلب فقط.
class InvoiceCandidate {
  InvoiceCandidate({required this.id, required this.customerName, required this.phone, required this.at});
  final int id;
  final String customerName;
  final String phone;
  final DateTime? at;
  final Map<int, double> qty = {};
  bool covers = false;
  bool sameCustomer = false;
}

class OrderMatcher {
  OrderMatcher._();

  /// فرق ساعة الجهاز عن الخادم: فاتورة قبل الطلب بأقل من هذا تُقبل.
  static const clockSlack = Duration(minutes: 10);

  /// أقصى عدد بنود فواتير يُفحص لكل طلب (الأحدث أولاً).
  static const _scanRows = 600;

  /// نفس تعريف دفتر المخزون لكمية البند بالوحدة الأساسية.
  static const _itemBaseQty = '''
    CASE WHEN COALESCE(ii.quantity_large_unit, 0) > 0
         THEN ii.quantity_large_unit * COALESCE(NULLIF(ii.units_in_large_unit, 0), 1)
         ELSE COALESCE(ii.quantity_individual, 0) END''';

  /// فاتورة تُحسب مبيعاً: غير محذوفة وغير معلّقة (كما في دفتر المخزون).
  static const _savedInvoice = "COALESCE(i.is_deleted, 0) = 0 AND COALESCE(i.status, '') != 'معلقة'";

  /// ما يحتاجه الطلب: رقم المادة ← الكمية (مجموعة إن تكررت المادة).
  static Map<int, double> needsOf(Map<String, Object?> order) {
    Object? raw;
    try {
      raw = jsonDecode('${order['items_json'] ?? '[]'}');
    } catch (_) {
      raw = const [];
    }
    final out = <int, double>{};
    if (raw is! List) return out;
    for (final it in raw.whereType<Map>()) {
      final id = it['id'];
      final q = it['qty'];
      if (id is num && q is num && q > 0) out[id.toInt()] = (out[id.toInt()] ?? 0) + q.toDouble();
    }
    return out;
  }

  /// الفاتورة فيها كل مواد الطلب بكميتها أو أكثر.
  static bool covers(Map<int, double> need, Map<int, double> have) =>
      need.isNotEmpty && need.entries.every((e) => (have[e.key] ?? 0) + 1e-6 >= e.value);

  /// نفس الزبون: الهاتف (آخر 10 أرقام) إن وُجد في الطرفين، وإلا الاسم المطبَّع (3 أحرف على الأقل).
  /// هاتفان مختلفان يعنيان زبونين مختلفين ولو تطابق الاسم.
  static bool sameCustomer(Map<String, Object?> order, String invName, String invPhone) {
    final op = OrderInvoice.phoneKey('${order['phone'] ?? ''}');
    final ip = OrderInvoice.phoneKey(invPhone);
    if (op.isNotEmpty && ip.isNotEmpty) return op == ip;
    final on = OrderInvoice.nameKey('${order['customer_name'] ?? ''}');
    return on.length >= 3 && on == OrderInvoice.nameKey(invName);
  }

  static DateTime? _time(Object? v) => DateTime.tryParse('${v ?? ''}');

  /// الفواتير المحفوظة بعد وقت الطلب التي فيها مادة واحدة على الأقل من مواده، وغير مربوطة بطلب آخر.
  /// الأحدث أولاً، ومعها: هل تغطي الطلب كله؟ وهل هي لنفس الزبون؟
  static Future<List<InvoiceCandidate>> candidates(DatabaseExecutor db, Map<String, Object?> order) async {
    final need = needsOf(order);
    if (need.isEmpty) return <InvoiceCandidate>[];
    final orderId = (order['id'] as num).toInt();
    final orderAt = _time(order['created_at']);
    final pids = need.keys.toList();
    final rows = await db.rawQuery('''
      SELECT i.id, i.customer_name, i.customer_phone, i.created_at, ii.product_id AS pid, SUM($_itemBaseQty) AS q
      FROM invoices i JOIN invoice_items ii ON ii.invoice_id = i.id
      WHERE $_savedInvoice
        AND ii.product_id IN (${List.filled(pids.length, '?').join(',')})
        AND i.id NOT IN (SELECT invoice_id FROM sales_agent_orders WHERE invoice_id IS NOT NULL AND id <> ?)
      GROUP BY i.id, ii.product_id
      ORDER BY i.id DESC
      LIMIT $_scanRows''', [...pids, orderId]);
    final byId = <int, InvoiceCandidate>{};
    for (final r in rows) {
      final id = (r['id'] as num).toInt();
      final c = byId.putIfAbsent(
          id,
          () => InvoiceCandidate(
                id: id,
                customerName: '${r['customer_name'] ?? ''}',
                phone: '${r['customer_phone'] ?? ''}',
                at: _time(r['created_at']),
              ));
      final pid = (r['pid'] as num?)?.toInt();
      if (pid != null) c.qty[pid] = (c.qty[pid] ?? 0) + ((r['q'] as num?)?.toDouble() ?? 0);
    }
    final out = <InvoiceCandidate>[];
    for (final c in byId.values) {
      // فاتورة قبل الطلب لا تخصه (إلا فرق ساعة بسيط). وقت مجهول: لا يُستبعد لكنه لا يُربط تلقائياً.
      if (orderAt != null && c.at != null && c.at!.isBefore(orderAt.subtract(clockSlack))) continue;
      c.covers = covers(need, c.qty);
      c.sameCustomer = sameCustomer(order, c.customerName, c.phone);
      out.add(c);
    }
    out.sort((a, b) => b.id.compareTo(a.id));
    return out;
  }

  /// الفاتورة الوحيدة التي يُربط بها الطلب تلقائياً، أو null.
  static InvoiceCandidate? autoPick(List<InvoiceCandidate> list) {
    final strong = [for (final c in list) if (c.covers && c.sameCustomer && c.at != null) c];
    return strong.length == 1 ? strong.first : null;
  }

  /// أحدث فاتورة تغطي مواد الطلب (للاقتراح فقط).
  static InvoiceCandidate? suggestion(List<InvoiceCandidate> list) {
    for (final c in list) {
      if (c.covers) return c;
    }
    return null;
  }

  /// يمر على الطلبات المفتوحة: يربطها بفواتيرها حين تكون المطابقة مؤكدة، ويحدّث الاقتراحات.
  /// يعيد عدد ما رُبط.
  static Future<int> reconcile(DatabaseExecutor db) async {
    // المفتوحة: الأقدم أولاً، حتى تأخذ الفاتورة أقدمُ طلب لنفس الزبون والمواد
    var linked = 0;
    final open = await db.rawQuery("SELECT * FROM sales_agent_orders WHERE status = 'new' ORDER BY id LIMIT 200");
    final taken = <int>{};
    for (final o in open) {
      final list = [for (final c in await candidates(db, o)) if (!taken.contains(c.id)) c];
      final pick = autoPick(list);
      if (pick != null) {
        taken.add(pick.id);
        linked += await db.rawUpdate(
            "UPDATE sales_agent_orders SET status = 'done', invoice_id = ?, link_source = 'auto', suggested_invoice_id = NULL "
            "WHERE id = ? AND status = 'new'",
            [pick.id, o['id']]);
        continue;
      }
      final s = suggestion(list);
      if (s?.id != (o['suggested_invoice_id'] as num?)?.toInt()) {
        await db.rawUpdate('UPDATE sales_agent_orders SET suggested_invoice_id = ? WHERE id = ?', [s?.id, o['id']]);
      }
    }
    return linked;
  }
}
