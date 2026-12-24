/// 主对话里，单独办的事（自动任务、做应用）的那一条怎么画：上面一行、选项与卡片。卡片就是任务对话与
/// 制作里的那一张，在哪边按都一样。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/actions.dart' show TaskConfirm;
import '../../agent/children.dart';
import '../../agent/results.dart';
import '../../agent/tasks/task.dart' show UserWords;
import '../../agent/tools/format.dart' show hm;
import '../../background/refresh.dart' show tellTaskFromChat;
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../miniapp/builder/app_build_card.dart';
import '../../miniapp/builder/build_job.dart';
import '../../miniapp/builder/build_screen.dart';
import '../../state/assistant.dart';
import '../../state/tasks.dart';
import 'action_cards.dart' show ConfirmScope;
import 'child_open.dart';
import 'remi.dart';
import 'result_cards.dart';

/// 每个应用最后在第几条里说到：卡片只跟着那一条。
Map<String, int> lastBuilds(List<ChatTurn> turns) => {
      for (final (i, turn) in turns.indexed)
        if (turn is ReplyTurn) ...{
          for (final c in turn.children)
            if (c.kind == ChildKind.build) c.id: i,
          if (turn.trace.isNotEmpty)
            for (final card in turn.cards)
              if (card is AppBuildCard) card.project: i,
        },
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
    final label = switch (one) {
      ChildPart(kind: ChildKind.task, :final name) => l10n.childTask(name, time),
      ChildPart(kind: ChildKind.build, :final name) => l10n.childBuild(name, time),
      null => parts.every((p) => p.outcome == ChildOutcome.done)
          ? l10n.childrenDone(parts.length, time)
          : l10n.childrenMixed(parts.length, time),
    };
    return InkWell(
      onTap: one == null ? null : () => _open(context, ref, one),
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
            if (one != null) Icon(Icons.chevron_right_rounded, size: 16, color: c.textTertiary),
          ],
        ),
      ),
    );
  }

  static void _open(BuildContext context, WidgetRef ref, ChildPart part) => switch (part.kind) {
        ChildKind.task => ChildOpen.of(context)?.call(part.id),
        ChildKind.build => unawaited(BuildScreen.open(context, ref, part.id)),
      };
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
    final job = part.kind == ChildKind.build ? ref.watch(buildJobsProvider).find(part.id) : null;
    // 制作还停在这个问题上时，中间聊过别的也还能点。
    if (job == null) return RucExpand(open: shown && answerable, builder: builder);
    return ListenableBuilder(
      listenable: job,
      builder: (context, _) => RucExpand(open: shown && job.phase == BuildPhase.asking, builder: builder),
    );
  }
}

class ChildCards extends StatelessWidget {
  const ChildCards({super.key, required this.parts, required this.showBuild});

  final List<ChildPart> parts;
  final bool Function(String project) showBuild;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final p in parts)
            switch (p.kind) {
              ChildKind.task => _TaskCards(key: ValueKey(p.address), part: p),
              ChildKind.build when showBuild(p.id) => Padding(
                  key: ValueKey(p.address),
                  padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
                  child: AppBuildView(project: p.id, name: p.name, inChat: true),
                ),
              ChildKind.build => const SizedBox.shrink(),
            },
        ],
      );
}

/// 任务那一次放出的卡片，从任务自己的对话里取。
class _TaskCards extends ConsumerStatefulWidget {
  const _TaskCards({super.key, required this.part});

  final ChildPart part;

  @override
  ConsumerState<_TaskCards> createState() => _TaskCardsState();
}

class _TaskCardsState extends ConsumerState<_TaskCards> {
  bool _asked = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked) return;
    _asked = true;
    final l10n = L10n.of(context);
    // 改提供者的状态不能在建页面的途中。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // 任务删掉了：没有卡片可放。
      if (await ref.read(taskStoreProvider).get(widget.part.id) == null || !mounted) return;
      final notifier = ref.read(taskChatProvider(widget.part.id).notifier)..mainCampus = l10n.campusMain;
      await notifier.loadTask(l10n);
    });
  }

  /// 按「办理」：等于用户在主对话里说「办理：那一步」，任务办完由主对话告诉用户。
  bool _press(TaskConfirm confirm) {
    unawaited(
      tellTaskFromChat(
        ProviderScope.containerOf(context, listen: false),
        widget.part.id,
        UserWords(text: '办理：${confirm.intent}', at: ref.read(assistantClockProvider)()),
        pressed: (tool: confirm.tool, intent: confirm.intent),
      ),
    );
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final turns = ref.watch(taskChatProvider(widget.part.id).select((s) => s.turns));
    final runs = turns.whereType<TaskRunTurn>().toList();
    final at = runs.indexWhere((t) => t.entry.at == widget.part.run);
    if (at < 0) return const SizedBox.shrink();
    // 后来照用户的话改办过，这一次的已经不算了。
    if (runs.skip(at + 1).any((t) => t.entry.said != null && t.cards.isNotEmpty)) return const SizedBox.shrink();
    return ConfirmScope(
      onPress: _press,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final card in runs[at].cards)
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
              child: ResultCard(card: card),
            ),
        ],
      ),
    );
  }
}
