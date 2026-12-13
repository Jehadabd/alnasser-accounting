// lib/sales_agent/sales_agent_screen.dart
//
// 🛍️ الموظف الذكي للمبيعات: يرد على زبائن فيسبوك وإنستغرام وواتساب من السحابة حتى والحاسبة مطفأة.
// بشكل شاشات الإعدادات الموحّد (settings_kit): رأس كحلي، بطاقات SetCard، وتبويبات بشكل أقراص.
// تبويبات: ربط الصفحات • المحل • المواد (أسماء أخرى وروابط) • الطلبات • التعليقات • تجربة.
// الربط اليدوي (واتساب أو تطبيق ميتا خاص بالمحل) في شاشة منفصلة، لا يظهر لمن لا يحتاجه.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../accounting/screens/acc_ui.dart' show accAppBar, accRoute;
import '../erp/erp_kit.dart' show ErpTheme;
import '../owner/agent_server/agent_server_screen.dart';
import '../owner/owner_access.dart';
import '../services/ai_models/ai_models_config.dart';
import '../services/database_service.dart';
import '../services/settings_manager.dart';
import '../widgets/settings_kit.dart';
import 'link_key.dart';
import 'sales_agent_client.dart';
import 'sales_agent_service.dart';
import 'sales_agent_store.dart';

const _fbBlue = Color(0xFF1877F2);

class SalesAgentScreen extends StatefulWidget {
  const SalesAgentScreen({super.key});

  @override
  State<SalesAgentScreen> createState() => _SalesAgentScreenState();
}

class _SalesAgentScreenState extends State<SalesAgentScreen> {
  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 6,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Theme(
          data: ErpTheme.apply(Theme.of(context)),
          child: Scaffold(
            backgroundColor: kSetBg,
            appBar: accAppBar(
              'الموظف الذكي للمبيعات',
              icon: Icons.support_agent_rounded,
              subtitle: 'يرد على زبائنك في فيسبوك وإنستغرام وواتساب حتى والحاسبة مطفأة',
            ),
            body: Column(children: [
              Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(12, 14, 12, 4),
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: kSetBorder),
                    ),
                    child: TabBar(
                      isScrollable: true,
                      tabAlignment: TabAlignment.start,
                      dividerColor: Colors.transparent,
                      indicatorSize: TabBarIndicatorSize.tab,
                      indicator: BoxDecoration(color: kSetNavy, borderRadius: BorderRadius.circular(10)),
                      labelColor: Colors.white,
                      unselectedLabelColor: kSetMuted,
                      labelStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                      unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                      tabs: const [
                        _TabLabel(Icons.hub_rounded, 'ربط الصفحات'),
                        _TabLabel(Icons.storefront_rounded, 'المحل'),
                        _TabLabel(Icons.inventory_2_outlined, 'المواد'),
                        _TabLabel(Icons.shopping_bag_outlined, 'الطلبات'),
                        _TabLabel(Icons.forum_outlined, 'التعليقات'),
                        _TabLabel(Icons.chat_bubble_outline_rounded, 'تجربة'),
                      ],
                    ),
                  ),
                ),
              ),
              const Expanded(
                child: TabBarView(children: [_ChannelsTab(), _SetupTab(), _LinksTab(), _OrdersTab(), _CommentsTab(), _TestTab()]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _TabLabel extends StatelessWidget {
  const _TabLabel(this.icon, this.text);
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) => Tab(
        height: 40,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 18),
            const SizedBox(width: 6),
            Text(text),
          ]),
        ),
      );
}

// ═══════════════════════════ أدوات صغيرة ═══════════════════════════

void _toast(BuildContext context, String msg, {bool error = false}) => setToast(context, msg, error: error);

/// ينفّذ عملية خادم ويعرض نتيجتها أو خطأها. يعيد true عند النجاح.
Future<bool> _run(BuildContext context, Future<Object?> Function() op, {String? ok}) async {
  try {
    final r = await op();
    if (context.mounted) _toast(context, ok ?? (r is String ? r : 'تم'));
    return true;
  } catch (e) {
    if (context.mounted) _toast(context, '$e', error: true);
    return false;
  }
}

/// صفحة تبويب: محتوى في الوسط بعرض مريح، كبقية شاشات الإعدادات.
Widget _page(List<Widget> children) => Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: ListView(padding: const EdgeInsets.fromLTRB(12, 10, 12, 32), children: children),
      ),
    );

/// بطاقة قسم بالشكل الموحّد (SetCard).
Widget _section(
  String title,
  List<Widget> children, {
  String? hint,
  IconData icon = Icons.tune_rounded,
  Color color = kSetNavy,
  Widget? trailing,
}) =>
    SetCard(
      title: title,
      subtitle: hint,
      icon: icon,
      color: color,
      trailing: trailing,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );

InputDecoration _dec(String label, {String? hint}) => InputDecoration(labelText: label, hintText: hint, isDense: true);

// ═══════════════════════════ المحل ═══════════════════════════

class _SetupTab extends StatefulWidget {
  const _SetupTab();
  @override
  State<_SetupTab> createState() => _SetupTabState();
}

