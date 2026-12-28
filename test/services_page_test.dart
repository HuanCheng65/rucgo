import 'dart:io';

import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/state/shell_tabs.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/portal/service_app.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/reminders/reminder_plan.dart' show ReminderKind;
import 'package:rucgo/ui/settings/reminders_page.dart';
import 'package:rucgo/ui/services/features.dart';
import 'package:rucgo/ui/services/services_page.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

import 'support/reminders.dart' show FakeNotifications, MemoryPrefs;

/// 服务页用真实的服务清单渲染一遍：手机宽度下不溢出，入口与可办项数摆出来，搜索
/// 能把清单筛下来，「全部」能按分类筛。

class _Portal implements PortalRepository {
  @override
  Future<List<ServiceApp>> serviceApps() async => parseServiceApps(asJsonObject(
      File('test/fixtures/service_apps.json').readAsStringSync()));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('服务页不该用到 ${invocation.memberName}');
}

/// 底栏照默认：课表、校园卡在底栏上，服务页不列它们。
class _Tabs extends ShellTabsNotifier {
  @override
  List<String> build() => defaultShellTabs;
}

Future<void> _show(WidgetTester tester, {List<Override> overrides = const []}) async {
  // 高一些：这里清点的是整页有哪些东西，列表按需建行，屏幕外的取不到。
  tester.view.physicalSize = const Size(390 * 3, 1600 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      portalRepositoryProvider.overrideWithValue(_Portal()),
      shellTabsProvider.overrideWith(_Tabs.new),
      ...overrides,
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(
          body: ServicesPage(nav: TodayNav(openCard: () {}, openTimetable: () {}))),
    ),
  ));
  await tester.pumpAndSettle();
}

/// 只认屏幕上的这段字：find.text 也会算上搜索框里输入的字。
Finder _label(String text) =>
    find.byWidgetPredicate((w) => w is Text && w.data == text);

