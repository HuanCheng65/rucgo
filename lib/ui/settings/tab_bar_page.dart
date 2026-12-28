import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/shell_tabs.dart';
import '../assistant/remi.dart';

/// 设置 › 底栏：中间那几格放什么（原型 v5「设置 › 底栏」，2026-12-11 Echo 定）。
///
/// 上面是底栏的样子，改了立刻跟着变。下面两组：在底栏上的（点 − 拿掉，长按拖动换顺序）、
/// 可以放上去的（点 + 加上；中间放满两格时灰掉）。今天、服务固定在两头，不在列表里。
class TabBarSettingsPage extends ConsumerWidget {
  const TabBarSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final mid = ref.watch(shellTabsProvider);
    final notifier = ref.read(shellTabsProvider.notifier);
    final choices = ref.watch(shellTabChoicesProvider);
    final full = mid.length >= shellMiddleMax;
    final off = [for (final c in choices) if (!mid.contains(c.id)) c];

    return Scaffold(
      body: RucPage(
        title: l10n.settingsTabBar,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
            child: _Preview(mid: [for (final id in mid) ?choices.named(id)]),
          ),
          if (mid.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: Gap.xl),
              child: ReorderableListView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.zero,
                buildDefaultDragHandles: false,
                proxyDecorator: (child, _, _) => Material(
                  color: Colors.transparent,
                  elevation: 6,
                  borderRadius: BorderRadius.circular(Radii.card),
                  child: child,
                ),
                onReorderItem: (from, to) {
                  final next = [...mid];
                  next.insert(to, next.removeAt(from));
                  unawaited(notifier.set(next));
                },
                children: [
                  for (final (i, id) in mid.indexed)
                    ReorderableDelayedDragStartListener(
                      key: ValueKey(id),
                      index: i,
                      child: RucGroupedItem(
                        first: i == 0,
                        last: i == mid.length - 1,
                        child: _ChoiceRow(
                          choice: choices.named(id)!,
                          add: false,
                          onTap: () => unawaited(notifier.set([...mid]..remove(id))),
                          trailing: ReorderableDragStartListener(
                            index: i,
                            child: Padding(
                              padding: const EdgeInsets.all(Gap.s),
                              child: Icon(Icons.drag_handle_rounded, color: context.colors.textTertiary),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (off.isNotEmpty) ...[
            const SizedBox(height: Gap.xl),
            for (final (i, choice) in off.indexed)
              RucGroupedItem(
                first: i == 0,
                last: i == off.length - 1,
                child: _ChoiceRow(
                  choice: choice,
                  add: true,
                  onTap: full ? null : () => unawaited(notifier.set([...mid, choice.id])),
                ),
              ),
            // 灰掉的几行点不了，说一声怎么才能添加。
            RucExpand(
              open: full,
              builder: (_) => Container(
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset + Gap.xs, 0),
                child: Text(l10n.settingsTabBarFull,
                    style: context.type.rowMeta.copyWith(color: context.colors.textTertiary)),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 一项：左边 −（红）或 +（绿），图标、名字。点整行就是拿掉或加上。
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({required this.choice, required this.add, required this.onTap, this.trailing});

  final ShellTabChoice choice;
  final bool add;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final enabled = onTap != null;
    final ink = enabled ? c.textPrimary : c.textTertiary;
    return Semantics(
      button: true,
      enabled: enabled,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(Gap.l, Gap.s, trailing == null ? Gap.l : Gap.xs, Gap.s),
          child: Row(
            children: [
              Icon(
                add ? Icons.add_circle_rounded : Icons.remove_circle_rounded,
                size: 22,
                color: !enabled ? c.textTertiary.withValues(alpha: 0.5) : (add ? c.positive : c.brand),
              ),
              const SizedBox(width: Gap.m),
              Icon(choice.icon, size: 22, color: ink),
              const SizedBox(width: Gap.m),
              Expanded(child: Text(choice.label, style: t.rowTitle.copyWith(color: ink))),
              ?trailing,
              if (trailing == null) const SizedBox(height: 40),
            ],
          ),
        ),
      ),
    );
  }
}

/// 底栏的样子：今天、中间几格、服务，右边 Remi 圆钮。实色画，不用玻璃。
class _Preview extends StatelessWidget {
  const _Preview({required this.mid});

  final List<ShellTabChoice> mid;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final l10n = L10n.of(context);
    final tabs = [
      (Icons.today, l10n.tabToday, true),
      for (final choice in mid) (choice.icon, choice.label, false),
      (Icons.apps_outlined, l10n.tabServices, false),
    ];
    const height = 62.0;
    final shape = BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(height / 2));
    return ExcludeSemantics(
      child: Row(
        children: [
          Expanded(
            child: Container(
              height: height,
              decoration: shape,
              child: Row(
                children: [
                  for (final (icon, label, selected) in tabs)
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(icon, size: 23, color: selected ? c.textPrimary : c.textTertiary),
                          const SizedBox(height: 2),
                          Text(
                            label,
                            maxLines: 1,
                            style: t.badge.copyWith(
                              fontSize: 11.5,
                              color: selected ? c.textPrimary : c.textTertiary,
                              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: Gap.m),
          Container(
            width: height,
            height: height,
            decoration: shape,
            alignment: Alignment.center,
            child: const Remi(size: 38),
          ),
        ],
      ),
    );
  }
}
