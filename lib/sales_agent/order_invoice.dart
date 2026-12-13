// lib/sales_agent/order_invoice.dart
//
// 🧾 طلب زبون من الموظف الذكي ← فاتورة جاهزة:
//   • الزبون يُطابق مع حساب موجود أولاً بالهاتف (آخر 10 أرقام، أي صيغة كُتب بها)، ثم بالاسم بعد
//     تطبيع الحروف (أ/إ/آ، ة/ه، ى/ي، گ/ك، چ/ج، پ/ب، ڤ/ف، التشكيل والمسافات). المطابقة الغامضة
//     (أكثر من حساب) لا تُخمَّن: يُكتب الاسم كما جاء في الطلب.
//   • المواد بالوحدة الأساسية وبالسعر الذي قيل للزبون في المحادثة، والكلفة من بطاقة المادة.
//   • لا شيء يُحفظ هنا: الفاتورة تفتح للمراجعة، والمخزون يُخصم عند «حفظ» كأي فاتورة.

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/product.dart';
import '../services/database/core/database_helpers.dart';

class OrderInvoice {
  OrderInvoice._();

  /// مفتاح مقارنة الأسماء: تطبيع كامل للحروف المتبادلة، بلا تشكيل ولا مسافات ولا رموز.
  static String nameKey(String s) {
    final n = DatabaseHelpers.foldLetters(DatabaseHelpers.normalizeArabic(s.trim())).toLowerCase();
    return n.replaceAll(RegExp(r'[\s\p{P}\p{S}]+', unicode: true), '');
  }

  /// مفتاح الهاتف: آخر 10 أرقام (07701234567 = +964 770 123 4567 = 9647701234567).
  static String phoneKey(String? s) {
    final d = DatabaseHelpers.foldLetters(s ?? '').replaceAll(RegExp(r'\D'), '');
    if (d.length < 7) return '';
    return d.length > 10 ? d.substring(d.length - 10) : d;
  }

  /// يجد حساب الزبون. يعيد الصف أو null إن لم يوجد أو كانت المطابقة غير مؤكدة.
  static Future<Map<String, Object?>?> matchCustomer(DatabaseExecutor db, String name, String? phone) async {
    List<Map<String, Object?>> rows;
    try {
      rows = await db.rawQuery(
          'SELECT id, name, phone, address FROM customers WHERE COALESCE(is_deleted, 0) = 0 AND merged_into_id IS NULL');
    } on DatabaseException {
      rows = await db.rawQuery('SELECT id, name, phone, address FROM customers WHERE COALESCE(is_deleted, 0) = 0');
    }
    final pk = phoneKey(phone);
    final nk = nameKey(name);
    final byPhone = pk.isEmpty ? const <Map<String, Object?>>[] : [for (final r in rows) if (phoneKey('${r['phone'] ?? ''}') == pk) r];
    final byName = nk.isEmpty ? const <Map<String, Object?>>[] : [for (final r in rows) if (nameKey('${r['name'] ?? ''}') == nk) r];
    // الهاتف والاسم معاً: أقوى مطابقة
    final both = [for (final r in byPhone) if (byName.contains(r)) r];
    if (both.isNotEmpty) return both.first;
    if (byPhone.length == 1) return byPhone.first;
    if (byName.length == 1) {
      // اسم مطابق لكن لحسابه رقم آخر: لا نحمّل دين زبون جديد على حساب شخص آخر بالاسم نفسه
      final cardPhone = phoneKey('${byName.first['phone'] ?? ''}');
      if (pk.isEmpty || cardPhone.isEmpty || cardPhone == pk) return byName.first;
    }
    return null;
  }

  /// يبني مسودة فاتورة (بشكل مسودة شاشة «إنشاء فاتورة») من صف طلب في sales_agent_orders.
  /// [missing]: مواد الطلب غير الموجودة في البرنامج (حُذفت مثلاً)، لتنبيه المستخدم.
  static Future<({Map<String, dynamic> draft, List<String> missing, bool knownCustomer})> buildDraft(
      DatabaseExecutor db, Map<String, Object?> order) async {
    final rawItems = jsonDecode('${order['items_json'] ?? '[]'}');
    final items = rawItems is List ? rawItems.whereType<Map>().toList() : const <Map>[];
    final ids = <int>{for (final i in items) if (i['id'] is num) (i['id'] as num).toInt()};
    final products = <int, Product>{};
    if (ids.isNotEmpty) {
      final rows = await db.rawQuery(
          'SELECT * FROM products WHERE id IN (${List.filled(ids.length, '?').join(',')})', ids.toList());
      for (final r in rows) {
        final p = Product.fromMap(r);
        if (p.id != null && !p.isDeleted) products[p.id!] = p;
      }
    }

    final now = DateTime.now().microsecondsSinceEpoch;
    final lines = <Map<String, dynamic>>[];
    final missing = <String>[];
    for (var n = 0; n < items.length; n++) {
      final it = items[n];
      final p = it['id'] is num ? products[(it['id'] as num).toInt()] : null;
      final qty = (it['qty'] as num?)?.toDouble() ?? 0;
      if (p == null || qty <= 0) {
        missing.add('${it['name'] ?? it['id']}');
        continue;
      }
      final price = (it['unit_price'] as num?)?.toDouble() ?? p.unitPrice;
      final cost = p.costPrice ?? 0;
      lines.add({
        'productId': p.id,
        'productName': p.name,
        'unit': p.unit,
        'unitPrice': p.unitPrice,
        'costPrice': cost * qty,
        'actualCostPrice': cost,
        'quantityIndividual': qty,
        'quantityLargeUnit': null,
        'appliedPrice': price,
        'itemTotal': _round(qty * price),
        'saleType': p.translatedUnit,
        'unitsInLargeUnit': null,
        'uniqueId': 'item_order${order['id']}_${now}_$n',
      });
    }

    final orderName = '${order['customer_name'] ?? ''}'.trim();
    final orderPhone = '${order['phone'] ?? ''}'.trim();
    final orderAddress = '${order['address'] ?? ''}'.trim();
    final c = orderName.isEmpty && orderPhone.isEmpty ? null : await matchCustomer(db, orderName, orderPhone);
    final draft = <String, dynamic>{
      'v': 2,
      'customerName': c != null ? '${c['name']}' : (orderName.isEmpty ? 'زبون ${order['platform'] ?? ''}'.trim() : orderName),
      'customerPhone': orderPhone.isNotEmpty ? orderPhone : '${c?['phone'] ?? ''}',
      'customerAddress': orderAddress.isNotEmpty ? orderAddress : '${c?['address'] ?? ''}',
      'paymentType': 'نقد',
      'discount': 0.0,
      'paidAmount': '',
      'loadingFee': '',
      'invoiceItems': lines,
    };
    return (draft: draft, missing: missing, knownCustomer: c != null);
  }

  static double _round(double v) => (v * 100).roundToDouble() / 100;
}
