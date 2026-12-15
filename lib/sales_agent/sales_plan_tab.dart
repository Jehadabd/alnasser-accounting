// lib/sales_agent/sales_plan_tab.dart
//
// 💳 تبويب «الباقة»: باقة الموظف الذكي واستهلاكها (المستعمل والمتبقي لكل بند)، وتوزيع الرصيد
// (ما لا تحتاجه من الصور/البصمات/الفواتير يتحول ردود واتساب)، وتنبيهات تيليغرام بضغطة، وطلب ربط واتساب.
// الحدود والأسعار على الخادم (cloud/sales_agent/src/plans.js)، والشاشة تعرض فقط.

part of 'sales_agent_screen.dart';

const _waGreen = Color(0xFF16A34A);

/// يفتح رابطاً في المتصفح أو تيليغرام، ويرمي رسالة مفهومة إن فشل.
Future<void> _openUrl(String url) async {
  if (!url.startsWith('https://') || !await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)) {
    throw SalesAgentException('تعذّر فتح الرابط: $url');
  }
}

/// للتجارب: تبويب «الباقة» وحده (بلا بقية شاشة الموظف).
@visibleForTesting
class SalesPlanTabForTest extends StatelessWidget {
  const SalesPlanTabForTest({super.key});
  @override
  Widget build(BuildContext context) => const _PlanTab();
}

class _PlanTab extends StatefulWidget {
  const _PlanTab();
  @override
  State<_PlanTab> createState() => _PlanTabState();
}

