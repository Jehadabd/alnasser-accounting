// lib/sales_agent/sales_inbox_screen.dart
//
// 🛍️ الطلبات والتعليقات: شاشة مستقلة لها زر في الصفحة الرئيسية (بشارة بالعدد)، وتتحدث وحدها
// خلال ثوانٍ (SalesAgentService.changes). «موافقة» على الطلب تفتح فاتورة جاهزة بالزبون والمواد
// والأسعار التي قيلت له؛ وعند حفظها يُغلق الطلب ويُربط برقمها.

part of 'sales_agent_screen.dart';

class SalesInboxScreen extends StatelessWidget {
  const SalesInboxScreen({super.key});

  @override
  Widget build(BuildContext context) => _tabbedPage(
        context,
        title: 'الطلبات والتعليقات',
        icon: Icons.shopping_bag_rounded,
        subtitle: 'طلبات الزبائن وتعليقاتهم من فيسبوك وإنستغرام، تصل وحدها خلال ثوانٍ',
        tabs: [
          _CountTab(Icons.shopping_bag_outlined, 'الطلبات', SalesAgentService.openOrders),
          _CountTab(Icons.forum_outlined, 'التعليقات', SalesAgentService.pendingComments),
        ],
        views: const [_OrdersTab(), _CommentsTab()],
      );
}

/// تبويب بعدد حي بجانب اسمه.
class _CountTab extends StatelessWidget {
  const _CountTab(this.icon, this.text, this.count);
  final IconData icon;
  final String text;
  final ValueListenable<int> count;
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: count,
        builder: (_, n, __) => _TabLabel(icon, n > 0 ? '$text ($n)' : text),
      );
}

const _platformName = {'messenger': 'ماسنجر', 'instagram': 'إنستغرام', 'whatsapp': 'واتساب', 'facebook': 'فيسبوك', 'test': 'تجربة'};

