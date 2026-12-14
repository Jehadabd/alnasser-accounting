// lib/sales_agent/sales_notes_tab.dart
//
// 📝 تبويب «الأوصاف»: لكل مادة وصف قصير وأسماء يستعملها الزبائن (عامية أو شائعة)، يولّدها نموذج المحل
// مرة واحدة لكل اسم مادة، ويستعملها الموظف في البحث وفي فهم المادة.
//   • تعديلك يغلب المولَّد دائماً، و«رجوع للمولَّد» يلغي تعديلك.
//   • إذا تغيّر اسم المادة في البرنامج يُولَّد وصفها من جديد (تعديلك يبقى).
//   • «لم يفهمه»: النموذج لم يعرف ماذا تعني المادة من اسمها، فاكتب وصفها بنفسك.

part of 'sales_agent_screen.dart';

class _NotesTab extends StatefulWidget {
  const _NotesTab();
  @override
  State<_NotesTab> createState() => _NotesTabState();
}

class _NotesTabState extends State<_NotesTab> with AutomaticKeepAliveClientMixin {
  Map<String, dynamic>? _data;
  String? _error;
  bool _loading = false;
  bool _generating = false;
  String _filter = 'all';
  String _query = '';

  /// حد العرض: القائمة الكاملة قد تكون آلاف المواد، والبحث يضيّقها.
  static const _shown = 150;

  static const _filters = <(String, String)>[
    ('all', 'الكل'),
    ('unclear', 'لم يفهمه'),
    ('waiting', 'لم يُولَّد بعد'),
    ('owner', 'عدّلته أنت'),
    ('ai', 'مولَّد'),
  ];

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final c = await SalesAgentService.client();
      try {
        _data = await c.productNotes();
      } finally {
        c.close();
      }
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _generate() async {
    if (_generating) return;
    setState(() => _generating = true);
    await _run(context, () async {
      final c = await SalesAgentService.client();
      try {
        final r = await c.generateProductNotes();
        if (r['busy'] == true) return 'التوليد يعمل الآن، حدّث القائمة بعد قليل';
        final failed = (r['failed'] as num?)?.toInt() ?? 0; // الخادم يعيد عدداً
        return 'وُلّد وصف ${r['done'] ?? 0} مادة${failed > 0 ? '، وتعذّر $failed (يُعاد لاحقاً)' : ''}';
      } finally {
        c.close();
      }
    });
    if (mounted) {
      setState(() => _generating = false);
      await _load();
    }
  }

  Future<void> _save(int pid, String ok, {Object? desc = keepNoteField, Object? names = keepNoteField}) async {
    final done = await _run(context, () async {
      final c = await SalesAgentService.client();
      try {
        await c.putProductNote(pid, desc: desc, names: names);
      } finally {
        c.close();
      }
      return ok;
    });
    if (done && mounted) await _load();
  }

  List<Map<String, dynamic>> get _items =>
      ((_data?['items'] as List?) ?? const []).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();

  /// تطبيع بسيط للبحث المحلي: همزات الألف، والتاء المربوطة، والألف المقصورة، والتشكيل.
  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp('[أإآ]'), 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .replaceAll(RegExp('[\u064B-\u0652\u0640]'), '')
      .trim();

  static List<String> _names(Object? v) => ((v as List?) ?? const []).map((e) => '$e').where((e) => e.trim().isNotEmpty).toList();

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final stats = Map<String, dynamic>.from((_data?['stats'] as Map?) ?? const {});
    final q = _norm(_query);
    final all = _items;
    final list = all.where((it) {
      if (_filter != 'all' && it['state'] != _filter) return false;
      if (q.isEmpty) return true;
      final hay = _norm('${it['name']} ${it['category'] ?? ''} ${it['desc'] ?? ''} ${_names(it['names']).join(' ')}');
      return hay.contains(q);
    }).toList();
    final waiting = (stats['waiting'] ?? 0) as num;
    final uncategorized = (stats['uncategorized'] ?? 0) as num;