class _SetupTabState extends State<_SetupTab> with AutomaticKeepAliveClientMixin {
  final _url = TextEditingController();
  final _shop = TextEditingController();
  final _address = TextEditingController();
  final _hours = TextEditingController();
  final _delivery = TextEditingController();
  final _extra = TextEditingController();
  final _tgToken = TextEditingController();
  final _tgChat = TextEditingController();
  bool _enabled = false;
  bool _paused = false;
  bool _showQty = false;
  String _commentsMode = 'off';
  Map<String, dynamic>? _status;
  String _statusError = '';
  bool _busy = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in [_url, _shop, _address, _hours, _delivery, _extra, _tgToken, _tgChat]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    _url.text = await SalesAgentService.serverUrl();
    _enabled = await SalesAgentService.enabled();
    if (mounted) setState(() {});
    await _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    if (_url.text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final c = await SalesAgentService.client();
      final s = await c.status();
      c.close();
      final st = Map<String, dynamic>.from(s['settings'] as Map? ?? const {});
      _shop.text = '${st['shopName'] ?? _shop.text}';
      _address.text = '${st['address'] ?? ''}';
      _hours.text = '${st['hours'] ?? ''}';
      _delivery.text = '${st['delivery'] ?? ''}';
      _extra.text = '${st['extra'] ?? ''}';
      _paused = st['paused'] == true;
      _showQty = st['showQty'] == true;
      _commentsMode = const ['off', 'approve', 'auto'].contains(st['comments']) ? '${st['comments']}' : 'off';
      _status = s;
      _statusError = '';
    } catch (e) {
      _statusError = '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<String> _saveAll() async {
    await SalesAgentService.setServerUrl(_url.text);
    await SalesAgentService.setEnabled(_enabled);
    final c = await SalesAgentService.client();
    try {
      // 🤖 النماذج والمفاتيح نفسها التي في «نماذج الذكاء الاصطناعي» (تُحفظ مشفّرة في الخادم)
      final chain = await AiModelsStore.usableChain();
      final keys = await AiModelsStore.keysByProvider();
      await c.putSettings(
        settings: {
          'shopName': _shop.text.trim(),
          'address': _address.text.trim(),
          'hours': _hours.text.trim(),
          'delivery': _delivery.text.trim(),
          'extra': _extra.text.trim(),
          'paused': _paused,
          'showQty': _showQty,
          'comments': _commentsMode,
        },
        ai: {
          'models': [for (final m in chain) {'provider': m.provider.name, 'model': m.model}],
          'keys': [
            for (final e in keys.entries)
              for (final k in e.value) {'provider': e.key.name, 'key': k.key},
          ],
        },
        telegram: _tgToken.text.trim().isEmpty ? null : {'botToken': _tgToken.text.trim(), 'chatId': _tgChat.text.trim()},
      );
      if (chain.isEmpty) return 'حُفظ — تنبيه: لا يوجد نموذج ذكاء مفعّل بمفتاح في «نماذج الذكاء الاصطناعي»';
      return 'حُفظ وأُرسل ${chain.length} نموذج';
    } finally {
      c.close();
    }
  }

  Future<void> _useBackupBot() async {
    final s = await SettingsManager.getAppSettings();
    _tgToken.text = s.telegramBotToken ?? '';
    _tgChat.text = s.telegramChannelId ?? '';
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = _status;
    final connected = s != null && _statusError.isEmpty;
    return _page([
      _section(
        'الاتصال بالخادم',
        [
          if (_busy) const LinearProgressIndicator(),
          if (_statusError.isNotEmpty) SetBanner(_statusError, kind: SetBannerKind.error),
          if (s != null) ...[
            Wrap(spacing: 6, runSpacing: 6, children: [
              SetStatusPill('المواد: ${s['counts']?['products'] ?? 0}', ok: true, icon: Icons.inventory_2_outlined),
              SetStatusPill('الروابط: ${s['counts']?['links'] ?? 0}', ok: true, icon: Icons.link_rounded),
              SetStatusPill('النماذج: ${s['ai']?['models'] ?? 0}', ok: (s['ai']?['models'] ?? 0) != 0, icon: Icons.auto_awesome_rounded),
              SetStatusPill(s['telegram'] == true ? 'تيليجرام مفعّل' : 'تيليجرام غير مفعّل', ok: s['telegram'] == true, icon: Icons.notifications_active_outlined),
            ]),
          ],
          const SizedBox(height: 6),
          SetSwitch(
            title: 'مزامنة تلقائية كل 5 دقائق',
            subtitle: 'ترفع ما تغيّر من المواد والأسعار والروابط، وتسحب طلبات الزبائن (الجهاز الرئيسي فقط)',
            icon: Icons.sync_rounded,
            value: _enabled,
            onChanged: (v) => setState(() => _enabled = v),
          ),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 8),
              title: const Text('خيارات متقدمة', style: TextStyle(fontSize: 13.5, color: kSetMuted, fontWeight: FontWeight.w600)),
              children: [
                TextField(
                  controller: _url,
                  textDirection: TextDirection.ltr,
                  decoration: _dec('رابط الخادم', hint: SalesAgentService.defaultServerUrl),
                ),
                const SizedBox(height: 4),
                const Text('مضبوط مسبقاً على خادم البرنامج. غيّره فقط إن كان لمحلك خادم خاص.',
                    style: TextStyle(fontSize: 12, color: kSetMuted)),
              ],
            ),
          ),
        ],
        icon: Icons.cloud_done_rounded,
        color: connected ? kSetGreen : kSetNavy,
        hint: connected ? 'متصل بالخادم' : null,
      ),
      _section(
        'المحل كما يعرّفه الموظف',
        [
          TextField(controller: _shop, decoration: _dec('اسم المحل')),
          const SizedBox(height: 10),
          TextField(controller: _address, decoration: _dec('العنوان')),
          const SizedBox(height: 10),
          TextField(controller: _hours, decoration: _dec('أوقات الدوام', hint: 'من 9 الصبح لـ 10 بالليل، الجمعة عطلة')),
          const SizedBox(height: 10),
          TextField(controller: _delivery, decoration: _dec('التوصيل', hint: 'توصيل لكل المحافظات، بغداد 5,000')),
          const SizedBox(height: 10),
          TextField(controller: _extra, maxLines: 3, decoration: _dec('معلومات إضافية', hint: 'الضمان، طرق الدفع، سياسة الإرجاع...')),
          const SizedBox(height: 6),
          SetSwitch(
            title: 'إظهار الكمية الدقيقة للزبون',
            subtitle: 'مطفأ: يقول «متوفر» أو «كمية قليلة» فقط',
            icon: Icons.inventory_2_outlined,
            value: _showQty,
            onChanged: (v) => setState(() => _showQty = v),
          ),
          SetSwitch(
            title: 'إيقاف الرد الآلي مؤقتاً',
            icon: Icons.pause_circle_outline_rounded,
            color: kSetOrange,
            value: _paused,
            onChanged: (v) => setState(() => _paused = v),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            initialValue: _commentsMode,
            decoration: _dec('الرد على تعليقات فيسبوك وإنستغرام'),
            items: const [
              DropdownMenuItem(value: 'off', child: Text('مطفأ')),
              DropdownMenuItem(value: 'approve', child: Text('يكتب الرد وينتظر موافقتي (موصى به)')),
              DropdownMenuItem(value: 'auto', child: Text('يرد وحده فوراً')),
            ],
            onChanged: (v) => setState(() => _commentsMode = v ?? 'off'),
          ),
        ],
        icon: Icons.storefront_rounded,
        hint: 'الأسعار والتوفر تُقرأ من المواد مباشرة؛ هنا ما لا يوجد في المواد.',
      ),
      _section(
        'تنبيهات تيليجرام',
        [
          TextField(controller: _tgToken, textDirection: TextDirection.ltr, obscureText: true, decoration: _dec('Bot Token (اتركه فارغاً لعدم التغيير)')),
          const SizedBox(height: 10),
          TextField(controller: _tgChat, textDirection: TextDirection.ltr, decoration: _dec('Chat ID')),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(onPressed: _useBackupBot, icon: const Icon(Icons.copy_all_rounded), label: const Text('استعمل بوت النسخ الاحتياطي')),
          ),
        ],
        icon: Icons.telegram,
        color: kSetBlue,
        hint: 'يصلك تنبيه عند طلب جديد، أو حين يطلب الزبون موظفاً',
      ),
      SetPrimaryButton(
        label: 'حفظ وإرسال للخادم',
        icon: Icons.save_rounded,
        busy: _busy,
        onPressed: () async {
          if (await _run(context, _saveAll)) await _refreshStatus();
        },
      ),
      const SizedBox(height: 8),
      Wrap(alignment: WrapAlignment.center, spacing: 10, runSpacing: 6, children: [
        OutlinedButton.icon(
          onPressed: () async {
            await SalesAgentService.setServerUrl(_url.text);
            if (!context.mounted) return;
            if (await _run(context, () => SalesAgentService.syncNow())) await _refreshStatus();
          },
          icon: const Icon(Icons.sync_rounded),
          label: const Text('مزامنة الآن'),
        ),
        TextButton.icon(
          onPressed: () async {
            await SalesAgentService.setServerUrl(_url.text);
            if (!context.mounted) return;
            if (await _run(context, () => SalesAgentService.syncNow(full: true))) await _refreshStatus();
          },
          icon: const Icon(Icons.restart_alt_rounded),
          label: const Text('إعادة رفع كل المواد'),
        ),
      ]),
    ]);
  }
}


