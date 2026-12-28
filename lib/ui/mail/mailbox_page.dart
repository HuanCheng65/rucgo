import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../design/components.dart';
import '../../design/floating.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart';
import '../../mail/mailbox.dart';
import '../../state/assistant.dart' show assistantClockProvider;
import '../../state/mail.dart';
import '../../state/mail_tasks.dart';
import '../../state/mailbox.dart';
import 'mail_actions.dart';
import 'mail_connect_page.dart';
import 'mail_labels.dart';
import 'mail_page.dart';
import 'mail_places.dart';
import 'mail_prefs_page.dart';
import 'mail_retry.dart';
import 'mail_search_page.dart';
import 'mail_settings.dart';
import 'mail_subscriptions_page.dart';
import 'mail_task_cards.dart';
import 'mail_task_kinds.dart';
import 'mail_tile.dart';

/// 邮箱。从服务页进来，几个邮箱合在一起，按时间排。
class MailboxPage extends ConsumerStatefulWidget {
  const MailboxPage({super.key})
      : subscriptions = false,
        account = null;

  /// 收件箱里收成一行的订阅，点进来是同一种列表。
  const MailboxPage.subscriptions({super.key, this.account}) : subscriptions = true;

  final bool subscriptions;
  final String? account;

  static Future<void> openSubscriptions(BuildContext context, {String? account}) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => MailboxPage.subscriptions(account: account)));

  @override
  ConsumerState<MailboxPage> createState() => _MailboxPageState();
}

class _MailboxPageState extends ConsumerState<MailboxPage> with SingleTickerProviderStateMixin {
  late MailPlace _place = MailPlace(account: widget.account);

  bool get _subscriptions => widget.subscriptions;

  /// 选中的几段往来，按 [MailThread.key]。为空而 [_selecting] 为真是刚从菜单里开始选。
  final _selected = <String>{};
  bool _selecting = false;
  bool _paging = false;

  late final _fade = AnimationController(vsync: this, duration: Motion.enter, value: 1);
  late final _faded = CurvedAnimation(parent: _fade, curve: Motion.enterCurve);

  /// 最后一次选着东西时的那条动作栏：退出多选时选中的已经清空，收下去的途中还照这个样子画。
  Widget? _bar;

