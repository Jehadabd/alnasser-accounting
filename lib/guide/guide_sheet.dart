// lib/guide/guide_sheet.dart
//
// ✨ نافذة «مساعد الناصر»: سؤال ← شروح من الخريطة فوراً (بلا إنترنت) ← وإن لم تكفِ، جواب النموذج.
// كل شرح فيه زرّان: «أرني الطريق» (إطار أحمر على الأزرار الحقيقية) و«انتقل الآن».

import 'dart:async';

import 'package:flutter/material.dart';

import 'guide_coach.dart';
import 'guide_kb.dart';
import 'guide_service.dart';

/// يفتح المساعد. [service] للتجارب.
Future<void> showGuide(BuildContext context, {GuideService? service, String? question}) async {
  final kb = await GuideKb.load();
  if (!context.mounted) return;
  final pick = await showDialog<(GuideTopic, GuideMode)>(
    context: context,
    builder: (_) => GuideSheet(kb: kb, service: service ?? GuideService(), initial: question),
  );
  if (pick != null) unawaited(GuideCoach.instance.start(pick.$1, pick.$2));
}

class GuideSheet extends StatefulWidget {
  const GuideSheet({super.key, required this.kb, required this.service, this.initial});
  final GuideKb kb;
  final GuideService service;
  final String? initial;

  @override
  State<GuideSheet> createState() => _GuideSheetState();
}

class _GuideSheetState extends State<GuideSheet> {
  final _q = TextEditingController();
  final _focus = FocusNode();
  List<GuideHit> _hits = const [];
  bool _asked = false; // سُئل شيء
  bool _confident = false;
  bool _thinking = false;
  GuideAnswer? _answer;
  String? _error;
  int _waitLeft = 0;
  Timer? _countdown;
  int _ask = 0;

  static const suggestions = [
    'كيف أضيف مادة جديدة؟',
    'ما هي كلفة القطعة؟',
    'ما هي الكمية الافتتاحية؟',
    'كيف أغيّر سعر البيع في الكاشير؟',
    'أين أجد المواد؟',
    'كيف أضيف موظفاً؟',
  ];

  @override
  void initState() {
    super.initState();
    final q = widget.initial;
    if (q != null && q.trim().isNotEmpty) {
      _q.text = q;
      WidgetsBinding.instance.addPostFrameCallback((_) => _submit());
    }
  }

  @override
  void dispose() {
    _countdown?.cancel();
    _q.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _submit([String? text]) {
    if (text != null) _q.text = text;
    final q = _q.text.trim();
    if (q.isEmpty) return;
    final hits = widget.kb.search(q, limit: 4);
    final sure = GuideKb.confident(hits);
    setState(() {
      _asked = true;
      _hits = sure ? hits.take(2).toList() : hits.take(3).toList();
      _confident = sure;
      _answer = null;
      _error = null;
    });
    if (!sure) _askModel();
  }

  Future<void> _askModel({int attempt = 0}) async {
    final q = _q.text.trim();
    if (q.isEmpty) return;
    final my = ++_ask;
    _countdown?.cancel();
    setState(() {
      _thinking = true;
      _error = null;
      _waitLeft = 0;
    });
    try {
      final a = await widget.service.ask(widget.kb, q, hints: [for (final h in _hits) h.topic.id]);
      if (!mounted || my != _ask) return;
      setState(() {
        _answer = a;
        _thinking = false;
      });
    } on GuideException catch (e) {
      if (!mounted || my != _ask) return;
      if (e.busy && attempt < 2) {
        // ⏳ «انتظر»: نعيد المحاولة وحدنا بعد المدة التي يطلبها الخادم
        _waitLeft = (e.retryAfter ?? const Duration(seconds: 10)).inSeconds;
        setState(() => _error = e.message);
        _countdown = Timer.periodic(const Duration(seconds: 1), (t) {
          if (!mounted || my != _ask) return t.cancel();
          setState(() => _waitLeft--);
          if (_waitLeft <= 0) {
            t.cancel();
            _askModel(attempt: attempt + 1);
          }
        });
        return;
      }
      setState(() {
        _thinking = false;
        _error = e.message;
      });
    }
  }

  void _go(GuideTopic t, GuideMode m) => Navigator.of(context).pop((t, m));

  @override
  Widget build(BuildContext context) {
    final phone = MediaQuery.sizeOf(context).width < 600;
    return Dialog(
      insetPadding: EdgeInsets.symmetric(horizontal: phone ? 10 : 40, vertical: phone ? 16 : 32),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 760),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            decoration: const BoxDecoration(
              gradient: LinearGradient(colors: [Color(0xFF4F46E5), Color(0xFF7C3AED)]),
              borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
            ),
            child: Row(children: [
              const Icon(Icons.auto_awesome_rounded, color: Colors.white),
              const SizedBox(width: 8),
              const Expanded(
                child: Text('مساعد الناصر',
                    style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
              ),
              IconButton(
                tooltip: 'إغلاق',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded, color: Colors.white),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            child: TextField(
              key: const ValueKey('guideQuestion'),
              controller: _q,
              focusNode: _focus,
              autofocus: true,
              maxLength: GuideService.maxQuestion,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                hintText: 'اسأل عن البرنامج: كيف أدخل إلى المواد؟',
                counterText: '',
                suffixIcon: IconButton(
                  key: const ValueKey('guideSend'),
                  tooltip: 'اسأل',
                  onPressed: _submit,
                  icon: const Icon(Icons.send_rounded),
                ),
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text('يشرح البرنامج فقط ولا يرى بياناتك. لا تكتب أسماء زبائن أو أرقاماً خاصة: السؤال قد يُرسل لخدمة ذكاء اصطناعي.',
                style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B))),
          ),
          const SizedBox(height: 6),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 16),
              children: [
                if (!_asked)
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final s in suggestions) ActionChip(label: Text(s), onPressed: () => _submit(s)),
                  ]),
                if (_asked && _hits.isEmpty && !_thinking && _answer == null && _error == null)
                  const Text('لا يوجد شرح مطابق. جرّب كلمات أخرى.'),
                if (_answer != null) _AnswerCard(answer: _answer!, onGo: _go),
                if (_thinking)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Row(children: [
                      const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(_waitLeft > 0 ? '${_error ?? 'المساعد مشغول'} — انتظر $_waitLeft ثانية، سأحاول وحدي…' : 'المساعد يفكّر…'),
                      ),
                    ]),
                  ),
                if (_error != null && !_thinking)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(_error!, style: const TextStyle(color: Color(0xFFB91C1C))),
                  ),
                if (_hits.isNotEmpty) ...[
                  if (_answer != null || !_confident)
                    const Padding(
                      padding: EdgeInsets.only(top: 10, bottom: 4),
                      child: Text('شروح قريبة:', style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF475569))),
                    ),
                  for (final h in _hits)
                    if (h.topic.id != _answer?.topic?.id) _TopicCard(topic: h.topic, onGo: _go),
                ],
                if (_asked && _confident && _answer == null && !_thinking)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      key: const ValueKey('guideAskAi'),
                      onPressed: _askModel,
                      icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                      label: const Text('لم أجد جوابي — اسأل المساعد الذكي'),
                    ),
                  ),
              ],
            ),
          ),
        ]),
      ),
    );
  }
}

