// lib/sales_agent/sales_agent_screen.dart
//
// 🛍️ الموظف الذكي للمبيعات: يرد على زبائن فيسبوك وإنستغرام وواتساب من السحابة حتى والحاسبة مطفأة.
// تبويبات: الإعداد • القنوات • روابط المواد • الطلبات • تجربة.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/ai_models/ai_models_config.dart';
import '../services/database_service.dart';
import '../services/settings_manager.dart';
import 'link_key.dart';
import 'sales_agent_client.dart';
import 'sales_agent_service.dart';
import 'sales_agent_store.dart';

class SalesAgentScreen extends StatefulWidget {
  const SalesAgentScreen({super.key});

  @override
  State<SalesAgentScreen> createState() => _SalesAgentScreenState();
}

class _SalesAgentScreenState extends State<SalesAgentScreen> {
  static const _accent = Color(0xFF7C3AED);

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 6,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('الموظف الذكي للمبيعات'),
            backgroundColor: _accent,
            foregroundColor: Colors.white,
            bottom: const TabBar(
              isScrollable: true,
              labelColor: Colors.white,
              unselectedLabelColor: Colors.white70,
              indicatorColor: Colors.white,
              tabs: [
                Tab(icon: Icon(Icons.tune_rounded), text: 'الإعداد'),
                Tab(icon: Icon(Icons.hub_rounded), text: 'القنوات'),
                Tab(icon: Icon(Icons.link_rounded), text: 'روابط المواد'),
                Tab(icon: Icon(Icons.shopping_bag_outlined), text: 'الطلبات'),
                Tab(icon: Icon(Icons.forum_outlined), text: 'التعليقات'),
                Tab(icon: Icon(Icons.chat_bubble_outline_rounded), text: 'تجربة'),
              ],
            ),
          ),
          body: const TabBarView(children: [_SetupTab(), _ChannelsTab(), _LinksTab(), _OrdersTab(), _CommentsTab(), _TestTab()]),
        ),
      ),
    );
  }
}

// ═══════════════════════════ أدوات صغيرة ═══════════════════════════

void _toast(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
    content: Text(msg),
    backgroundColor: error ? Colors.red.shade700 : null,
  ));
}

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

Widget _section(String title, List<Widget> children, {String? hint}) => Card(
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          if (hint != null) ...[
            const SizedBox(height: 4),
            Text(hint, style: TextStyle(color: Colors.grey.shade700, fontSize: 12.5)),
          ],
          const SizedBox(height: 12),
          ...children,
        ]),
      ),
    );

InputDecoration _dec(String label, {String? hint}) =>
    InputDecoration(labelText: label, hintText: hint, border: const OutlineInputBorder(), isDense: true);

