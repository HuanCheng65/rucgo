import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';

import '../../agent/mail_draft.dart';
import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../intake/intake.dart' show IntakeOrigin;
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart';
import '../../mail/mail_text.dart';
import '../../mail/mailbox.dart';
import '../../state/assistant_prefill.dart';
import '../../state/mail.dart';
import '../../state/mail_tasks.dart';
import '../../state/mailbox.dart';
import '../../systems/public_downloads.dart';
import '../assistant/remi.dart';
import '../browser/browser.dart';
import '../format.dart';
import '../intake/intake_actions.dart';
import '../intake/intake_sheet.dart' show IntakeSource;
import 'mail_actions.dart';
import 'mail_file.dart';
import 'mail_html.dart';
import 'mail_labels.dart';
import 'mail_marks.dart';
import 'mail_task_cards.dart' show MailPill;
import 'mail_task_kinds.dart';
import 'mail_subscriptions_page.dart';
import 'mail_tile.dart';
import 'mailbox_page.dart' show MailBar, MailBarItem;

/// 对话里列出来的一封邮件：标题、发件人、时间，点了看原文。
class MailRow extends StatelessWidget {
  const MailRow({super.key, required this.mail});

  final MailSummary mail;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    return InkWell(
      onTap: () => MailPage.open(context, mail),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.s, Gap.l, Gap.s),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              mail.subject.isEmpty ? l10n.mailNoSubject : mail.subject,
              style: t.rowTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(child: Text(mail.from.label, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis)),
                const SizedBox(width: Gap.s),
                Text(
                  formatMomentShort(l10n, mail.date),
                  style: t.rowMeta.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 一段往来：最新一封展开，之前的各收成一行，点了展开。
///
/// 从回答的来源点进来时只有一封，标出被引用的那一段。
class MailPage extends ConsumerStatefulWidget {
  const MailPage({super.key, required this.mail, this.thread, this.quotes = const []});

  final MailSummary mail;

  /// 从列表点进来的那段往来。
  final MailThread? thread;

  /// 回答里引用这封邮件的那几句。
  final List<String> quotes;

  static Future<void> open(BuildContext context, MailSummary mail, {MailThread? thread, List<String> quotes = const []}) =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => MailPage(mail: mail, thread: thread, quotes: quotes)));

  @override
  ConsumerState<MailPage> createState() => _MailPageState();
}

class _MailPageState extends ConsumerState<MailPage> {
  /// 旧的在前。
  late List<MailSummary> _mails = widget.thread?.mails ?? [widget.mail];

  /// 读到的与没读成的。
  final _messages = <String, MailMessage>{};
  final _errors = <String, Object>{};
  late final _open = <String>{_mails.last.key, widget.mail.key};

  @override
  void initState() {
    super.initState();
    if (widget.thread == null) {
      // 从待处理、通知点进来的，列表里有它的往来就一起看。
      final view = ref.read(mailViewProvider(MailPlace.inbox));
      final thread = view.threads.where((t) => t.mails.any((m) => m.key == widget.mail.key)).firstOrNull;
      if (thread != null && widget.quotes.isEmpty) {
        _mails = thread.mails;
        _open.add(_mails.last.key);
      }
    }
    for (final m in _mails) {
      if (_open.contains(m.key)) unawaited(_load(m));
    }
  }

  Future<void> _load(MailSummary mail) async {
    if (_messages.containsKey(mail.key)) return;
    if (_errors.containsKey(mail.key)) setState(() => _errors.remove(mail.key));
    try {
      // 邮箱列表可能还没从安全存储里读出来（重开应用后直接点旧对话里的来源）。
      await ref.read(mailAccountsProvider.future);
      final message = await ref.read(mailDeskProvider).open(mail);
      if (!mounted) return;
      setState(() => _messages[mail.key] = message);
      if (_state(mail).seen) return;
      await ref.read(mailboxProvider.notifier).mark([mail], seen: true).onError<MailFailure>((_, _) {
        // 没标上已读不碍着看信，下次打开再标。
      });
    } on Object catch (error) {
      if (mounted) setState(() => _errors[mail.key] = error);
    }
  }