/// 10000 → 10,000 (والكسور حتى منزلتين).
String _money(num v) {
  final r = (v * 100).round() / 100;
  final neg = r < 0;
  final parts = r.abs().toString().split('.');
  final i = parts[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  final f = parts.length > 1 && parts[1] != '0' ? '.${parts[1]}' : '';
  return '${neg ? '-' : ''}$i$f';
}

String _when(Object? iso) {
  final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  if (t == null) return '';
  String two(int x) => x.toString().padLeft(2, '0');
  return '${t.year}/${two(t.month)}/${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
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
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    SalesAgentService.changes.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    SalesAgentService.changes.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final db = await DatabaseService().database;
    final rows = await SalesAgentStore.orders(db, openOnly: !_all);
    await SalesAgentService.refreshCounts(db);
    if (!mounted) return;
    setState(() => _orders = rows);
  }

  Future<void> _setStatus(int id, String status) async {
    final db = await DatabaseService().database;
    await SalesAgentStore.setOrderStatus(db, id, status);
    SalesAgentService.bump();
    SalesAgentService.syncSoon();
  }

  /// «موافقة»: فاتورة جاهزة في نافذة فاتورة خاصة بها (لا تمس الفاتورة المفتوحة في الشاشة الرئيسية).
  Future<void> _approve(Map<String, Object?> o) async {
    if (_opening) return;
    if (!AuthService().hasPermission(AppPermissions.createInvoice)) {
      _toast(context, 'ليس لديك صلاحية إنشاء فاتورة', error: true);
      return;
    }
    _opening = true;
    String? slot;
    try {
      final id = (o['id'] as num).toInt();
      final db = await DatabaseService().database;
      final built = await OrderInvoice.buildDraft(db, o);
      if (!mounted) return;
      if ((built.draft['invoiceItems'] as List).isEmpty) {
        _toast(context, 'مواد هذا الطلب غير موجودة في البرنامج الآن: ${built.missing.join('، ')}', error: true);
        return;
      }
      if (built.missing.isNotEmpty) {
        _toast(context, 'لم تُضف للفاتورة لأنها غير موجودة في البرنامج: ${built.missing.join('، ')}', error: true);
      }
      slot = CreateInvoiceScreen.claimSlot();
      if (slot == null) {
        _toast(context, 'مفتوحة 8 فواتير. احفظ أو أغلق واحدة أولاً', error: true);
        return;
      }
      const storage = FlutterSecureStorage();
      final key = CreateInvoiceScreen.draftKeyFor(slot);
      await storage.delete(key: key);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => CreateInvoiceScreen(
            draftSlot: slot!,
            prefill: built.draft,
            onSaved: (inv) async {
              await SalesAgentStore.setOrderStatus(db, id, 'done', invoiceId: inv.id, linkSource: 'approve');
              SalesAgentService.bump();
              SalesAgentService.syncSoon();
            },
          ),
        ),
      );
      // المسودة المؤقتة لهذه النافذة لا تبقى لتظهر في «فاتورة جديدة في نافذة منفصلة» لاحقاً
      await storage.delete(key: key);
    } catch (e) {
      if (mounted) _toast(context, 'تعذّر فتح الفاتورة: $e', error: true);
    } finally {
      if (slot != null) CreateInvoiceScreen.liveSlots.remove(slot);
      _opening = false;
      await _reload();
    }
  }

  /// ربط الطلب بفاتورة كتبها صاحب المحل بنفسه (أو إغلاقه بلا رقم): يُفك حجز كميته في الخادم.
  Future<void> _link(int id, int? invoiceId) async {
    final db = await DatabaseService().database;
    await SalesAgentStore.setOrderStatus(db, id, 'done', invoiceId: invoiceId, linkSource: 'manual');
    SalesAgentService.bump();
    SalesAgentService.syncSoon();
    if (mounted) _toast(context, invoiceId == null ? 'أُغلق الطلب وفُك حجز كميته' : 'رُبط الطلب بالفاتورة رقم $invoiceId');
  }

  /// «كتبت فاتورته يدوياً»: قائمة الفواتير بعد وقت الطلب التي فيها مواده، والتي تغطيه كله أولاً.
  Future<void> _manualLink(Map<String, Object?> o) async {
    final id = (o['id'] as num).toInt();
    final db = await DatabaseService().database;
    final list = await OrderMatcher.candidates(db, o);
    list.sort((a, b) => a.covers == b.covers ? b.id.compareTo(a.id) : (a.covers ? -1 : 1));
    if (!mounted) return;
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text('فاتورة الطلب #$id'),
          content: SizedBox(
            width: 520,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(
                list.isEmpty
                    ? 'لا توجد فاتورة بعد وقت الطلب فيها مواده. يمكنك إغلاق الطلب بلا رقم فاتورة.'
                    : 'اختر الفاتورة التي كتبتها لهذا الطلب، فيُغلق ويُفك حجز كميته.',
                style: const TextStyle(color: kSetMuted),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView(shrinkWrap: true, children: [
                  for (final c in list.take(30))
                    ListTile(
                      dense: true,
                      leading: Icon(c.covers ? Icons.check_circle_rounded : Icons.remove_circle_outline_rounded,
                          color: c.covers ? kSetGreen : kSetMuted),
                      title: Text('فاتورة #${c.id} • ${c.customerName.isEmpty ? 'بلا اسم' : c.customerName}'),
                      subtitle: Text([
                        if (c.at != null) _when(c.at!.toIso8601String()),
                        c.covers ? 'فيها كل مواد الطلب' : 'فيها بعض مواده فقط',
                        if (c.sameCustomer) 'نفس الزبون',
                      ].join(' • ')),
                      onTap: () => Navigator.pop(ctx, c.id),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
            OutlinedButton(onPressed: () => Navigator.pop(ctx, 0), child: const Text('إغلاق بلا رقم فاتورة')),
          ],
        ),
      ),
    );
    if (picked == null) return;
    await _link(id, picked == 0 ? null : picked);
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        await SalesAgentService.pollNow(force: true);
        await _reload();
      },
      child: _page([
        const SetBanner('اضغط «موافقة» تُفتح فاتورة جاهزة بالزبون والمواد وبالأسعار التي قيلت له. '
            'راجعها واحفظها، فيُغلق الطلب ويُخصم المخزون مع الفاتورة كالعادة. '
            'وإن كتبت الفاتورة بنفسك لنفس الزبون والمواد يُربط الطلب بها وحده عند المزامنة، أو اربطه بزر «كتبت فاتورته يدوياً».'),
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
        if (_orders.isEmpty) const _Empty(Icons.shopping_bag_outlined, 'لا توجد طلبات', 'الطلبات الجديدة تظهر هنا وحدها خلال ثوانٍ'),
        for (final o in _orders) _orderCard(o),
      ]),
    );
  }

  Widget _orderCard(Map<String, Object?> o) {
    List<Map> items;
    try {
      items = (jsonDecode('${o['items_json'] ?? '[]'}') as List).whereType<Map>().toList();
    } catch (_) {
      items = const [];
    }
    num lineTotal(Map i) => ((i['qty'] as num?) ?? 0) * ((i['unit_price'] as num?) ?? 0);
    final total = items.fold<num>(0, (s, i) => s + lineTotal(i));
    final id = (o['id'] as num).toInt();
    final status = '${o['status']}';
    final platform = _platformName['${o['platform']}'] ?? '${o['platform'] ?? ''}';
    final text = [
      'طلب #$id ($platform) ${_when(o['created_at'])}',
      '${o['customer_name'] ?? ''} • ${o['phone'] ?? ''}',
      if ('${o['address'] ?? ''}'.isNotEmpty) 'المنطقة: ${o['address']}',
      for (final i in items)
        '• ${i['name']} × ${_money((i['qty'] as num?) ?? 0)}${i['price_kind'] == 'wholesale' ? ' (جملة)' : ''}'
            ' × ${_money((i['unit_price'] as num?) ?? 0)} = ${_money(lineTotal(i))}',
      'المجموع: ${_money(total)} دينار (بدون أجور التوصيل)',
      if ('${o['note'] ?? ''}'.isNotEmpty) 'ملاحظة: ${o['note']}',
    ].join('\n');
    final done = status == 'done';
    final suggested = (o['suggested_invoice_id'] as num?)?.toInt();
    final color = status == 'new' ? kSetGreen : (done ? kSetNavy : kSetMuted);
    return _section(
      'طلب #$id • ${o['customer_name'] ?? ''}',
      icon: Icons.receipt_long_rounded,
      color: color,
      hint: '$platform • ${_when(o['created_at'])}',
      [
        SelectableText(text),
        if (done) ...[
          const SizedBox(height: 6),
          Text(_doneLabel(o), style: const TextStyle(color: kSetGreen, fontWeight: FontWeight.w700)),
        ],
        if (status == 'new' && suggested != null) ...[
          const SizedBox(height: 6),
          Text('قد تكون الفاتورة رقم $suggested لهذا الطلب: فيها كل مواده، لكن الزبون فيها غير مطابق أو غير مكتوب.',
              style: const TextStyle(color: kSetNavy, fontWeight: FontWeight.w600)),
        ],
        if (status == 'dismissed') ...[
          const SizedBox(height: 6),
          const Text('مرفوض', style: TextStyle(color: kSetMuted, fontWeight: FontWeight.w700)),
        ],
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 6, children: [
          if (status == 'new')
            FilledButton.icon(
              onPressed: _opening ? null : () => _approve(o),
              icon: const Icon(Icons.check_rounded),
              label: const Text('موافقة وإنشاء الفاتورة'),
            ),
          OutlinedButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              _toast(context, 'نُسخ الطلب');
            },
            icon: const Icon(Icons.copy_rounded),
            label: const Text('نسخ'),
          ),
          if (status == 'new' && suggested != null)
            OutlinedButton.icon(
              onPressed: () => _link(id, suggested),
              icon: const Icon(Icons.link_rounded),
              label: Text('نعم، الفاتورة $suggested له'),
            ),
          if (status == 'new')
            OutlinedButton.icon(
              onPressed: () => _manualLink(o),
              icon: const Icon(Icons.edit_note_rounded),
              label: const Text('كتبت فاتورته يدوياً'),
            ),
          if (status == 'new')
            TextButton(
              onPressed: () => _setStatus(id, 'dismissed'),
              child: const Text('رفض'),
            ),
          if (status == 'dismissed')
            TextButton(
              onPressed: () => _setStatus(id, 'new'),
              child: const Text('إرجاع للطلبات المفتوحة'),
            ),
        ]),
      ],
    );
  }
}

