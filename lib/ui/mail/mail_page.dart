import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import '../../agent/mail_draft.dart';
import '../../design/components.dart';
import '../../design/floating.dart';
import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_client.dart';
import '../../state/assistant_prefill.dart';
import '../../state/mail.dart';
import '../../systems/public_downloads.dart';
import '../browser/browser.dart';
import '../format.dart';
import '../settings/storage_page.dart' show formatBytes;
import 'mail_compose_page.dart';
import 'mail_labels.dart';
import 'mail_marks.dart';
import 'mail_send.dart';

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

/// 一封邮件的原文。从回答的来源点进来时，标出被引用的那一段。
class MailPage extends ConsumerStatefulWidget {
  const MailPage({super.key, required this.mail, this.quotes = const []});

  final MailSummary mail;

  /// 回答里引用这封邮件的那几句。
  final List<String> quotes;

  static Future<void> open(BuildContext context, MailSummary mail, {List<String> quotes = const []}) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MailPage(mail: mail, quotes: quotes)));

  @override
  ConsumerState<MailPage> createState() => _MailPageState();
}

class _MailPageState extends ConsumerState<MailPage> {
  MailMessage? _message;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_error != null) setState(() => _error = null);
    try {
      // 邮箱列表可能还没从安全存储里读出来（重开应用后直接点旧对话里的来源）。
      await ref.read(mailAccountsProvider.future);
      final message = await ref.read(mailDeskProvider).open(widget.mail);
      if (mounted) setState(() => _message = message);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  Future<void> _reply(MailMessage message) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final l10n = L10n.of(context);
    final draft = await ref.read(replyDraftsProvider).of(message);
    if (!mounted) return;
    await _compose(navigator, messenger, l10n, draft);
  }

  /// 写完按了发送，退回来用提示条接着说；撤销就回到写信页。
  static Future<void> _compose(NavigatorState navigator, ScaffoldMessengerState messenger, L10n l10n, MailDraft draft) async {
    if (draft.editable && !await MailComposePage.openOn(navigator, draft)) return;
    trackMailSending(messenger, l10n, draft, onUndo: () {
      if (navigator.mounted) unawaited(_compose(navigator, messenger, l10n, draft));
    });
  }

  void _ask() {
    final l10n = L10n.of(context);
    final mail = widget.mail;
    ref.read(assistantPrefillProvider.notifier).ask(l10n.mailAskRemiAbout(mail.subject.isEmpty ? l10n.mailNoSubject : mail.subject));
  }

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

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final media = MediaQuery.of(context);
    final mail = widget.mail;
    final message = _message;
    final subject = mail.subject.isEmpty ? l10n.mailNoSubject : mail.subject;
    final initial = mail.from.label.characters.firstOrNull?.toUpperCase() ?? '';
    final blocked = ref.watch(mailAccountsProvider).value?.any((a) => a.id == mail.account && a.blocks(mail.from)) ?? false;
    final accountGone = ref.watch(mailAccountsProvider).value?.every((a) => a.id != mail.account) ?? false;
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: MediaQuery(
              data: media.copyWith(padding: media.padding.copyWith(bottom: media.padding.bottom + 52 + Gap.xxl + Gap.l)),
              child: RucPage(
                title: subject,
                longTitle: true,
                actions: [
                  RucMenu(
                    semanticLabel: l10n.mailMore,
                    groups: [
                      [RucMenuItem(icon: Icons.chat_bubble_outline_rounded, label: l10n.mailAskRemi, onTap: _ask)],
                      if (!blocked && !accountGone)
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
                padding: const EdgeInsets.fromLTRB(0, Gap.m, 0, 0),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
                    child: Row(
                      children: [
                        ExcludeSemantics(
                          child: Container(
                            width: 34,
                            height: 34,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: c.surfaceMuted, shape: BoxShape.circle),
                            child: Text(initial, style: t.button, textScaler: TextScaler.noScaling),
                          ),
                        ),
                        const SizedBox(width: Gap.m),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(mail.from.label, style: t.rowTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                              Text(formatMoment(l10n, mail.date), style: t.rowMeta),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: Gap.xl),
                  RucSwitcher(
                    child: switch ((message, _error)) {
                      (final m?, _) => _Content(key: const ValueKey('content'), message: m, quotes: widget.quotes),
                      (_, final error?) => _Failed(
                          key: const ValueKey('error'),
                          text: accountGone ? l10n.mailGone : mailFailureText(l10n, error),
                          onRetry: accountGone ? null : _load,
                        ),
                      _ => const SizedBox(
                          key: ValueKey('loading'),
                          height: 160,
                          width: double.infinity,
                          child: Center(child: RucDelayedSpinner(size: 24)),
                        ),
                    },
                  ),
                ],
              ),
            ),
          ),
          if (message != null)
            Positioned(
              right: floatInset,
              bottom: media.padding.bottom + floatGap,
              child: _ReplyButton(label: l10n.mailReply, onTap: () => unawaited(_reply(message))),
            ),
        ],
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
          padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs, vertical: Gap.xxl),
          child: Column(
            children: [
              Text(text, style: context.type.body, textAlign: TextAlign.center),
              if (onRetry case final retry?) RucTextButton(label: L10n.of(context).mailRetry, onPressed: retry),
            ],
          ),
        ),
      );
}