void main() {
  testWidgets('上半按六组列原生功能，下半学校服务只有标题与全部', (tester) async {
    await _show(tester);
    final apps = await _Portal().serviceApps();
    final allowed = apps.where((app) => app.allowed).length;

    final groups = ['学业', '生活', '场地', '资讯', '事务', '财务'];
    for (final name in [...groups, '成绩', '空闲教室', '办事大厅', '我的申请', '预约空间',
        '成长空间', '我的预约', '电费', '用水码', '通知公告', '缴费', '收入', '学校服务']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    // 组按这个顺序从上往下排。
    final tops = [for (final g in groups) tester.getTopLeft(find.text(g)).dy];
    expect(tops, [...tops]..sort());
    // 学校服务的分类标签挪进了「全部」页。
    for (final name in ['课程', '预约', '办事']) {
      expect(find.text(name), findsNothing, reason: name);
    }
    expect(find.text('全部 $allowed'), findsOneWidget);
    // 身份没取到时只列人人都有的功能。
    expect(find.text('评教'), findsNothing);
  });

  testWidgets('「我的」只有一枚「新建」时，读屏的范围就是那一枚', (tester) async {
    final handle = tester.ensureSemantics();
    await _show(tester);
    final node = tester.getSemantics(find.text('新建'));
    expect(node.label, '新建');
    expect(node.rect.width, lessThan(100));
    handle.dispose();
  });

  testWidgets('搜索先列名字对得上的应用', (tester) async {
    await _show(tester);

    await tester.enterText(find.byType(TextField), '电费');
    // 首页与结果交替，等首页淡完。
    await tester.pumpAndSettle();

    expect(find.text('功能'), findsOneWidget);
    expect(_label('电费'), findsOneWidget);
  });

  testWidgets('开始搜：首页淡出的途中结果已经在了；途中又清空，停下来只剩首页', (tester) async {
    await _show(tester);
    await tester.enterText(find.byType(TextField), '电费');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('功能'), findsOneWidget);
    expect(find.text('学业'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    // 点到的是新的那一份，不是正在淡出的。
    expect(find.text('缴费').hitTestable(), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('功能'), findsNothing);
    expect(find.text('学业'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜「提醒」列出在别处的提醒，并说明在哪', (tester) async {
    await _show(tester);

    await tester.enterText(find.byType(TextField), '提醒');
    await tester.pump();

    expect(find.text('在别处'), findsOneWidget);
    expect(_label('考试提醒'), findsOneWidget);
    expect(_label('提醒设置'), findsOneWidget);
    expect(find.text('考试安排页右上角 · 设置 › 通知'), findsOneWidget);
    expect(find.text('设置 › 通知'), findsOneWidget);
    expect(_label('助手'), findsNothing);
  });

  testWidgets('在别处的条目按说明与别名也能搜到', (tester) async {
    await _show(tester);

    await tester.enterText(find.byType(TextField), '付款码');
    await tester.pump();
    expect(_label('校园码'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '底栏');
    await tester.pump();
    expect(_label('助手'), findsOneWidget);
  });

  testWidgets('搜索不分大小写；考试提醒打开后停在考试那一块', (tester) async {
    final prefs = MemoryPrefs();
    await _show(tester, overrides: [
      preferencesProvider.overrideWithValue(prefs),
      reminderSchedulerProvider.overrideWithValue(ReminderScheduler(
        port: FakeNotifications(),
        settings: ReminderSettings(prefs),
        locale: () => const Locale('zh'),
      )),
    ]);
    final names = parseServiceApps(asJsonObject(File('test/fixtures/service_apps.json').readAsStringSync()))
        .where((a) => a.allowed)
        .map((a) => a.name);
    final latin = names.firstWhere((n) => n.contains(RegExp('[A-Z]{2,}')));
    final word = RegExp('[A-Z]{2,}').firstMatch(latin)!.group(0)!;
    await tester.enterText(find.byType(TextField), word.toLowerCase());
    await tester.pump();
    expect(_label(latin), findsOneWidget);

    await tester.enterText(find.byType(TextField), '考试提醒');
    await tester.pump();
    await tester.tap(_label('考试提醒'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<RemindersPage>(find.byType(RemindersPage)).focus, ReminderKind.exams);
  });

  testWidgets('搜索把清单筛下来', (tester) async {
    await _show(tester);

    await tester.enterText(find.byType(TextField), '图书馆');
    await tester.pump();

    expect(find.text('在别处'), findsNothing);
    expect(find.textContaining('图书馆'), findsWidgets);
  });

  testWidgets('「全部」页按分类筛，默认全部', (tester) async {
    await _show(tester);
    final apps = await _Portal().serviceApps();
    final allowed = apps.where((app) => app.allowed).length;

    await tester.tap(find.text('全部 $allowed'));
    await tester.pumpAndSettle();
    for (final name in ['全部', '课程', '预约', '办事', '财务', '生活']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    expect(find.text('财务综合门户'), findsOneWidget);
    expect(find.text('研究生教育信息系统'), findsOneWidget);

    await tester.tap(find.text('财务'));
    await tester.pumpAndSettle();
    expect(find.text('财务综合门户'), findsOneWidget);
    expect(find.text('研究生教育信息系统'), findsNothing);
  });

  for (final level in ['本科', '硕士']) {
    testWidgets('$level身份在评教期：学业组有评教，图标上标未提交的门数', (tester) async {
      Map<String, dynamic> fixture(String name) => asJsonObject(
          File('test/fixtures/evaluation_$name.json').readAsStringSync());
      final round = EvaluationRound(
        batch: parseEvaluationBatches(fixture('batches')).first,
        forbidden: false,
        courses: parseEvaluationCourses(fixture('courses')),
      );
      expect(round.pending, isNotEmpty);
      await _show(tester, overrides: [
        accountProvider.overrideWith((ref) async => Account(
              identities: [
                Identity(code: '1', name: '甲', category: '学生', alumni: false,
                    orgCode: '', orgName: '', levelText: level),
              ],
              currentCode: '1',
            )),
        evaluationReminderProvider
            .overrideWith((ref) async => EvaluationReminder(round: round)),
      ]);

      expect(find.text('评教'), findsOneWidget);
      expect(find.text('${round.pending.length}'), findsOneWidget);
      // 评教排在考试安排之后、课程查询之前。
      double order(String name) {
        final at = tester.getCenter(find.text(name));
        return at.dy * 1000 + at.dx;
      }

      expect(order('考试安排') < order('评教') && order('评教') < order('课程查询'), isTrue);
    });
  }

  test('能固定到「今天」的功能都有同名磁贴，标了不能固定的都没有', () {
    for (final f in builtinFeatures) {
      final hasTile = builtinTiles.any((s) => s.id == f.id);
      expect(hasTile, f.pinnable,
          reason: f.pinnable
              ? '「${f.id}」可以固定，却没有磁贴：补一块磁贴，或标 pinnable: false'
              : '「${f.id}」有磁贴，却标了不能固定');
    }
  });

  testWidgets('长按有磁贴的功能能固定到「今天」，没有磁贴的长按不出菜单', (tester) async {
    await _show(tester,
        overrides: [preferencesProvider.overrideWithValue(MemoryPrefs())]);

    // 按住不放：没有长按的项松手就算点了，会进那一页。
    final hold = await tester.startGesture(tester.getCenter(_label('食堂热度')));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(find.text('固定到「今天」'), findsNothing);
    await hold.cancel();
    await tester.pumpAndSettle();

    await tester.longPress(_label('成绩'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('固定到「今天」'));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(tester.element(find.byType(ServicesPage)));
    expect(container.read(todayTilesProvider).any((s) => s.members.contains('grades')), isTrue);
  });
}