// ═══════════════════════════ الإعداد ═══════════════════════════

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
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      _section('الخادم', [
        TextField(controller: _url, textDirection: TextDirection.ltr, decoration: _dec('رابط الخادم', hint: 'https://alnasser-sales-agent.xxx.workers.dev')),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _enabled,
          onChanged: (v) => setState(() => _enabled = v),
          title: const Text('مزامنة تلقائية كل 5 دقائق'),
          subtitle: const Text('ترفع ما تغيّر من المواد والأسعار والروابط، وتسحب طلبات الزبائن (الجهاز الرئيسي فقط)'),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_statusError.isNotEmpty) Text(_statusError, style: TextStyle(color: Colors.red.shade700)),
        if (s != null) ...[
          Text('المواد في الخادم: ${s['counts']?['products'] ?? 0} • الروابط: ${s['counts']?['links'] ?? 0} • '
              'النماذج: ${s['ai']?['models'] ?? 0} • تنبيه تيليجرام: ${s['telegram'] == true ? 'نعم' : 'لا'}'),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(child: SelectableText('رابط Webhook لميتا: ${s['webhook'] ?? ''}', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12))),
            IconButton(
              tooltip: 'نسخ',
              icon: const Icon(Icons.copy_rounded, size: 18),
              onPressed: () => Clipboard.setData(ClipboardData(text: '${s['webhook'] ?? ''}')),
            ),
          ]),
        ],
      ]),
      _section('المحل كما يعرّفه الموظف', [
        TextField(controller: _shop, decoration: _dec('اسم المحل')),
        const SizedBox(height: 8),
        TextField(controller: _address, decoration: _dec('العنوان')),
        const SizedBox(height: 8),
        TextField(controller: _hours, decoration: _dec('أوقات الدوام', hint: 'من 9 الصبح لـ 10 بالليل، الجمعة عطلة')),
        const SizedBox(height: 8),
        TextField(controller: _delivery, decoration: _dec('التوصيل', hint: 'توصيل لكل المحافظات، بغداد 5,000')),
        const SizedBox(height: 8),
        TextField(controller: _extra, maxLines: 3, decoration: _dec('معلومات إضافية', hint: 'الضمان، طرق الدفع، سياسة الإرجاع...')),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _showQty,
          onChanged: (v) => setState(() => _showQty = v),
          title: const Text('إظهار الكمية الدقيقة للزبون'),
          subtitle: const Text('مطفأ: يقول «متوفر» أو «كمية قليلة» فقط'),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _paused,
          onChanged: (v) => setState(() => _paused = v),
          title: const Text('إيقاف الرد الآلي مؤقتاً'),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          value: _commentsMode,
          decoration: _dec('الرد على تعليقات فيسبوك وإنستغرام'),
          items: const [
            DropdownMenuItem(value: 'off', child: Text('مطفأ')),
            DropdownMenuItem(value: 'approve', child: Text('يكتب الرد وينتظر موافقتي (موصى به)')),
            DropdownMenuItem(value: 'auto', child: Text('يرد وحده فوراً')),
          ],
          onChanged: (v) => setState(() => _commentsMode = v ?? 'off'),
        ),
      ], hint: 'الأسعار والتوفر تُقرأ من المواد مباشرة؛ هنا ما لا يوجد في المواد.'),
      _section('تنبيهات تيليجرام (طلب جديد، زبون يطلب موظفاً)', [
        TextField(controller: _tgToken, textDirection: TextDirection.ltr, obscureText: true, decoration: _dec('Bot Token (اتركه فارغاً لعدم التغيير)')),
        const SizedBox(height: 8),
        TextField(controller: _tgChat, textDirection: TextDirection.ltr, decoration: _dec('Chat ID')),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(onPressed: _useBackupBot, icon: const Icon(Icons.copy_all_rounded), label: const Text('استعمل بوت النسخ الاحتياطي')),
        ),
      ]),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 0),
        child: Wrap(spacing: 10, runSpacing: 10, children: [
          FilledButton.icon(
            onPressed: () async {
              if (await _run(context, _saveAll)) await _refreshStatus();
            },
            icon: const Icon(Icons.save_rounded),
            label: const Text('حفظ وإرسال للخادم'),
          ),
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
      ),
    ]);
  }
}

// ═══════════════════════════ القنوات ═══════════════════════════

class _ChannelsTab extends StatefulWidget {
  const _ChannelsTab();
  @override
  State<_ChannelsTab> createState() => _ChannelsTabState();
}

