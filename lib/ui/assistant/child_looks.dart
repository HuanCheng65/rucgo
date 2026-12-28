/// 单独在办的事（`agent/agents.dart`）在主对话里的样子：每一种登记一份，对话页不认识具体是哪一种。
library;

import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../agent/agents.dart';
import '../../agent/tasks/task_result.dart' show TaskResults;
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/kernel.dart';
import '../../state/child_now.dart';
import '../../state/plugins.dart' show pluginKernelProvider;
import 'assistant_labels.dart' show stepDone;
import 'remi.dart';

@immutable
class ChildLook {
  const ChildLook({
    required this.kind,
    required this.header,
    required this.open,
    required this.card,
    this.latestOnly = false,
    this.link,
    this.now,
    this.progress = false,
    this.resume,
    this.fileAt,
    this.results,
    this.openResult,
  });

  /// 同 [AgentKind.id]。
  final String kind;

  /// 那一条上面的一行，如「自动任务「周五约研讨室」11:32」。
  final String Function(L10n l10n, String name, String time) header;

  /// 点开那一行：看原话与过程。
  final void Function(BuildContext context, WidgetRef ref, ChildPart part) open;

  /// 那一条下面的卡片，自己管会不会变，自己留边。没有要放的画空的。
  final Widget Function(ChildPart part) card;

  /// 卡片画的是这件事现在的样子，同一件只留一张，跟着最后说到它的那一条。为假时每一条各有各的卡片。
  final bool latestOnly;

  /// 不与主对话互发消息时，Remi 的回答里只放这一张，点了去它自己的页面。边由放它的地方留。
  final Widget Function(ChildPart part)? link;

  /// 现在怎么样了，按 [ChildPart.id]。为空的不跟着看。
  final ProviderListenable<ChildNow?> Function(String id)? now;

  /// 交办时要不要另放一张办到哪了的卡（[ChildProgress]）。[card] 自己就画着进度的不用。
  final bool progress;

  /// 停下了、没有办成的，接着办。
  final void Function(WidgetRef ref, ChildPart part)? resume;

  /// 它交给用户的文件（[ChildPart.files]）在哪。
  final File? Function(WidgetRef ref, String id, String path)? fileAt;

  /// 它的结果现在的样子。读出来以前是空值，先用消息里带的那份（[ChildPart.report]）。
  final ProviderListenable<TaskResults?> Function(String id)? results;

  /// 打开其中一份结果；还没读出来的不给路径，打开最近的那份。
  final void Function(BuildContext context, WidgetRef ref, ChildPart part, String? path)? openResult;
}

String _kind(ChildLook look) => look.kind;

/// 各种单独在办的事的样子。只由 App 自带的插件登记。
const childLooks = ListMethod<void, ChildLook>(
  'agent.kinds.looks@1',
  id: _kind,
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

/// [kind] 的样子；管它的插件不在了为空。
ChildLook? childLookOf(WidgetRef ref, String kind) =>
    ref.read(pluginKernelProvider).get(childLooks, null).where((l) => l.kind == kind).firstOrNull;

/// 办到哪了的那张卡，各种单独在办的事共用：图标、名字、状态，下面一排按钮。
class ChildProgressCard extends StatelessWidget {
  const ChildProgressCard({
    super.key,
    required this.icon,
    required this.name,
    required this.status,
    required this.onTap,
    this.working = false,
    this.done = false,
    this.trailing,
    this.actions = const [],
  });

  final Widget icon;
  final String name;
  final String status;
  final VoidCallback onTap;

  /// 正在办：状态那行有光扫过。
  final bool working;

  /// 办妥了：状态换成绿色。
  final bool done;
  final Widget? trailing;

  /// 等用户按的几个，平分一行；没有时收起。
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Material(
      color: c.surface,
      shape: rucShape(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(Gap.m + 2),
              child: Row(
                spacing: Gap.m,
                children: [
                  icon,
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.rowTitle.copyWith(fontWeight: FontWeight.w600),
                        ),
                        RucSwitcher(
                          fast: true,
                          alignment: Alignment.centerLeft,
                          child: working
                              ? RucShimmerText(
                                  key: ValueKey(status),
                                  status,
                                  style: t.rowMeta,
                                  base: c.textTertiary,
                                  highlight: c.textPrimary,
                                )
                              : Text(
                                  status,
                                  key: ValueKey(status),
                                  style: done ? t.rowMeta.copyWith(color: c.positive) : t.rowMeta,
                                ),
                        ),
                      ],
                    ),
                  ),
                  ?trailing,
                ],
              ),
            ),
          ),
          RucExpand(
            open: actions.isNotEmpty,
            builder: (context) => Padding(
              padding: const EdgeInsets.fromLTRB(Gap.m + 2, 0, Gap.m + 2, Gap.m + 2),
              child: Row(spacing: Gap.s, children: [for (final a in actions) Expanded(child: a)]),
            ),
          ),
        ],
      ),
    );
  }
}

