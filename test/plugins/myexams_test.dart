// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/myexams_test.dart
//
// 名单里的一项整个换成应用自己的：示例应用「我的考试」（miniapps/examples/myexams）代替服务页图标、今天页磁贴、
// 日程来源、「此刻」、提醒五处；停用后原来的都回来。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/campus/common.dart' show local, ymd;
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/hosts.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/miniapp_plugin.dart' show MiniAppHookCalls;
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/agenda.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/evaluation.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/reminders.dart';
import 'package:rucgo/state/repair.dart';
import 'package:rucgo/state/term_calendar.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/state/visitor.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/ui/entries.dart';
import 'package:rucgo/ui/today/now_sources.dart';

import '../miniapp/example_apps.dart';
import '../support/reminders.dart';

// 定在今晚八点：明天 14:00 的考试在 24 小时之内，几点跑这个测试都一样。
final _now = DateUtils.dateOnly(DateTime.now()).add(const Duration(hours: 20));

/// 学校排的考试：明天上午九点。
final _start = DateTime(_now.year, _now.month, _now.day + 1, 9);
final _school = Exam(
  course: '数据库系统',
  time: '${ymd(_start)} 09:00-11:00',
  room: '明德楼0302',
  seat: null,
  session: '1',
  weekday: _start.weekday,
  className: null,
  conflict: false,
);

class _NoTiles extends TodayTilesNotifier {
  @override
  List<TileSlot> build() => const [];
}

void main() {
  testWidgets('五处都换成应用自己的，停用后原来的都回来', (tester) async {
    final l10n = lookupL10n(const Locale('zh'));
    late final Directory dir;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('myexams');
      await allowExamples();
      await CallerStores(() async => Directory('${dir.path}/capabilities')).write(
        myExamsApp.caller,
        (m) => m['exams'] = [
          {
            'id': '1',
            'course': '高级算法',
            'room': '信息楼 245',
            'start': local(_start.add(const Duration(hours: 5))).substring(0, 16),
            'end': local(_start.add(const Duration(hours: 7))).substring(0, 16),
          },
          // 还远：日程里有，「此刻」还不出现。
          {
            'id': '2',
            'course': '矩阵论',
            'room': '',
            'start': local(_start.add(const Duration(days: 20))).substring(0, 16),
            'end': local(_start.add(const Duration(days: 20, hours: 2))).substring(0, 16),
          },
        ],
      );
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => dir.path,
    );
    final prefs = MemoryPrefs();
    final port = FakeNotifications();
    final scheduler = ReminderScheduler(
      port: port,
      settings: ReminderSettings(prefs),
      locale: () => const Locale('zh'),
      clock: () => _now,
    );
    UserApps.installed = const [];
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        preferencesProvider.overrideWithValue(prefs),
        reminderSchedulerProvider.overrideWithValue(scheduler),
        todayTilesProvider.overrideWith(_NoTiles.new),
        todoSourcesProvider.overrideWithValue(const []),
        storedTermProvider.overrideWith((ref) async => null),
        termCalendarProvider.overrideWith((ref) async => throw StateError('没有校历')),
        scheduleCoursesProvider.overrideWith((ref) async => const {}),
        myReservationsProvider.overrideWith((ref) async => const []),
        evaluationReminderProvider.overrideWith((ref) async => null),
        visitorUsedProvider.overrideWithValue(false),
        repairSubmittedProvider.overrideWithValue(false),
        examsProvider.overrideWith((ref) async => [
          (const ExamBatch(id: '1', term: '2026-2027-1', name: '期末考试', note: ''), [_school]),
        ]),
      ],
    );
    c.read(reminderPluginsProvider);
    final kernel = c.read(pluginKernelProvider);
    c.listen(examsProvider, (_, _) {});
    c.listen(eventSourcesProvider, (_, _) {});
    var now = <String>[];
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: Consumer(
          builder: (context, ref, _) {
            now = [
              for (final i in nowItems(ref, l10n, _now)) '${i.label} ${i.when} ${i.title}',
            ];
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    Future<void> until(bool Function() ok, String what) async {
      for (var i = 0; i < 200 && !ok(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump();
      }
      expect(ok(), isTrue, reason: '等了 5 秒：$what');
    }

    final range = (from: DateTime(_start.year, _start.month, _start.day), to: _start.add(const Duration(days: 30)));
    c.listen(agendaOthersProvider(range), (_, _) {});
    List<String> agenda() => [for (final e in c.read(agendaOthersProvider(range)).events) e.title];
    String icon() => c.read(appEntriesProvider).feature('exams')!.label(l10n);
    String tile() => c.read(appEntriesProvider).tile('exams').label(l10n);
    const spots = {'services.exams', 'today.tiles.exams', 'agenda.sources.exams', 'today.now.exams', 'reminders.exams'};
    Set<PluginState> states() => {
      for (final p in kernel.inspect())
        if (spots.contains(p.plugin.id)) p.state,
    };

    Future<void> original(String when) async {
      await until(() => agenda().join() == '数据库系统', '$when：日程');
      await until(() => now.length == 1 && now.single.endsWith('数据库系统 · 明德楼0302'), '$when：此刻 $now');
      expect((icon(), tile()), (l10n.examsTitle, l10n.examsTitle));
      expect(states(), {PluginState.running});
    }

    await scheduler.syncExams([_school]);
    await original('没装时');
    expect(port.pending, isNotEmpty);

    UserApps.installed = const [myExamsApp];
    UserApps.changes.value++;
    await until(() => agenda().join() == '高级算法考试矩阵论考试', '换上后：日程');
    await until(() => now.length == 1 && now.single == '考试 明天 14:00 高级算法 · 信息楼 245', '换上后：此刻 $now');
    await until(() => port.pending.isEmpty, '换上后：App 不再发考试提醒');
    expect((icon(), tile()), ('我的考试', '我的考试'));
    expect(states(), {PluginState.replaced});

    await tester.runAsync(() => PluginSwitches.set(myExamsApp.caller, false));
    await original('停用后');
    await until(() => port.pending.values.any((r) => r.kind == ReminderKind.exams), '停用后：考试提醒回来');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      UserApps.installed = const [];
      await PluginSwitches.forget(myExamsApp.caller);
      MiniAppHookCalls.drop(myExamsApp.caller);
      c.dispose();
      MiniAppHosts.stopAll();
      await pumpEventQueue();
      await dir.delete(recursive: true);
    });
  });
}
