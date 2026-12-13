// lib/sales_agent/sales_learning_tab.dart
//
// 🧠 تبويب «التعلّم»: ما تعلّمه الموظف من شغل المحل، وما ينتظر موافقة صاحب المحل.
//   • أسئلة لم يعرف الموظف جوابها: تكتب الجواب مرة واحدة فيصير من معلومات المحل.
//   • أسماء تعلّمها من الطلبات: كلمة الزبون ← المادة التي طلبها (وما يحتاج أن تختار مادته).
//   • ردودك أنت على الزبائن من صندوق ميتا: لا يتعلّم منها إلا بعد موافقتك (الأسعار والأرقام محذوفة منها).
// لا شيء هنا يصل للموظف إلا بموافقتك، عدا اسم أثبته طلب زبون بمادة واحدة (وتستطيع حذفه).

part of 'sales_agent_screen.dart';

class _LearningTab extends StatefulWidget {
  const _LearningTab();
  @override
  State<_LearningTab> createState() => _LearningTabState();
}

class _LearningTabState extends State<_LearningTab> with AutomaticKeepAliveClientMixin {
  Map<String, dynamic>? _data;
  String? _error;
  bool _loading = false;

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
        _data = await c.learning();
      } finally {
        c.close();
      }
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  /// ينفّذ قراراً على الخادم ثم يعيد تحميل القائمة.
  Future<void> _act(Future<void> Function(SalesAgentClient c) op, String ok) async {
    final done = await _run(context, () async {
      final c = await SalesAgentService.client();
      try {
        await op(c);
      } finally {
        c.close();
      }
      return ok;
    });
    if (done && mounted) await _load();
  }

  List<Map<String, dynamic>> _list(String key) =>
      ((_data?[key] as List?) ?? const []).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final faq = _list('faq');
    final aliases = _list('aliases');
    final examples = _list('examples');
    final openFaq = faq.where((f) => f['status'] == 'open').toList();
    final doneFaq = faq.where((f) => f['status'] == 'approved').toList();
    final pendingAliases = aliases.where((a) => a['status'] == 'pending').toList();
    final activeAliases = aliases.where((a) => a['status'] == 'active').toList();
    final pendingExamples = examples.where((e) => e['status'] == 'pending').toList();
    final doneExamples = examples.where((e) => e['status'] == 'approved').toList();

    return RefreshIndicator(
      onRefresh: _load,
      child: _page([
        Row(children: [
          const Expanded(
            child: SetBanner(
              'الموظف يتعلّم من شغل محلك: الأسئلة التي لم يعرفها، والأسماء التي يكتبها زبائنك للمواد، وردودك أنت عليهم. '
              'لا يستعمل شيئاً منها قبل موافقتك، عدا اسم أثبته طلب زبون بمادة واحدة (تستطيع حذفه).',
            ),
          ),
          const SizedBox(width: 8),
          IconButton(tooltip: 'تحديث', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh_rounded)),
        ]),
        if (_loading && _data == null) const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
        if (_error != null) ...[const SizedBox(height: 8), SetBanner(_error!, kind: SetBannerKind.error)],
        const SizedBox(height: 8),

        // ───── أسئلة تنتظر جوابك ─────
        _section(
          'أسئلة تنتظر جوابك (${openFaq.length})',
          [
            if (openFaq.isEmpty) const _Hint('لا أسئلة الآن. حين يسأل زبون عن شيء لا يعرفه الموظف (توصيل، دفع، ضمان...) يظهر هنا.'),
            for (final f in openFaq)
              _LearnItem(
                title: '${f['question']}',
                subtitle: 'سُئل ${f['asked']} مرة',
                actions: [
                  _btn('اكتب الجواب', Icons.edit_note_rounded, primary: true, onTap: () => _answerFaq(f)),
                  _btn('تجاهل', Icons.visibility_off_outlined,
                      onTap: () => _act((c) => c.learningDecide('faq', _id(f), 'dismiss'), 'تم التجاهل')),
                ],
              ),
          ],
          icon: Icons.help_outline_rounded,
          color: kSetOrange,
          hint: 'جوابك يصير من «معلومات المحل»، فيجيب به الموظف كل زبون يسأل نفس السؤال.',
        ),

        // ───── أسماء تعلّمها من الطلبات ─────
        _section(
          'أسماء المواد التي تعلّمها من زبائنك',
          [
            if (pendingAliases.isEmpty && activeAliases.isEmpty)
              const _Hint('لا شيء بعد. حين يكتب زبون اسماً لم يجده البحث ثم يطلب المادة، يتعلّم الموظف أن هذا الاسم يعني تلك المادة.'),
            for (final a in pendingAliases)
              _LearnItem(
                title: 'الزبون كتب «${a['alias']}» ثم طلب عدة مواد: أيها يقصد؟',
                actions: [
                  for (final p in ((a['candidates'] as List?) ?? const []).whereType<Map>())
                    _btn('${p['name'] ?? 'مادة ${p['id']}'}', Icons.check_rounded,
                        onTap: () => _act((c) => c.learningDecide('alias', _id(a), 'approve', pid: (p['id'] as num).toInt()), 'تعلّم الاسم')),
                  _btn('لا شيء منها', Icons.close_rounded,
                      danger: true, onTap: () => _act((c) => c.learningDecide('alias', _id(a), 'reject'), 'تم الرفض')),
                ],
              ),
            for (final a in activeAliases)
              _LearnItem(
                title: '«${a['alias']}» ← ${(a['product'] as Map?)?['name'] ?? 'مادة محذوفة'}',
                subtitle: '${a['source'] == 'owner' ? 'أضفته أنت' : 'من طلب زبون'} • استُعمل ${a['hits']} مرة',
                actions: [
                  _btn('حذف', Icons.delete_outline_rounded,
                      danger: true, onTap: () => _act((c) => c.learningDecide('alias', _id(a), 'delete'), 'تم الحذف')),
                ],
              ),
          ],
          icon: Icons.translate_rounded,
          hint: 'البحث يضع المادة أولاً حين يكتب أي زبون هذا الاسم. الأسماء التي تكتبها أنت للمادة في تبويب «المواد» تعمل أيضاً.',
        ),

        // ───── ردودك أنت ─────
        _section(
          'ردودك على الزبائن: هل يتعلّم منها؟ (${pendingExamples.length})',
          [
            if (pendingExamples.isEmpty) const _Hint('حين ترد أنت على زبون من صندوق رسائل ميتا، يظهر ردك هنا لتقرر إن كان الموظف يتعلّم منه.'),
            for (final e in pendingExamples)
              _LearnItem(
                title: 'الزبون: ${e['question']}',
                subtitle: 'أنت: ${e['answer']}',
                actions: [
                  _btn('يتعلّم منه', Icons.check_rounded,
                      primary: true, onTap: () => _act((c) => c.learningDecide('example', _id(e), 'approve'), 'سيتعلّم منه')),
                  _btn('عدّل ثم وافق', Icons.edit_outlined, onTap: () => _editExample(e)),
                  _btn('لا', Icons.close_rounded,
                      danger: true, onTap: () => _act((c) => c.learningDecide('example', _id(e), 'reject'), 'لن يتعلّم منه')),
                ],
              ),
          ],
          icon: Icons.record_voice_over_outlined,
          color: kSetBlue,
          hint: 'الأسعار والأرقام تُحذف تلقائياً، والموظف يأخذ الأسعار من المواد دائماً. لا توافق على رد فيه اسم زبون أو عنوانه.',
        ),

        // ───── ما تعلّمه ─────
        _section(
          'أجوبتك المعتمدة (${doneFaq.length})',
          [
            for (final f in doneFaq)
              _LearnItem(
                title: '${f['question']}',
                subtitle: '${f['answer']}',
                actions: [
                  _btn('تعديل', Icons.edit_outlined, onTap: () => _answerFaq(f)),
                  _btn('حذف', Icons.delete_outline_rounded,
                      danger: true, onTap: () => _act((c) => c.learningDecide('faq', _id(f), 'delete'), 'تم الحذف')),
                ],
              ),
            const SizedBox(height: 6),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: _btn('أضف سؤالاً وجوابه', Icons.add_rounded, onTap: _addFaq),
            ),
          ],
          icon: Icons.fact_check_outlined,
          color: kSetGreen,
        ),
        if (doneExamples.isNotEmpty)
          _section(
            'ردود يتعلّم منها (${doneExamples.length})',
            [
              for (final e in doneExamples)
                _LearnItem(
                  title: 'الزبون: ${e['question']}',
                  subtitle: 'أنت: ${e['answer']}  •  استُعمل ${e['used']} مرة',
                  actions: [
                    _btn('حذف', Icons.delete_outline_rounded,
                        danger: true, onTap: () => _act((c) => c.learningDecide('example', _id(e), 'delete'), 'تم الحذف')),
                  ],
                ),
            ],
            icon: Icons.school_outlined,
            color: kSetBlue,
          ),
      ]),
    );
  }

  int _id(Map<String, dynamic> m) => (m['id'] as num).toInt();

  Future<void> _answerFaq(Map<String, dynamic> f) async {
    final r = await _askTexts(
      title: 'جواب السؤال',
      fields: [('السؤال', '${f['question'] ?? ''}', 1), ('الجواب كما تريد أن يقوله الموظف', '${f['answer'] ?? ''}', 4)],
    );
    if (r == null) return;
    await _act((c) => c.learningDecide('faq', _id(f), 'answer', question: r[0], answer: r[1]), 'تم حفظ الجواب');
  }

  Future<void> _addFaq() async {
    final r = await _askTexts(title: 'سؤال وجوابه', fields: [('السؤال', '', 1), ('الجواب', '', 4)]);
    if (r == null) return;
    await _act((c) => c.learningAdd({'kind': 'faq', 'question': r[0], 'answer': r[1]}), 'تمت الإضافة');
  }

  Future<void> _editExample(Map<String, dynamic> e) async {
    final r = await _askTexts(
      title: 'عدّل قبل أن يتعلّم منه',
      fields: [('سؤال الزبون', '${e['question'] ?? ''}', 2), ('ردك', '${e['answer'] ?? ''}', 4)],
    );
    if (r == null) return;
    await _act((c) => c.learningDecide('example', _id(e), 'approve', question: r[0], answer: r[1]), 'سيتعلّم منه');
  }

  /// نافذة بحقول نصية: (العنوان، القيمة الأولى، عدد الأسطر). يعيد القيم أو null عند الإلغاء أو حقل فارغ.
  Future<List<String>?> _askTexts({required String title, required List<(String, String, int)> fields}) async {
    final ctrls = [for (final f in fields) TextEditingController(text: f.$2)];
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: 480,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 0; i < fields.length; i++) ...[
                  TextField(controller: ctrls[i], minLines: 1, maxLines: fields[i].$3, decoration: _dec(fields[i].$1)),
                  const SizedBox(height: 10),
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
      if (ok != true) return null;
      final out = [for (final c in ctrls) c.text.trim()];
      if (out.any((t) => t.isEmpty)) {
        if (mounted) _toast(context, 'املأ كل الحقول', error: true);
        return null;
      }
      return out;
    } finally {
      for (final c in ctrls) {
        c.dispose();
      }
    }
  }
}

