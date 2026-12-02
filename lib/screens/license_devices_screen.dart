// lib/screens/license_devices_screen.dart
//
// 💻 الترخيص والأجهزة — شاشة واحدة بأقل خيارات:
//   • من أنا: الحساب، النمط/النوع، دور هذا الجهاز (البطاقة العليا).
//   • 🧮 الوحدات: كل حاسبة أو أندرويد أو آيفون/متصفح = وحدة، وكل شاشة إضافية على
//     الحاسبة نفسها = وحدة. الرصيد يحدده صاحب البرنامج؛ زيادته بالتواصل معه.
//   • الجهاز الرئيسي فقط: «إضافة جهاز» (رمز 10 دقائق)، «فك الربط»، و«تحرير شاشة».
//     الشاشة الإضافية تُحجز وحدها حين يُفتح البرنامج عليها — لا إعداد لها.

import '../services/admin_unlocks.dart'; // 🔓
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../services/firebase_sync/firebase_custom_config.dart';
import '../services/license_service.dart';
import 'firebase_custom_setup_screen.dart';
import '../lan/lan_bootstrap.dart' show LanRuntime;
import '../erp/erp_kit.dart' show ErpDialog;
import '../widgets/settings_kit.dart';
import 'license_screen.dart' show openSupportWhatsApp;
import '../accounting/screens/acc_ui.dart' show requirePermission;
import '../models/app_user.dart' show AppPermissions;

class LicenseDevicesScreen extends StatefulWidget {
  const LicenseDevicesScreen({super.key});

  @override
  State<LicenseDevicesScreen> createState() => _LicenseDevicesScreenState();
}

class _LicenseDevicesScreenState extends State<LicenseDevicesScreen> {
  static const _navy = Color(0xFF0F3460);
  final _license = LicenseService();
  final _df = DateFormat('yyyy/MM/dd HH:mm');

  bool _loading = false;
  String? _error;
  DevicesResult? _devices;