class _ChannelsTabState extends State<_ChannelsTab> {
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
  List<Map<String, dynamic>> _channels = const [];
  Map<String, dynamic>? _report; // آخر نتيجة ربط: الخطوات والتحذيرات والاختيارات
  bool _busy = false;
  bool _fbLogin = false; // الخادم يدعم «تسجيل الدخول بفيسبوك» (الطريقة الثالثة)

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _poll?.cancel();
    for (final c in [_appId, _appSecret, _token, _pin]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final c = await SalesAgentService.client();
      final s = await c.status();
      c.close();
      _channels = [for (final x in (s['channels'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];
      _metaApp = s['metaApp'] == null ? null : Map<String, dynamic>.from(s['metaApp'] as Map);
      _fbLogin = s['fbLogin'] == true;
      if (_metaApp != null && _appId.text.isEmpty) _appId.text = '${_metaApp!['appId']}';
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
        title: Text(label),
        subtitle: SelectableText(value, textDirection: TextDirection.ltr),
        trailing: IconButton(
          tooltip: 'نسخ',
          icon: const Icon(Icons.copy_rounded),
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
      for (final s in steps)
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(s['ok'] == true ? Icons.check_circle_rounded : Icons.cancel_rounded,
              color: s['ok'] == true ? Colors.green.shade700 : Colors.red.shade700),
          title: Text('${s['title']}'),
          subtitle: s['fix'] == null ? null : Text('الحل: ${s['fix']}'),
        ),
      for (final w in warnings)
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(Icons.warning_amber_rounded, color: Colors.orange.shade800),
          title: Text(w),
        ),
      if (choices.isNotEmpty) ...[
        const Text('التوكن يصل إلى أكثر من واحد، اختر:'),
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

  // ───────── الربط بضغطة زر: يفتح المتصفح، ثم ننتظر القناة الجديدة وحدنا ─────────

  Timer? _poll;
  bool _waiting = false;

  Future<void> _startFacebookLogin() async {
    final before = _channels.length;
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
    if (!ok || !mounted) return;
    _poll?.cancel();
    setState(() => _waiting = true);
    var ticks = 0;
    // نتحقق كل 5 ثوانٍ لمدة 5 دقائق (مدة رابط الربط 15 دقيقة، وزر «تحقق الآن» متاح دائماً)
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

  Widget _easyCard() {
    final linked = {for (final ch in _channels) '${ch['platform']}'};
    Widget check(bool ok, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            Icon(ok ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                size: 20, color: ok ? Colors.green.shade700 : Colors.grey.shade500),
            const SizedBox(width: 8),
            Expanded(child: Text(text)),
          ]),
        );
    if (!_fbLogin) {
      return _section('اربط صفحتك بضغطة زر', [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: Colors.orange.shade50, borderRadius: BorderRadius.circular(12)),
          child: const Text(
            'الربط بضغطة زر غير مفعّل بعد على الخادم. سيظهر الزر هنا وحده حين يفعّله صاحب البرنامج، '
            'وحتى ذلك الحين يمكنك استعمال الطريقة اليدوية أدناه.',
            style: TextStyle(height: 1.6),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(onPressed: _reload, icon: const Icon(Icons.refresh_rounded), label: const Text('تحقق مرة أخرى')),
      ]);
    }
    return _section('اربط فيسبوك وإنستغرام في دقيقتين', [
      const Text('قبل أن تبدأ تأكد من:', style: TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      for (final t in const [
        'لديك صفحة فيسبوك للمحل (لا يكفي الحساب الشخصي)',
        'حساب إنستغرام «احترافي» مربوط بالصفحة، إن أردت إنستغرام',
      ])
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            Icon(Icons.info_outline_rounded, size: 20, color: Colors.blue.shade700),
            const SizedBox(width: 8),
            Expanded(child: Text(t)),
          ]),
        ),
      const SizedBox(height: 8),
      SizedBox(
        height: 52,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFF1877F2), textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          onPressed: _busy ? null : _startFacebookLogin,
          icon: const Icon(Icons.facebook_rounded),
          label: const Text('اربط فيسبوك وإنستغرام'),
        ),
      ),
      const SizedBox(height: 6),
      Text('تفتح نافذة فيسبوك الرسمية: سجّل دخولك، اضغط «متابعة»، واختر صفحة المحل. نطلب الرد على الرسائل والتعليقات فقط، ولا ننشر شيئاً.',
          style: TextStyle(color: Colors.grey.shade700, fontSize: 12.5, height: 1.5)),
      if (_waiting) ...[
        const SizedBox(height: 10),
        Row(children: [
          const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
          const Expanded(child: Text('ننتظر إكمال الربط في المتصفح…')),
          TextButton(onPressed: _reload, child: const Text('تحقق الآن')),
        ]),
      ],
      if (linked.contains('facebook') || linked.contains('instagram')) ...[
        const Divider(height: 24),
        check(linked.contains('facebook'), linked.contains('facebook') ? 'رسائل فيسبوك (ماسنجر) شغّالة' : 'فيسبوك غير مربوط'),
        check(linked.contains('instagram'), linked.contains('instagram') ? 'رسائل إنستغرام شغّالة' : 'إنستغرام غير مربوط بعد'),
        if (!linked.contains('instagram'))
          Text('لإضافة إنستغرام: حوّله لحساب احترافي واربطه بالصفحة من مركز الحسابات، ثم اضغط زر الربط من جديد.',
              style: TextStyle(color: Colors.grey.shade700, fontSize: 12.5)),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final app = _metaApp;
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      _easyCard(),
      _section('القنوات المربوطة', [
        if (_channels.isEmpty) const Text('لا توجد قنوات بعد'),
        for (final ch in _channels)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(switch ('${ch['platform']}') {
              'whatsapp' => Icons.chat_rounded,
              'instagram' => Icons.camera_alt_rounded,
              _ => Icons.facebook_rounded,
            }),
            title: Text('${ch['label'] ?? ch['platform']}'),
            subtitle: Text('${ch['external_id']}', textDirection: TextDirection.ltr),
            trailing: IconButton(
              tooltip: 'فك الربط',
              icon: const Icon(Icons.link_off_rounded),
              onPressed: () async {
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
              },
            ),
          ),
      ]),
      Card(
        margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: ValueKey(_fbLogin),
          initiallyExpanded: !_fbLogin,
          leading: const Icon(Icons.build_circle_outlined),
          title: const Text('الطريقة اليدوية (واتساب، أو تطبيق ميتا خاص بالمحل)', style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: const Text('للمتقدمين فقط: تحتاج App ID وتوكن', style: TextStyle(fontSize: 12.5)),
          childrenPadding: const EdgeInsets.only(bottom: 12),
          children: [
      _section('1) تطبيق ميتا الخاص بالمحل', [
        TextField(controller: _appId, textDirection: TextDirection.ltr, decoration: _dec('App ID')),
        const SizedBox(height: 8),
        TextField(
            controller: _appSecret,
            textDirection: TextDirection.ltr,
            obscureText: true,
            decoration: _dec('App Secret', hint: app == null ? null : 'محفوظ. اتركه فارغاً لعدم التغيير')),
        const SizedBox(height: 10),
        FilledButton.icon(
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
          icon: const Icon(Icons.verified_rounded),
          label: const Text('تحقق واحفظ'),
        ),
        if (app != null) ...[
          const SizedBox(height: 8),
          Text('التطبيق: ${app['name'] ?? app['appId']}', style: const TextStyle(fontWeight: FontWeight.w600)),
          _copyRow('رابط الويب هوك (Callback URL)', '${app['webhook']}'),
          _copyRow('رمز التحقق (Verify token)', '${app['verifyToken']}'),
        ],
      ], hint: 'مرة واحدة: أنشئ تطبيقاً في developers.facebook.com والصق رقمه وسرّه. بعدها الصق الرابط والرمز أدناه في إعداد Webhooks داخل التطبيق.'),
      _section('2) ربط قناة', [
        DropdownButtonFormField<String>(
          initialValue: _platform,
          decoration: _dec('المنصة'),
          items: [for (final e in _platforms.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
          onChanged: (v) => setState(() {
            _platform = v ?? 'whatsapp';
            _report = null;
          }),
        ),
        const SizedBox(height: 8),
        TextField(
            controller: _token,
            textDirection: TextDirection.ltr,
            obscureText: true,
            decoration: _dec('توكن مستخدم النظام (System User Token)')),
        if (_platform == 'whatsapp') ...[
          const SizedBox(height: 8),
          TextField(
              controller: _pin,
              textDirection: TextDirection.ltr,
              keyboardType: TextInputType.number,
              maxLength: 6,
              obscureText: true,
              decoration: _dec('رمز PIN من 6 أرقام (يُطلب فقط إن لم يكن الرقم مفعّلاً)')),
        ],
        const SizedBox(height: 10),
        FilledButton.icon(
          onPressed: _busy ? null : () => _connect(),
          icon: _busy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.add_link_rounded),
          label: const Text('افحص واربط'),
        ),
        _reportView(),
      ], hint: 'الصق التوكن فقط: البرنامج يجد الرقم أو الصفحة بنفسه، يفعّله، ويخبرك بالخطوة الناقصة إن وُجدت. التوكن يُرسل مشفّراً ولا يُحفظ في هذا الجهاز.'),
          ],
        ),
      ),
    ]);
  }
}

