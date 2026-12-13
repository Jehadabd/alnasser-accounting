// lib/sales_agent/sales_agent_service.dart
//
// 🛍️ الموظف الذكي للمبيعات — جانب البرنامج:
//   • من يحق له: حساب المالك، أو من فُتح له «الذكاء الاصطناعي» أو «المزامنة»، أو اشتراك المزامنة
//     (الخادم يتحقق من الشيء نفسه بالترخيص الموقَّع)، والمستخدم مدير أو له «كل صلاحيات واتساب».
//   • المزامنة: ترفع ما تغيّر من المواد والروابط فقط (بصمة لكل مادة)، وتسحب الطلبات الجديدة
//     كمسودات. لا تُنشأ فاتورة ولا يُخصم مخزون تلقائياً أبداً.
//   • تعمل كل 5 دقائق على الجهاز الرئيسي إن فُعّلت، ويمكن تشغيلها يدوياً.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_user.dart';
import '../services/admin_unlocks.dart';
import '../services/auth_service.dart';
import '../services/database_service.dart';
import '../services/license_service.dart';
import '../services/seat_service.dart';
import '../services/sync_perks.dart';
import '../owner/owner_access.dart';
import 'sales_agent_client.dart';
import 'sales_agent_store.dart';

class SalesAgentService {
  SalesAgentService._();

  static const _kUrl = 'sales_agent_url';
  static const _kEnabled = 'sales_agent_enabled';
  static const _kLastSync = 'sales_agent_last_sync';
  static const batchSize = 400;

  /// الترخيص يسمح بالميزة (نفس شرط الخادم).
  static bool get licensed {
    if (OwnerAccess.enabled || SyncPerks.enabled) return true;
    return AdminUnlocks.visible(AdminUnlocks.ai) || AdminUnlocks.visible(AdminUnlocks.sync);
  }

  /// يظهر للمستخدم الحالي: ترخيص + (مدير أو كل صلاحيات واتساب).
  static bool get visible {
    if (!licensed) return false;
    try {
      final a = AuthService();
      return a.isAdmin || a.hasPermission(AppPermissions.waAdmin);
    } catch (_) {
      return false;
    }
  }

  /// خادم البرنامج الرسمي: كل المحلات تتصل به افتراضياً، فلا يحتاج صاحب المحل أن يكتب رابطاً.
  static const defaultServerUrl = 'https://alnasser-sales-agent.jjeehhaaddaabbdd7.workers.dev';

  static Future<String> serverUrl() async {
    final v = (await SharedPreferences.getInstance()).getString(_kUrl) ?? '';
    return v.trim().isEmpty ? defaultServerUrl : v;
  }
  static Future<void> setServerUrl(String v) async =>
      (await SharedPreferences.getInstance()).setString(_kUrl, v.trim().replaceAll(RegExp(r'/+$'), ''));
  static Future<bool> enabled() async => (await SharedPreferences.getInstance()).getBool(_kEnabled) ?? false;
  static Future<void> setEnabled(bool v) async => (await SharedPreferences.getInstance()).setBool(_kEnabled, v);
  static Future<DateTime?> lastSync() async {
    final s = (await SharedPreferences.getInstance()).getString(_kLastSync);
    return s == null ? null : DateTime.tryParse(s);
  }

  /// عميل جاهز، أو استثناء بسبب واضح.
  static Future<SalesAgentClient> client() async {
    final url = await serverUrl();
    if (!url.startsWith('https://')) throw SalesAgentException('أدخل رابط خادم الموظف الذكي (https://...)');
    final token = LicenseService().currentToken;
    if (token == null || token.isEmpty) throw SalesAgentException('البرنامج غير مفعّل بترخيص');
    return SalesAgentClient(url, token);
  }

  static bool _running = false;

  /// رفع ما تغيّر + سحب الطلبات. [full]: رفع الكاتالوج كله من جديد (إصلاح).
  /// يعيد ملخصاً عربياً لما حدث.
  static Future<String> syncNow({bool full = false}) async {
    if (_running) return 'مزامنة جارية';
    _running = true;
    final c = await client();
    try {
      final db = await DatabaseService().database;
      await SalesAgentStore.ensure(db);
      final current = await SalesAgentStore.currentCatalog(db);
      final pushed = full ? <int, String>{} : await SalesAgentStore.pushedFingerprints(db);
      final d = SalesAgentStore.diff(current, pushed);
      final links = [
        for (final l in await SalesAgentStore.links(db)) {'key': l['link_key'], 'pid': l['product_id'], 'url': l['url']},
      ];
      // الدفعة الأولى تحمل الحذف والروابط (والمسح الكامل إن طُلب)، والباقي مواد فقط
      var first = true;
      for (var i = 0; first || i < d.changed.length; i += batchSize) {
        final chunk = d.changed.sublist(i.clamp(0, d.changed.length), (i + batchSize).clamp(0, d.changed.length));
        await c.putCatalog(products: chunk, deleted: first ? d.deleted : const [], links: first ? links : const [], full: first && full);
        final sent = {for (final p in chunk) (p['id'] as num).toInt(): d.fps[(p['id'] as num).toInt()]!};
        await SalesAgentStore.markPushed(db, sent, first ? d.deleted : const [], full: first && full);
        first = false;
      }
      final after = await SalesAgentStore.lastOrderId(db);
      final orders = await c.orders(after: after);
      if (orders.isNotEmpty) {
        await SalesAgentStore.saveOrders(db, orders);
        await c.ackOrders([for (final o in orders) (o['id'] as num).toInt()]);
      }
      await (await SharedPreferences.getInstance()).setString(_kLastSync, DateTime.now().toIso8601String());
      return 'رُفعت ${d.changed.length} مادة، حُذفت ${d.deleted.length}، روابط ${links.length}، طلبات جديدة ${orders.length}';
    } finally {
      c.close();
      _running = false;
    }
  }

  static Timer? _timer;

  /// تشغيل دوري هادئ (الجهاز الرئيسي فقط، ومن له الترخيص، وبعد تفعيلها).
  static void start() {
    _timer?.cancel();
    if (!SeatService.isPrimary) return;
    _timer = Timer.periodic(const Duration(minutes: 5), (_) => _tick());
    Future.delayed(const Duration(seconds: 45), _tick);
  }

  static Future<void> _tick() async {
    try {
      if (!licensed || !await enabled()) return;
      await syncNow();
    } catch (e) {
      debugPrint('🛍️ الموظف الذكي: $e');
    }
  }
}