/// سطر حالة الطلب المغلق: كيف رُبط بفاتورته.
String _doneLabel(Map<String, Object?> o) {
  final inv = o['invoice_id'];
  if (inv == null) return '✓ أُغلق: كُتبت فاتورته يدوياً';
  return switch ('${o['link_source'] ?? ''}') {
    'auto' => '✓ رُبط وحده بالفاتورة رقم $inv (كتبتها لنفس الزبون وفيها كل مواده)',
    'manual' => '✓ ربطته بالفاتورة رقم $inv',
    _ => '✓ حُفظت له الفاتورة رقم $inv',
  };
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
    SalesAgentService.changes.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    SalesAgentService.changes.removeListener(_reload);
    for (final e in _edits.values) {
      e.$1.dispose();
      e.$2.dispose();
    }
    super.dispose();
  }

  bool _loading = false;

  Future<void> _reload() async {
    if (_loading) return;
    _loading = true;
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
    } finally {
      _loading = false;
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
      onRefresh: () async {
        await SalesAgentService.pollNow(force: true);
        await _reload();
      },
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
          const _Empty(Icons.forum_outlined, 'لا توجد تعليقات', 'تظهر هنا وحدها خلال ثوانٍ. فعّل الرد على التعليقات من الإعدادات ← الموظف الذكي ← «المحل»'),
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
              if (ok) await SalesAgentService.pollNow(force: true);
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
              if (ok) await SalesAgentService.pollNow(force: true);
            },
            child: const Text('تجاهل'),
          ),
        ]),
      ],
    ]);
  }
}