class _PlanTabState extends State<_PlanTab> with AutomaticKeepAliveClientMixin {
  Map<String, dynamic>? _u;
  String _error = '';
  bool _loaded = false;
  bool _busy = false;
  final Map<String, int> _alloc = {};
  bool _allocDirty = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final c = await SalesAgentService.client();
      try {
        _u = await c.usage();
      } finally {
        c.close();
      }
      _alloc
        ..clear()
        ..addAll({for (final e in Map<String, dynamic>.from((_u?['alloc'] as Map?) ?? const {}).entries) e.key: (e.value as num).toInt()});
      _allocDirty = false;
      _error = '';
    } catch (e) {
      _error = '$e';
    }
    _loaded = true;
    if (mounted) setState(() {});
  }

  List<Map<String, dynamic>> get _items => [for (final x in (_u?['items'] as List? ?? const [])) Map<String, dynamic>.from(x as Map)];

  Future<void> _saveAlloc() async {
    setState(() => _busy = true);
    final ok = await _run(context, () async {
      final c = await SalesAgentService.client();
      try {
        await c.setAllocation(_alloc);
      } finally {
        c.close();
      }
      return 'حُفظ التوزيع: ما تركته صار ردود واتساب';
    });
    if (mounted) setState(() => _busy = false);
    if (ok) await _reload();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    final plan = _u?['plan'] as Map?;
    return RefreshIndicator(
      onRefresh: _reload,
      child: _page([
        if (_error.isNotEmpty) ...[
          SetBanner('تعذّر الوصول إلى الخادم: $_error', kind: SetBannerKind.error),
          const SizedBox(height: 12),
        ],
        if (plan == null && '${_u?['stopped'] ?? ''}'.isNotEmpty)
          const SetHero(
            icon: Icons.pause_circle_outline_rounded,
            color: kSetRed,
            title: 'أُلغيت باقة الموظف الذكي',
            text: 'الموظف متوقف وإعداداتك وربط صفحاتك محفوظة كما هي. تواصل مع صاحب البرنامج لتفعيل باقة.',
          )
        else if (plan == null)
          const SetHero(
            icon: Icons.workspace_premium_outlined,
            color: kSetNavy,
            title: 'لا باقة مسجّلة للموظف الذكي',
            text: 'الموظف يعمل بمفاتيح الذكاء التي أدخلتها وبحدّه اليومي. للاشتراك في باقة تواصل مع صاحب البرنامج.',
          )
        else ...[
          _planHero(Map<String, dynamic>.from(plan)),
          _usageCard(Map<String, dynamic>.from(plan)),
          if (plan['ownKeys'] != true) _allocCard(),
        ],
        const _TelegramEasyCard(),
        const _WhatsAppEasyCard(),
      ]),
    );
  }

  Widget _planHero(Map<String, dynamic> p) {
    final active = p['active'] == true;
    final until = p['until'] is num && p['until'] > 0 ? DateTime.fromMillisecondsSinceEpoch((p['until'] as num).toInt()) : null;
    final renew = DateTime.fromMillisecondsSinceEpoch((p['cycleEnd'] as num).toInt());
    String d(DateTime x) => '${x.year}/${x.month}/${x.day}';
    return SetHero(
      icon: active ? Icons.workspace_premium_rounded : Icons.pause_circle_outline_rounded,
      color: active ? kSetGreen : kSetRed,
      title: 'باقة ${p['label']}',
      text: active
          ? 'الرصيد الشهري يتجدد في ${d(renew)}${until == null ? '' : ' • الاشتراك حتى ${d(until)}'}'
          : 'انتهى الاشتراك: الموظف متوقف وإعداداتك محفوظة. جدّد مع صاحب البرنامج.',
      status: Wrap(spacing: 6, runSpacing: 6, children: [
        SetStatusPill('${p['pages']} صفحة فيسبوك/إنستغرام', ok: true, icon: Icons.facebook_rounded),
        SetStatusPill(p['waNumbers'] == 0 ? 'بلا واتساب' : '${p['waNumbers']} رقم واتساب', ok: p['waNumbers'] != 0, icon: Icons.chat_rounded),
        if (p['weeklyReport'] == true) const SetStatusPill('تقرير أسبوعي', ok: true, icon: Icons.insights_rounded),
        if (p['ownKeys'] == true) const SetStatusPill('بمفاتيحك', ok: true, icon: Icons.key_rounded),
      ]),
    );
  }

  Widget _usageCard(Map<String, dynamic> p) {
    final rows = <Widget>[];
    for (final it in _items) {
      if (it['metered'] != true) continue;
      final limit = (it['limit'] as num?)?.toInt() ?? 0;
      final used = (it['used'] as num?)?.toInt() ?? 0;
      if (limit <= 0 && used == 0) continue;
      final frac = limit <= 0 ? 1.0 : (used / limit).clamp(0.0, 1.0);
      final color = frac >= 1 ? kSetRed : frac >= 0.8 ? kSetOrange : kSetGreen;
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text('${it['label']}${it['daily'] == true ? ' (اليوم)' : ''}', style: const TextStyle(fontWeight: FontWeight.w700, color: kSetText))),
            Text('$used من $limit', style: TextStyle(color: color, fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(value: frac, minHeight: 8, color: color, backgroundColor: kSetBorder),
          ),
          if (frac >= 1)
            const Padding(
              padding: EdgeInsets.only(top: 3),
              child: Text('اكتمل: الرد الآلي على هذا البند متوقف حتى يتجدد، وبقية المنصات تعمل.', style: TextStyle(fontSize: 12, color: kSetRed)),
            ),
        ]),
      ));
    }
    final bonus = (_u?['waBonus'] as num?)?.toInt() ?? 0;
    return _section(
      'الاستهلاك',
      [
        ...rows,
        if (bonus > 0) ...[
          const SizedBox(height: 6),
          SetBanner('ردود واتساب تشمل $bonus رداً إضافياً من الرصيد الذي حوّلته.', kind: SetBannerKind.ok),
        ],
      ],
      icon: Icons.data_usage_rounded,
      color: kSetBlue,
      hint: 'يصلك تنبيه عند 80% وعند الاكتمال',
      trailing: IconButton(tooltip: 'تحديث', onPressed: _reload, icon: const Icon(Icons.refresh_rounded)),
    );
  }

  Widget _allocCard() {
    const transferable = ['invoice', 'image', 'voice_in', 'voice_out'];
    final rows = <Widget>[];
    for (final it in _items) {
      final k = '${it['kind']}';
      final base = (it['base'] as num?)?.toInt() ?? 0;
      if (!transferable.contains(k) || base <= 0) continue;
      final want = _alloc[k] ?? base;
      rows.add(Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(children: [
          SizedBox(width: 170, child: Text('${it['label']}', style: const TextStyle(color: kSetText, fontWeight: FontWeight.w600))),
          Expanded(
            child: Slider(
              value: want.toDouble(),
              min: 0,
              max: base.toDouble(),
              divisions: base >= 10 ? 10 : base,
              label: '$want',
              onChanged: _busy
                  ? null
                  : (v) => setState(() {
                        _alloc[k] = v.round();
                        _allocDirty = true;
                      }),
            ),
          ),
          SizedBox(width: 72, child: Text('$want / $base', textAlign: TextAlign.end, style: const TextStyle(color: kSetMuted))),
        ]),
      ));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return _section(
      'توزيع الرصيد',
      [
        const Text('لا تحتاج كل البنود؟ قلّل ما لا تستعمله، وما تتركه يتحول تلقائياً إلى ردود واتساب إضافية.',
            style: TextStyle(color: kSetMuted, fontSize: 13)),
        ...rows,
        const SizedBox(height: 8),
        SetPrimaryButton(label: 'حفظ التوزيع', icon: Icons.swap_horiz_rounded, busy: _busy, onPressed: _allocDirty ? _saveAlloc : null),
      ],
      icon: Icons.tune_rounded,
      color: kSetNavy,
    );
  }
}