// ═══════════════════════════ روابط المواد ═══════════════════════════

class _LinksTab extends StatefulWidget {
  const _LinksTab();
  @override
  State<_LinksTab> createState() => _LinksTabState();
}

class _LinksTabState extends State<_LinksTab> {
  final _search = TextEditingController();
  final _url = TextEditingController();
  List<Map<String, Object?>> _matches = const [];
  Map<String, Object?>? _product;
  List<Map<String, Object?>> _links = const [];

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _search.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final db = await DatabaseService().database;
    _links = await SalesAgentStore.links(db);
    if (mounted) setState(() {});
  }

  Future<void> _find(String q) async {
    if (q.trim().length < 2) return setState(() => _matches = const []);
    final db = await DatabaseService().database;
    _matches = await db.rawQuery(
        "SELECT id, name FROM products WHERE COALESCE(is_deleted, 0) = 0 AND name LIKE ? ORDER BY name LIMIT 8", ['%${q.trim()}%']);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      _section('ربط فيديو أو منشور بمادة', [
        TextField(controller: _search, onChanged: _find, decoration: _dec('ابحث عن المادة', hint: 'اسم المادة')),
        for (final m in _matches)
          ListTile(
            dense: true,
            selected: _product?['id'] == m['id'],
            title: Text('${m['name']}'),
            onTap: () => setState(() {
              _product = m;
              _search.text = '${m['name']}';
              _matches = const [];
            }),
          ),
        const SizedBox(height: 8),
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
        ),
      ], hint: 'عندما يرسل الزبون هذا الرابط يعرف الموظف المادة فوراً وبلا تكلفة ذكاء.'),
      _section('الروابط (${_links.length})', [
        if (_links.isEmpty) const Text('لا توجد روابط بعد'),
        for (final l in _links)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${l['product_name'] ?? 'مادة محذوفة'}'),
            subtitle: Text('${linkPlatform('${l['link_key']}')} • ${l['url']}', textDirection: TextDirection.ltr, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: IconButton(
              tooltip: 'حذف',
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () async {
                final db = await DatabaseService().database;
                await SalesAgentStore.removeLink(db, (l['id'] as num).toInt());
                await _reload();
              },
            ),
          ),
      ]),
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
      child: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        SwitchListTile(
          value: _all,
          onChanged: (v) {
            _all = v;
            _reload();
          },
          title: const Text('عرض المنتهية أيضاً'),
          subtitle: const Text('الطلب مسودة: لا فاتورة ولا خصم مخزون حتى تُنشئ الفاتورة بنفسك'),
        ),
        if (_orders.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('لا توجد طلبات — اسحب للتحديث'))),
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
    return _section('طلب #${o['id']} • ${o['customer_name'] ?? ''}', [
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
      child: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        SwitchListTile(
          value: _pendingOnly,
          onChanged: (v) {
            _pendingOnly = v;
            _reload();
          },
          title: const Text('ما ينتظر موافقتي فقط'),
          subtitle: const Text('الرسالة الخاصة مرة واحدة لكل تعليق، وتسمح بها ميتا خلال 7 أيام فقط'),
        ),
        if (_error.isNotEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(_error, style: TextStyle(color: Colors.red.shade700))),
        if (_items.isEmpty && _error.isEmpty)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('لا توجد تعليقات — اسحب للتحديث، وفعّل الميزة من «الإعداد»'))),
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
      if ('${m['note'] ?? ''}'.isNotEmpty) Text('${m['note']}', style: TextStyle(color: Colors.orange.shade800, fontSize: 12)),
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
        child: ListView(padding: const EdgeInsets.all(12), children: [
          Text('اكتب كأنك زبون. المحادثة تمر بالخادم والنموذج والمواد نفسها، بلا فيسبوك ولا واتساب.',
              style: TextStyle(color: Colors.grey.shade700)),
          for (final (mine, msg) in _log)
            Align(
              alignment: mine ? AlignmentDirectional.centerStart : AlignmentDirectional.centerEnd,
              child: Container(
                margin: const EdgeInsets.symmetric(vertical: 4),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                constraints: const BoxConstraints(maxWidth: 520),
                decoration: BoxDecoration(
                  color: mine ? const Color(0xFFEDE9FE) : Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(14),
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
          FilledButton(onPressed: _busy ? null : _send, child: const Text('إرسال')),
        ]),
      ),
    ]);
  }
}