  @override
  void initState() {
    super.initState();
    if (_license.isMainDevice) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await _license.listDevices();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _devices = r.success ? r : null;
      _error = r.success ? null : r.message;
    });
  }

  Future<void> _refreshLicense() async {
    setState(() => _loading = true);
    final r = await _license.refreshNow();
    if (!mounted) return;
    setState(() => _loading = false);
    setToast(context, r.success ? 'تم تحديث الترخيص من السيرفر' : (r.message ?? 'تعذّر التحديث'), error: !r.success);
    if (!_license.isLicenseActivated()) {
      Navigator.of(context).pushNamedAndRemoveUntil('/license', (route) => false);
      return;
    }
    if (_license.isMainDevice) _load();
  }

  Future<void> _addDevice() async {
    final sync = _license.payload?.syncAllowed == true;
    // ⭐ حساب مزامنة والمزامنة غير مضبوطة هنا بعد: الرمز لا يحمل ربطها، فيبقى الجهاز
    //    الجديد ينتظر. نعرض ذلك قبل إنشاء الرمز لا بعده.
    if (sync && !await _syncReadyOrAsk()) return;
    if (!mounted) return;
    setState(() => _loading = true);
    // 🖧 حساب بلا مزامنة: الرئيسي يخدم الأجهزة على شبكة المحل (الجديد يرتبط به بعد الرمز).
    //    حساب مزامنة: الجهاز الإضافي مستقل يتصل عبر الإنترنت — لا يصير الرئيسي سيرفراً لأجله.
    if (!sync) await LanRuntime.ensureServerForPairing();
    final r = await _license.createPairCode();
    if (!mounted) return;
    setState(() => _loading = false);
    if (!r.success) {
      await showDialog(
        context: context,
        builder: (ctx) => ErpDialog(
          title: 'لا يمكن إضافة جهاز',
          icon: Icons.devices_other_rounded,
          color: kSetOrange,
          content: Text(r.message ?? 'تعذّر إنشاء الرمز', style: const TextStyle(height: 1.6)),
          actions: [
            TextButton.icon(
              onPressed: openSupportWhatsApp,
              icon: const Icon(Icons.chat_rounded, color: kSetGreen),
              label: const Text('تواصل عبر واتساب'),
            ),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('حسناً')),
          ],
        ),
      );
      return;
    }
    await showDialog(context: context, barrierDismissible: false, builder: (_) => _PairCodeDialog(result: r));
    if (mounted) _load();
  }

  Future<void> _unbind(LicenseDeviceInfo d) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => ErpDialog(
        title: 'فك ربط الجهاز',
        subtitle: d.name.isEmpty ? d.id : d.name,
        icon: Icons.link_off_rounded,
        color: kSetRed,
        content: const SetBanner(
          'سيتوقف البرنامج على هذا الجهاز وتتحرّر وحداته لجهاز أو شاشة أخرى. يمكنك ربطه من جديد لاحقاً.',
          kind: SetBannerKind.warn,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: kSetRed),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.link_off_rounded, size: 19),
            label: const Text('فك الربط'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _loading = true);
    final r = await _license.unbindDevice(d.id);
    if (!mounted) return;
    setState(() => _loading = false);
    setToast(context, r.success ? 'فُكّ ربط الجهاز' : (r.message ?? 'تعذّر فك الربط'), error: !r.success);
    _load();
  }

  /// تحرير آخر شاشة إضافية لحاسبة: تعود وحدتها إلى الرصيد (لجهاز أو شاشة أخرى).
  Future<void> _releaseScreen(LicenseDeviceInfo d) async {
    final name = d.name.isEmpty ? d.id : d.name;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => ErpDialog(
        title: 'تحرير شاشة',
        subtitle: name,
        icon: Icons.desktop_access_disabled_rounded,
        color: _navy,
        content: SetBanner(
          'تصير شاشات «$name» ${d.screens - 1} وتعود وحدة إلى الرصيد.\n'
          'أغلق البرنامج على الشاشة الزائدة أولاً؛ وإن فُتح عليها لاحقاً تُحجز لها وحدة من جديد إن بقي رصيد.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('تحرير شاشة')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _loading = true);
    final r = await _license.setDeviceScreens(d.id, d.screens - 1);
    if (!mounted) return;
    setState(() => _loading = false);
    setToast(context, r.success ? 'تحررت شاشة — ${_unitsText(r.used, r.max)}' : (r.message ?? 'تعذّر التحرير'),
        error: !r.success);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final data = _license.getStoredLicense();
    return SettingsScaffold(
      title: 'الترخيص والأجهزة',
      subtitle: 'معلومات الترخيص والأجهزة المرتبطة بالحساب',
      icon: Icons.verified_user_rounded,
      actions: [
        IconButton(
          tooltip: 'تفعيل هذا الجهاز بحساب ترخيص آخر أو برمز من جهاز رئيسي',
          onPressed: _loading ? null : () => Navigator.of(context).pushNamed('/license'),
          icon: const Icon(Icons.swap_horiz_rounded),
        ),
        IconButton(
          tooltip: 'تحديث الترخيص الآن',
          onPressed: _loading ? null : _refreshLicense,
          icon: const Icon(Icons.sync_rounded),
        ),
      ],
      body: data == null
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: SetBanner('الترخيص غير مفعّل على هذا الجهاز.', kind: SetBannerKind.warn),
              ),
            )
          : null,
      children: data == null
          ? null
          : [
              SetHero(
                icon: data.isMainDevice ? Icons.workspace_premium_rounded : Icons.devices_other_rounded,
                title: data.username,
                text: [
                  if (data.customer.isNotEmpty) data.customer,
                  '${data.modeLabel} • ${data.typeLabel}',
                ].join('\n'),
                status: Wrap(spacing: 8, runSpacing: 6, children: [
                  const SetStatusPill('الترخيص مفعّل', ok: true, icon: Icons.verified_rounded),
                  SetStatusPill(data.isMainDevice ? 'هذا هو الجهاز الرئيسي' : 'هذا جهاز إضافي',
                      ok: true, icon: data.isMainDevice ? Icons.star_rounded : Icons.computer_rounded),
                  if (_license.payload?.unitsModel == true)
                    SetStatusPill(_unitsText(_devices?.unitsUsed ?? _license.payload!.unitsUsed, _devices?.max ?? data.maxDevices),
                        ok: true, icon: Icons.widgets_rounded),
                ]),
              ),
              if (data.isMainDevice) _devicesCard(data) else _secondaryNote(),
              _networkCard(),
            ],
    );
  }

  /// «3 من 5 وحدات»
  static String _unitsText(int used, int max) => '$used من $max ${max == 1 ? 'وحدة' : 'وحدات'}';

  static const _unitsRule = 'كل حاسبة أو أندرويد أو آيفون/متصفح = وحدة، وكل شاشة إضافية على الحاسبة نفسها = وحدة.';

  /// 🖧 بعد إضافة الجهاز: الخطوة التالية هي ربطه بالشبكة (المكانان معاً في الإعدادات)
  Widget _networkCard() => SetCard(
        title: 'ربط الأجهزة ببعضها',
        icon: Icons.lan_rounded,
        child: SetActionRow(
          icon: Icons.lan,
          title: 'الشبكة المحلية والآيفون/المتصفح',
          subtitle: 'حاسبة السيرفر والطرفيات، ربط آيفون أو متصفح، وشبكة Wi-Fi من الحاسبة بلا راوتر',
          onTap: () {
            if (requirePermission(context, AppPermissions.networkSettings)) {
              Navigator.pushNamed(context, '/network_settings');
            }
          },
        ),
      );

  Widget _secondaryNote() => const SetCard(
        title: 'الأجهزة والشاشات',
        icon: Icons.devices_rounded,
        child: Padding(
          padding: EdgeInsets.only(top: 10),
          child: SetBanner('هذا جهاز إضافي. إضافة الأجهزة وفك ربطها وتحرير الشاشات من الجهاز الرئيسي فقط.\n$_unitsRule'),
        ),
      );

  Widget _devicesCard(LicenseData d) {
    final list = _devices?.devices ?? const <LicenseDeviceInfo>[];
    final max = _devices?.max ?? d.maxDevices;
    final used = _devices?.unitsUsed ?? list.length;
    final frac = max <= 0 ? 0.0 : (used / max).clamp(0.0, 1.0);
    final full = max > 0 && used >= max;
    return SetCard(
      title: 'الأجهزة والشاشات',
      subtitle: _unitsText(used, max),
      icon: Icons.devices_rounded,
      trailing: FilledButton.icon(
        onPressed: _loading ? null : _addDevice,
        icon: const Icon(Icons.add_to_queue_rounded, size: 19),
        label: const Text('إضافة جهاز'),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: frac),
            duration: const Duration(milliseconds: 350),
            builder: (_, v, __) => LinearProgressIndicator(
              value: _loading ? null : v,
              minHeight: 8,
              color: full ? kSetOrange : _navy,
              backgroundColor: const Color(0xFFE8EDF5),
            ),
          ),
        ),
        if (full) ...[
          const SizedBox(height: 10),
          const SetBanner('كل الوحدات مستعملة — فكّ ربط جهاز أو حرّر شاشة، أو تواصل مع صاحب البرنامج لزيادة العدد.',
              kind: SetBannerKind.warn),
        ],
        if (_error != null) ...[
          const SizedBox(height: 10),
          SetBanner(_error!, kind: SetBannerKind.error),
        ],
        const SizedBox(height: 12),
        if (list.isEmpty && !_loading && _error == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Text('لا توجد أجهزة لعرضها', textAlign: TextAlign.center, style: TextStyle(color: kSetMuted)),
          ),
        for (final dev in list) _deviceTile(dev),
        const SizedBox(height: 6),
        const SetBanner(
          '$_unitsRule\n'
          '• حاسبة أو أندرويد: «إضافة جهاز» ثم اكتب الرمز في الجهاز الجديد.\n'
          '• شاشة إضافية: افتح البرنامج عليها — تُحجز وحدها.\n'
          '• آيفون أو متصفح: من «الشبكة المحلية والآيفون/المتصفح» أدناه.\n'
          'لزيادة الوحدات تواصل مع صاحب البرنامج: ${LicenseConfig.supportPhone}',
        ),
      ]),
    );
  }

  /// حساب مزامنة: هل ربط المزامنة مضبوط على هذا الجهاز الرئيسي؟ إن لا: يُسأل المستخدم.
  /// true = أنشئ الرمز (مضبوطة، أو اختار المتابعة رغم ذلك).
  Future<bool> _syncReadyOrAsk() async {
    var ready = false;
    try {
      ready = await FirebaseCustomConfig.isCustomConfigured();
    } catch (_) {}
    if (ready || !mounted) return ready;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => ErpDialog(
        title: 'المزامنة غير مضبوطة على هذا الجهاز بعد',
        icon: Icons.cloud_off_rounded,
        color: kSetOrange,
        content: const Text(
          'حسابك يشمل المزامنة عبر الإنترنت، لكنها لم تُضبط على هذا الجهاز الرئيسي. '
          'الجهاز الإضافي يأخذ إعدادها من هنا، فإن أنشأت الرمز الآن يُضاف لكنه لا يعمل '
          'حتى تضبطها (ثم يتصل وحده).\n\n'
          'الأفضل: اضبط المزامنة أولاً ثم أنشئ الرمز.',
          style: TextStyle(height: 1.6),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          TextButton(onPressed: () => Navigator.pop(ctx, 'anyway'), child: const Text('أنشئ الرمز على أي حال')),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, 'setup'),
            icon: const Icon(Icons.cloud_sync_rounded),
            label: const Text('اضبط المزامنة الآن'),
          ),
        ],
      ),
    );
    if (choice == 'anyway') return true;
    if (choice != 'setup' || !mounted) return false;
    if (!await AdminUnlocks.confirm(context, AdminUnlocks.fb) || !mounted) return false; // 🔓
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const FirebaseCustomSetupScreen()));
    try {
      ready = await FirebaseCustomConfig.isCustomConfigured();
    } catch (_) {}
    if (!mounted) return false;
    if (!ready) {
      setToast(context, 'لم تُضبط المزامنة بعد — اضبطها ثم اضغط «إضافة جهاز» من جديد', error: true);
      return false;
    }
    return true;
  }

  Widget _deviceTile(LicenseDeviceInfo dev) {
    final c = dev.isMain ? _navy : (dev.isWeb ? const Color(0xFF6D28D9) : const Color(0xFF0E7490));
    final units = dev.screens <= 1 ? 'وحدة' : (dev.screens == 2 ? 'شاشتان • وحدتان' : '${dev.screens} شاشات • ${dev.screens} وحدات');
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: dev.isThis ? const Color(0xFFF0FDF4) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: dev.isThis ? kSetGreen.withValues(alpha: 0.35) : kSetBorder),
      ),
      child: Material(type: MaterialType.transparency, child: ListTile(
        contentPadding: const EdgeInsetsDirectional.fromSTEB(12, 6, 6, 6),
        leading: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: dev.isMain ? c : c.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(dev.isMain ? Icons.star_rounded : (dev.isWeb ? Icons.phone_iphone_rounded : Icons.computer_rounded),
              color: dev.isMain ? Colors.white : c),
        ),
        title: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(dev.name.isEmpty ? dev.id : dev.name,
              style: const TextStyle(fontWeight: FontWeight.w800, color: kSetText)),
          _chip(dev.isMain ? 'رئيسي' : (dev.isWeb ? 'آيفون/متصفح' : 'إضافي'), c),
          _chip(units, kSetMuted),
          if (dev.isThis) _chip('هذا الجهاز', kSetGreen),
        ]),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            [
              if (dev.firstSeen != null) 'رُبط ${_df.format(dev.firstSeen!)}',
              if (dev.lastSeen != null) 'آخر تحقق ${_df.format(dev.lastSeen!)}',
            ].join('  •  '),
            style: const TextStyle(fontSize: 12, color: kSetMuted),
          ),
        ),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          if (dev.screens > 1)
            IconButton(
              tooltip: 'تحرير شاشة (تعود وحدتها إلى الرصيد)',
              style: IconButton.styleFrom(backgroundColor: const Color(0xFFF1F5F9)),
              icon: const Icon(Icons.desktop_access_disabled_rounded, color: _navy),
              onPressed: _loading ? null : () => _releaseScreen(dev),
            ),
          if (!dev.isMain) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'فك الربط',
              style: IconButton.styleFrom(backgroundColor: const Color(0xFFFEF2F2)),
              icon: const Icon(Icons.link_off_rounded, color: kSetRed),
              onPressed: _loading ? null : () => _unbind(dev),
            ),
          ],
        ]),
      )),
    );
  }

  static Widget _chip(String t, Color c) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: c.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(10)),
        child: Text(t, style: TextStyle(fontSize: 11, color: c, fontWeight: FontWeight.w800)),
      );
}

