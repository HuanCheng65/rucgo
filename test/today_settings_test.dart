import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/sources.dart';
import 'package:rucgo/state/today_settings.dart';
import 'package:rucgo/state/usage_log.dart';
import 'package:rucgo/systems/canteen/canteen.dart';
import 'package:rucgo/ui/settings/today_settings_page.dart';

import 'support/reminders.dart';

/// 设置页用的是自己的页头，没有系统的返回键：直接退一层。
void _back(WidgetTester tester) => tester.state<NavigatorState>(find.byType(Navigator)).pop();

DateTime _noon() => DateTime(2026, 12, 2, 12);

ProviderContainer _container(MemoryPrefs prefs) {
  final container = ProviderContainer(
    retry: (_, _) => null,
    overrides: [
      preferencesProvider.overrideWithValue(prefs),
      sourceClockProvider.overrideWithValue(_noon),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Future<ProviderContainer> _show(WidgetTester tester, MemoryPrefs prefs) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final container = _container(prefs);
  await tester.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: const TodaySettingsPage(),
    ),
  ));
  await tester.pumpAndSettle();
  return container;
}

void main() {
  test('各项存进设置，重开以后读回来；改回正常的类不再存', () async {
    final prefs = MemoryPrefs();
    final first = _container(prefs).read(todaySettingsProvider.notifier);
    await first.setNowOn(false);
    await first.setNowShown(NowKind.evaluation, false);
    await first.setLevel(SuggestionKind.canteen, SuggestLevel.less);
    await first.setLevel(SuggestionKind.freeRooms, SuggestLevel.off);
    await first.setLevel(SuggestionKind.freeRooms, SuggestLevel.normal);
    await first.setCampus(Campus.tongzhou);
    await first.setShowScores(true);
    await first.setHabit(false);

    final again = _container(prefs).read(todaySettingsProvider);
    expect(again.nowOn, isFalse);
    expect(again.nowHidden, {NowKind.evaluation});
    expect(again.levels, {SuggestionKind.canteen: SuggestLevel.less});
    expect(again.campus, Campus.tongzhou);
    expect(again.showScores, isTrue);
    expect(again.habit, isFalse);
    expect(again.shows(NowKind.classes), isFalse, reason: '总开关关着，哪一类都不显示');
  });

  test('关了「按使用习惯推荐」不再记录；清除使用记录清空已有的', () async {
    final container = _container(MemoryPrefs());
    final log = container.read(usageLogProvider.notifier);
    await log.add(UsageAction.open, 'payCode');
    expect(container.read(usageLogProvider), hasLength(1));

    await container.read(todaySettingsProvider.notifier).setHabit(false);
    await log.add(UsageAction.open, 'canteen');
    expect(container.read(usageLogProvider), hasLength(1));

    await log.clear();
    expect(container.read(usageLogProvider), isEmpty);
  });

  testWidgets('三组：此刻、建议、使用习惯；关掉此刻，显示内容变灰、点不进去', (tester) async {
    await _show(tester, MemoryPrefs());

    expect(find.text('今天'), findsOneWidget);
    expect(find.text('全部'), findsNWidgets(2));
    expect(find.text('中关村'), findsOneWidget);
    expect(find.text('显示在日期下方，列出即将开始或临近截止的事项。首页已有对应磁贴的，不重复显示。'), findsOneWidget);
    expect(find.text('移除首页的「建议」磁贴后不再显示建议。「显示新成绩分数」同时作用于「新成绩」磁贴。'), findsOneWidget);
    expect(find.text('记录打开的功能和建议的点击情况，用于调整建议顺序，仅保存在本机。关闭后不再记录，建议按时间排序。'),
        findsOneWidget);

    await tester.tap(find.text('此刻').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示内容'));
    await tester.pumpAndSettle();
    expect(find.text('访客、报修、挂号、图书到期仅在使用过相应功能后显示。'), findsNothing);

    await tester.tap(find.text('按使用习惯推荐'));
    await tester.pumpAndSettle();
    expect(find.text('不再记录，建议按时间排序。'), findsOneWidget);
  });

  testWidgets('显示内容：十类各一个开关，关一类后上一层写还剩几类', (tester) async {
    await _show(tester, MemoryPrefs());
    await tester.tap(find.text('显示内容'));
    await tester.pumpAndSettle();

    for (final name in ['上课', '预约', '考试', '评教', '申请结果', '余额和电量', '访客', '报修', '挂号', '图书到期']) {
      expect(find.text(name), findsOneWidget);
    }
    expect(find.text('访客、报修、挂号、图书到期仅在使用过相应功能后显示。'), findsOneWidget);
    await tester.tap(find.text('评教'));
    await tester.pumpAndSettle();
    _back(tester);
    await tester.pumpAndSettle();
    expect(find.text('9 类'), findsOneWidget);
  });

  testWidgets('建议内容：按场合分组，点一行从三档里选，上一层写几类关闭、几类减少', (tester) async {
    final container = await _show(tester, MemoryPrefs({
      TodaySettingsKeys.levels: '{"freeRooms":"off","canteen":"less"}',
    }));
    expect(find.text('1 类关闭，1 类减少'), findsOneWidget);

    await tester.tap(find.text('建议内容'));
    await tester.pumpAndSettle();
    for (final group in ['上课', '吃饭', '宿舍', '活动']) {
      expect(find.text(group), findsOneWidget);
    }
    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('减少'), findsOneWidget);
    expect(find.text('正常'), findsNWidgets(7));

    await tester.tap(find.text('空教室'));
    await tester.pumpAndSettle();
    expect(find.text('空教室'), findsNWidgets(2), reason: '菜单标题写这一类');
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.tap(find.widgetWithText(GlassMenuItem, '正常'));
    await tester.pumpAndSettle();
    expect(container.read(todaySettingsProvider).level(SuggestionKind.freeRooms), SuggestLevel.normal);
    expect(find.text('已恢复「空教室」建议'), findsOneWidget);

    _back(tester);
    await tester.pumpAndSettle();
    expect(find.text('1 类减少'), findsOneWidget);
  });

  testWidgets('校区：单选，选了上一层跟着变', (tester) async {
    final container = await _show(tester, MemoryPrefs());
    await tester.tap(find.text('校区'));
    await tester.pumpAndSettle();
    expect(find.text('无校园卡消费记录时，按所选校区推荐食堂。'), findsOneWidget);

    await tester.tap(find.text('通州'));
    await tester.pumpAndSettle();
    expect(container.read(todaySettingsProvider).campus, Campus.tongzhou);
    _back(tester);
    await tester.pumpAndSettle();
    expect(find.text('通州'), findsOneWidget);
  });

  testWidgets('清除使用记录：先确认，清完提示', (tester) async {
    final container = await _show(tester, MemoryPrefs());
    await container.read(usageLogProvider.notifier).add(UsageAction.open, 'payCode');

    await tester.tap(find.text('清除使用记录'));
    await tester.pumpAndSettle();
    expect(find.text('清除后，建议按时间排序，直至重新积累记录。'), findsOneWidget);
    await tester.tap(find.text('清除使用记录').last);
    await tester.pumpAndSettle();
    expect(container.read(usageLogProvider), isEmpty);
    expect(find.text('已清除使用记录'), findsOneWidget);
  });
}
