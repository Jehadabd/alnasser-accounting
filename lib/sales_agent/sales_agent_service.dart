// lib/sales_agent/sales_agent_service.dart
//
// 🛍️ الموظف الذكي للمبيعات — جانب البرنامج:
//   • من يحق له: حساب المالك، أو من فُتح له «الذكاء الاصطناعي» أو «المزامنة»، أو اشتراك المزامنة
//     (الخادم يتحقق من الشيء نفسه بالترخيص الموقَّع)، والمستخدم مدير أو له «كل صلاحيات واتساب».
//   • المزامنة: ترفع ما تغيّر من المواد والروابط فقط (بصمة لكل مادة) كل 5 دقائق على الجهاز الرئيسي.
//   • التحديث الفوري: اتصال WebSocket دائم (/live) يصل منه حدث لحظة تسجيل طلب أو تعليق، فيسحب
//     البرنامج فوراً. احتياطاً: سؤال خفيف (/inbox) كل 8 ثوانٍ إن انقطع الاتصال، وكل دقيقة وهو متصل.
//     الشاشات تستمع إلى [changes] وتعيد التحميل وحدها.
//   • لا تُنشأ فاتورة ولا يُخصم مخزون تلقائياً: «موافقة» تفتح فاتورة جاهزة يحفظها صاحب المحل.

import 'dart:async';
import 'dart:io' show WebSocket;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../models/app_user.dart';
import '../services/admin_unlocks.dart';
import '../services/auth_service.dart';
import '../services/database_service.dart';
import '../services/license_service.dart';
import '../services/seat_service.dart';
import '../services/smart_search/smart_search_db.dart';
import '../services/sync_perks.dart';
import '../owner/owner_access.dart';
import 'company_info.dart';
import 'order_matcher.dart';
import 'sales_agent_client.dart';
import 'sales_agent_store.dart';

class SalesAgentService {
  SalesAgentService._();

  static const _kUrl = 'sales_agent_url';
  static const _kEnabled = 'sales_agent_enabled';
  static const _kLastSync = 'sales_agent_last_sync';
  static const _kSuggestRelated = 'sales_agent_suggest_related';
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
  /// «اقتراح مواد مرتبطة»: عند تفعيله تُرفع مع كل مادة أقوى المواد التي تُباع معها (من «البحث الذكي»).
  static Future<bool> suggestRelated() async => (await SharedPreferences.getInstance()).getBool(_kSuggestRelated) ?? false;
  static Future<void> setSuggestRelated(bool v) async => (await SharedPreferences.getInstance()).setBool(_kSuggestRelated, v);

  static Future<DateTime?> lastSync() async {
    final s = (await SharedPreferences.getInstance()).getString(_kLastSync);
    return s == null ? null : DateTime.tryParse(s);
  }

  /// عميل جاهز، أو استثناء بسبب واضح.
  /// للتجارب: عميل بخادم وهمي بدل الخادم الحقيقي والترخيص.
  @visibleForTesting
  static SalesAgentClient Function()? clientForTest;

