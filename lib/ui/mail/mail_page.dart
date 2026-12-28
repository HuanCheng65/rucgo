import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/mail_draft.dart';
import '../../agent/mail_translate.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../intake/intake.dart' show IntakeOrigin;
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart';
import '../../mail/mail_pieces.dart';
import '../../mail/mailbox.dart';
import '../../state/assistant_config.dart';
import '../../state/assistant_prefill.dart';
import '../../state/mail.dart';
import '../../state/mail_subscriptions.dart';
import '../../state/mail_translation.dart';
import '../../state/mailbox.dart';
import '../assistant/assistant_model_page.dart' show ModelSettingsPage;
import '../assistant/remi.dart';
import '../format.dart';
import '../intake/intake_actions.dart';
import '../intake/intake_sheet.dart' show IntakeSource;
import 'mail_actions.dart';
import 'mail_file.dart';
import 'mail_task_kinds.dart';
import 'mail_subscriptions_page.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import 'mail_tile.dart' show SharedMail;
import 'mail_web.dart';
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

  /// 切成段的正文。
  final _parts = <String, MailParts>{};
  late final _open = <String>{_mails.last.key, widget.mail.key};
  final _titleHeight = ValueNotifier<double>(0);

  /// 应用加在底部的那一块有多高，正文要多留这么多。
  var _addedHeight = 0.0;

  /// 正在退订。
  var _unsubscribing = false;

  @override
  void dispose() {
    _titleHeight.dispose();
    super.dispose();
  }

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
      final parts = mailParts(message, whole: _quotes(mail).isNotEmpty);
      setState(() {
        _messages[mail.key] = message;
        _parts[mail.key] = parts;
      });
      unawaited(ref.read(mailTranslationProvider(mail.key).notifier).open(
            message,
            parts,
            Localizations.localeOf(context).languageCode == 'en' ? MailLanguage.en : MailLanguage.zh,
            auto: ref.read(mailPrefsProvider).translate && _allowed(mail),
          ));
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

  List<String> _quotes(MailSummary mail) => mail.key == widget.mail.key ? widget.quotes : const [];

  /// 能不能不问就发给模型：用户不让 Remi 查看的邮箱与发件人不行。
  bool _allowed(MailSummary mail) =>
      ref.read(mailAccountsProvider).value?.any((a) => a.id == mail.account && a.remi && !a.blocks(mail.from)) ?? false;

  Future<void> _translate(MailSummary mail, {bool again = false}) async {
    final config = await ref.read(assistantConfigProvider.future);
    if (!mounted) return;
    if (!config.llm.complete) return ModelSettingsPage.open(context);
    // 从菜单点的，信可能收着。
    setState(() => _open.add(mail.key));
    await ref.read(mailTranslationProvider(mail.key).notifier).translate(again: again);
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

  /// 菜单点完就收起了，等结果的时候用提示条说。
  Future<void> _unsubscribe() async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    void Function()? done;
    await unsubscribeMail(context, widget.mail, onBusy: (busy) {
      if (mounted) setState(() => _unsubscribing = busy);
      if (busy) {
        done = showMailWaiting(messenger, l10n.mailUnsubscribing);
      } else {
        done?.call();
      }
    });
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
    // 与订阅管理里同一个判断：退过的不再给「退订」。
    final left = mail.unsubscribe != null &&
        ref.watch(mailSendersProvider(mail.account)).any((s) => s.left && s.key == MailSender.keyOf(mail));
    final folder = account == null ? null : ref.read(mailboxProvider).foldersOf(account.id).where((f) => f.path == mail.folder).firstOrNull;
    final latest = _messages[_mails.last.key] ?? _messages[mail.key];
    final many = latest != null &&
        (() {
          final people = replyAllTargets(latest.summary, accounts ?? const [], replyTarget(latest.summary));
          return people.to.length + people.cc.length > 1;
        })();
    final task = ref.watch(mailTaskViewsProvider).where((v) => v.task.mails.any((t) => _mails.any((m) => m.key == t.key))).toList();
    final answers = [for (final v in task) ...v.answers];
    final translations = {for (final m in _mails) m.key: ref.watch(mailTranslationProvider(m.key))};
    // 看着译文时标题也用译文，以最新的一封为准。
    final subject = [
          for (final m in _mails.reversed)
            if (translations[m.key] case MailTranslation(shown: true, done: {0: final text})) _parts[m.key]?.pieces.first.words(text),
        ].nonNulls.firstOrNull ??
        (mail.subject.isEmpty ? l10n.mailNoSubject : mail.subject);
    // 菜单里的翻译对着最新的那封。
    final reading = _mails.reversed.where((m) => _parts.containsKey(m.key)).firstOrNull;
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
                  // 答复要等信读完才想得出来，晚一步浮出来。
                  RucSwitcher(
                    glass: true,
                    alignment: Alignment.bottomLeft,
                    child: latest == null || answers.isEmpty
                        ? const SizedBox(key: ValueKey('none'), width: double.infinity)
                        : Padding(
                            key: const ValueKey('answers'),
                            padding: const EdgeInsets.only(bottom: Gap.s),
                            child: SizedBox(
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
                          ),
                  ),
                  SharedMail(
                    mail: mail,
                    builder: (props) => MeasureHeight(
                      onHeight: (h) => WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && h != _addedHeight) setState(() => _addedHeight = h);
                      }),
                      child: props == null || !PluginSlot.used(context, mailDetail)
                          ? const SizedBox(width: double.infinity)
                          : PluginSlot(
                              point: mailDetail,
                              data: props,
                              padding: const EdgeInsets.only(bottom: Gap.s),
                            ),
                    ),
                  ),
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
              data: media.copyWith(padding: media.padding.copyWith(bottom: media.padding.bottom + bar + chips + _addedHeight + Gap.l)),
              child: RucPage(
                title: subject,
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
                        if (reading != null)
                          RucMenuItem(
                            icon: Icons.translate_rounded,
                            label: translations[reading.key]!.started ? l10n.mailTranslateAgain : l10n.mailTranslate,
                            onTap: () => unawaited(_translate(reading, again: translations[reading.key]!.started)),
                          ),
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
                            label: left
                                ? l10n.mailUnsubscribed
                                : _unsubscribing
                                    ? l10n.mailUnsubscribing
                                    : l10n.mailUnsubscribe,
                            onTap: left || _unsubscribing ? null : () => unawaited(_unsubscribe()),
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
                scrollerTitleHeight: _titleHeight,
                // 换主题要换掉整个网页：颜色写在里面。
                scroller: MailWeb(
                  key: ValueKey(Theme.of(context).brightness),
                  subject: subject,
                  entries: [
                    for (final m in _mails)
                      MailEntry(
                        mail: m,
                        message: _messages[m.key],
                        parts: _parts[m.key],
                        translation: translations[m.key]!,
                        error: _errors[m.key],
                        open: _open.contains(m.key),
                        quotes: _quotes(m),
                      ),
                  ],
                  tasks: task,
                  accounts: accounts ?? const [],
                  gone: gone,
                  titleHeight: _titleHeight,
                  onToggle: _toggle,
                  onRetry: _load,
                  onTranslate: _translate,
                  onView: (m, view) => ref.read(mailTranslationProvider(m.key).notifier).show(view),
                ),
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