/// 右下角浮着的「回复」。
class _ReplyButton extends StatelessWidget {
  const _ReplyButton({required this.label, required this.onTap});

  static const height = 52.0;

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      child: RucPressScale(
        scale: 0.95,
        child: GestureDetector(
          onTap: onTap,
          child: GlassContainer(
            useOwnLayer: true,
            settings: floatingGlassSettings(context),
            quality: floatingGlassQuality,
            height: height,
            shape: const LiquidRoundedSuperellipse(borderRadius: height / 2),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.xl),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.reply_rounded, size: 20, color: c.textPrimary),
                  const SizedBox(width: Gap.s),
                  Text(label, style: context.type.button),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 正文与附件。正文是纯文字，一行一段；里面的网址可以点。
class _Content extends StatelessWidget {
  const _Content({super.key, required this.message, required this.quotes});

  final MailMessage message;
  final List<String> quotes;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = context.type.body.copyWith(color: c.textPrimary, height: 1.7);
    final paragraphs = [for (final p in message.text.split('\n')) if (p.trim().isNotEmpty) p.trimRight()];
    final cited = citedParagraphs(paragraphs, quotes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
          child: SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, p) in paragraphs.indexed) ...[
                  if (i > 0) const SizedBox(height: Gap.m),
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
          ),
        ),
        if (message.attachments.isNotEmpty) ...[
          const SizedBox(height: Gap.xl),
          for (final (i, a) in message.attachments.indexed)
            RucGroupedItem(
              first: i == 0,
              last: i == message.attachments.length - 1,
              child: _AttachmentRow(mail: message.summary, attachment: a),
            ),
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

/// 一个附件：点了下载，存进系统「下载」，再用别的应用打开。
class _AttachmentRow extends ConsumerStatefulWidget {
  const _AttachmentRow({required this.mail, required this.attachment});

  final MailSummary mail;
  final MailAttachment attachment;

  @override
  ConsumerState<_AttachmentRow> createState() => _AttachmentRowState();
}

class _AttachmentRowState extends ConsumerState<_AttachmentRow> {
  bool _busy = false;
  File? _file;

  Future<void> _open() async {
    if (_busy) return;
    setState(() => _busy = true);
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final MailAttachment(:name, :index) = widget.attachment;
    try {
      var file = _file;
      if (file == null) {
        final bytes = await ref.read(mailDeskProvider).download(widget.mail, widget.attachment);
        // 各封邮件各放一个文件夹：附件常常重名。
        final dir = Directory('${(await getTemporaryDirectory()).path}/mail/${widget.mail.key.hashCode.toUnsigned(32)}-$index');
        await dir.create(recursive: true);
        file = File('${dir.path}/${PublicDownloads.safeName(name)}');
        await file.writeAsBytes(bytes, flush: true);
        _file = file;
        try {
          final saved = await PublicDownloads.save(file, name: PublicDownloads.safeName(name));
          if (saved != null) messenger.showRucSnackBar(l10n.webSavedToDownloads(saved.name));
        } on PlatformException {
          // 没能存进「下载」，留在应用目录里照样能打开。
        }
      }
      final result = await OpenFilex.open(file.path);
      if (result.type != ResultType.done) messenger.showRucSnackBar(l10n.attachmentCannotOpen(name));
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
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: _open,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 20,
                child: _busy ? const RucSpinner(size: 20) : Icon(Icons.attach_file_rounded, size: 20, color: c.textTertiary),
              ),
              const SizedBox(width: Gap.m),
              Expanded(
                child: Text(widget.attachment.name, style: t.rowTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
              if (widget.attachment.size case final size?) ...[
                const SizedBox(width: Gap.s),
                Text(formatBytes(size), style: t.rowMeta),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
