import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/dialogs.dart';
import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/today_settings.dart';
import '../../state/usage_log.dart';
import '../../systems/canteen/canteen.dart';
import 'settings_widgets.dart';

/// 设置 › 今天：「此刻」显示哪些、「建议」推哪些、校区、新成绩显不显示分数、按不按
/// 使用习惯推荐。
///
/// 长按「此刻」卡与建议卡、编辑首页时点「建议」磁贴，进的都是这一页（或它下面的
/// 「建议内容」）：哪里改的都能在这里看到、改回来。
class TodaySettingsPage extends ConsumerWidget {
  const TodaySettingsPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TodaySettingsPage()));

  /// 直接到「建议内容」，返回时先回到这一页。
  static void openSuggestions(BuildContext context) {
    final navigator = Navigator.of(context);
    unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const TodaySettingsPage())));
    unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const SuggestionLevelsPage())));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final settings = ref.watch(todaySettingsProvider);
    final notifier = ref.read(todaySettingsProvider.notifier);

    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

    final hidden = settings.nowHidden.length;
    final off = settings.levels.values.where((l) => l == SuggestLevel.off).length;
    final less = settings.levels.values.where((l) => l == SuggestLevel.less).length;

    return Scaffold(
      body: RucPage(
        title: l10n.settingsToday,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(
            first: true,
            label: l10n.todaySetNow,
            footer: l10n.todaySetNowFooter,
            children: [
              SettingsSwitchTile(title: l10n.todaySetNow, value: settings.nowOn, onChanged: notifier.setNowOn),
            ],
          ),
          // 关着时没有内容可挑，不出现。
          RucExpand(
            open: settings.nowOn,
            builder: (_) => SettingsGroup(
              children: [
                SettingsTile(
                  title: l10n.todaySetNowContent,
                  value: hidden == 0 ? l10n.todaySetAll : l10n.todaySetKinds(NowKind.values.length - hidden),
                  onTap: () => push(const NowKindsPage()),
                ),
              ],
            ),
          ),
          SettingsGroup(
            label: l10n.tileSuggestions,
            footer: l10n.todaySetSuggestFooter,
            children: [
              SettingsTile(
                title: l10n.todaySetSuggestContent,
                value: switch ((off, less)) {
                  (0, 0) => l10n.todaySetAll,
                  (_, 0) => l10n.todaySetOff(off),
                  (0, _) => l10n.todaySetLess(less),
                  _ => l10n.todaySetOffLess(off, less),
                },
                onTap: () => push(const SuggestionLevelsPage()),
              ),
              SettingsTile(
                title: l10n.todaySetCampus,
                value: campusName(l10n, settings.campus),
                onTap: () => push(const CampusPage()),
              ),
              SettingsSwitchTile(
                title: l10n.todaySetShowScores,
                value: settings.showScores,
                onChanged: notifier.setShowScores,
              ),
            ],
          ),
          SettingsGroup(
            footer: settings.habit ? l10n.todaySetHabitFooterOn : l10n.todaySetHabitFooterOff,
            children: [
              SettingsSwitchTile(title: l10n.todaySetHabit, value: settings.habit, onChanged: notifier.setHabit),
              SettingsTile(
                title: l10n.todaySetClearUsage,
                destructive: true,
                onTap: () => _clearUsage(context, ref),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _clearUsage(BuildContext context, WidgetRef ref) async {
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      body: l10n.todaySetClearBody,
      confirm: l10n.todaySetClearUsage,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    await ref.read(usageLogProvider.notifier).clear();
    messenger.showRucSnackBar(l10n.todaySetCleared);
  }
}

/// 设置 › 今天 › 显示内容：「此刻」里每类一个开关。
class NowKindsPage extends ConsumerWidget {
  const NowKindsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final settings = ref.watch(todaySettingsProvider);
    final notifier = ref.read(todaySettingsProvider.notifier);
    return Scaffold(
      body: RucPage(
        title: l10n.todaySetNowContent,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(
            first: true,
            footer: l10n.todaySetNowContentFooter,
            children: [
              for (final kind in NowKind.values)
                SettingsSwitchTile(
                  title: nowKindName(l10n, kind),
                  value: !settings.nowHidden.contains(kind),
                  onChanged: (on) => notifier.setNowShown(kind, on),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 设置 › 今天 › 建议内容：按场合分组，每类一行，点开从正常、减少、关闭里选。
class SuggestionLevelsPage extends ConsumerWidget {
  const SuggestionLevelsPage({super.key});

  static const _groups = [
    (_Group.classes, [SuggestionKind.freeRooms, SuggestionKind.firstClass, SuggestionKind.exams, SuggestionKind.newGrades]),
    (_Group.meals, [SuggestionKind.canteen, SuggestionKind.payCode]),
    (_Group.dorm, [SuggestionKind.waterCode, SuggestionKind.balanceDays]),
    (_Group.activities, [SuggestionKind.activity]),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final settings = ref.watch(todaySettingsProvider);
    assert(_groups.expand((g) => g.$2).length == SuggestionKind.values.length, '每类建议都要有一行');
    return Scaffold(
      body: RucPage(
        title: l10n.todaySetSuggestContent,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          for (final (i, (group, kinds)) in _groups.indexed)
            SettingsGroup(
              first: i == 0,
              label: group.label(l10n),
              footer: i == _groups.length - 1 ? l10n.todaySetSuggestFooterLevels : null,
              children: [
                for (final kind in kinds)
                  RucMenu(
                    header: suggestionKindName(l10n, kind),
                    semanticLabel: suggestionKindName(l10n, kind),
                    groups: [
                      [
                        for (final level in SuggestLevel.values)
                          RucMenuItem(
                            label: suggestLevelName(l10n, level),
                            selected: settings.level(kind) == level,
                            onTap: () => setSuggestLevel(context, ref, kind, level),
                          ),
                      ],
                    ],
                    triggerBuilder: (context, toggle) => SettingsTile(
                      title: suggestionKindName(l10n, kind),
                      value: suggestLevelName(l10n, settings.level(kind)),
                      popup: true,
                      onTap: toggle,
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

enum _Group {
  classes,
  meals,
  dorm,
  activities;

  String label(L10n l10n) => switch (this) {
        classes => l10n.todayGroupClasses,
        meals => l10n.todayGroupMeals,
        dorm => l10n.todayGroupDorm,
        activities => l10n.todayGroupActivities,
      };
}

/// 设置 › 今天 › 校区。
class CampusPage extends ConsumerWidget {
  const CampusPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final campus = ref.watch(todaySettingsProvider.select((s) => s.campus));
    final notifier = ref.read(todaySettingsProvider.notifier);
    return Scaffold(
      body: RucPage(
        title: l10n.todaySetCampus,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(
            first: true,
            footer: l10n.todaySetCampusFooter,
            children: [
              for (final c in Campus.values)
                SettingsChoiceTile(
                  title: campusName(l10n, c),
                  selected: c == campus,
                  onTap: () => notifier.setCampus(c),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 改一类建议的档位，提示条说一声，能撤销。设置页与长按建议卡共用。
void setSuggestLevel(BuildContext context, WidgetRef ref, SuggestionKind kind, SuggestLevel level) {
  final l10n = L10n.of(context);
  final name = suggestionKindName(l10n, kind);
  final settings = ref.read(todaySettingsProvider.notifier);
  final before = ref.read(todaySettingsProvider).level(kind);
  if (before == level) return;
  unawaited(settings.setLevel(kind, level));
  // 接连改几类时，新的一句替掉旧的，不排队。
  ScaffoldMessenger.of(context).showRucSnackBar(
    switch (level) {
      SuggestLevel.normal => l10n.todaySnackNormal(name),
      SuggestLevel.less => l10n.todaySnackLess(name),
      SuggestLevel.off => l10n.todaySnackOff(name),
    },
    replace: true,
    action: SnackBarAction(label: l10n.actionUndo, onPressed: () => unawaited(settings.setLevel(kind, before))),
  );
}

String campusName(L10n l10n, Campus campus) => switch (campus) {
      Campus.zhongguancun => l10n.todaySetZhongguancun,
      Campus.tongzhou => l10n.todaySetTongzhou,
    };

String nowKindName(L10n l10n, NowKind kind) => switch (kind) {
      NowKind.classes => l10n.todayNowKindClasses,
      NowKind.reservations => l10n.todayNowKindReservations,
      NowKind.exams => l10n.todayNowKindExams,
      NowKind.evaluation => l10n.todayNowKindEvaluation,
      NowKind.applications => l10n.todayNowKindApplications,
      NowKind.money => l10n.todayNowKindMoney,
      NowKind.visitors => l10n.todayNowKindVisitors,
      NowKind.repairs => l10n.todayNowKindRepairs,
      NowKind.library => l10n.todayNowKindLibrary,
      NowKind.hospital => l10n.todayNowKindHospital,
    };

/// 一类建议在设置与长按菜单里叫什么。校园码、用水码与卡上、功能里的叫法相同。
String suggestionKindName(L10n l10n, SuggestionKind kind) => switch (kind) {
      SuggestionKind.freeRooms => l10n.todaySuggestKindFreeRooms,
      SuggestionKind.firstClass => l10n.todaySuggestKindFirstClass,
      SuggestionKind.exams => l10n.todaySuggestKindExams,
      SuggestionKind.newGrades => l10n.todaySuggestKindNewGrades,
      SuggestionKind.canteen => l10n.todaySuggestKindCanteen,
      SuggestionKind.payCode => l10n.cardPayCode,
      SuggestionKind.waterCode => l10n.cardWaterCode,
      SuggestionKind.balanceDays => l10n.todaySuggestKindBalance,
      SuggestionKind.activity => l10n.todaySuggestKindActivity,
    };

String suggestLevelName(L10n l10n, SuggestLevel level) => switch (level) {
      SuggestLevel.normal => l10n.todaySetLevelNormal,
      SuggestLevel.less => l10n.todaySetLevelLess,
      SuggestLevel.off => l10n.todaySetLevelOff,
    };
