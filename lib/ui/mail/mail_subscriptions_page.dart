import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_client.dart';
import '../../mail/mail_account.dart';
import '../../mail/mailbox.dart';
import '../../state/assistant.dart' show assistantClockProvider;
import '../../state/mail.dart';
import '../../state/mail_subscriptions.dart';
import '../../state/mailbox.dart';
import '../browser/browser.dart';
import '../format.dart';
import 'mail_actions.dart';
import 'mail_page.dart';
import 'mail_task_cards.dart' show MailPill;
import 'mail_tile.dart';

/// 退订 [mail] 的发件方：先说清会做什么，用户确认了才做。
///
/// 对方只给了网页的，打开网页由用户自己点，退没退掉这边不知道，不标「已退订」。
///
/// 确认以后、有结果之前 [onBusy] 为真。
Future<void> unsubscribeMail(BuildContext context, MailSummary mail, {void Function(bool busy)? onBusy}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  // 提示条上的按钮按下时，这一页可能已经退掉了。
  final navigator = Navigator.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final u = mail.unsubscribe;
  final account = container.read(mailDeskProvider).account(mail.account);
  if (u == null || account == null) return;
  final name = mail.from.label;
  final way = UnsubscribeWay.of(u);
  final ok = await showRucConfirm(
    context,
    title: l10n.mailUnsubscribeTitle(name),
    body: switch (way) {
      UnsubscribeWay.post => l10n.mailUnsubscribeAsk(account.address),
      UnsubscribeWay.mail => l10n.mailUnsubscribeSend(account.address, unsubscribeAddress(u.mail!)),
      UnsubscribeWay.web => l10n.mailUnsubscribeOpen,
    },
    confirm: way == UnsubscribeWay.web ? l10n.mailUnsubscribeWeb : l10n.mailUnsubscribe,
    dismiss: l10n.mailCancel,
  );
  if (!ok || !context.mounted) return;
  if (way == UnsubscribeWay.web) return openInApp(context, u.link!, name);
  onBusy?.call(true);
  try {
    await container.read(mailSubscriptionsProvider).leave(mail);
    if (!messenger.mounted) return;
    messenger.showRucSnackBar(
      way == UnsubscribeWay.mail ? l10n.mailUnsubscribeSent(name) : l10n.mailUnsubscribeDone(name),
      replace: true,
      action: SnackBarAction(
        label: l10n.mailUnsubscribeDelete,
        onPressed: () {
          final sender = container
              .read(mailSendersProvider(mail.account))
              .where((s) => s.key == MailSender.keyOf(mail))
              .firstOrNull;
          if (sender != null && navigator.mounted) unawaited(deleteMail(navigator.context, mailsHere(sender.threads)));
        },
      ),
    );
  } on Object catch (error) {
    if (!messenger.mounted) return;
    messenger.showRucSnackBar(
      l10n.mailUnsubscribeFailed(switch (error) {
        UnsubscribeFailure(:final status?) => l10n.mailUnsubscribeStatus(status),
        UnsubscribeFailure() => l10n.mailUnsubscribeNoReply,
        _ => mailErrorText(l10n, error),
      }),
      replace: true,
      action: u.link == null
          ? null
          : SnackBarAction(
              label: l10n.mailUnsubscribeWeb,
              onPressed: () {
                if (navigator.mounted) unawaited(openInApp(navigator.context, u.link!, name));
              },
            ),
    );
  } finally {
    onBusy?.call(false);
  }
}

/// 「退订」按钮，退过的写「已退订」。
class _Leave extends StatefulWidget {
  const _Leave({required this.sender});

  final MailSender sender;

  @override
  State<_Leave> createState() => _LeaveState();
}

class _LeaveState extends State<_Leave> {
  bool _busy = false;

