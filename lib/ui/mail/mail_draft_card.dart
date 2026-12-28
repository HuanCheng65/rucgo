import 'package:flutter/material.dart';

import '../../agent/mail_draft.dart';
import '../../agent/results.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'mail_compose_page.dart';
import 'mail_labels.dart';
import 'mail_marks.dart';
import 'mail_send.dart';

/// 对话里的草稿卡：整份正文，底下「编辑」「发送」。
///
/// 接着说「短一点」会放一张新卡，旧的那张收成一行：草稿只有一份，两张都能按发送就不知道发的
/// 是哪一份。
class MailDraftView extends StatelessWidget {
  const MailDraftView(this.card, {super.key});

  final MailDraftCard card;

  @override
  Widget build(BuildContext context) {
    final draft = card.draft;
    return ListenableBuilder(
      listenable: draft,
      builder: (context, _) => RucSwitcher(
        // 旧的那张从一整份收成一行，底下的对话跟着上来。
        resize: true,
        child: card.version == draft.version
            ? _Card(key: const ValueKey('draft'), draft: draft)
            : const _Moved(key: ValueKey('moved')),
      ),
    );
  }
}

class _Moved extends StatelessWidget {
  const _Moved({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      width: double.infinity,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Gap.xs),
        child: Row(
          children: [
            Icon(Icons.description_outlined, size: 18, color: c.textTertiary),
            const SizedBox(width: Gap.s),
            Expanded(child: Text(L10n.of(context).mailDraftMoved, style: context.type.rowMeta)),
          ],
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({super.key, required this.draft});

  final MailDraft draft;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final people = [for (final p in draft.to) p.label].join(l10n.listSeparator);
    final named = draft.to.length == 1 && draft.to.first.name.isNotEmpty;
    void edit() => MailComposePage.open(context, draft);
    return Material(
      color: c.surface,
      shape: rucShape(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: draft.editable ? edit : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l - 2, Gap.l, Gap.s),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(draft.original == null ? l10n.mailNewTo(people) : l10n.mailReplyTo(people), style: t.rowTitle),
                  if (named) Text(draft.to.first.address, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                  if (draft.original == null && draft.subject.isNotEmpty) ...[
                    const SizedBox(height: Gap.s),
                    Text(draft.subject, style: t.rowTitle),
                  ],
                  const SizedBox(height: Gap.m),
                  _Paragraphs(text: draft.body, marks: draft.marks),
                ],
              ),
            ),
          ),
          for (final f in draft.files)
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xs, Gap.l, Gap.xs),
              child: Row(
                children: [
                  Icon(Icons.attach_file_rounded, size: 18, color: c.textTertiary),
                  const SizedBox(width: Gap.s),
                  Expanded(
                    child: Text(f.name, style: t.rowTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ],
              ),
            ),
          RucMaybe(
            child: switch (draft.failure) {
              final failure? => Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xs, Gap.l, 0),
                  child: SizedBox(
                    width: double.infinity,
                    child: Text(
                      l10n.mailSendFailed(mailFailureText(l10n, failure)),
                      style: t.rowMeta.copyWith(color: c.warning),
                    ),
                  ),
                ),
              null => null,
            },
          ),
          // 没有按钮时底下不用留一整圈边。
          AnimatedPadding(
            duration: Motion.of(context, Motion.enter),
            curve: Motion.enterCurve,
            padding: EdgeInsets.fromLTRB(Gap.l, draft.editable ? Gap.s : 0, Gap.l, draft.editable ? Gap.l : Gap.xs),
            child: SizedBox(height: actionHeight, child: RucSwitcher(alignment: Alignment.center, child: _foot(context, edit))),
          ),
        ],
      ),
    );
  }

  Widget _foot(BuildContext context, VoidCallback edit) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return switch (draft.state) {
      MailDraftState.editing => Row(
          key: const ValueKey('edit'),
          children: [
            Expanded(child: RucButton(label: l10n.mailEdit, muted: true, onPressed: edit)),
            const SizedBox(width: Gap.s),
            Expanded(
              child: RucButton(label: l10n.mailSend, primary: true, onPressed: () => sendMailDraft(context, draft)),
            ),
          ],
        ),
      MailDraftState.waiting => Row(
          key: const ValueKey('wait'),
          children: [
            Expanded(
              child: Text(
                l10n.mailSendingIn(draft.remaining),
                style: t.body.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ),
            RucTextButton(label: l10n.mailUndo, onPressed: draft.cancelSend),
          ],
        ),
      MailDraftState.sending => Row(
          key: const ValueKey('sending'),
          children: [
            const RucSpinner(size: 18),
            const SizedBox(width: Gap.s),
            Text(l10n.mailSending, style: t.body),
          ],
        ),
      MailDraftState.sent => Row(
          key: const ValueKey('sent'),
          children: [
            Icon(Icons.check_rounded, size: 20, color: c.positive),
            const SizedBox(width: Gap.xs + 2),
            Text(l10n.mailSent, style: t.rowTitle.copyWith(color: c.positive)),
          ],
        ),
    };
  }
}

/// 正文，一行一段，段与段之间留一点空；Remi 改过的几处标出来。
class _Paragraphs extends StatelessWidget {
  const _Paragraphs({required this.text, required this.marks});

  final String text;
  final List<MailMark> marks;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = context.type.body.copyWith(color: c.textPrimary, height: 1.7);
    final rows = <Widget>[];
    var at = 0;
    for (final line in text.split('\n')) {
      final from = at;
      final to = at + line.length;
      at = to + 1;
      if (line.trim().isEmpty) continue;
      if (rows.isNotEmpty) rows.add(const SizedBox(height: Gap.s));
      rows.add(MailMarks(
        text: line,
        marks: [
          for (final m in marks)
            if (m.start < to && m.end > from)
              (start: (m.start - from).clamp(0, line.length), end: (m.end - from).clamp(0, line.length)),
        ],
        style: style,
        color: c.highlight,
        child: Text(line, style: style, strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true)),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: rows);
  }
}
