/// 单独在办的事（`agent/children.dart`）在主对话里的样子：每一种登记一份，对话页不认识具体是哪一种。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/children.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/kernel.dart';
import '../../state/plugins.dart' show pluginKernelProvider;

@immutable
class ChildLook {
  const ChildLook({
    required this.kind,
    required this.header,
    required this.open,
    required this.card,
    this.latestOnly = false,
    this.link,
    this.asking,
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

  /// 还停不停在问用户的那个问题上，会变时通知。为空的只看用户后来说没说过话。
  final ({Listenable changes, bool Function() open})? Function(WidgetRef ref, String id)? asking;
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