    return RefreshIndicator(
      onRefresh: _load,
      child: _page([
        Row(children: [
          const Expanded(
            child: SetBanner(
              'لكل مادة وصف قصير وأسماء يكتبها الزبائن، يولّدها نموذج المحل مرة واحدة لكل اسم، فيفهم الموظف المادة ويجدها '
              'حين يكتب الزبون اسماً عامياً. راجعها وعدّل ما تريد: تعديلك يغلب دائماً.',
            ),
          ),
          const SizedBox(width: 8),
          IconButton(tooltip: 'تحديث', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded)),
        ]),
        if (_loading && _data == null) const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
        if (_error != null) ...[const SizedBox(height: 8), SetBanner(_error!, kind: SetBannerKind.error)],
        if (_data != null) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            SetStatusPill('المواد: ${stats['total'] ?? 0}', ok: true, icon: Icons.inventory_2_outlined),
            SetStatusPill('مولَّد: ${stats['generated'] ?? 0}', ok: true, icon: Icons.auto_awesome_rounded),
            SetStatusPill('عدّلته: ${stats['edited'] ?? 0}', ok: true, icon: Icons.edit_outlined),
            if (((stats['unclear'] ?? 0) as num) > 0)
              SetStatusPill('لم يفهمه: ${stats['unclear']}', ok: false, icon: Icons.help_outline_rounded),
            if (waiting > 0) SetStatusPill('ينتظر: $waiting', ok: false, icon: Icons.hourglass_empty_rounded),
            if (uncategorized > 0) SetStatusPill('بلا قسم: $uncategorized', ok: false, icon: Icons.folder_off_outlined),
          ]),
          if (uncategorized > 0) ...[
            const SizedBox(height: 8),
            SetBanner(
              '$uncategorized مادة بلا قسم في البرنامج. القسم يساعد الموظف على اقتراح البدائل وعرض أقسام المحل الحقيقية؛ '
              'أضفه من بطاقة المادة وسيصل مع المزامنة التالية.',
              kind: SetBannerKind.warn,
            ),
          ],
        ],
        const SizedBox(height: 8),
        _section(
          'أوصاف المواد (${list.length})',
          [
            Row(children: [
              Expanded(
                child: TextField(
                  decoration: _dec('بحث باسم المادة أو القسم أو الوصف').copyWith(prefixIcon: const Icon(Icons.search_rounded)),
                  onChanged: (v) => setState(() => _query = v),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: kSetNavy),
                onPressed: _generating || waiting == 0 ? null : _generate,
                icon: _generating
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.auto_awesome_rounded, size: 18),
                label: const Text('ولّد الآن'),
              ),
            ]),
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final f in _filters)
                ChoiceChip(
                  label: Text(f.$2),
                  selected: _filter == f.$1,
                  onSelected: (_) => setState(() => _filter = f.$1),
                ),
            ]),
            if (_data != null && list.isEmpty) const _Hint('لا مواد بهذا الشرط.'),
            for (final it in list.take(_shown)) _noteItem(it),
            if (list.length > _shown) _Hint('يظهر أول $_shown من ${list.length}. ابحث باسم المادة لتجد غيرها.'),
          ],
          icon: Icons.description_outlined,
          color: kSetBlue,
          hint: 'الوصف يقرؤه الموظف ليفهم المادة، والأسماء الأخرى تجعل البحث يجدها. التوليد يكمل تلقائياً مع المزامنة كل 5 دقائق، '
              'ويأخذ من حد النماذج اليومي (80% منه على الأكثر).',
        ),
      ]),
    );
  }

  Widget _noteItem(Map<String, dynamic> it) {
    final pid = (it['pid'] as num).toInt();
    final state = '${it['state']}';
    final desc = '${it['desc'] ?? ''}'.trim();
    final names = _names(it['names']);
    final category = '${it['category'] ?? ''}'.trim();
    final stateText = switch (state) {
      'owner' => 'عدّلته أنت',
      'unclear' => 'النموذج لم يفهم المادة من اسمها: اكتب وصفها',
      'waiting' => 'لم يُولَّد بعد',
      _ => 'مولَّد',
    };
    return _LearnItem(
      title: '${it['name']}${category.isEmpty ? '' : '  •  $category'}',
      subtitle: [
        if (desc.isNotEmpty) desc,
        if (names.isNotEmpty) 'يسمونها: ${names.join('، ')}',
        stateText,
      ].join('\n'),
      actions: [
        _btn('تعديل', Icons.edit_outlined, primary: state == 'unclear', onTap: () => _edit(it)),
        if (state == 'owner')
          _btn('رجوع للمولَّد', Icons.undo_rounded,
              onTap: () => _save(pid, 'رجع للوصف المولَّد', desc: null, names: null)),
      ],
    );
  }

  Future<void> _edit(Map<String, dynamic> it) async {
    final pid = (it['pid'] as num).toInt();
    final descCtl = TextEditingController(text: '${it['desc'] ?? ''}');
    final namesCtl = TextEditingController(text: _names(it['names']).join('، '));
    final ai = Map<String, dynamic>.from((it['ai'] as Map?) ?? const {});
    final aiDesc = '${ai['desc'] ?? ''}'.trim();
    final aiNames = _names(ai['names']);
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: Text('${it['name']}'),
            content: SizedBox(
              width: 480,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                TextField(controller: descCtl, minLines: 2, maxLines: 4, maxLength: 160, decoration: _dec('الوصف (جملة قصيرة)')),
                const SizedBox(height: 6),
                TextField(
                  controller: namesCtl,
                  minLines: 1,
                  maxLines: 3,
                  decoration: _dec('أسماء يكتبها الزبائن', hint: 'افصل بينها بفاصلة، 5 على الأكثر'),
                ),
                if (aiDesc.isNotEmpty || aiNames.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    'المولَّد: ${aiDesc.isEmpty ? '—' : aiDesc}${aiNames.isEmpty ? '' : '\nيسمونها: ${aiNames.join('، ')}'}',
                    style: const TextStyle(color: kSetMuted, fontSize: 12.5, height: 1.5),
                  ),
                ],
              ]),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: kSetNavy),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('حفظ'),
              ),
            ],
          ),
        ),
      );
      if (ok != true) return;
      final names = namesCtl.text.split(RegExp(r'[،,\n]')).map((e) => e.trim()).where((e) => e.isNotEmpty).take(5).toList();
      await _save(pid, 'تم الحفظ', desc: descCtl.text.trim(), names: names);
    } finally {
      descCtl.dispose();
      namesCtl.dispose();
    }
  }
}