  Future<void> _tap() => unsubscribeMail(context, widget.sender.latest, onBusy: (busy) {
        if (mounted) setState(() => _busy = busy);
      });

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucSwitcher(
      fast: true,
      // 「退订」与「已退订」不一样宽，左边的名字跟着让。
      resize: true,
      alignment: Alignment.centerRight,
      child: widget.sender.left
          ? SizedBox(
              key: const ValueKey('left'),
              height: 44,
              child: Center(widthFactor: 1, child: Text(l10n.mailUnsubscribed, style: context.type.rowMeta)),
            )
          : MailPill(key: const ValueKey('leave'), label: l10n.mailUnsubscribe, busy: _busy, onTap: () => unawaited(_tap())),
    );
  }
}

/// 管理订阅。每个发件方一行，最近来信的在前。
class MailSubscriptionsPage extends ConsumerStatefulWidget {
  const MailSubscriptionsPage({super.key, this.account});

  final String? account;

  static Future<void> open(BuildContext context, {String? account}) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MailSubscriptionsPage(account: account)));

  @override
  ConsumerState<MailSubscriptionsPage> createState() => _MailSubscriptionsPageState();
}

class _MailSubscriptionsPageState extends ConsumerState<MailSubscriptionsPage> {
  MailPlace get _place => MailPlace(account: widget.account);

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final senders = ref.watch(mailSendersProvider(widget.account));
    final now = ref.read(assistantClockProvider)();
    final box = ref.read(mailboxProvider.notifier);
    return Scaffold(
      body: RucPage(
        title: l10n.mailSubscriptionsManage,
        onRefresh: () => box.refresh(_place),
        slivers: [
          SliverToBoxAdapter(
            child: RucExpand(
              open: senders.isEmpty,
              builder: (_) => RucMessage(icon: Icons.layers_outlined, text: l10n.mailSubscriptionsEmpty),
            ),
          ),
          RucSliverChanges(
            items: senders,
            idOf: (s) => s.key,
            builder: (context, s, i, count) => MailGroupItem(
              first: i == 0,
              last: i == count - 1,
              child: _SenderRow(sender: s, now: now),
            ),
          ),
          SliverToBoxAdapter(child: MailOlder(place: _place)),
        ],
      ),
    );
  }
}

class _SenderRow extends StatelessWidget {
  const _SenderRow({required this.sender, required this.now});