  static Future<SalesAgentClient> client() async {
    final forTest = clientForTest;
    if (forTest != null) return forTest();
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
      Map<int, List<int>>? related;
      if (await suggestRelated()) {
        try {
          related = await SmartSearchDatabase.instance.strongAssociations();
        } catch (e) {
          debugPrint('🛍️ المواد المرتبطة: $e');
        }
      }
      final current = await SalesAgentStore.currentCatalog(db, related: related);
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
      // 🏢 معلومات الشركة من الإعدادات هي تعريف المحل عند الموظف: تُرسل حين تتغير فقط
      try {
        await pushCompanyInfo(c);
      } catch (e) {
        debugPrint('🛍️ معلومات الشركة: $e');
      }
      // فواتير كُتبت يدوياً لطلبات مفتوحة: تُربط بها حين تكون المطابقة مؤكدة (الزبون والمواد)
      var linked = 0;
      try {
        linked = await OrderMatcher.reconcile(db);
        if (linked > 0) {
          await refreshCounts(db);
          bump();
        }
      } catch (e) {
        debugPrint('🛍️ ربط الفواتير بالطلبات: $e');
      }
      // بعد رفع الكميات الجديدة فقط: الطلبات التي صارت فاتورة أو رُفضت يُفك حجزها في الخادم
      final closed = await _reportClosed(c, db);
      final got = await _pullOrders(c, db);
      await (await SharedPreferences.getInstance()).setString(_kLastSync, DateTime.now().toIso8601String());
      return 'رُفعت ${d.changed.length} مادة، حُذفت ${d.deleted.length}، روابط ${links.length}، طلبات جديدة $got'
          '${linked > 0 ? '، رُبط $linked بفواتير يدوية' : ''}${closed > 0 ? '، أُغلقت $closed' : ''}';
    } finally {
      c.close();
      _running = false;
    }
  }

  /// يبلغ الخادم بالطلبات التي صارت فاتورة أو رُفضت (أو أُرجعت بعد الرفض) حتى يفك حجز كميتها.
  static Future<int> _reportClosed(SalesAgentClient c, DatabaseExecutor db) async {
    final pending = await SalesAgentStore.ordersToReport(db);
    var n = 0;
    for (final e in pending.entries) {
      for (var i = 0; i < e.value.length; i += 200) {
        final ids = e.value.sublist(i, (i + 200).clamp(0, e.value.length));
        await c.closeOrders(ids, e.key);
        await SalesAgentStore.markReported(db, ids, e.key);
        n += ids.length;
      }
    }
    return n;
  }

  /// يرسل معلومات الشركة (الاسم، العنوان، الهواتف، النشاط) إن تغيّرت منذ آخر إرسال، أو دائماً مع [force].
  static Future<bool> pushCompanyInfo(SalesAgentClient c, {bool force = false}) async {
    final info = await CompanyInfo.read();
    if (info.isEmpty) return false;
    if (!force && !await CompanyInfo.changedSinceLastPush(info)) return false;
    await c.putSettings(settings: info.toSettings());
    await CompanyInfo.markPushed(info);
    return true;
  }

  /// بعد حفظ أي فاتورة: إن كانت هناك طلبات مفتوحة نزامن بعد ثوانٍ، فتُربط الفاتورة اليدوية بطلبها
  /// ويُفك حجزه فوراً بدل انتظار الدورة القادمة (5 دقائق). لا يرمي ولا يؤخر الحفظ.
  static void afterInvoiceSaved() {
    try {
      if (!SeatService.isPrimary || openOrders.value <= 0) return;
      syncSoon();
    } catch (e) {
      debugPrint('🛍️ بعد حفظ الفاتورة: $e');
    }
  }

  /// مزامنة قريبة بعد حفظ فاتورة طلب أو رفضه (على الجهاز الرئيسي)، حتى لا يبقى الحجز حتى الدورة القادمة.
  static Timer? _soon;
  static void syncSoon() {
    if (!SeatService.isPrimary) return;
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 4), _tick);
  }

  /// يسحب الطلبات الجديدة ويحفظها ويؤكد استلامها. يعيد عددها.
  static Future<int> _pullOrders(SalesAgentClient c, DatabaseExecutor db) async {
    final orders = await c.orders(after: await SalesAgentStore.lastOrderId(db));
    if (orders.isEmpty) return 0;
    await SalesAgentStore.saveOrders(db, orders);
    await c.ackOrders([for (final o in orders) (o['id'] as num).toInt()]);
    await refreshCounts(db);
    bump();
    return orders.length;
  }

  // ───────────────────────── التحديث الفوري ─────────────────────────

  /// عدد الطلبات المفتوحة (للشارة على زر الصفحة الرئيسية).
  static final openOrders = ValueNotifier<int>(0);

  /// عدد التعليقات التي تنتظر موافقتك.
  static final pendingComments = ValueNotifier<int>(0);

  /// المجموع (للشارة الحمراء على زر «الطلبات والتعليقات» في الصفحة الرئيسية).
  static final inboxCount = ValueNotifier<int>(0);
  static void _sum() => inboxCount.value = openOrders.value + pendingComments.value;

  /// يزيد كلما وصل طلب أو تغيّرت التعليقات أو أُغلق طلب: الشاشات تستمع وتعيد التحميل.
  static final changes = ValueNotifier<int>(0);
  static void bump() => changes.value++;

  static const liveEvery = Duration(seconds: 8);
  static Timer? _live;
  static bool _polling = false;
  static bool _pollAgain = false;
  static DateTime _lastPoll = DateTime.fromMillisecondsSinceEpoch(0);
  static String _commentsStamp = '';
  static int _fails = 0;
  static DateTime _retryAt = DateTime.fromMillisecondsSinceEpoch(0);

  static Future<void> refreshCounts([DatabaseExecutor? db]) async {
    try {
      openOrders.value = await SalesAgentStore.openOrdersCount(db ?? await DatabaseService().database);
      _sum();
    } catch (_) {}
  }

  /// سؤال خفيف للخادم؛ يسحب الطلبات فقط إن وصل جديد. الأخطاء تُبطئ المحاولة (حتى 5 دقائق) ولا تُزعج.
  static Future<void> pollNow({bool force = false}) async {
    if (_polling) {
      // حدث وصل أثناء سؤال جارٍ: نعيد السؤال بعده حتى لا يضيع.
      if (force) _pollAgain = true;
      return;
    }
    if (!force && DateTime.now().isBefore(_retryAt)) return;
    // وهو متصل بالحدث الفوري يكفي سؤال احتياطي كل دقيقة.
    if (!force && _ws != null && DateTime.now().difference(_lastPoll) < const Duration(seconds: 60)) return;
    _polling = true;
    _lastPoll = DateTime.now();
    SalesAgentClient? c;
    try {
      if (!licensed || !await enabled()) return;
      final db = await DatabaseService().database;
      c = await client();
      final box = await c.inbox();
      final last = (box['last_order_id'] as num?)?.toInt() ?? 0;
      // الطلبات تُسحب على الجهاز الرئيسي فقط (هو من يحفظها في القاعدة)، حتى لا تُسحب مرتين.
      if (SeatService.isPrimary && last > await SalesAgentStore.lastOrderId(db)) await _pullOrders(c, db);
      pendingComments.value = (box['pending_comments'] as num?)?.toInt() ?? 0;
      _sum();
      final stamp = '${box['comments_stamp'] ?? ''}';
      if (stamp != _commentsStamp) {
        _commentsStamp = stamp;
        bump();
      }
      await refreshCounts(db);
      _fails = 0;
      _retryAt = DateTime.fromMillisecondsSinceEpoch(0);
    } catch (e) {
      _fails++;
      _retryAt = DateTime.now().add(Duration(seconds: math.min(300, 8 << math.min(_fails, 5))));
      debugPrint('🛍️ تحديث الطلبات: $e');
    } finally {
      c?.close();
      _polling = false;
      if (_pollAgain) {
        _pollAgain = false;
        unawaited(pollNow(force: true));
      }
    }
  }

  // ───────────────────────── الحدث الفوري (WebSocket) ─────────────────────────

  static WebSocket? _ws;
  static bool _wsConnecting = false;
  static int _wsFails = 0;
  static Timer? _wsRetry;

  /// متصل الآن بالحدث الفوري؟
  static bool get liveConnected => _ws != null;

  static Future<void> _connectLive() async {
    if (_wsConnecting || _ws != null) return;
    _wsConnecting = true;
    try {
      if (!licensed || !await enabled()) {
        _scheduleLive(const Duration(minutes: 1));
        return;
      }
      final c = await client();
      final WebSocket ws;
      try {
        ws = await c.live();
      } finally {
        c.close();
      }
      _ws = ws;
      _wsFails = 0;
      ws.listen((_) => pollNow(force: true), onDone: _liveDown, onError: (_) => _liveDown(), cancelOnError: true);
      unawaited(pollNow(force: true)); // ما فات أثناء الانقطاع
    } catch (e) {
      _wsFails++;
      debugPrint('🛍️ الحدث الفوري: $e');
      _scheduleLive();
    } finally {
      _wsConnecting = false;
    }
  }

  static void _liveDown() {
    _ws = null;
    _wsFails++;
    _scheduleLive();
  }

  /// إعادة الاتصال بتباطؤ متدرج (2، 4، 8… حتى دقيقتين).
  static void _scheduleLive([Duration? after]) {
    _wsRetry?.cancel();
    _wsRetry = Timer(after ?? Duration(seconds: math.min(120, 2 << math.min(_wsFails, 6))), _connectLive);
  }

  static Timer? _timer;

  /// تشغيل دوري هادئ: التحديث الفوري على كل جهاز يراه، ورفع المواد على الجهاز الرئيسي فقط.
  static void start() {
    _timer?.cancel();
    _live?.cancel();
    _live = Timer.periodic(liveEvery, (_) => pollNow());
    Future.delayed(const Duration(seconds: 3), () => pollNow(force: true));
    _scheduleLive(const Duration(seconds: 2));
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