/// زر صغير موحّد لعناصر التعلّم.
Widget _btn(String label, IconData icon, {required VoidCallback onTap, bool primary = false, bool danger = false}) {
  final color = danger ? kSetRed : kSetNavy;
  return primary
      ? FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: color, visualDensity: VisualDensity.compact),
          onPressed: onTap,
          icon: Icon(icon, size: 17),
          label: Text(label),
        )
      : OutlinedButton.icon(
          style: OutlinedButton.styleFrom(foregroundColor: color, visualDensity: VisualDensity.compact),
          onPressed: onTap,
          icon: Icon(icon, size: 17),
          label: Text(label),
        );
}

/// عنصر واحد: نص، وسطر ثانٍ، وأزرار.
class _LearnItem extends StatelessWidget {
  const _LearnItem({required this.title, this.subtitle, this.actions = const []});
  final String title;
  final String? subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: kSetBorder),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SelectableText(title, style: const TextStyle(fontWeight: FontWeight.w700, color: kSetText, height: 1.5)),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: 4),
            SelectableText(subtitle!, style: const TextStyle(color: kSetMuted, fontSize: 13, height: 1.5)),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          ],
        ]),
      );
}

/// سطر توضيح رمادي داخل قسم فارغ.
class _Hint extends StatelessWidget {
  const _Hint(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(text, style: const TextStyle(color: kSetMuted, fontSize: 13, height: 1.5)),
      );
}