// ═══════════════════════════ ربط الصفحات ═══════════════════════════

class _ChannelsTab extends StatefulWidget {
  const _ChannelsTab();
  @override
  State<_ChannelsTab> createState() => _ChannelsTabState();
}

class _ChannelsTabState extends State<_ChannelsTab> with AutomaticKeepAliveClientMixin {
  List<Map<String, dynamic>> _channels = const [];
  bool _fbLogin = false; // الخادم يدعم «تسجيل الدخول بفيسبوك»
  bool _loaded = false;
  String _error = '';
  bool _busy = false;
  Timer? _poll;
  bool _waiting = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final c = await SalesAgentService.client();
      try {
        final s = await c.status();
        _channels = [for (final x in (s['channels'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
        _fbLogin = s['fbLogin'] == true;
      } finally {
        c.close();
      }
      _error = '';
    } catch (e) {
      _error = '$e';
    }
    _loaded = true;
    if (mounted) setState(() {});
  }

  /// الربط بضغطة زر: يفتح نافذة فيسبوك في المتصفح، ثم ننتظر القناة الجديدة وحدنا.
  Future<void> _startFacebookLogin() async {
    final before = _channels.length;
    setState(() => _busy = true);
    final ok = await _run(context, () async {
      final c = await SalesAgentService.client();
      try {
        final url = await c.startFacebookLogin();
        if (!await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)) {
          throw SalesAgentException('تعذّر فتح المتصفح. افتح المتصفح يدوياً وأعد المحاولة');
        }
      } finally {
        c.close();
      }
      return 'أكمل في المتصفح: سجّل الدخول، وافق، واختر صفحة المحل';
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) return;
    _poll?.cancel();
    setState(() => _waiting = true);
    var ticks = 0;
    // نتحقق كل 5 ثوانٍ لمدة 5 دقائق (زر «تحقق الآن» متاح دائماً)
    _poll = Timer.periodic(const Duration(seconds: 5), (t) async {
      ticks++;
      await _reload();
      if (!mounted) return t.cancel();
      if (_channels.length > before || ticks >= 60) {
        t.cancel();
        setState(() => _waiting = false);
        if (_channels.length > before) _toast(context, 'تم الربط: الموظف يرد الآن على زبائنك');
      }
    });
  }

  Future<void> _unlink(Map<String, dynamic> ch) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('فك الربط؟'),
        content: Text('سيتوقف الموظف عن الرد على «${ch['label'] ?? ch['platform']}».'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kSetRed),
            onPressed: () => Navigator.pop(d, true),
            child: const Text('فك الربط'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    final ok = await _run(context, () async {
      final c = await SalesAgentService.client();
      try {
        await c.deleteChannel('${ch['platform']}', '${ch['external_id']}');
      } finally {
        c.close();
      }
      return 'فُك الربط';
    });
    if (ok) await _reload();
  }

  Future<void> _open(Widget page) async {
    await Navigator.push(context, accRoute(page));
    await _reload();
  }

  Widget _hero(Set<String> linked) {
    final any = linked.isNotEmpty;
    return SetHero(
      icon: any ? Icons.check_circle_rounded : Icons.link_rounded,
      color: any ? kSetGreen : kSetNavy,
      title: any ? 'الموظف يرد على زبائنك' : 'لم تُربط أي صفحة بعد',
      text: any
          ? 'القنوات المربوطة أدناه، ويمكنك إضافة غيرها في أي وقت.'
          : 'اربط صفحة فيسبوك وحساب إنستغرام بضغطة زر، ويبدأ الموظف بالرد فوراً.',
      status: Wrap(spacing: 6, runSpacing: 6, children: [
        SetStatusPill('فيسبوك', ok: linked.contains('facebook'), icon: Icons.facebook_rounded),
        SetStatusPill('إنستغرام', ok: linked.contains('instagram'), icon: Icons.camera_alt_rounded),
        SetStatusPill('واتساب', ok: linked.contains('whatsapp'), icon: Icons.chat_rounded),
      ]),
    );
  }

  Widget _easyCard(Set<String> linked) {
    if (!_fbLogin) {
      final owner = OwnerAccess.enabled;
      return _section(
        'اربط فيسبوك وإنستغرام بضغطة زر',
        [
          SetBanner(
            owner
                ? 'الزر يظهر هنا بعد أن تُدخل مفاتيح تطبيق ميتا في شاشة «الخادم». خطوة واحدة تفعلها مرة واحدة، فتعمل لكل المحلات.'
                : 'زر الربط لم يُفعَّل بعد. يفعّله صاحب البرنامج مرة واحدة، ثم يظهر هنا وحده.',
            kind: SetBannerKind.warn,
          ),
          const SizedBox(height: 12),
          if (owner) ...[
            SetPrimaryButton(
              label: 'فتح شاشة «الخادم»',
              icon: Icons.dns_rounded,
              onPressed: () => _open(const AgentServerScreen()),
            ),
            const SizedBox(height: 6),
          ],
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(onPressed: _reload, icon: const Icon(Icons.refresh_rounded), label: const Text('تحقق مرة أخرى')),
          ),
        ],
        icon: Icons.facebook_rounded,
        color: _fbBlue,
      );
    }
    return _section(
      'اربط فيسبوك وإنستغرام بضغطة زر',
      [
        const SetSteps([
          'اضغط الزر: تفتح نافذة فيسبوك الرسمية في المتصفح.',
          'سجّل دخولك، اضغط «متابعة»، واختر صفحة المحل.',
          'ارجع إلى البرنامج: يظهر الربط هنا وحده خلال ثوانٍ.',
        ], color: _fbBlue),
        const SizedBox(height: 6),
        SetPrimaryButton(
          label: linked.contains('facebook') ? 'ربط صفحة أخرى أو إعادة الربط' : 'اربط فيسبوك وإنستغرام',
          icon: Icons.facebook_rounded,
          color: _fbBlue,
          busy: _busy,
          onPressed: _startFacebookLogin,
        ),
        if (_waiting) ...[
          const SizedBox(height: 12),
          Row(children: [
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            const Expanded(child: Text('ننتظر إكمال الربط في المتصفح…', style: TextStyle(color: kSetMuted))),
            TextButton(onPressed: _reload, child: const Text('تحقق الآن')),
          ]),
        ],
        const SizedBox(height: 12),
        const SetBanner(
          'تحتاج صفحة فيسبوك للمحل (الحساب الشخصي لا يكفي). ولإنستغرام: حساب احترافي مربوط بالصفحة. '
          'نطلب الرد على الرسائل والتعليقات فقط، ولا ننشر شيئاً باسمك.',
        ),
        if (linked.contains('facebook') && !linked.contains('instagram')) ...[
          const SizedBox(height: 8),
          const SetBanner(
            'إنستغرام غير مربوط: حوّله لحساب احترافي، واربطه بالصفحة من مركز الحسابات، ثم اضغط الزر من جديد.',
            kind: SetBannerKind.warn,
          ),
        ],
      ],
      icon: Icons.facebook_rounded,
      color: _fbBlue,
      hint: 'دقيقتان، بلا أرقام ولا توكنات',
    );
  }

  Widget _channelRow(Map<String, dynamic> ch) {
    final p = '${ch['platform']}';
    final (IconData ic, Color c, String name) = switch (p) {
      'whatsapp' => (Icons.chat_rounded, const Color(0xFF16A34A), 'واتساب'),
      'instagram' => (Icons.camera_alt_rounded, const Color(0xFFC13584), 'إنستغرام'),
      _ => (Icons.facebook_rounded, _fbBlue, 'فيسبوك'),
    };
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(11)),
        child: Icon(ic, size: 20, color: c),
      ),
      title: Text('${ch['label'] ?? name}', style: const TextStyle(fontWeight: FontWeight.w700, color: kSetText)),
      subtitle: Text(name, style: const TextStyle(fontSize: 12.5, color: kSetMuted)),
      trailing: IconButton(
        tooltip: 'فك الربط',
        icon: const Icon(Icons.link_off_rounded, color: kSetMuted),
        onPressed: () => _unlink(ch),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    final linked = {for (final ch in _channels) '${ch['platform']}'};
    return RefreshIndicator(
      onRefresh: _reload,
      child: _page([
        if (_error.isNotEmpty) ...[
          SetBanner('تعذّر الوصول إلى الخادم: $_error', kind: SetBannerKind.error),
          const SizedBox(height: 12),
        ],
        _hero(linked),
        _easyCard(linked),
        if (_channels.isNotEmpty)
          _section('القنوات المربوطة (${_channels.length})', [for (final ch in _channels) _channelRow(ch)], icon: Icons.hub_rounded, color: kSetGreen),
        SetCard(
          title: 'واتساب وطرق أخرى',
          icon: Icons.more_horiz_rounded,
          color: kSetMuted,
          child: SetActionRow(
            icon: Icons.chat_rounded,
            color: const Color(0xFF16A34A),
            title: 'ربط واتساب، أو ربط يدوي',
            subtitle: 'واتساب لا يدخل في زر فيسبوك: يحتاج رقم WhatsApp Business وتوكن. وفيه أيضاً ربط فيسبوك يدوياً بتطبيق ميتا خاص بالمحل',
            onTap: () => _open(const _ManualLinkScreen()),
          ),
        ),
      ]),
    );
  }
}

