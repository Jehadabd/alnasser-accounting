// lib/owner/ai_invoice/ai_server_invoice.dart
//
// 💳 قراءة فاتورة المورد بذكاء الباقة (عبر خادم الموظف الذكي) للمحل المشترك في باقة مدفوعة:
//   • قبل القراءة: الخادم يأخذ فاتورة واحدة من رصيد الباقة ويعطي «تذكرة».
//   • كل طلبات النموذج لهذه الفاتورة (القراءة، الأسطر الفائتة، المطابقة) تمر بالتذكرة — تُحسب فاتورة واحدة.
//   • مفتاح الذكاء على الخادم فقط؛ البرنامج لا يراه.
// بلا باقة مدفوعة، أو انتهى رصيد الفواتير ولدى المحل مفاتيحه: تعمل القراءة بمفاتيح المحل كما كانت.

import 'package:flutter/foundation.dart';

import '../../sales_agent/sales_agent_client.dart';
import '../../sales_agent/sales_agent_service.dart';
import '../../services/ai_models/ai_models_config.dart';
import '../../services/ai_models/ai_vision_client.dart';
import '../../services/sync_perks.dart';

/// 👁️ من يرى «فاتورة شراء بالذكاء الاصطناعي»: المالك ومشترك المزامنة (بمفاتيحه)، أو محل في باقة
/// مدفوعة تسمح بفواتير الموردين (بذكاء الباقة). الشاشات تستدعي [refresh] عند فتحها.
class AiInvoiceAccess {
  AiInvoiceAccess._();

  /// الباقة تسمح (آخر ما عرفناه من الخادم).
  static final planAllows = ValueNotifier<bool>(false);

  static bool get enabled => SyncPerks.enabled || planAllows.value;

  /// يسأل الخادم عن الباقة (محفوظ دقيقتين) — بلا طلب لمن عنده الميزة أصلاً أو بلا ترخيص للموظف.
  static Future<void> refresh() async {
    if (SyncPerks.enabled) return;
    if (!SalesAgentService.licensed) {
      planAllows.value = false;
      return;
    }
    planAllows.value = await AiServerInvoice.available();
  }
}

/// إرسال رسائل فاتورة للخادم بالتذكرة: (رسائل بصيغة OpenAI، المهلة) ← نص الرد.
typedef AiServerSend = Future<String> Function(List<Object?> messages, Duration timeout);

/// جلسة فاتورة واحدة بذكاء الباقة: تذكرتها، وطريقة إرسالها ([complete])، وما يُغلق بعدها.
/// كل فاتورة لها جلستها — فاتورتان في الوقت نفسه لا تتداخلان.
class AiServerSession {
  AiServerSession(this.ticket, this.used, this.limit, {required AiServerSend send, void Function()? onClose})
      : _send = send,
        _onClose = onClose;
  final String ticket;
  final int used;
  final int limit;
  final AiServerSend _send;
  final void Function()? _onClose;

  /// نموذج واحد باسم «ذكاء الباقة». المعرّفان فريدان لكل تذكرة: أي «استراحة» يضعها الموجّه
  /// لا تنتقل لفاتورة أخرى. المفتاح لا يُستعمل (الإرسال عبر [complete])، لكن الموجّه يحتاج واحداً.
  List<AiModelEntry> get chain => [
        AiModelEntry(provider: AiProvider.openrouter, model: 'plan-ai-${_short(ticket)}', label: 'ذكاء الباقة ($used من $limit)'),
      ];
  Map<AiProvider, List<AiKey>> get keys => {
        for (final p in AiProvider.values) p: <AiKey>[],
        AiProvider.openrouter: [AiKey(id: 'plan_$ticket', provider: AiProvider.openrouter, key: 'plan', label: 'الباقة')],
      };

  static String _short(String t) => t.length <= 8 ? t : t.substring(0, 8);

  /// بتوقيع AiVisionClient.complete: يُمرَّر لمحرك الفاتورة بدل مفاتيح المحل.
  Future<String> complete({
    required AiProvider provider,
    required String model,
    required String apiKey,
    required String prompt,
    List<AiBlob> files = const [],
    bool jsonOutput = true,
    Duration timeout = const Duration(seconds: 90),
  }) async {
    if (files.any((f) => f.isPdf)) throw AiCallException(AiErrorKind.badRequest, 'يجب تحويل صفحات الـ PDF إلى صور');
    try {
      final text = await _send(AiVisionClient.serverMessages(prompt, files), timeout + const Duration(seconds: 10));
      if (text.trim().isEmpty) throw AiCallException(AiErrorKind.empty, 'رد فارغ');
      return text;
    } on SalesAgentException catch (e) {
      final kind = switch (e.status) {
        429 => AiErrorKind.quota,
        401 || 403 => AiErrorKind.auth,
        400 || 413 => AiErrorKind.badRequest,
        null => AiErrorKind.network,
        _ => AiErrorKind.server,
      };
      throw AiCallException(kind, e.message, raw: e.message);
    }
  }

  void close() => _onClose?.call();
}

class AiServerInvoice {
  AiServerInvoice._();

  static Map<String, dynamic>? _usage;
  static DateTime? _at;

  /// مدة تذكّر حالة الباقة: قصيرة كي يظهر التجديد أو تغيير الباقة خلال دقيقتين على الأكثر.
  static const _fresh = Duration(minutes: 2);

  /// تُنسى حالة الباقة المحفوظة (بعد فشل طلب من الخادم أو تغيّر الباقة).
  static void forget() {
    _usage = null;
    _at = null;
  }

  /// الباقة تسمح بفواتير الموردين عبر الخادم؟
  static Future<bool> available() async {
    try {
      if (_usage == null || _at == null || DateTime.now().difference(_at!) > _fresh) {
        final c = await SalesAgentService.client();
        try {
          _usage = await c.usage();
        } finally {
          c.close();
        }
        _at = DateTime.now();
      }
      final u = _usage!;
      final plan = u['plan'] as Map?;
      if (plan == null || plan['active'] != true || plan['ownKeys'] == true) return false;
      if ((u['ai'] as Map?)?['platform'] != true) return false;
      final inv = (u['items'] as List? ?? const []).whereType<Map>().where((x) => x['kind'] == 'invoice').firstOrNull;
      return ((inv?['limit'] as num?) ?? 0) > 0;
    } catch (_) {
      forget();
      return false; // الخادم بعيد أو بلا ترخيص: المسار المعتاد بمفاتيح المحل
    }
  }

  /// يبدأ فاتورة من الباقة. null = لا باقة مدفوعة. يرمي SalesAgentException(429) إن انتهى الرصيد.
  /// على المستدعي إغلاق الجلسة (close) بعد الفاتورة.
  static Future<AiServerSession?> start() async {
    if (!await available()) return null;
    final c = await SalesAgentService.client();
    try {
      final Map<String, dynamic> t;
      try {
        t = await c.aiTicket();
      } finally {
        forget(); // العدّاد تغيّر، أو الباقة تغيّرت/انتهت على الخادم: نسأله من جديد في المرة القادمة
      }
      final ticket = '${t['ticket']}';
      return AiServerSession(
        ticket,
        (t['used'] as num?)?.toInt() ?? 0,
        (t['limit'] as num?)?.toInt() ?? 0,
        send: (messages, timeout) => c.aiChat(ticket, messages, timeout: timeout),
        onClose: c.close,
      );
    } catch (_) {
      c.close();
      rethrow;
    }
  }
}