class _PairCodeDialog extends StatefulWidget {
  const _PairCodeDialog({required this.result});
  final PairCodeResult result;

  @override
  State<_PairCodeDialog> createState() => _PairCodeDialogState();
}

class _PairCodeDialogState extends State<_PairCodeDialog> {
  Timer? _t;
  bool _copied = false;
  // السيرفر يعيد وقت الانتهاء؛ إن غاب (احتياط) نفترض 10 دقائق من الآن بدل الانهيار عند «!».
  late final DateTime _expiresAt = widget.result.expiresAt ?? DateTime.now().add(const Duration(minutes: 10));
  late final int _totalSeconds = _expiresAt.difference(DateTime.now()).inSeconds.clamp(1, 1 << 30).toInt();

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final code = widget.result.code ?? '';
    final left = _expiresAt.difference(DateTime.now());
    final expired = left.isNegative;
    final mm = left.inMinutes.remainder(60).toString().padLeft(2, '0');
    final ss = left.inSeconds.remainder(60).toString().padLeft(2, '0');
    final frac = expired ? 0.0 : (left.inSeconds / _totalSeconds).clamp(0.0, 1.0);
    final c = expired ? kSetMuted : const Color(0xFF0F3460);

    return ErpDialog(
      title: 'رمز إضافة جهاز',
      subtitle: 'يُستعمل مرة واحدة • الوحدات ${widget.result.used}/${widget.result.max}',
      icon: Icons.add_to_queue_rounded,
      width: 460,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SetSteps([
          'في الجهاز الجديد افتح البرنامج.',
          'اختر «جهاز إضافي».',
          'اكتب الرمز التالي — على شبكة هذا المحل يرتبط بهذه الحاسبة وحده، ومن فرع آخر يتصل بالمزامنة عبر الإنترنت.',
        ]),
        const SizedBox(height: 8),
        Directionality(
          textDirection: TextDirection.ltr,
          child: Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
            for (final ch in code.split(''))
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 46,
                height: 58,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: expired ? const Color(0xFFF1F5F9) : const Color(0xFFEFF4FF),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.withValues(alpha: 0.30), width: 1.4),
                ),
                child: Text(ch,
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      color: c,
                      decoration: expired ? TextDecoration.lineThrough : null,
                    )),
              ),
          ]),
        ),
        const SizedBox(height: 16),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: frac,
            minHeight: 6,
            color: frac < 0.2 ? kSetOrange : const Color(0xFF0F3460),
            backgroundColor: const Color(0xFFE8EDF5),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          expired ? 'انتهت صلاحية الرمز — أغلق وأنشئ رمزاً جديداً' : 'صالح لمدة $mm:$ss',
          textAlign: TextAlign.center,
          style: TextStyle(color: expired ? kSetRed : kSetMuted, fontWeight: FontWeight.w700),
        ),
      ]),
      actions: [
        TextButton.icon(
          onPressed: expired || code.isEmpty
              ? null
              : () async {
                  await Clipboard.setData(ClipboardData(text: code));
                  if (mounted) setState(() => _copied = true);
                },
          icon: Icon(_copied ? Icons.check_rounded : Icons.copy_rounded, size: 18),
          label: Text(_copied ? 'نُسخ' : 'نسخ الرمز'),
        ),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('تم')),
      ],
    );
  }
}