// ═══════════════════════════ تيليغرام بضغطة ═══════════════════════════

class _TelegramEasyCard extends StatefulWidget {
  const _TelegramEasyCard();
  @override
  State<_TelegramEasyCard> createState() => _TelegramEasyCardState();
}

class _TelegramEasyCardState extends State<_TelegramEasyCard> {
  Map<String, dynamic>? _tg;
  bool _busy = false;
  Timer? _poll;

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
        _tg = Map<String, dynamic>.from(((await c.usage())['telegram'] as Map?) ?? const {});
      } finally {
        c.close();
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _link() async {
    setState(() => _busy = true);
    final ok = await _run(context, () async {
      final c = await SalesAgentService.client();
      try {
        await _openUrl(await c.telegramLink());
      } finally {
        c.close();
      }
      return 'في تيليغرام اضغط «ابدأ» (Start) وانتهى';
    });
    if (mounted) setState(() => _busy = false);
    if (!ok) return;
    _poll?.cancel();
    var ticks = 0;
    _poll = Timer.periodic(const Duration(seconds: 4), (t) async {
      ticks++;
      await _reload();
      if (!mounted || _tg?['linked'] == true || ticks >= 75) {
        t.cancel();
        if (mounted && _tg?['linked'] == true) _toast(context, 'تم ربط تيليغرام ✅');
      }
    });
  }

  Future<void> _call(Future<Object?> Function(SalesAgentClient c) op, String done) async {
    setState(() => _busy = true);
    await _run(context, () async {
      final c = await SalesAgentService.client();
      try {
        await op(c);
      } finally {
        c.close();
      }
      return done;
    });
    if (mounted) setState(() => _busy = false);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final tg = _tg;
    if (tg == null) return const SizedBox.shrink();
    if (tg['ownBot'] == true) {
      return _section('تنبيهات تيليغرام', [const SetBanner('مفعّلة ببوتك الخاص (من تبويب «المحل»).', kind: SetBannerKind.ok)],
          icon: Icons.telegram, color: kSetBlue);
    }
    if (tg['platformBot'] != true) return const SizedBox.shrink();
    final linked = tg['linked'] == true;
    return _section(
      'تنبيهات تيليغرام',
      [
        if (linked) ...[
          SetBanner('مربوط${tg['linkedName'] == null ? '' : ' بحساب ${tg['linkedName']}'}: تصلك الطلبات والزبائن المنتظرون وتنبيهات الاستهلاك.',
              kind: SetBannerKind.ok),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _call((c) => c.telegramTest(), 'أُرسلت رسالة تجربة'),
              icon: const Icon(Icons.send_rounded),
              label: const Text('رسالة تجربة'),
            ),
            TextButton.icon(
              onPressed: _busy ? null : () => _call((c) => c.telegramUnlink(), 'فُك ربط تيليغرام'),
              icon: const Icon(Icons.link_off_rounded),
              label: const Text('فك الربط'),
            ),
          ]),
        ] else ...[
          const SetSteps(['اضغط الزر: يفتح تيليغرام على بوت التنبيهات.', 'اضغط «ابدأ» (Start).', 'انتهى — يظهر هنا «مربوط» خلال ثوانٍ.'], color: kSetBlue),
          const SizedBox(height: 6),
          SetPrimaryButton(label: 'اربط تيليغرام', icon: Icons.telegram, color: kSetBlue, busy: _busy, onPressed: _link),
        ],
      ],
      icon: Icons.telegram,
      color: kSetBlue,
      hint: 'ضغطة واحدة، بلا توكن ولا أرقام',
    );
  }
}