  final MailSender sender;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final mail = sender.latest;
    final strong = sender.unread ? t.button.fontWeight : null;
    return InkWell(
      onTap: () => unawaited(MailSenderPage.open(context, sender)),
      child: Stack(
        children: [
          Positioned(left: 5, top: 0, bottom: 0, child: Center(child: RucUnreadDot(color: c.brand, shown: sender.unread))),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.m, Gap.m),
            child: Row(
              children: [
                MailAvatar(person: sender.person),
                const SizedBox(width: Gap.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              sender.person.label,
                              style: t.rowTitle.copyWith(fontWeight: strong),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: Gap.s),
                          Text(
                            formatMomentShort(l10n, mail.date, now: now),
                            style: t.rowMeta.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                          ),
                        ],
                      ),
                      const SizedBox(height: 1),
                      Text(
                        mail.subject.isEmpty ? l10n.mailNoSubject : mail.subject,
                        style: t.rowMeta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: Gap.m),
                _Leave(sender: sender),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 收件箱取到哪里，这里就列到哪里；要更早的由用户自己点，不一路把整个邮箱取下来。
class MailOlder extends ConsumerStatefulWidget {
  const MailOlder({super.key, required this.place});

  final MailPlace place;

  @override
  ConsumerState<MailOlder> createState() => _MailOlderState();
}

class _MailOlderState extends ConsumerState<MailOlder> {
  bool _busy = false;

  Future<void> _tap() async {
    setState(() => _busy = true);
    await ref.read(mailboxProvider.notifier).more(widget.place);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return RucExpand(
      open: ref.watch(mailViewProvider(widget.place).select((v) => v.more)) || _busy,
      builder: (context) => SizedBox(
        height: 72,
        child: Center(
          child: RucSwitcher(
            fast: true,
            alignment: Alignment.center,
            child: _busy
                ? const RucSpinner(key: ValueKey('busy'), size: 20)
                : RucTextButton(
                    key: const ValueKey('older'),
                    label: L10n.of(context).mailOlder,
                    color: context.colors.textSecondary,
                    onPressed: () => unawaited(_tap()),
                  ),
          ),
        ),
      ),
    );
  }
}

/// 一个发件方发来的全部。
class MailSenderPage extends ConsumerWidget {
  const MailSenderPage({super.key, required this.sender});

  /// 打开时的样子，之后的从 [mailSendersProvider] 看。
  final MailSender sender;

  static Future<void> open(BuildContext context, MailSender sender) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MailSenderPage(sender: sender)));

  void _keep(BuildContext context, WidgetRef ref, MailPerson person) {
    final l10n = L10n.of(context);
    final subscriptions = ref.read(mailSubscriptionsProvider)..keep(person);
    ScaffoldMessenger.of(context).showRucSnackBar(
      l10n.mailKept(person.label),
      replace: true,
      action: SnackBarAction(label: l10n.mailUndo, onPressed: () => subscriptions.keep(person, on: false)),
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final now = ref.read(assistantClockProvider)();
    final live = ref.watch(mailSendersProvider(sender.latest.account)).where((s) => s.key == sender.key).firstOrNull;
    final shown = live ?? sender;
    final threads = live?.threads ?? const <MailThread>[];
    final person = shown.person;
    return Scaffold(
      body: RucPage(
        title: person.label,
        longTitle: true,
        header: Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Row(
            children: [
              Expanded(
                child: Text(person.address, style: context.type.body, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              const SizedBox(width: Gap.m),
              _Leave(sender: shown),
            ],
          ),
        ),
        actions: [
          RucMenu(
            semanticLabel: l10n.mailMore,
            groups: [
              [
                if (shown.unread && threads.isNotEmpty)
                  RucMenuItem(
                    icon: Icons.drafts_outlined,
                    label: l10n.mailReadAll,
                    onTap: () => unawaited(markMail(context, mailsHere(threads), seen: true, tell: true)),
                  ),
                RucMenuItem(
                  icon: Icons.inbox_outlined,
                  label: l10n.mailKeep,
                  onTap: () => _keep(context, ref, person),
                ),
              ],
              if (threads.isNotEmpty)
                [
                  RucMenuItem(
                    icon: Icons.delete_outline_rounded,
                    label: l10n.mailDeleteAll,
                    destructive: true,
                    onTap: () => unawaited(deleteMail(context, mailsHere(threads))),
                  ),
                ],
            ],
            triggerBuilder: (context, toggle) =>
                RucBarAction(icon: Icons.more_horiz_rounded, tooltip: l10n.mailMore, onPressed: toggle),
          ),
        ],
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.only(top: Gap.xs),
            sliver: RucSliverChanges(
              items: threads,
              idOf: (t) => t.key,
              builder: (_, t, i, count) => MailGroupItem(
                first: i == 0,
                last: i == count - 1,
                child: MailTile(
                  thread: t,
                  now: now,
                  dated: true,
                  onTap: () => unawaited(MailPage.open(context, t.latest, thread: t)),
                  onStar: () => unawaited(markMail(context, t.flagged ? t.here : [t.latest], flagged: !t.flagged)),
                  onDelete: () => deleteMail(context, t.here),
                  onToggleRead: () => unawaited(markMail(context, t.unread ? t.here : [t.latest], seen: t.unread)),
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: RucExpand(
              open: threads.isEmpty,
              builder: (_) => RucMessage(icon: Icons.layers_outlined, text: l10n.mailEmpty),
            ),
          ),
          SliverToBoxAdapter(child: MailOlder(place: MailPlace(account: sender.latest.account))),
        ],
      ),
    );
  }
}
