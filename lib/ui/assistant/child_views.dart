/// 主对话里，单独在办的事发来的那一条怎么画：上面一行、选项与卡片。各种事自己的样子见
/// `child_looks.dart`。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agents.dart';
import '../../agent/results.dart' show ChildCard;
import '../../agent/tools/format.dart' show hm;
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../state/child_now.dart';
import 'child_looks.dart';
import 'remi.dart';

/// 每件事、它的结果、它交来的每个文件最后在第几条里出现，按 [ChildPart.subject]、[resultSubject] 与 [fileSubject]：只留一张的跟着那一条。
Map<String, int> lastTold(List<ChatTurn> turns) => {
      for (final (i, turn) in turns.indexed)
        if (turn is ReplyTurn) ...{
          for (final part in turn.children) ...{
            part.subject: i,
            if (part.report.isNotEmpty) resultSubject(part): i,
            for (final path in part.files) fileSubject(part, path): i,
          },
          for (final part in startedIn(turn)) part.subject: i,
        },
    };

/// 结果只有一份，改过以后卡片跟着最新的那一条。
String resultSubject(ChildPart part) => '${part.subject}#result';

/// 改过的文件路径不变，凭它认是不是同一份。
String fileSubject(ChildPart part, String path) => '${part.subject}$path';

/// 这一问里交办的几件。
List<ChildPart> startedIn(ReplyTurn turn) =>
    turn.trace.isEmpty ? const [] : [for (final card in turn.cards) if (card is ChildCard) card.part];

/// 说到过的各件事，一件一条，早说到的在前。
Map<String, ChildPart> toldChildren(Iterable<ChatTurn> turns) => {
      for (final turn in turns)
        if (turn is ReplyTurn)
          for (final part in [...startedIn(turn), ...turn.children]) part.subject: part,
    };

/// 「制作「电费提醒」11:32 ›」：点了看原话与过程。几件一起说时只写几件，不能点。
class ChildHeader extends ConsumerWidget {
  const ChildHeader({super.key, required this.parts, required this.at});

  final List<ChildPart> parts;
  final DateTime? at;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final time = at == null ? '' : hm(at!);
    final one = parts.length == 1 ? parts.single : null;
    final look = one == null ? null : childLookOf(ref, one.kind);
    final label = switch (one) {
      final part? => look?.header(l10n, part.name, time) ?? part.name,
      null => parts.every((p) => p.outcome == ChildOutcome.done)
          ? l10n.childrenDone(parts.length, time)
          : l10n.childrenMixed(parts.length, time),
    };
    return InkWell(
      onTap: look == null ? null : () => look.open(context, ref, one!),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs, vertical: Gap.xs),
        child: Row(
          children: [
            const Remi(size: 18, mood: RemiMood.done),
            const SizedBox(width: Gap.s),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.type.rowMeta.copyWith(color: c.textSecondary),
              ),
            ),
            if (look != null) Icon(Icons.chevron_right_rounded, size: 16, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}

/// 问题下面的选项：还在等回答时显示，回答了就收起。
class ChildAsk extends ConsumerWidget {
  const ChildAsk({super.key, required this.parts, required this.answerable, required this.shown, required this.builder});

  final List<ChildPart> parts;

  /// 这一条之后用户还没有说过话。
  final bool answerable;
  final bool shown;
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final part = parts.lastWhere((p) => p.outcome == ChildOutcome.asking);
    final now = switch (childLookOf(ref, part.kind)?.now) { final now? => ref.watch(now(part.id)), null => null };
    // 它自己知道还停不停在这个问题上：中间聊过别的也还能点。
    return RucExpand(open: shown && (now == null ? answerable : now.stage == ChildStage.asking), builder: builder);
  }
}

/// 这一条说到的几件事的卡片。
class ChildCards extends ConsumerWidget {
  const ChildCards({super.key, required this.parts, required this.isLatest});

  final List<ChildPart> parts;

  /// 编号为这个的事，最后说到它的是不是这一条。
  final bool Function(String subject) isLatest;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final part in parts)
            if (childLookOf(ref, part.kind) case final look? when !look.latestOnly || isLatest(part.subject))
              KeyedSubtree(key: ValueKey(part.subject), child: look.card(part)),
        ],
      );
}

/// 不与主对话互发消息时，回答里放的那一张（[ChildLook.link]）。
class ChildLink extends ConsumerWidget {
  const ChildLink(this.part, {super.key});

  final ChildPart part;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      childLookOf(ref, part.kind)?.link?.call(part) ?? const SizedBox.shrink();
}