// ═══════════════════════════ واتساب بطلب واحد ═══════════════════════════

class _WhatsAppEasyCard extends StatefulWidget {
  const _WhatsAppEasyCard();
  @override
  State<_WhatsAppEasyCard> createState() => _WhatsAppEasyCardState();
}

class _WhatsAppEasyCardState extends State<_WhatsAppEasyCard> {
  Map<String, dynamic>? _wa;
  final _phone = TextEditingController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final c = await SalesAgentService.client();
      try {
        _wa = await c.whatsapp();
      } finally {
        c.close();
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _request() async {
    setState(() => _busy = true);
    final ok = await _run(context, () async {
      final c = await SalesAgentService.client();
      try {
        await c.requestWhatsapp(_phone.text.trim());
      } finally {
        c.close();
      }
      return 'وصل طلبك: سنتواصل معك على الرقم لإكمال الربط';
    });
    if (mounted) setState(() => _busy = false);
    if (ok) await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final wa = _wa;
    if (wa == null) return const SizedBox.shrink();
    final allowed = wa['allowed'];
    final channels = (wa['channels'] as List? ?? const []);
    final req = wa['request'] as Map?;
    final List<Widget> body;
    if (allowed == 0) {
      body = [const SetBanner('واتساب غير متاح في باقتك الحالية. رقِّ باقتك مع صاحب البرنامج لتفعيله.', kind: SetBannerKind.warn)];
    } else if (channels.isNotEmpty) {
      body = [
        SetBanner('مربوط: ${channels.map((c) => (c as Map)['label'] ?? 'واتساب').join('، ')} — الموظف يرد على زبائن واتساب.', kind: SetBannerKind.ok),
      ];
    } else if (req != null && req['status'] == 'new') {
      body = [
        SetBanner('طلبك قيد التنفيذ للرقم ${req['phone']}. سنتواصل معك لإكمال الربط (رسالة تأكيد من واتساب/فيسبوك).',
            kind: SetBannerKind.info),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(onPressed: _reload, icon: const Icon(Icons.refresh_rounded), label: const Text('تحقق الآن')),
        ),
      ];
    } else {
      body = [
        if (req != null && req['status'] == 'rejected')
          SetBanner('لم يكتمل الطلب السابق${req['note'] == null ? '' : ': ${req['note']}'}. يمكنك الطلب مجدداً.', kind: SetBannerKind.warn),
        const SetSteps([
          'اكتب رقم واتساب المحل (رقم لا تستعمله في تطبيق واتساب العادي، أو رقم واتساب أعمال).',
          'اضغط «اطلب الربط»: نجهّز الرقم ونتواصل معك لتأكيده برسالة.',
          'يصلك تنبيه «تم الربط» ويبدأ الموظف بالرد على واتساب.',
        ], color: _waGreen),
        const SizedBox(height: 8),
        TextField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          textDirection: TextDirection.ltr,
          decoration: _dec('رقم واتساب مع رمز الدولة', hint: '9647701234567'),
        ),
        const SizedBox(height: 10),
        SetPrimaryButton(label: 'اطلب الربط', icon: Icons.chat_rounded, color: _waGreen, busy: _busy, onPressed: _request),
      ];
    }
    return _section('واتساب', body, icon: Icons.chat_rounded, color: _waGreen, hint: 'بلا توكنات ولا لوحات: نحن نكمل الربط');
  }
}