  late final AppLifecycleListener _lifecycle;
  late final _retry = MailRetry(() async {
    final cut = await _box.recover(_place);
    if (!cut) _scan();
    return cut;
  });

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _subscriptions ? null : () => unawaited(_refresh()));
    // 从收件箱进来的，邮件已经取好了。
    if (_subscriptions) return;
    unawaited(_open());
    unawaited(ref.read(replyDraftsProvider).retry());
  }

  @override
  void dispose() {
    _retry.dispose();
    _lifecycle.dispose();
    _faded.dispose();
    _fade.dispose();
    super.dispose();
  }

  Mailbox get _box => ref.read(mailboxProvider.notifier);

  Future<void> _open() async {
    await _box.open(_place);
    _scan();
  }

  Future<void> _refresh() async {
    await _box.refresh(_place);
    _scan();
  }

  void _scan() {
    if (!mounted) return;
    final container = ProviderScope.containerOf(context, listen: false);
    unawaited(container.read(mailTasksProvider.notifier).scan(
          ref.read(mailViewProvider(MailPlace.inbox)).received,
          mailTaskSpecs,
          known: () => mailKnown(container),
        ));
  }

  void _go(MailPlace place) {
    if (place == _place) return;
    setState(() {
      _place = place;
      _endSelect();
    });
    // 只是淡入，减少动态效果时也留着，硬切会闪一下。
    _fade.forward(from: 0);
    unawaited(_open());
  }

  // ---------------------------------------------------------------------------
  // 多选
  // ---------------------------------------------------------------------------

  void _endSelect() {
    _selecting = false;
    _selected.clear();
  }

  void _toggle(MailThread thread) => setState(() {
        _selecting = true;
        if (!_selected.remove(thread.key)) _selected.add(thread.key);
      });

  Future<void> _withSelected(List<MailThread> all, Future<bool> Function(List<MailSummary> mails) work) async {
    final mails = mailsHere([for (final t in all) if (_selected.contains(t.key)) t]);
    if (mails.isEmpty) return;
    if (await work(mails) && mounted) setState(_endSelect);
  }

  Future<void> _more() async {
    if (_paging) return;
    _paging = true;
    await _box.more(_place);
    _paging = false;
  }

  void _tap(MailThread thread) {
    if (_selecting) {
      _toggle(thread);
    } else if (_place.role == MailRole.drafts) {
      unawaited(reopenDraft(context, thread.latest));
    } else {
      unawaited(MailPage.open(context, thread.latest, thread: thread));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final accounts = ref.watch(mailAccountsProvider).value;
    if (accounts != null && accounts.isEmpty) {
      return Scaffold(
        body: RucPage(title: l10n.mailFeature, children: [
          RucMessage(
            icon: Icons.mail_outline_rounded,
            text: l10n.mailNoneTitle,
            actionLabel: l10n.mailAdd,
            onAction: () async {
              await MailSettingsGroup.add(context);
              if (mounted) unawaited(_open());
            },
          ),
        ]),
      );
    }
    ref.listen(mailFailuresProvider(_place), (_, failures) {
      if (failures.any((f) => f.error is MailUnreachable)) {
        _retry.start();
      } else {
        _retry.stop();
      }
    });
    // 转着圈等来的内容淡入；手机上就有的一进来就在，不走这里。
    ref.listen(mailViewProvider(_place).select((v) => v.loaded || v.threads.isNotEmpty), (before, ready) {
      if (before == false && ready) _fade.forward(from: 0);
    });
    final state = ref.watch(mailboxProvider);
    final view = ref.watch(mailViewProvider(_place));
    final prefs = ref.watch(mailPrefsProvider);
    final now = ref.read(assistantClockProvider)();
    final inbox = !_subscriptions && _place == MailPlace(account: _place.account);
    final threads = _subscriptions ? [for (final t in view.threads) if (prefs.subscribed(t.latest)) t] : view.threads;
    final unread = _subscriptions
        ? threads.where((t) => t.unread).length
        : inbox
            ? view.unread
            : 0;
    final sections = sectionsOf(threads, now, fold: prefs.fold && inbox ? prefs.subscribed : null);
    final shown = [for (final s in sections) ...s.threads];
    final account = accounts?.where((a) => a.id == _place.account).firstOrNull;
    final where = account != null
        ? mailAccountName(l10n, account)
        : accounts?.length == 1
            ? mailAccountName(l10n, accounts!.first)
            : l10n.mailAllAccounts;
    final title = _subscriptions ? l10n.mailSubscriptions : mailPlaceName(l10n, _place, state);
    final media = MediaQuery.of(context);
    const floating = 56 + Gap.l;

    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) setState(_endSelect);
      },
      child: Scaffold(
        floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
        floatingActionButton: _subscriptions
            ? null
            : AnimatedScale(
                scale: _selecting ? 0 : 1,
                duration: Motion.of(context, _selecting ? Motion.exit : Motion.enter),
                curve: _selecting ? Motion.exitCurve : Motion.enterCurve,
                child: IgnorePointer(
                  ignoring: _selecting,
                  child: ExcludeSemantics(
                    excluding: _selecting,
                    child: _WriteButton(
                      label: l10n.mailWrite,
                      onTap: () => unawaited(writeMail(context, account: _place.account)),
                    ),
                  ),
                ),
              ),
        body: RucMenuFocus(
          child: Stack(
            children: [
              Positioned.fill(
                child: MediaQuery(
                  data: media.copyWith(padding: media.padding.copyWith(bottom: media.padding.bottom + floating + Gap.l)),
                  child: RucPage(
                    title: title,
                    largeTitle: _subscriptions
                        ? null
                        : _Title(
                            title: title,
                            onTap: _selecting ? null : () => unawaited(MailPlacesSheet.open(context, _place, _go)),
                          ),
                    header: Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: RucSwitcher(
                        fast: true,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          key: ValueKey((where, unread)),
                          unread > 0 ? l10n.mailUnread(where, unread) : where,
                          style: context.type.body,
                        ),
                      ),
                    ),
                    onRefresh: _refresh,
                    mode: !_selecting
                        ? null
                        : RucPageMode(
                            title: _selected.isEmpty ? l10n.mailSelectNone : l10n.mailSelected(_selected.length),
                            onClose: () => setState(_endSelect),
                            actions: [
                              RucTextButton(
                                label: _selected.length == shown.length ? l10n.mailSelectClear : l10n.mailSelectAll,
                                color: context.colors.textPrimary,
                                onPressed: () => setState(() {
                                  if (_selected.length == shown.length) {
                                    _selected.clear();
                                  } else {
                                    _selected.addAll([for (final t in shown) t.key]);
                                  }
                                }),
                              ),
                            ],
                          ),
                    actions: [
                      if (!_subscriptions)
                        RucBarAction(
                          icon: Icons.search_rounded,
                          tooltip: l10n.mailSearch,
                          onPressed: () => unawaited(MailSearchPage.open(context, account: _place.account)),
                        ),
                      RucMenu(
                        semanticLabel: l10n.mailMore,
                        groups: [
                          [
                            RucMenuItem(
                              icon: Icons.check_circle_outline_rounded,
                              label: l10n.mailSelect,
                              onTap: () => setState(() => _selecting = true),
                            ),
                            if (threads.any((t) => t.unread))
                              RucMenuItem(
                                icon: Icons.drafts_outlined,
                                label: l10n.mailReadAll,
                                onTap: () => unawaited(markMail(context, mailsHere(threads), seen: true, tell: true)),
                              ),
                          ],
                          [
                            if (_subscriptions)
                              RucMenuItem(
                                icon: Icons.layers_outlined,
                                label: l10n.mailSubscriptionsManage,
                                onTap: () => unawaited(MailSubscriptionsPage.open(context, account: _place.account)),
                              )
                            else
                              RucMenuItem(
                                icon: Icons.settings_outlined,
                                label: l10n.mailPrefs,
                                onTap: () => unawaited(MailPrefsPage.open(context)),
                              ),
                          ],
                        ],
                        triggerBuilder: (context, toggle) =>
                            RucBarAction(icon: Icons.more_horiz_rounded, tooltip: l10n.mailMore, onPressed: toggle),
                      ),
                    ],
                    slivers: [
                      SliverToBoxAdapter(child: _Notices(place: _place, onRetry: _refresh)),
                      if (inbox)
                        SliverToBoxAdapter(
                          child: RucExpand(
                            open: !_selecting,
                            builder: (_) => Column(
                              children: [MailTaskAsk(onStart: _scan), MailTaskStrip(onRetry: _scan)],
                            ),
                          ),
                        ),
                      SliverFadeTransition(
                        opacity: _faded,
                        sliver: _list(context, view, sections, now),
                      ),
                      if (_subscriptions) SliverToBoxAdapter(child: MailOlder(place: _place)),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: floatInset,
                right: floatInset,
                bottom: media.padding.bottom + floatGap,
                child: IgnorePointer(
                  ignoring: !_selecting,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: _selecting ? 1 : 0),
                    duration: Motion.of(context, _selecting ? Motion.enter : Motion.exit),
                    curve: _selecting ? Motion.enterCurve : Motion.exitCurve,
                    // 收起以后不留在页面上：玻璃一直画着费电，读屏也不该念到。
                    builder: (context, v, child) =>
                        v == 0 ? const SizedBox.shrink() : FractionalTranslation(translation: Offset(0, (1 - v) * 2), child: child),
                    child: _selecting ? _bar = _selectBar(context, view) : _bar,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _selectBar(BuildContext context, MailView view) {
    final l10n = L10n.of(context);
    final chosen = [for (final t in view.threads) if (_selected.contains(t.key)) t];
    final unread = chosen.any((t) => t.unread);
    final starred = chosen.isNotEmpty && chosen.every((t) => t.flagged);
    final can = chosen.isNotEmpty;
    return MailBar(
      items: [
        MailBarItem(
          icon: unread || !can ? Icons.drafts_outlined : Icons.mark_email_unread_outlined,
          label: unread || !can ? l10n.mailRead : l10n.mailUnreadShort,
          stacked: true,
          onTap: !can
              ? null
              : () => unawaited(_withSelected(view.threads, (mails) async {
                    unawaited(markMail(context, unread ? mails : [for (final t in chosen) t.latest], seen: unread, tell: unread));
                    return true;
                  })),
        ),
        MailBarItem(
          icon: starred ? Icons.star_rounded : Icons.star_outline_rounded,
          label: starred ? l10n.mailUnstar : l10n.mailStarred,
          stacked: true,
          onTap: !can
              ? null
              : () => unawaited(_withSelected(view.threads, (mails) async {
                    unawaited(_star(chosen, !starred));
                    return true;
                  })),
        ),
        MailBarItem(
          icon: Icons.folder_outlined,
          label: l10n.mailMove,
          stacked: true,
          // 各邮箱的文件夹不相通。
          onTap: can && sameMailbox(mailsHere(chosen))
              ? () => unawaited(_withSelected(view.threads, (mails) => moveMail(context, mails)))
              : null,
        ),
        MailBarItem(
          icon: Icons.delete_outline_rounded,
          label: l10n.mailDelete,
          stacked: true,
          onTap: can ? () => unawaited(_withSelected(view.threads, (mails) => deleteMail(context, mails))) : null,
        ),
      ],
    );
  }

  /// 加星标加在最新一封上，取消时整段都取消。
  Future<void> _star(List<MailThread> threads, bool on) =>
      markMail(context, on ? [for (final t in threads) t.latest] : mailsHere(threads), flagged: on);

  Widget _list(BuildContext context, MailView view, List<MailSection> sections, DateTime now) {
    final l10n = L10n.of(context);
    if (sections.isEmpty && !view.loaded) {
      // 出错的在上面说了，这里不再说没有邮件。
      final failed = ref.watch(mailFailuresProvider(_place)).isNotEmpty;
      return SliverToBoxAdapter(child: failed ? const SizedBox.shrink() : RucMessage.loading());
    }
    final waiting = ref.watch(mailPrefsProvider.select((p) => p.waiting));
    final outgoing = _place.role == MailRole.sent || _place.role == MailRole.drafts;
    final rows = <Widget>[
      // 最后一封删掉以后，它收起的同时这句话出来，所以也是列表里的一行。
      if (sections.isEmpty)
        RucMessage(
          key: const ValueKey('empty'),
          icon: _subscriptions ? Icons.layers_outlined : Icons.inbox_outlined,
          text: _subscriptions ? l10n.mailSubscriptionsEmpty : l10n.mailEmpty,
        ),
    ];
    void tile(MailThread t, {required bool first, required bool last}) => rows.add(MailGroupItem(
          key: ValueKey(t.key),
          first: first,
          last: last,
          child: MailTile(
            thread: t,
            now: now,
            outgoing: outgoing,
            echo: waiting && _place.role == MailRole.sent ? echoOf(t.latest, view.received, now) : null,
            selecting: _selecting,
            selected: _selected.contains(t.key),
            onTap: () => _tap(t),
            onSelect: () => _toggle(t),
            onStar: () => unawaited(_star([t], !t.flagged)),
            onDelete: () => deleteMail(context, t.here),
            onToggleRead: outgoing ? null : () => unawaited(markMail(context, t.unread ? t.here : [t.latest], seen: t.unread)),
          ),
        ));
    for (final (i, s) in sections.indexed) {
      rows.add(RucSectionLabel(
        key: ValueKey(s.day),
        first: i == 0,
        text: switch (s.day) {
          MailDay.today => l10n.mailToday,
          MailDay.yesterday => l10n.mailYesterday,
          MailDay.earlier => l10n.mailEarlier,
        },
      ));
      for (final (j, t) in s.threads.indexed) {
        tile(t, first: j == 0, last: j == s.threads.length - 1 && s.folded.isEmpty);
      }
      if (s.folded.isEmpty) continue;
      rows.add(MailGroupItem(
        key: const ValueKey('bulk'),
        first: s.threads.isEmpty,
        last: true,
        child: _FoldRow(
          latest: s.folded.first.latest,
          now: now,
          onTap: _selecting ? null : () => unawaited(MailboxPage.openSubscriptions(context, account: _place.account)),
        ),
      ));
    }
    // 订阅只是收件箱里的几封，滚到底就接着取会把整个邮箱都取下来，由用户自己点。
    if (sections.isNotEmpty && view.more && !_subscriptions) {
      // 这一行自己不进出，取完一页换个新的再看要不要接着取。
      rows.add(KeyedSubtree(
        key: const ValueKey('more'),
        child: _More(key: ValueKey(view.threads.length), onShown: _more),
      ));
    }
    return RucSliverChanges<Widget>(
      // 换了文件夹就是另一份列表，整份换掉，不逐条收放。
      key: ValueKey(_place),
      items: rows,
      idOf: (row) => row.key!,
      builder: (_, row, _, _) => row,
    );
  }
}

/// 大标题：文件夹的名字，点了换。
class _Title extends StatelessWidget {
  const _Title({required this.title, required this.onTap});

  final String title;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Align(
        alignment: AlignmentDirectional.centerStart,
        child: Semantics(
          button: onTap != null,
          hint: L10n.of(context).mailPlaces,
          child: RucPressScale(
            scale: 0.98,
            enabled: onTap != null,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: RucSwitcher(
                        fast: true,
                        resize: true,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          title,
                          key: ValueKey(title),
                          style: context.type.pageTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    const SizedBox(width: Gap.xs),
                    AnimatedOpacity(
                      opacity: onTap == null ? 0 : 1,
                      duration: Motion.press,
                      curve: Motion.pressCurve,
                      child: Icon(Icons.expand_more_rounded, size: 26, color: context.colors.textPrimary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}

/// 右下角的「写邮件」。
class _WriteButton extends StatelessWidget {
  const _WriteButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return RucPressScale(
      scale: 0.95,
      child: Material(
        color: c.textPrimary,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 56,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.xl + 2, 0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.edit_outlined, size: 20, color: c.surface),
                  const SizedBox(width: Gap.s),
                  Text(label, style: context.type.button.copyWith(color: c.surface)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 收成一行的订阅：写最新一封是谁发的、说什么，点进去看全部。
class _FoldRow extends StatelessWidget {
  const _FoldRow({required this.latest, required this.now, required this.onTap});

  final MailSummary latest;
  final DateTime now;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.m, Gap.m),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: const BoxDecoration(color: mailBulkTint, shape: BoxShape.circle),
                child: const Icon(Icons.layers_outlined, size: 20, color: Colors.white),
              ),
              const SizedBox(width: Gap.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text(l10n.mailSubscriptions, style: t.rowTitle)),
                        Text(
                          mailMoment(l10n, latest.date, now),
                          style: t.rowMeta.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                        ),
                      ],
                    ),
                    const SizedBox(height: 1),
                    Text(
                      l10n.mailSubscriptionLatest(latest.from.label, latest.subject.isEmpty ? l10n.mailNoSubject : latest.subject),
                      style: t.rowMeta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Gap.s),
              Icon(Icons.chevron_right_rounded, size: 22, color: c.textTertiary),
            ],
          ),
        ),
      ),
    );
  }
}

/// 滚到底，接着取更早的。
class _More extends StatefulWidget {
  const _More({super.key, required this.onShown});

  final Future<void> Function() onShown;

  @override
  State<_More> createState() => _MoreState();
}

class _MoreState extends State<_More> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(widget.onShown()));
  }

  @override
  Widget build(BuildContext context) => const SizedBox(height: 72, child: Center(child: RucDelayedSpinner(size: 20)));
}

/// 哪个邮箱没取到、为什么。
final mailFailuresProvider = Provider.family<List<({MailAccount account, Object error})>, MailPlace>((ref, place) {
  final accounts = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
  final boxes = ref.watch(mailboxProvider.select((s) => s.boxes));
  final state = ref.read(mailboxProvider);
  return [
    for (final a in accounts)
      if (place.account == null || place.account == a.id)
        for (final f in state.foldersOf(a.id))
          if (place.covers(f))
            if (boxes[(account: a.id, path: f.path, starred: place.starred)]?.error case final error?) (account: a, error: error),
  ];
});

class _Notices extends ConsumerWidget {
  const _Notices({required this.place, required this.onRetry});

  final MailPlace place;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final failures = ref.watch(mailFailuresProvider(place));
    if (failures.isEmpty) return const RucMaybe(child: null);
    return RucMaybe(
      child: Padding(
        padding: const EdgeInsets.only(bottom: Gap.l),
        child: Column(
          children: [
            for (final (i, f) in failures.indexed)
              RucGroupedItem(
                first: i == 0,
                last: i == failures.length - 1,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.s, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.mailFailedAt(mailAccountName(l10n, f.account), mailErrorText(l10n, f.error)),
                          style: context.type.body,
                        ),
                      ),
                      if (f.error is MailAuthFailure)
                        RucTextButton(
                          label: l10n.mailUpdateCode,
                          onPressed: () async {
                            await Navigator.of(context).push(MaterialPageRoute<void>(
                              builder: (_) => MailConnectPage(kind: f.account.kind, account: f.account),
                            ));
                            unawaited(onRetry());
                          },
                        )
                      else
                        RucTextButton(label: l10n.mailRetry, onPressed: () => unawaited(onRetry())),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 浮在底部的一条玻璃：读信页的回复、转发，多选时的几个动作。
class MailBar extends StatelessWidget {
  const MailBar({super.key, required this.items});

  static const height = 58.0;

  final List<MailBarItem> items;

  @override
  Widget build(BuildContext context) => Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: maxContentWidth),
          child: GlassContainer(
            useOwnLayer: true,
            settings: floatingGlassSettings(context),
            quality: floatingGlassQuality,
            height: height,
            shape: const LiquidRoundedSuperellipse(borderRadius: height / 2),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.s),
              child: Row(children: [for (final i in items) Expanded(child: i)]),
            ),
          ),
        ),
      );
}

class MailBarItem extends StatelessWidget {
  const MailBarItem({super.key, required this.icon, required this.label, required this.onTap, this.stacked = false});

  final IconData icon;
  final String label;

  /// 图标在上、字在下，给项目多的。
  final bool stacked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final glyph = RucSwitcher(
      fast: true,
      scale: true,
      alignment: Alignment.center,
      child: Icon(icon, key: ValueKey(icon), size: stacked ? 22 : 20, color: c.textPrimary),
    );
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: RucPressScale(
        enabled: onTap != null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedOpacity(
            opacity: onTap == null ? 0.35 : 1,
            duration: Motion.press,
            curve: Motion.pressCurve,
            child: stacked
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      glyph,
                      const SizedBox(height: 2),
                      RucSwitcher(
                        fast: true,
                        alignment: Alignment.center,
                        child: Text(
                          label,
                          key: ValueKey(label),
                          style: t.badge.copyWith(color: c.textPrimary),
                          textScaler: TextScaler.noScaling,
                          maxLines: 1,
                        ),
                      ),
                    ],
                  )
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      glyph,
                      const SizedBox(width: 6),
                      Flexible(child: Text(label, style: t.button, maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
