import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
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
          // 加上、拿掉一格时高度滑过去，下面那组跟着让位。
          RucResize(
            child: mid.isEmpty
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(top: Gap.xl),
                    child: ReorderableListView(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      padding: EdgeInsets.zero,
                      buildDefaultDragHandles: false,
                      // 拿起来时影子跟着浮起，放下时跟着落回。
                      proxyDecorator: (child, _, animation) => AnimatedBuilder(
                        animation: animation,
                        builder: (context, child) => Material(
                          color: Colors.transparent,
                          elevation: 6 * Motion.enterCurve.transform(animation.value),
                          borderRadius: BorderRadius.circular(Radii.card),
                          child: child,
                        ),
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
          ),
          if (off.isNotEmpty) ...[
            const SizedBox(height: Gap.xl),
            RucColumnChanges(
              children: [
                for (final (i, choice) in off.indexed)
                  RucGroupedItem(
                    key: ValueKey(choice.id),
                    first: i == 0,
                    last: i == off.length - 1,
                    child: _ChoiceRow(
                      choice: choice,
                      add: true,
                      onTap: full ? null : () => unawaited(notifier.set([...mid, choice.id])),
                    ),
                  ),
              ],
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
    return Semantics(
      button: true,
      enabled: enabled,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(Gap.l, Gap.s, trailing == null ? Gap.l : Gap.xs, Gap.s),
          // 放满两格时其余几行一起灰下去，拿掉一格再一起亮回来。
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: enabled ? 1 : 0),
            duration: Motion.press,
            curve: Motion.pressCurve,
            builder: (context, on, _) {
              final ink = Color.lerp(c.textTertiary, c.textPrimary, on);
              return Row(
                children: [
                  Icon(
                    add ? Icons.add_circle_rounded : Icons.remove_circle_rounded,
                    size: 22,
                    color: Color.lerp(c.textTertiary.withValues(alpha: 0.5), add ? c.positive : c.brand, on),
                  ),
                  const SizedBox(width: Gap.m),
                  Icon(choice.icon, size: 22, color: ink),
                  const SizedBox(width: Gap.m),
                  Expanded(child: Text(choice.label, style: t.rowTitle.copyWith(color: ink))),
                  ?trailing,
                  if (trailing == null) const SizedBox(height: 40),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 底栏的样子：今天、中间几格、服务，右边 Remi 圆钮。实色画，不用玻璃。
///
/// 加了、拿掉、换了顺序，几格滑到新的位置；新来的在自己那一格淡入，拿掉的在原处淡出。
class _Preview extends StatefulWidget {
  const _Preview({required this.mid});

  final List<ShellTabChoice> mid;

  @override
  State<_Preview> createState() => _PreviewState();
}

/// 一格占的位置，按整条宽的几分之几。
typedef _Slot = ({double left, double width});

class _PreviewState extends State<_Preview> {
  /// 拿掉了的几格停在哪里。淡完也留着，不画。
  final _gone = <String, (ShellTabChoice, _Slot)>{};

  /// 每一项是第几次放上来。放回来算新的一格，从新位置淡入，不从旧位置滑过来。
  final _round = <String, int>{};

  @override
  void didUpdateWidget(_Preview old) {
    super.didUpdateWidget(old);
    final now = {for (final choice in widget.mid) choice.id};
    final before = {for (final choice in old.mid) choice.id};
    for (final (i, choice) in old.mid.indexed) {
      if (!now.contains(choice.id)) _gone[choice.id] = (choice, _slot(i + 1, old.mid.length + 2));
    }
    for (final id in now.difference(before)) {
      _gone.remove(id);
      _round.update(id, (n) => n + 1, ifAbsent: () => 1);
    }
  }

  static _Slot _slot(int i, int count) => (left: i / count, width: 1 / count);

  @override
  Widget build(BuildContext context) {
    final mid = widget.mid;
    final c = context.colors;
    final t = context.type;
    final l10n = L10n.of(context);
    final count = mid.length + 2;
    // 两头两格不会没有，编号用不会与各项重的。
    final tabs = [
      for (final MapEntry(key: id, value: (choice, slot)) in _gone.entries)
        (id: id, icon: choice.icon, label: choice.label, selected: false, shown: false, slot: slot),
      (id: ' today', icon: Icons.today, label: l10n.tabToday, selected: true, shown: true, slot: _slot(0, count)),
      for (final (i, choice) in mid.indexed)
        (id: choice.id, icon: choice.icon, label: choice.label, selected: false, shown: true, slot: _slot(i + 1, count)),
      (
        id: ' services',
        icon: Icons.apps_outlined,
        label: l10n.tabServices,
        selected: false,
        shown: true,
        slot: _slot(count - 1, count),
      ),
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
              child: LayoutBuilder(
                builder: (context, box) => Stack(
                  children: [
                    for (final (:id, :icon, :label, :selected, :shown, :slot) in tabs)
                      AnimatedPositioned(
                        key: ValueKey((id, _round[id])),
                        duration: Motion.of(context, Motion.enter),
                        curve: Motion.enterCurve,
                        left: slot.left * box.maxWidth,
                        width: slot.width * box.maxWidth,
                        top: 0,
                        bottom: 0,
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(begin: _round[id] == null ? 1 : 0, end: shown ? 1 : 0),
                          duration: shown ? Motion.enter : Motion.exit,
                          curve: Motion.enterCurve,
                          builder: (context, opacity, tab) => Opacity(opacity: opacity, child: tab),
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
                      ),
                  ],
                ),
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
