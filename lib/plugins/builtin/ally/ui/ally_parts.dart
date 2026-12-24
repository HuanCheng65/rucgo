/// Remi Ally 的介绍、引导、设置三页共用的几块。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../design/components.dart';
import '../../../../design/menu.dart';
import '../../../../design/motion.dart';
import '../../../../design/motion_kit.dart';
import '../../../../design/theme.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../settings.dart';
import '../sources.dart';
import 'ally_colors.dart';
import '../../../../ui/settings/settings_widgets.dart';

/// 换成 Remi Ally 的底色，深浅跟着外面。
class AllyTheme extends StatelessWidget {
  const AllyTheme({super.key, required this.child});

  final Widget child;

  static final _light = rucTheme(Brightness.light, colors: allyLight);
  static final _dark = rucTheme(Brightness.dark, colors: allyDark);

  @override
  Widget build(BuildContext context) =>
      Theme(data: Theme.of(context).brightness == Brightness.dark ? _dark : _light, child: child);
}

String interestName(L10n l10n, ProactiveInterest i) => switch (i) {
  ProactiveInterest.scholarship => l10n.interestScholarship,
  ProactiveInterest.contest => l10n.interestContest,
  ProactiveInterest.lecture => l10n.interestLecture,
  ProactiveInterest.career => l10n.interestCareer,
  ProactiveInterest.exchange => l10n.interestExchange,
  ProactiveInterest.volunteer => l10n.interestVolunteer,
  ProactiveInterest.culture => l10n.interestCulture,
  ProactiveInterest.research => l10n.interestResearch,
  ProactiveInterest.policy => l10n.interestPolicy,
  ProactiveInterest.credits => l10n.interestCredits,
};

/// 选关注哪些单位。推荐的与已经选上的先列出来，其余收在「其他来源」里。
class NoticePicker extends StatefulWidget {
  const NoticePicker({super.key, required this.first, required this.others, required this.selected, required this.onToggle});

  final List<NoticeUnit> first;
  final List<NoticeUnit> others;
  final bool Function(NoticeUnit unit) selected;
  final ValueChanged<NoticeUnit> onToggle;

  @override
  State<NoticePicker> createState() => _NoticePickerState();
}

class _NoticePickerState extends State<NoticePicker> {
  late bool _all = widget.first.isEmpty;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final units = [...widget.first, if (_all) ...widget.others];
    return Column(
      children: [
        for (final (i, unit) in units.indexed)
          RucGroupedItem(
            first: i == 0,
            last: i == units.length - 1,
            child: Semantics(
              checked: widget.selected(unit),
              child: SettingsTile(
                title: unit.name,
                trailing: _Check(on: widget.selected(unit)),
                onTap: () {
                  HapticFeedback.selectionClick();
                  widget.onToggle(unit);
                },
              ),
            ),
          ),
        if (!_all && widget.others.isNotEmpty)
          SettingsGroup(
            children: [
              SettingsTile(
                title: l10n.allyMoreSources,
                value: l10n.allyMoreCount(widget.others.length),
                onTap: () => setState(() => _all = true),
              ),
            ],
          ),
      ],
    );
  }
}

class _Check extends StatelessWidget {
  const _Check({required this.on});

  final bool on;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AnimatedContainer(
      duration: Motion.of(context, Motion.press),
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        color: on ? c.textPrimary : c.textPrimary.withValues(alpha: 0),
        shape: BoxShape.circle,
        border: Border.all(color: on ? c.textPrimary : c.textTertiary, width: 1.5),
      ),
      child: on ? Icon(Icons.check_rounded, size: 16, color: c.surface) : null,
    );
  }
}

class InterestPicker extends StatelessWidget {
  const InterestPicker({super.key, required this.selected, required this.onChanged});

  final Set<ProactiveInterest> selected;
  final ValueChanged<Set<ProactiveInterest>> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Wrap(
        spacing: Gap.s + 2,
        runSpacing: Gap.s + 2,
        children: [
          for (final i in ProactiveInterest.values)
            RucChip(
              label: interestName(l10n, i),
              selected: selected.contains(i),
              onPressed: () => onChanged(selected.contains(i) ? ({...selected}..remove(i)) : {...selected, i}),
            ),
        ],
      ),
    );
  }
}