  /// 列表里那一份的标记是最新的。
  MailSummary _state(MailSummary mail) {
    for (final b in ref.read(mailboxProvider).boxes.values) {
      for (final m in b.mails) {
        if (m.key == mail.key) return m;
      }
    }
    return mail;
  }

  void _toggle(MailSummary mail) {
    setState(() => _open.remove(mail.key) || _open.add(mail.key));
    if (_open.contains(mail.key)) unawaited(_load(mail));
  }

  void _ask() {
    final l10n = L10n.of(context);
    final mail = widget.mail;
    ref.read(assistantPrefillProvider.notifier).ask(l10n.mailAskRemiAbout(mail.subject.isEmpty ? l10n.mailNoSubject : mail.subject));
  }

  Future<void> _todo(MailMessage message) => intake(
        context,
        IntakeSource.text(
          '${message.summary.subject}\n\n${message.text}',
          origin: IntakeOrigin(kind: 'mail', id: message.summary.key, from: message.summary.from.label),
        ),
      );

  Future<void> _block() async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final accounts = ref.read(mailAccountsProvider.notifier);
    final MailSummary(:account, from: sender) = widget.mail;
    await accounts.change(account, (a) => a.blocks(sender) ? a : a.copyWith(blocked: [...a.blocked, sender]));
    messenger.showRucSnackBar(
      l10n.mailSenderBlocked(sender.label),
      replace: true,
      action: SnackBarAction(
        label: l10n.mailUndo,
        onPressed: () => unawaited(accounts.change(
          account,
          (a) => a.copyWith(blocked: [for (final p in a.blocked) if (!p.same(sender.address)) p]),
        )),
      ),
    );
  }

  /// 当前文件夹里的那几封，标记、移动对它们做。
  List<MailSummary> get _here => [for (final m in _mails) if (m.folder == widget.mail.folder) _state(m)];

  /// 删掉、移走以后回到列表，提示条在那边接着说。
  Future<void> _leave(Future<bool> Function(BuildContext context, List<MailSummary> mails) work) async {
    final navigator = Navigator.of(context);
    if (await work(context, _here) && mounted) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final media = MediaQuery.of(context);
    final mail = widget.mail;
    final accounts = ref.watch(mailAccountsProvider).value;
    // 标记变了要重画。
    ref.watch(mailboxProvider);
    final account = accounts?.where((a) => a.id == mail.account).firstOrNull;
    final gone = accounts != null && account == null;
    final own = account != null && mail.from.same(account.address);
    // Remi 不能查看这个邮箱时，也不用再挑发件人。
    final blocked = account != null && (!account.remi || account.blocks(mail.from));
    final starred = _here.any((m) => m.flagged);
    final folder = account == null ? null : ref.read(mailboxProvider).foldersOf(account.id).where((f) => f.path == mail.folder).firstOrNull;
    final latest = _messages[_mails.last.key] ?? _messages[mail.key];
    final many = latest != null &&
        (() {
          final people = replyAllTargets(latest.summary, accounts ?? const [], replyTarget(latest.summary));
          return people.to.length + people.cc.length > 1;
        })();
    final task = ref.watch(mailTaskViewsProvider).where((v) => _mails.any((m) => m.key == v.task.mail.key)).toList();
    final answers = [for (final v in task) ...v.answers];
    const bar = MailBar.height + Gap.l;
    final chips = latest != null && answers.isNotEmpty ? 44 + Gap.s : 0.0;

    return Scaffold(
      // 放在这个位置，提示条会浮在它上面，不盖住。
      floatingActionButtonLocation: const _BarLocation(),
      floatingActionButton: SizedBox(
        width: media.size.width - floatInset * 2,
        child: AnimatedSlide(
              offset: Offset(0, latest == null ? 2 : 0),
              duration: Motion.of(context, Motion.enter),
              curve: Motion.enterCurve,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (latest != null && answers.isNotEmpty)
                    SizedBox(
                      height: 44,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        clipBehavior: Clip.none,
                        children: [
                          for (final a in answers)
                            Padding(
                              padding: const EdgeInsets.only(right: Gap.s),
                              child: MailFloatChip(
                                label: a,
                                leading: const Remi(size: 18),
                                onTap: () => unawaited(replyMail(context, latest, ask: l10n.mailChipAnswer(a))),
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (latest != null && answers.isNotEmpty) const SizedBox(height: Gap.s),
                  MailBar(
                    items: [
                      MailBarItem(
                        icon: Icons.reply_rounded,
                        label: l10n.mailReply,
                        onTap: latest == null ? null : () => unawaited(replyMail(context, latest)),
                      ),
                      if (many)
                        MailBarItem(
                          icon: Icons.reply_all_rounded,
                          label: l10n.mailReplyAll,
                          onTap: () => unawaited(replyMail(context, latest, all: true)),
                        ),
                      MailBarItem(
                        icon: Icons.shortcut_rounded,
                        label: l10n.mailForward,
                        onTap: latest == null ? null : () => unawaited(forwardMail(context, latest)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: MediaQuery(
              data: media.copyWith(padding: media.padding.copyWith(bottom: media.padding.bottom + bar + chips + Gap.l)),
              child: RucPage(
                title: mail.subject.isEmpty ? l10n.mailNoSubject : mail.subject,
                longTitle: true,
                actions: [
                  if (!gone) ...[
                    RucBarAction(
                      icon: starred ? Icons.star_rounded : Icons.star_outline_rounded,
                      tooltip: starred ? l10n.mailUnstar : l10n.mailStar,
                      onPressed: () => unawaited(markMail(context, starred ? _here : [_here.last], flagged: !starred)),
                    ),
                    RucBarAction(
                      icon: Icons.delete_outline_rounded,
                      tooltip: l10n.mailDelete,
                      onPressed: () => unawaited(_leave(deleteMail)),
                    ),
                  ],
                  RucMenu(
                    semanticLabel: l10n.mailMore,
                    groups: [
                      if (!gone)
                        [
                          if (!own)
                            RucMenuItem(
                              icon: Icons.mark_email_unread_outlined,
                              label: l10n.mailMarkUnread,
                              onTap: () {
                                unawaited(markMail(context, [_here.last], seen: false));
                                Navigator.of(context).pop();
                              },
                            ),
                          RucMenuItem(
                            icon: Icons.folder_outlined,
                            label: l10n.mailMoveTo,
                            onTap: () => unawaited(_leave(moveMail)),
                          ),
                          if (folder?.role == MailRole.junk)
                            RucMenuItem(
                              icon: Icons.inbox_outlined,
                              label: l10n.mailNotJunk,
                              onTap: () => unawaited(_leave((c, m) => moveMail(c, m, role: MailRole.inbox))),
                            )
                          else if (!own && ref.read(mailboxProvider).folder(mail.account, MailRole.junk) != null)
                            RucMenuItem(
                              icon: Icons.report_gmailerrorred_rounded,
                              label: l10n.mailToJunk,
                              onTap: () => unawaited(_leave((c, m) => moveMail(c, m, role: MailRole.junk))),
                            ),
                        ],
                      [
                        RucMenuItem(icon: Icons.chat_bubble_outline_rounded, label: l10n.mailAskRemi, onTap: _ask),
                        if (latest != null)
                          RucMenuItem(
                            icon: Icons.playlist_add_check_rounded,
                            label: l10n.mailAddTodo,
                            onTap: () => unawaited(_todo(latest)),
                          ),
                      ],
                      if (!gone && !own && folder?.role != MailRole.junk && mail.unsubscribe != null)
                        [
                          RucMenuItem(
                            icon: Icons.unsubscribe_outlined,
                            label: l10n.mailUnsubscribe,
                            onTap: () => unawaited(unsubscribeMail(context, mail)),
                          ),
                        ],
                      if (!blocked && !gone && !own)
                        [
                          RucMenuItem(
                            icon: Icons.visibility_off_outlined,
                            label: l10n.mailBlockSender,
                            onTap: _block,
                            destructive: true,
                          ),
                        ],
                    ],
                    triggerBuilder: (context, toggle) =>
                        RucBarAction(icon: Icons.more_horiz_rounded, tooltip: l10n.mailMore, onPressed: toggle),
                  ),
                ],
                children: [
                  for (final v in task) _TaskBanner(key: ValueKey(v.task.id), view: v, message: _messages[v.task.mail.key]),
                  for (final m in _mails)
                    Padding(
                      key: ValueKey(m.key),
                      padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.s),
                      child: _MailCard(
                        mail: m,
                        own: accounts?.any((a) => m.from.same(a.address)) ?? false,
                        accounts: accounts ?? const [],
                        message: _messages[m.key],
                        error: _errors[m.key],
                        open: _open.contains(m.key),
                        gone: gone,
                        quotes: m.key == mail.key ? widget.quotes : const [],
                        onToggle: _mails.length == 1 ? null : () => _toggle(m),
                        onRetry: () => _load(m),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 底部居中，离手势条 [floatGap]。
class _BarLocation extends FloatingActionButtonLocation {
  const _BarLocation();

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry g) => Offset(
        (g.scaffoldSize.width - g.floatingActionButtonSize.width) / 2,
        g.scaffoldSize.height - g.minViewPadding.bottom - floatGap - g.floatingActionButtonSize.height,
      );
}

/// 信里要办的事：一句话和一个动作。
class _TaskBanner extends ConsumerStatefulWidget {
  const _TaskBanner({super.key, required this.view, required this.message});

  final MailTaskView view;
  final MailMessage? message;

  @override
  ConsumerState<_TaskBanner> createState() => _TaskBannerState();
}

class _TaskBannerState extends ConsumerState<_TaskBanner> {
  bool _busy = false;
  bool _done = false;

  Future<void> _run() async {
    setState(() => _busy = true);
    final done = await runMailTask(context, widget.view, message: widget.message);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _done = done;
    });
    if (!done) return;
    await Future<void>.delayed(Motion.of(context, Motion.enter));
    if (mounted) await ref.read(mailTasksProvider.notifier).change(widget.view.task.id, (t) => t.copyWith(done: true));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final view = widget.view;
    final conflict = view.start == null ? null : ref.watch(mailTaskConflictProvider(view.start!));
    final place = view.event ? view.task.found.values.text('place') : null;
    final sub = [
      ?view.when?.call(l10n),
      if (conflict != null) l10n.mailConflict(conflict) else ?place,
    ].join('，');
    return RucExpand(
      open: !_done,
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.s),
        child: DecoratedBox(
          decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.card)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.m, Gap.s),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(view.task.found.title, style: t.button),
                      if (sub.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(sub, style: t.rowMeta.copyWith(color: view.urgent || conflict != null ? c.brand : null)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: Gap.s),
                MailPill(label: view.action(l10n), busy: _busy, onMuted: true, onTap: _run),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 往来里的一封。
class _MailCard extends StatefulWidget {
  const _MailCard({
    required this.mail,
    required this.own,
    required this.accounts,
    required this.message,
    required this.error,
    required this.open,
    required this.gone,
    required this.quotes,
    required this.onToggle,
    required this.onRetry,
  });

  final MailSummary mail;

  /// 是用户自己发出的。
  final bool own;
  final List<MailAccount> accounts;
  final MailMessage? message;
  final Object? error;
  final bool open;
  final bool gone;
  final List<String> quotes;

  /// 为空是只有这一封，不能收。
  final VoidCallback? onToggle;
  final VoidCallback onRetry;

  @override
  State<_MailCard> createState() => _MailCardState();
}

class _MailCardState extends State<_MailCard> {
  bool _details = false;

  String _to(L10n l10n) {
    final mail = widget.mail;
    final all = [...mail.to, ...mail.cc];
    final others = [for (final p in all) if (!widget.accounts.any((a) => p.same(a.address))) p.label];
    if (others.length == all.length) return others.isEmpty ? l10n.mailToMe : l10n.mailSentTo(others.join(l10n.listSeparator));
    return others.isEmpty ? l10n.mailToMe : l10n.mailToMeAnd(others.join(l10n.listSeparator));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final mail = widget.mail;
    final open = widget.open;
    final message = widget.message;
    return Material(
      color: c.surface,
      shape: rucShape(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: widget.onToggle != null,
            expanded: widget.onToggle == null ? null : open,
            child: InkWell(
              onTap: widget.onToggle,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l - 2, Gap.l, Gap.m),
                child: Row(
                  children: [
                    MailAvatar(person: mail.from),
                    const SizedBox(width: Gap.m),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  widget.own ? l10n.mailMe : mail.from.label,
                                  style: open ? t.button : t.rowTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: Gap.s),
                              Text(formatMoment(l10n, mail.date), style: t.rowMeta),
                            ],
                          ),
                          RucSwitcher(
                            fast: true,
                            alignment: Alignment.centerLeft,
                            child: open
                                ? GestureDetector(
                                    key: const ValueKey('to'),
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => setState(() => _details = !_details),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(vertical: 3),
                                      child: Row(
                                        children: [
                                          Flexible(
                                            child: Text(_to(l10n), style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                                          ),
                                          const SizedBox(width: 2),
                                          AnimatedRotation(
                                            turns: _details ? 0.5 : 0,
                                            duration: Motion.of(context, Motion.enter),
                                            child: Icon(Icons.expand_more_rounded, size: 16, color: c.textTertiary),
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                : Padding(
                                    key: const ValueKey('preview'),
                                    padding: const EdgeInsets.symmetric(vertical: 3),
                                    child: Text(mail.preview, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          RucExpand(open: open && _details, builder: (_) => _Details(mail: mail)),
          RucExpand(
            open: open,
            builder: (context) => Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xs, Gap.l, Gap.l),
              child: RucSwitcher(
                child: switch ((message, widget.error)) {
                  (final m?, _) => _Content(key: const ValueKey('content'), message: m, quotes: widget.quotes),
                  (_, final error?) => _Failed(
                      key: const ValueKey('error'),
                      text: widget.gone ? l10n.mailGone : mailFailureText(l10n, error),
                      onRetry: widget.gone ? null : widget.onRetry,
                    ),
                  _ => const SizedBox(
                      key: ValueKey('loading'),
                      height: 120,
                      width: double.infinity,
                      child: Center(child: RucDelayedSpinner(size: 24)),
                    ),
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 「发给我」展开的那一块：全部地址与准确的时间。
class _Details extends StatelessWidget {
  const _Details({required this.mail});

  final MailSummary mail;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    String people(List<MailPerson> all) => all.map((p) => p.name.isEmpty ? p.address : '${p.name} ${p.address}').join('\n');
    final d = mail.date;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
      child: DecoratedBox(
        decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.control)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: Gap.s),
          child: Column(
            children: [
              for (final (label, value) in [
                (l10n.mailFrom, people([mail.from])),
                (l10n.mailTo, people(mail.to)),
                (l10n.mailCc, people(mail.cc)),
                (l10n.mailTime, l10n.agendaDayTime(l10n.momentEarlier(d), '${'${d.hour}'.padLeft(2, '0')}:${'${d.minute}'.padLeft(2, '0')}')),
              ])
                if (value.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 48, child: Text(label, style: t.rowMeta)),
                        const SizedBox(width: Gap.s),
                        Expanded(child: SelectableText(value, style: t.rowMeta.copyWith(color: c.textPrimary))),
                      ],
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Failed extends StatelessWidget {
  const _Failed({super.key, required this.text, required this.onRetry});

  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.l),
          child: Column(
            children: [
              Text(text, style: context.type.body, textAlign: TextAlign.center),
              if (onRetry case final retry?) RucTextButton(label: L10n.of(context).mailRetry, onPressed: retry),
            ],
          ),
        ),
      );
}

/// 正文与附件。有版式的按原样显示，其余是一段段的文字，网址可以点。
class _Content extends ConsumerStatefulWidget {
  const _Content({super.key, required this.message, required this.quotes});

  final MailMessage message;
  final List<String> quotes;

  @override
  ConsumerState<_Content> createState() => _ContentState();
}

class _ContentState extends ConsumerState<_Content> {
  bool _quoted = false;

  /// 要标出引用的那一段时用文字的，网页里标不了。
  late final bool _styled =
      widget.quotes.isEmpty && widget.message.html != null && isStyledHtml(widget.message.html!);
  late final _split = widget.quotes.isEmpty ? splitQuoted(widget.message.text) : (text: widget.message.text, quoted: '');

  Widget _paragraphs(String text, TextStyle style, {bool mark = false}) {
    final c = context.colors;
    final all = [for (final p in text.split('\n')) if (p.trim().isNotEmpty) p.trimRight()];
    final cited = mark ? citedParagraphs(all, widget.quotes) : const <int>{};
    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (i, p) in all.indexed) ...[
            if (i > 0) const SizedBox(height: Gap.s),
            MailMarks(
              text: p,
              marks: [if (cited.contains(i)) (start: 0, end: p.length)],
              style: style,
              color: c.textPrimary.withValues(alpha: 0.1),
              child: _Linked(p, style: style),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final message = widget.message;
    final style = context.type.body.copyWith(color: c.textPrimary, height: 1.7);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_styled)
          ref.watch(mailHtmlViewProvider)(message.html!, message.summary.subject)
        else ...[
          _paragraphs(_split.text, style, mark: true),
          if (_split.quoted.isNotEmpty) ...[
            // 按钮的字与正文左缘对齐。
            Transform.translate(
              offset: const Offset(-Gap.m, 0),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: RucTextButton(
                label: _quoted ? l10n.mailQuotedHide : l10n.mailQuoted,
                color: c.textSecondary,
                onPressed: () => setState(() => _quoted = !_quoted),
              ),
              ),
            ),
            RucExpand(open: _quoted, builder: (_) => _paragraphs(_split.quoted, style.copyWith(color: c.textSecondary))),
          ],
        ],
        if (message.attachments.isNotEmpty) ...[
          const SizedBox(height: Gap.l),
          for (final (i, a) in message.attachments.indexed) ...[
            if (i > 0) const SizedBox(height: Gap.s),
            _AttachmentRow(mail: message.summary, attachment: a),
          ],
        ],
      ],
    );
  }
}

/// 回答里的 [quotes] 说的是 [paragraphs] 里的哪几段。
///
/// 回答多半换了说法，没法逐字找：按相邻两个字的重合比，每一句取重合最多的一段，太少的不标。
Set<int> citedParagraphs(List<String> paragraphs, List<String> quotes) {
  Set<String> pairs(String text) {
    final s = text.toLowerCase().replaceAll(RegExp(r'[\s\p{P}\p{S}]+', unicode: true), '');
    return {for (var i = 0; i + 1 < s.length; i++) s.substring(i, i + 2)};
  }

  final all = [for (final p in paragraphs) pairs(p)];
  final cited = <int>{};
  for (final quote in quotes) {
    final q = pairs(quote);
    if (q.isEmpty) continue;
    var best = -1;
    var score = 0.0;
    for (final (i, p) in all.indexed) {
      if (p.isEmpty) continue;
      final common = q.intersection(p).length;
      // 按短的那一边算：回答只取了长段里的一句，也算说的是这一段。
      final s = common < 3 ? 0.0 : common / (q.length < p.length ? q.length : p.length);
      if (s > score) (best, score) = (i, s);
    }
    if (score >= 0.3) cited.add(best);
  }
  return cited;
}

/// 一段文字，里面的网址可以点，在应用里打开。
class _Linked extends StatefulWidget {
  const _Linked(this.text, {required this.style});

  final String text;
  final TextStyle style;

  @override
  State<_Linked> createState() => _LinkedState();
}

class _LinkedState extends State<_Linked> {
  static final _url = RegExp(r'https?://[A-Za-z0-9\-._~:/?#\[\]@!$&()*+,;=%]+');
  final _taps = <TapGestureRecognizer>[];
  late final List<InlineSpan> _spans = _split();

  List<InlineSpan> _split() {
    final spans = <InlineSpan>[];
    var at = 0;
    for (final m in _url.allMatches(widget.text)) {
      // 句末的标点不算网址的一部分。
      final link = m[0]!.replaceFirst(RegExp(r'[.,;:!?)\]]+$'), '');
      final uri = Uri.tryParse(link);
      if (uri == null || uri.host.isEmpty) continue;
      final tap = TapGestureRecognizer()..onTap = () => openInApp(context, uri, uri.host);
      _taps.add(tap);
      spans
        ..add(TextSpan(text: widget.text.substring(at, m.start)))
        ..add(TextSpan(text: link, recognizer: tap, style: const TextStyle(decoration: TextDecoration.underline)));
      at = m.start + link.length;
    }
    return spans..add(TextSpan(text: widget.text.substring(at)));
  }

  @override
  void dispose() {
    for (final t in _taps) {
      t.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text.rich(
        TextSpan(children: _spans),
        style: widget.style,
        strutStyle: StrutStyle.fromTextStyle(widget.style, forceStrutHeight: true),
      );
}

/// 一个附件。
class _AttachmentRow extends ConsumerStatefulWidget {
  const _AttachmentRow({required this.mail, required this.attachment});

  final MailSummary mail;
  final MailAttachment attachment;

  @override
  ConsumerState<_AttachmentRow> createState() => _AttachmentRowState();
}

class _AttachmentRowState extends ConsumerState<_AttachmentRow> {
  bool _busy = false;
  bool _saved = false;
  File? _file;

  /// 下载到手机上。已经下载过的不再下。
  Future<File> _fetch() async => _file ??= await saveMailFile(
        widget.mail,
        widget.attachment,
        await ref.read(mailDeskProvider).download(widget.mail, widget.attachment),
      );

  /// 点整块是打开，点「保存」是存进系统「下载」。
  Future<void> _run({required bool save}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final name = widget.attachment.name;
    try {
      final file = await _fetch();
      if (save) {
        final saved = await PublicDownloads.save(file, name: PublicDownloads.safeName(name));
        if (saved != null) {
          if (mounted) setState(() => _saved = true);
          messenger.showRucSnackBar(l10n.webSavedToDownloads(saved.name), replace: true);
        }
      } else {
        final result = await OpenFilex.open(file.path);
        if (result.type != ResultType.done) messenger.showRucSnackBar(l10n.attachmentCannotOpen(name));
      }
    } on MailFailure catch (failure) {
      messenger.showRucSnackBar(l10n.attachmentFailed(mailFailureText(l10n, failure)));
    } on Object catch (error) {
      messenger.showRucSnackBar(l10n.attachmentFailed('$error'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return MailFileCard(
      name: widget.attachment.name,
      size: widget.attachment.size,
      muted: true,
      onTap: () => unawaited(_run(save: false)),
      trailing: _busy
          ? const SizedBox(width: 60, height: 44, child: Center(child: RucSpinner(size: 18)))
          : _saved
              ? SizedBox(width: 60, height: 44, child: Icon(Icons.check_rounded, size: 20, color: context.colors.textTertiary))
              : MailPill(label: l10n.mailSave, onMuted: true, onTap: () => unawaited(_run(save: true))),
    );
  }
}