class _AnswerCard extends StatelessWidget {
  const _AnswerCard({required this.answer, required this.onGo});
  final GuideAnswer answer;
  final void Function(GuideTopic, GuideMode) onGo;

  @override
  Widget build(BuildContext context) {
    final t = answer.topic;
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF5F3FF),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFDDD6FE)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.auto_awesome_rounded, size: 18, color: Color(0xFF6D28D9)),
          const SizedBox(width: 6),
          const Text('المساعد الذكي', style: TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF6D28D9))),
          if (answer.cached) const Text('  • من الذاكرة', style: TextStyle(fontSize: 11, color: Color(0xFF7C3AED))),
        ]),
        const SizedBox(height: 6),
        // نص عادي فقط: لا روابط ولا تنسيق من النموذج
        SelectableText(answer.text, key: const ValueKey('guideAnswer'), style: const TextStyle(height: 1.6)),
        if (t != null && t.navigable) ...[
          const SizedBox(height: 8),
          Text(t.breadcrumb, style: const TextStyle(fontSize: 12.5, color: Color(0xFF475569))),
          _GoButtons(topic: t, onGo: onGo),
        ],
      ]),
    );
  }
}

class _TopicCard extends StatelessWidget {
  const _TopicCard({required this.topic, required this.onGo});
  final GuideTopic topic;
  final void Function(GuideTopic, GuideMode) onGo;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(top: 8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(topic.title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          if (topic.navigable)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(topic.breadcrumb, style: const TextStyle(fontSize: 12.5, color: Color(0xFF4F46E5))),
            ),
          if (topic.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(topic.text, style: const TextStyle(height: 1.55, color: Color(0xFF334155))),
            ),
          if (topic.navigable) _GoButtons(topic: topic, onGo: onGo),
        ]),
      ),
    );
  }
}

class _GoButtons extends StatelessWidget {
  const _GoButtons({required this.topic, required this.onGo});
  final GuideTopic topic;
  final void Function(GuideTopic, GuideMode) onGo;

  @override
  Widget build(BuildContext context) => Wrap(alignment: WrapAlignment.end, spacing: 6, children: [
        TextButton.icon(
          onPressed: () => onGo(topic, GuideMode.tour),
          icon: const Icon(Icons.ads_click_rounded, size: 18, color: Color(0xFFDC2626)),
          label: const Text('أرني الطريق'),
        ),
        FilledButton.tonalIcon(
          onPressed: () => onGo(topic, GuideMode.go),
          icon: const Icon(Icons.arrow_back_rounded, size: 18),
          label: const Text('انتقل الآن'),
        ),
      ]);
}