/// 主动程度：三档与选中那一档的一句说明。[title] 为假时不写名称（页面标题已经写了）。
class LevelCard extends StatelessWidget {
  const LevelCard({super.key, required this.level, required this.onChanged, this.title = true});

  final ProactiveLevel level;
  final ValueChanged<ProactiveLevel> onChanged;
  final bool title;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final (names, note) = (
      [l10n.allyLevelLess, l10n.allyLevelMedium, l10n.allyLevelMore],
      switch (level) {
        ProactiveLevel.less => l10n.allyLevelLessNote,
        ProactiveLevel.medium => l10n.allyLevelMediumNote,
        ProactiveLevel.more => l10n.allyLevelMoreNote,
      },
    );
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      padding: const EdgeInsets.all(Gap.l),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title) ...[Text(l10n.allyLevel, style: t.rowTitle), const SizedBox(height: Gap.m)],
          Container(
            height: 48,
            padding: const EdgeInsets.all(Gap.xs),
            decoration: ShapeDecoration(color: c.surfaceMuted, shape: const StadiumBorder()),
            child: Stack(
              children: [
                AnimatedAlign(
                  alignment: Alignment(level.index - 1.0, 0),
                  duration: Motion.of(context, Motion.enter),
                  curve: Motion.enterCurve,
                  child: FractionallySizedBox(
                    widthFactor: 1 / 3,
                    heightFactor: 1,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        // 深色下卡片比槽还深，选中的那块往亮处走才看得出是浮起来的。
                        color: Theme.of(context).brightness == Brightness.dark
                            ? Color.lerp(c.surfaceMuted, c.textPrimary, 0.18)
                            : c.surface,
                        shape: const StadiumBorder(),
                      ),
                    ),
                  ),
                ),
                Row(
                  children: [
                    for (final v in ProactiveLevel.values)
                      Expanded(
                        child: Semantics(
                          button: true,
                          selected: v == level,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              if (v == level) return;
                              HapticFeedback.selectionClick();
                              onChanged(v);
                            },
                            child: Center(
                              child: Text(
                                names[v.index],
                                style: v == level ? t.button : t.rowTitle.copyWith(color: c.textSecondary),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: Gap.m),
          RucSwitcher(
            fast: true,
            child: Text(note, key: ValueKey(level), style: t.rowMeta.copyWith(color: c.textSecondary)),
          ),
        ],
      ),
    );
  }
}

/// 免打扰时段：开始与结束各点开一个菜单选整点。
class QuietTile extends StatelessWidget {
  const QuietTile({super.key, required this.choices, required this.onChanged});

  final ProactiveChoices choices;
  final ValueChanged<ProactiveChoices> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    Widget hour(String label, int value, ValueChanged<int> pick) => RucMenu(
      semanticLabel: label,
      header: label,
      groups: [
        // 从当前这一档往前两小时排起：一打开就看得见它，临近的也不用滚动去找。
        [
          for (var i = 22; i < 46; i++)
            if ((value + i) % 24 case final h)
              RucMenuItem(label: '$h:00', selected: h == value, onTap: () => pick(h)),
        ],
      ],
      triggerBuilder: (context, toggle) => Semantics(
        button: true,
        label: label,
        child: Material(
          color: c.surfaceMuted,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: toggle,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 68, minHeight: 36),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Gap.s),
                  child: Text('$value:00', style: t.button),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return SettingsTile(
      title: l10n.allyQuiet,
      // 两个时刻和标题同在一行：字号再大也只放大到这里，窄屏才放得下。
      trailing: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.2,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            hour(l10n.allyQuietFrom, choices.quietFrom, (h) => onChanged(choices.copyWith(quietFrom: h))),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.s),
              child: Text(l10n.allyTo, style: t.rowMeta),
            ),
            hour(l10n.allyQuietUntil, choices.quietUntil, (h) => onChanged(choices.copyWith(quietUntil: h))),
          ],
        ),
      ),
    );
  }
}