// ═══════════════════════════ الربط اليدوي ═══════════════════════════

class _ManualLinkScreen extends StatefulWidget {
  const _ManualLinkScreen();
  @override
  State<_ManualLinkScreen> createState() => _ManualLinkScreenState();
}

class _ManualLinkScreenState extends State<_ManualLinkScreen> {
  static const _platforms = {
    'whatsapp': 'واتساب (Cloud API)',
    'facebook': 'فيسبوك (صفحة)',
    'instagram': 'إنستغرام',
  };
  String _platform = 'whatsapp';
  final _appId = TextEditingController();
  final _appSecret = TextEditingController();
  final _token = TextEditingController();
  final _pin = TextEditingController();
  Map<String, dynamic>? _metaApp;
  Map<String, dynamic>? _report; // آخر نتيجة ربط: الخطوات والتحذيرات والاختيارات
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    for (final c in [_appId, _appSecret, _token, _pin]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final c = await SalesAgentService.client();
      try {
        final s = await c.status();
        _metaApp = s['metaApp'] == null ? null : Map<String, dynamic>.from(s['metaApp'] as Map);
        if (_metaApp != null && _appId.text.isEmpty) _appId.text = '${_metaApp!['appId']}';
      } finally {
        c.close();
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _connect({String? externalId}) async {
    setState(() => _busy = true);
    try {
      final c = await SalesAgentService.client();
      try {
        _report = await c.connectChannel(platform: _platform, token: _token.text.trim(), externalId: externalId, pin: _pin.text.trim());
      } finally {
        c.close();
      }
      if (_report?['ok'] == true) {
        _token.clear();
        _pin.clear();
        await _reload();
      }
    } catch (e) {
      _report = {
        'ok': false,
        'steps': [
          {'ok': false, 'title': '$e'}
        ]
      };
    }
    if (mounted) setState(() => _busy = false);
  }

  Widget _copyRow(String label, String value) => ListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(label, style: const TextStyle(fontWeight: FontWeight.w700, color: kSetText)),
        subtitle: SelectableText(value, textDirection: TextDirection.ltr),
        trailing: IconButton(
          tooltip: 'نسخ',
          icon: const Icon(Icons.copy_rounded, size: 19),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: value));
            _toast(context, 'نُسخ');
          },
        ),
      );

  Widget _reportView() {
    final r = _report;
    if (r == null) return const SizedBox.shrink();
    final steps = [for (final x in (r['steps'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
    final warnings = [for (final w in (r['warnings'] as List? ?? const [])) '$w'];
    final choices = [for (final x in (r['choices'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 12),
      for (final s in steps) ...[
        SetBanner(
          s['fix'] == null ? '${s['title']}' : '${s['title']}\nالحل: ${s['fix']}',
          kind: s['ok'] == true ? SetBannerKind.ok : SetBannerKind.error,
        ),
        const SizedBox(height: 6),
      ],
      for (final w in warnings) ...[
        SetBanner(w, kind: SetBannerKind.warn),
        const SizedBox(height: 6),
      ],
      if (choices.isNotEmpty) ...[
        const Text('التوكن يصل إلى أكثر من واحد، اختر:', style: TextStyle(fontWeight: FontWeight.w700)),
        for (final ch in choices)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.radio_button_unchecked_rounded),
            title: Text('${ch['label']}'),
            onTap: _busy ? null : () => _connect(externalId: '${ch['id']}'),
          ),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final app = _metaApp;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SettingsScaffold(
        title: 'واتساب والربط اليدوي',
        icon: Icons.build_circle_outlined,
        subtitle: 'لواتساب، أو لمن عنده تطبيق ميتا خاص بمحله',
        children: [
          const SetBanner(
            'لفيسبوك وإنستغرام استعمل زر «اربط فيسبوك وإنستغرام» في الشاشة السابقة، فهو أسهل ولا يحتاج شيئاً من هنا.',
          ),
          const SizedBox(height: 14),
          _section(
            'ربط قناة بتوكن',
            [
              DropdownButtonFormField<String>(
                initialValue: _platform,
                decoration: _dec('المنصة'),
                items: [for (final e in _platforms.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                onChanged: (v) => setState(() {
                  _platform = v ?? 'whatsapp';
                  _report = null;
                }),
              ),
              const SizedBox(height: 10),
              TextField(
                  controller: _token,
                  textDirection: TextDirection.ltr,
                  obscureText: true,
                  decoration: _dec('توكن مستخدم النظام (System User Token)')),
              if (_platform == 'whatsapp') ...[
                const SizedBox(height: 10),
                TextField(
                    controller: _pin,
                    textDirection: TextDirection.ltr,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    obscureText: true,
                    decoration: _dec('رمز PIN من 6 أرقام (يُطلب فقط إن لم يكن الرقم مفعّلاً)')),
              ],
              const SizedBox(height: 10),
              SetPrimaryButton(
                label: 'افحص واربط',
                icon: Icons.add_link_rounded,
                busy: _busy,
                onPressed: () => _connect(),
              ),
              _reportView(),
            ],
            icon: Icons.add_link_rounded,
            hint: 'الصق التوكن فقط: البرنامج يجد الرقم أو الصفحة بنفسه ويخبرك بالخطوة الناقصة. التوكن يُرسل مشفّراً ولا يُحفظ في هذا الجهاز.',
          ),
          _section(
            'تطبيق ميتا خاص بالمحل (للمتقدمين)',
            [
              TextField(controller: _appId, textDirection: TextDirection.ltr, decoration: _dec('App ID')),
              const SizedBox(height: 10),
              TextField(
                  controller: _appSecret,
                  textDirection: TextDirection.ltr,
                  obscureText: true,
                  decoration: _dec('App Secret', hint: app == null ? null : 'محفوظ. اتركه فارغاً لعدم التغيير')),
              const SizedBox(height: 10),
              SetPrimaryButton(
                label: 'تحقق واحفظ',
                icon: Icons.verified_rounded,
                onPressed: () async {
                  if (_appSecret.text.trim().isEmpty && app != null) return;
                  final ok = await _run(context, () async {
                    final c = await SalesAgentService.client();
                    try {
                      await c.putMetaApp(_appId.text.trim(), _appSecret.text.trim());
                    } finally {
                      c.close();
                    }
                    return 'حُفظ التطبيق وتحققت منه ميتا';
                  });
                  if (ok) {
                    _appSecret.clear();
                    await _reload();
                  }
                },
              ),
              if (app != null) ...[
                const SizedBox(height: 10),
                Text('التطبيق: ${app['name'] ?? app['appId']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                _copyRow('رابط الويب هوك (Callback URL)', '${app['webhook']}'),
                _copyRow('رمز التحقق (Verify token)', '${app['verifyToken']}'),
              ],
            ],
            icon: Icons.apps_rounded,
            color: kSetMuted,
            hint: 'لا تحتاجه إن كان زر فيسبوك يعمل. هو لمن يريد تطبيق ميتا باسم محله هو.',
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════ المواد: أسماء أخرى وروابط ═══════════════════════════

class _LinksTab extends StatefulWidget {
  const _LinksTab();
  @override
  State<_LinksTab> createState() => _LinksTabState();
}

class _LinksTabState extends State<_LinksTab> {
  final _search = TextEditingController();
  final _url = TextEditingController();
  final _aliases = TextEditingController();
  List<Map<String, Object?>> _matches = const [];
  Map<String, Object?>? _product;
  List<Map<String, Object?>> _links = const [];
  List<Map<String, Object?>> _aliasRows = const [];

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _search.dispose();
    _url.dispose();
    _aliases.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final db = await DatabaseService().database;
    _links = await SalesAgentStore.links(db);
    _aliasRows = await SalesAgentStore.allAliases(db);
    if (mounted) setState(() {});
  }

  Future<void> _find(String q) async {
    if (q.trim().length < 2) return setState(() => _matches = const []);
    final db = await DatabaseService().database;
    await SalesAgentStore.ensure(db);
    final like = '%${q.trim()}%';
    _matches = await db.rawQuery('''
      SELECT id, name FROM products WHERE COALESCE(is_deleted, 0) = 0
        AND (name LIKE ? OR id IN (SELECT product_id FROM sales_agent_aliases WHERE aliases LIKE ?))
      ORDER BY name LIMIT 8''', [like, like]);
    if (mounted) setState(() {});
  }

  Future<void> _pick(Map<String, Object?> m) async {
    final db = await DatabaseService().database;
    final a = await SalesAgentStore.aliasesOf(db, (m['id'] as num).toInt());
    if (!mounted) return;
    setState(() {
      _product = m;
      _search.text = '${m['name']}';
      _aliases.text = a;
      _matches = const [];
    });
  }

  Future<void> _saveAliases() async {
    final db = await DatabaseService().database;
    await SalesAgentStore.setAliases(db, (_product!['id'] as num).toInt(), _aliases.text);
    if (!mounted) return;
    _aliases.text = await SalesAgentStore.aliasesOf(db, (_product!['id'] as num).toInt());
    if (!mounted) return;
    _toast(context, 'حُفظت — تُرفع مع المزامنة القادمة');
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    return _page([
      _section('اختر المادة', [
        TextField(controller: _search, onChanged: _find, decoration: _dec('ابحث عن المادة', hint: 'اسم المادة أو اسمها الآخر')),
        for (final m in _matches)
          ListTile(
            dense: true,
            selected: _product?['id'] == m['id'],
            title: Text('${m['name']}'),
            onTap: () => _pick(m),
          ),
      ], icon: Icons.search_rounded),
      _section('أسماء أخرى للمادة', [
        TextField(
          controller: _aliases,
          enabled: _product != null,
          minLines: 1,
          maxLines: 3,
          decoration: _dec('الأسماء التي يستعملها الزبائن', hint: 'مثلاً: وايه شحن، سلك تايب سي، type c'),
        ),
        const SizedBox(height: 10),
        FilledButton.icon(
          onPressed: _product == null ? null : _saveAliases,
          icon: const Icon(Icons.save_outlined),
          label: const Text('حفظ الأسماء'),
          style: FilledButton.styleFrom(backgroundColor: kSetNavy, minimumSize: const Size(0, 46)),
        ),
      ],
          icon: Icons.translate_rounded,
          hint: 'افصل بين الأسماء بفاصلة. اكتب الاسم الشعبي والإنكليزي والأخطاء الشائعة، فيفهم الموظف الزبون مهما كتب.'),
      _section('ربط فيديو أو منشور بالمادة', [
        TextField(controller: _url, textDirection: TextDirection.ltr, decoration: _dec('رابط الفيديو/المنشور', hint: 'https://www.tiktok.com/@shop/video/...')),
        const SizedBox(height: 10),
        FilledButton.icon(
          onPressed: _product == null
              ? null
              : () async {
                  final db = await DatabaseService().database;
                  final url = _url.text.trim();
                  if (isShortLink(url) && context.mounted) {
                    _toast(context, 'رابط مختصر: افتحه في المتصفح وانسخ الرابط الكامل', error: true);
                    return;
                  }
                  final err = await SalesAgentStore.addLink(db, (_product!['id'] as num).toInt(), url);
                  if (!context.mounted) return;
                  if (err != null) return _toast(context, err, error: true);
                  _url.clear();
                  _toast(context, 'رُبط — يُرفع مع المزامنة القادمة');
                  await _reload();
                },
          icon: const Icon(Icons.add_link_rounded),
          label: const Text('ربط بالمادة'),
          style: FilledButton.styleFrom(backgroundColor: kSetNavy, minimumSize: const Size(0, 46)),
        ),
      ], icon: Icons.add_link_rounded, hint: 'عندما يرسل الزبون هذا الرابط يعرف الموظف المادة فوراً وبلا تكلفة ذكاء.'),
      _section('الروابط (${_links.length})', [
        if (_links.isEmpty) const Text('لا توجد روابط بعد', style: TextStyle(color: kSetMuted)),
        for (final l in _links)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${l['product_name'] ?? 'مادة محذوفة'}', style: const TextStyle(fontWeight: FontWeight.w700, color: kSetText)),
            subtitle: Text('${linkPlatform('${l['link_key']}')} • ${l['url']}', textDirection: TextDirection.ltr, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: IconButton(
              tooltip: 'حذف',
              icon: const Icon(Icons.delete_outline_rounded, color: kSetRed),
              onPressed: () async {
                final db = await DatabaseService().database;
                await SalesAgentStore.removeLink(db, (l['id'] as num).toInt());
                await _reload();
              },
            ),
          ),
      ], icon: Icons.link_rounded, color: kSetGreen),
      _section('مواد لها أسماء أخرى (${_aliasRows.length})', [
        if (_aliasRows.isEmpty) const Text('لا توجد بعد', style: TextStyle(color: kSetMuted)),
        for (final a in _aliasRows)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${a['product_name']}', style: const TextStyle(fontWeight: FontWeight.w700, color: kSetText)),
            subtitle: Text('${a['aliases']}', maxLines: 2, overflow: TextOverflow.ellipsis),
            trailing: const Icon(Icons.edit_outlined, size: 20, color: kSetMuted),
            onTap: () => _pick({'id': a['product_id'], 'name': a['product_name']}),
          ),
      ], icon: Icons.translate_rounded, color: kSetGreen),
    ]);
  }
}

// ═══════════════════════════ الطلبات ═══════════════════════════

class _OrdersTab extends StatefulWidget {
  const _OrdersTab();
  @override
  State<_OrdersTab> createState() => _OrdersTabState();
}

class _OrdersTabState extends State<_OrdersTab> {
  List<Map<String, Object?>> _orders = const [];
  bool _all = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final db = await DatabaseService().database;
    _orders = await SalesAgentStore.orders(db, openOnly: !_all);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        try {
          await SalesAgentService.syncNow();
        } catch (e) {
          if (context.mounted) _toast(context, '$e', error: true);
        }
        await _reload();
      },
      child: _page([
        const SetBanner('الطلب مسودة: لا فاتورة ولا خصم مخزون حتى تُنشئ الفاتورة بنفسك.'),
        const SizedBox(height: 8),
        SetSwitch(
          title: 'عرض المنتهية أيضاً',
          icon: Icons.history_rounded,
          value: _all,
          onChanged: (v) {
            _all = v;
            _reload();
          },
        ),
        if (_orders.isEmpty) const _Empty(Icons.shopping_bag_outlined, 'لا توجد طلبات بعد', 'اسحب للأسفل للتحديث'),
        for (final o in _orders) _orderCard(o),
      ]),
    );
  }

  Widget _orderCard(Map<String, Object?> o) {
    final items = (jsonDecode('${o['items_json'] ?? '[]'}') as List).cast<Map>();
    final total = items.fold<double>(0, (s, i) => s + ((i['qty'] as num?) ?? 0) * ((i['unit_price'] as num?) ?? 0));
    final text = [
      'طلب #${o['id']} (${o['platform']})',
      '${o['customer_name'] ?? ''} — ${o['phone'] ?? ''}',
      if ('${o['address'] ?? ''}'.isNotEmpty) 'العنوان: ${o['address']}',
      for (final i in items) '• ${i['name']} × ${i['qty']} ${i['price_kind'] == 'wholesale' ? '(جملة)' : ''} = ${((i['qty'] as num) * ((i['unit_price'] as num?) ?? 0)).toStringAsFixed(0)}',
      'المجموع التقريبي: ${total.toStringAsFixed(0)}',
      if ('${o['note'] ?? ''}'.isNotEmpty) 'ملاحظة: ${o['note']}',
    ].join('\n');
    return _section('طلب #${o['id']} • ${o['customer_name'] ?? ''}', icon: Icons.receipt_long_rounded, color: kSetGreen, [
      SelectableText(text),
      const SizedBox(height: 8),
      Wrap(spacing: 8, children: [
        OutlinedButton.icon(
          onPressed: () => Clipboard.setData(ClipboardData(text: text)),
          icon: const Icon(Icons.copy_rounded),
          label: const Text('نسخ'),
        ),
        if (o['status'] == 'new') ...[
          FilledButton.icon(
            onPressed: () async {
              final db = await DatabaseService().database;
              await SalesAgentStore.setOrderStatus(db, (o['id'] as num).toInt(), 'done');
              await _reload();
            },
            icon: const Icon(Icons.check_rounded),
            label: const Text('تمت المعالجة'),
          ),
          TextButton(
            onPressed: () async {
              final db = await DatabaseService().database;
              await SalesAgentStore.setOrderStatus(db, (o['id'] as num).toInt(), 'dismissed');
              await _reload();
            },
            child: const Text('رفض'),
          ),
        ],
      ]),
    ]);
  }
}

// ═══════════════════════════ التعليقات ═══════════════════════════

class _CommentsTab extends StatefulWidget {
  const _CommentsTab();
  @override
  State<_CommentsTab> createState() => _CommentsTabState();
}

class _CommentsTabState extends State<_CommentsTab> {
  List<Map<String, dynamic>> _items = const [];
  bool _pendingOnly = true;
  String _error = '';
  final _edits = <String, (TextEditingController, TextEditingController)>{};

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    for (final e in _edits.values) {
      e.$1.dispose();
      e.$2.dispose();
    }
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final c = await SalesAgentService.client();
      try {
        _items = await c.comments(status: _pendingOnly ? 'pending' : null);
      } finally {
        c.close();
      }
      _error = '';
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() {});
  }

  (TextEditingController, TextEditingController) _ctl(Map<String, dynamic> m) {
    final key = '${m['platform']}|${m['comment_id']}';
    return _edits.putIfAbsent(key, () => (
          TextEditingController(text: '${m['reply_public'] ?? ''}'),
          TextEditingController(text: '${m['reply_private'] ?? ''}'),
        ));
  }

  static const _statusText = {
    'pending': 'ينتظر موافقتك',
    'sent': 'أُرسل',
    'partial': 'أُرسل جزء فقط',
    'skipped': 'تُجوهل',
    'failed': 'فشل الإرسال',
    'sending': 'يُرسل الآن',
    'new': 'قيد الكتابة',
  };

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: _reload,
      child: _page([
        SetSwitch(
          title: 'ما ينتظر موافقتي فقط',
          subtitle: 'الرسالة الخاصة مرة واحدة لكل تعليق، وتسمح بها ميتا خلال 7 أيام فقط',
          icon: Icons.filter_list_rounded,
          value: _pendingOnly,
          onChanged: (v) {
            _pendingOnly = v;
            _reload();
          },
        ),
        if (_error.isNotEmpty) SetBanner(_error, kind: SetBannerKind.error),
        if (_items.isEmpty && _error.isEmpty)
          const _Empty(Icons.forum_outlined, 'لا توجد تعليقات', 'فعّل الرد على التعليقات من تبويب «المحل»، ثم اسحب للتحديث'),
        for (final m in _items) _card(context, m),
      ]),
    );
  }

  Widget _card(BuildContext context, Map<String, dynamic> m) {
    final (pub, priv) = _ctl(m);
    final platform = '${m['platform']}';
    final id = '${m['comment_id']}';
    final canSend = m['status'] == 'pending' || m['status'] == 'failed';
    return _section('${platform == 'instagram' ? 'إنستغرام' : 'فيسبوك'} • ${m['from_name'] ?? 'زبون'} • ${_statusText[m['status']] ?? m['status']}', [
      SelectableText('«${m['text'] ?? ''}»'),
      if ('${m['note'] ?? ''}'.isNotEmpty) Text('${m['note']}', style: const TextStyle(color: kSetOrange, fontSize: 12)),
      const SizedBox(height: 8),
      TextField(controller: pub, enabled: canSend, maxLines: 2, decoration: _dec('الرد العلني تحت المنشور (يراه الجميع)')),
      const SizedBox(height: 8),
      TextField(controller: priv, enabled: canSend, maxLines: 3, decoration: _dec('الرسالة الخاصة للمعلّق (مرة واحدة)')),
      if (canSend) ...[
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          FilledButton.icon(
            onPressed: () async {
              final ok = await _run(context, () async {
                final c = await SalesAgentService.client();
                try {
                  final r = await c.approveComment(platform, id, publicText: pub.text.trim(), privateText: priv.text.trim());
                  return r['status'] == 'sent' ? 'أُرسل' : 'النتيجة: ${_statusText[r['status']] ?? r['status']} ${(r['errors'] as List? ?? const []).join(' • ')}';
                } finally {
                  c.close();
                }
              });
              if (ok) await _reload();
            },
            icon: const Icon(Icons.send_rounded),
            label: const Text('إرسال'),
          ),
          TextButton(
            onPressed: () async {
              final ok = await _run(context, () async {
                final c = await SalesAgentService.client();
                try {
                  await c.dismissComment(platform, id);
                  return 'تُجوهل';
                } finally {
                  c.close();
                }
              });
              if (ok) await _reload();
            },
            child: const Text('تجاهل'),
          ),
        ]),
      ],
    ]);
  }
}

// ═══════════════════════════ تجربة ═══════════════════════════

class _TestTab extends StatefulWidget {
  const _TestTab();
  @override
  State<_TestTab> createState() => _TestTabState();
}

class _TestTabState extends State<_TestTab> {
  final _text = TextEditingController();
  final _log = <(bool, String)>[];
  bool _busy = false;
  bool _reset = true;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final t = _text.text.trim();
    if (t.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _log.add((true, t));
      _text.clear();
    });
    try {
      final c = await SalesAgentService.client();
      try {
        _log.add((false, await c.testChat(t, reset: _reset)));
      } finally {
        c.close();
      }
      _reset = false;
    } on SalesAgentException catch (e) {
      _log.add((false, '⚠️ ${e.message}'));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Expanded(
        child: _page([
          const SetBanner('اكتب كأنك زبون. المحادثة تمر بالخادم والنموذج والمواد نفسها، بلا فيسبوك ولا واتساب.'),
          const SizedBox(height: 8),
          for (final (mine, msg) in _log)
            Align(
              alignment: mine ? AlignmentDirectional.centerStart : AlignmentDirectional.centerEnd,
              child: Container(
                margin: const EdgeInsets.symmetric(vertical: 4),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                constraints: const BoxConstraints(maxWidth: 520),
                decoration: BoxDecoration(
                  color: mine ? kSetNavy.withValues(alpha: 0.09) : Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: mine ? kSetNavy.withValues(alpha: 0.18) : kSetBorder),
                ),
                child: SelectableText(msg),
              ),
            ),
          if (_busy) const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator()),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.all(12),
        child: Row(children: [
          IconButton(
            tooltip: 'محادثة جديدة',
            onPressed: () => setState(() {
              _log.clear();
              _reset = true;
            }),
            icon: const Icon(Icons.refresh_rounded),
          ),
          Expanded(child: TextField(controller: _text, onSubmitted: (_) => _send(), decoration: _dec('رسالة الزبون', hint: 'عندكم شاحن سامسونج؟'))),
          const SizedBox(width: 8),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: kSetNavy, minimumSize: const Size(0, 46)),
            onPressed: _busy ? null : _send,
            icon: const Icon(Icons.send_rounded, size: 18),
            label: const Text('إرسال'),
          ),
        ]),
      ),
    ]);
  }
}

// ═══════════════════════════ حالة فارغة ═══════════════════════════

class _Empty extends StatelessWidget {
  const _Empty(this.icon, this.title, this.text);
  final IconData icon;
  final String title;
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 16),
        child: Column(children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(color: kSetNavy.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(20)),
            child: Icon(icon, size: 32, color: kSetNavy),
          ),
          const SizedBox(height: 12),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: kSetText)),
          const SizedBox(height: 4),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(color: kSetMuted, fontSize: 13)),
        ]),
      );
}