/// 办到哪了的一行字：在办时是清单上正在做的一项，没列清单的是正在做的那一步，停下以后是怎么停的。
String childStatus(L10n l10n, ChildNow now) => switch (now.stage) {
  ChildStage.working => now.progress?.text ?? switch (now.step) {
    final step? => stepDone(l10n, step),
    null => l10n.jobWorking,
  },
  ChildStage.asking => l10n.jobAsking,
  // 办完了由 Remi 说，说了以后这一行只是入口。
  ChildStage.done => now.telling ? l10n.jobTelling : '',
  ChildStage.stopped => l10n.jobStopped,
  ChildStage.failed => l10n.jobFailed,
};

/// 交办的那件事办到哪了：在办时一张卡，停下以后原处收成一行。点了去它自己的页面。
class ChildProgress extends ConsumerWidget {
  const ChildProgress(this.part, {super.key});

  final ChildPart part;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final look = childLookOf(ref, part.kind);
    if (look == null) return const SizedBox.shrink();
    final now = switch (look.now) { final now? => ref.watch(now(part.id)), null => null };
    final working = now?.stage == ChildStage.working;
    return RucSwitcher(
      resize: true,
      alignment: Alignment.topLeft,
      child: Builder(
        key: ValueKey(working),
        builder: (context) {
          void open() => look.open(context, ref, part);
          return working
              ? RucPressScale(
                  child: ChildProgressCard(
                    icon: const Remi(size: 36, mood: RemiMood.working),
                    name: part.name,
                    status: childStatus(L10n.of(context), now!),
                    working: true,
                    onTap: open,
                    trailing: Row(
                      spacing: Gap.s,
                      children: [
                        if (now.progress case (:final at, :final of, text: _))
                          RucNumberText(
                            '$at/$of',
                            value: at,
                            style: context.type.label.copyWith(
                              fontWeight: FontWeight.w600,
                              height: 20 / 14,
                              color: context.colors.textSecondary,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        Icon(Icons.chevron_right_rounded, size: 18, color: context.colors.textTertiary),
                      ],
                    ),
                  ),
                )
              : _ChildLine(name: part.name, status: now == null ? '' : childStatus(L10n.of(context), now), live: now?.telling ?? false, onTap: open);
        },
      ),
    );
  }
}

class _ChildLine extends StatelessWidget {
  const _ChildLine({required this.name, required this.status, required this.onTap, this.live = false});

  final String name;
  final String status;

  /// 状态写的是正在做的事：有光扫过。
  final bool live;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = context.type.rowMeta.copyWith(fontSize: 14, height: 22 / 14);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Semantics(
        button: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: ConstrainedBox(
            // 能点的东西点击区不小于 44 高。
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.l),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(name, style: style.copyWith(color: c.textSecondary), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                  RucSwitcher(
                    resize: true,
                    alignment: Alignment.centerLeft,
                    child: status.isEmpty
                        ? const SizedBox.shrink()
                        : Padding(
                            key: ValueKey((status, live)),
                            padding: const EdgeInsets.only(left: Gap.s - 2),
                            child: live
                                ? RucShimmerText(status, style: style, base: c.textTertiary, highlight: c.textPrimary)
                                : Text(status, style: style.copyWith(color: c.textTertiary)),
                          ),
                  ),
                  Icon(Icons.chevron_right_rounded, size: 16, color: c.textTertiary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
