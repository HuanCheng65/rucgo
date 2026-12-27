/// 到点要做的事的底座：先做哪件、夜里顺延、再试几次、下一次什么时候醒。
library;

import 'package:flutter/material.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/tasks/task_store.dart' show MemoryTaskStore;
import 'package:rucgo/auth/topology.dart' show portalSystem;
import 'package:rucgo/net/http_client.dart' show SessionExpired;
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/background/due_jobs.dart' show runDueAfterRefresh;
import 'package:rucgo/state/due.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/tasks.dart';

import '../support/reminders.dart';

/// 一件事：到 [at] 该做，做完就没有了。
class _Job {
  _Job(this.name, this.at, {this.exact = false, this.until});

  final String name;
  final DateTime at;
  final bool exact;
  final DateTime? until;
  Object? error;
  var runs = 0;
  Object? gaveUp;
  var over = false;
}

class _Jobs extends Plugin {
  _Jobs(this.jobs, this.now);

  final List<_Job> jobs;
  final DateTime Function() now;

  @override
  String get id => 'test.due';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope scope) => scope.contribute(dueSources, (_) => [
    DueSource('test', look: (_) async => (
      due: [
        for (final j in jobs)
          if (!j.over && !j.at.isAfter(now()))
            DueWork(
              key: j.name,
              name: j.name,
              due: j.at,
              exact: j.exact,
              until: j.until,
              run: () async {
                j.runs++;
                if (j.error case final e?) throw e;
                j.over = true;
              },
              giveUp: (e) async {
                j.gaveUp = e;
                j.over = true;
              },
            ),
      ],
      later: [
        for (final j in jobs)
          if (!j.over && j.at.isAfter(now())) (at: j.at, exact: j.exact, key: j.name, name: j.name),
      ],
    )),
  ]);
}

void main() {
  late DateTime now;
  late MemoryPrefs prefs;

  Future<ProviderContainer> make(List<_Job> jobs) async {
    final container = ProviderContainer(retry: (_, _) => null, overrides: [
      assistantClockProvider.overrideWithValue(() => now),
      preferencesProvider.overrideWithValue(prefs),
      dueReloadProvider.overrideWithValue(() async => false),
      taskStoreProvider.overrideWithValue(MemoryTaskStore()),
      reminderSchedulerProvider.overrideWithValue(
        ReminderScheduler(port: FakeNotifications(), settings: ReminderSettings(prefs), locale: () => const Locale('zh')),
      ),
    ]);
    addTearDown(container.dispose);
    await container.read(pluginKernelProvider).install(_Jobs(jobs, () => now));
    return container;
  }

  setUp(() {
    now = DateTime(2026, 12, 25, 12);
    prefs = MemoryPrefs();
  });

  DateTime at(int h, [int m = 0, int day = 25]) => DateTime(2026, 12, day, h, m);

  test('手机没有网时没做成的不算试过，一刻钟后再试；有网以后照常计次', () async {
    final job = _Job('简报', at(11), until: at(18))..error = StateError('连不上');
    final c = await make([job]);
    for (var i = 0; i < 5; i++) {
      expect((await runDue(c, online: false)).end, DueEnd.failed);
      expect((await nextDue(c)).at, now.add(const Duration(minutes: 15)));
      now = now.add(const Duration(minutes: 15));
    }
    // 有网了，这才是第一次：没做成五分钟后再试。
    expect((await runDue(c)).end, DueEnd.failed);
    expect((await nextDue(c)).at, now.add(const Duration(minutes: 5)));
    job.error = null;
    now = now.add(const Duration(minutes: 5));
    expect((await runDue(c)).end, DueEnd.done);
    expect(job.gaveUp, isNull);
  });

  test('一遍只做一件：准时的在前，别的按该做的先后；做完就没有了', () async {
    final jobs = [_Job('晚的', at(11)), _Job('早的', at(9)), _Job('准时的', at(12), exact: true)];
    final c = await make(jobs);
    final names = [for (var i = 0; i < 4; i++) (await runDue(c)).name];
    expect(names, ['准时的', '早的', '晚的', null]);
    expect((await nextDue(c)).at, isNull);
  });

  test('取数的那次叫醒：到点了的一次做完，没到的留着，没做成的不马上重来', () async {
    final jobs = [_Job('a', at(11)), _Job('b', at(11, 10))..error = StateError('不行'), _Job('c', at(11, 20)), _Job('d', at(15))];
    final c = await make(jobs);
    var settled = 0;
    final next = await runDueAfterRefresh(c, () async => settled++, DateTime.now());
    expect([for (final j in jobs) j.runs], [1, 1, 1, 0]);
    expect(settled, greaterThanOrEqualTo(3));
    expect(next.at, at(12, 5));
  });

  test('一次叫醒已经用了太久：只做一件，剩下的另约', () async {
    final jobs = [_Job('a', at(11)), _Job('b', at(11, 10))];
    final c = await make(jobs);
    final next = await runDueAfterRefresh(c, () async {}, DateTime.now().subtract(const Duration(minutes: 5)));
    expect([for (final j in jobs) j.runs], [1, 0]);
    expect(next.at, now);
  });

  test('夜里不做的顺延到早上，下一次醒也落在早上，不会断；准时的照做；开着 App 照做', () async {
    now = at(2);
    final late = _Job('检查', at(1)), exact = _Job('约空间', at(3), exact: true);
    final c = await make([late, exact]);
    expect((await runDue(c)).end, DueEnd.idle);
    expect(await nextDue(c), (at: at(3), exact: (at: at(3), exact: true, key: 'test/约空间', name: '约空间')));
    now = at(3);
    expect((await runDue(c)).name, '约空间');
    expect((await nextDue(c)).at, at(6));
    expect((await runDue(c, awake: true)).name, '检查');
  });

  test('没做成的再试两次，隔 5 分钟、15 分钟；试满了放手', () async {
    final job = _Job('简报', at(11))..error = StateError('连不上');
    final c = await make([job]);
    expect((await runDue(c)).end, DueEnd.failed);
    expect((await nextDue(c)).at, at(12, 5));
    expect((await runDue(c)).end, DueEnd.idle, reason: '还没到再试的时候');
    now = at(12, 5);
    expect((await runDue(c)).end, DueEnd.failed);
    expect((await nextDue(c)).at, at(12, 20));
    now = at(12, 20);
    expect((await runDue(c)).end, DueEnd.gaveUp);
    expect((job.runs, job.gaveUp), (3, job.error));
  });

  test('还值得做的时候试满了也不放手，隔两小时接着试，打开 App 马上再试；过了才放手', () async {
    final job = _Job('简报', at(11), until: at(15))..error = StateError('连不上');
    final c = await make([job]);
    for (final next in [at(12, 5), at(12, 20), at(14, 20)]) {
      expect((await runDue(c)).end, DueEnd.failed);
      expect((await nextDue(c)).at, next);
      now = next;
    }
    now = at(14, 10);
    expect((await runDue(c)).end, DueEnd.idle);
    expect((await runDue(c, awake: true, again: now)).end, DueEnd.failed);
    now = at(16, 10);
    expect((await runDue(c)).end, DueEnd.gaveUp);
    expect(job.runs, 4);
    expect(job.gaveUp, isStateError);
  });

  test('准时的隔一分钟就再试', () async {
    final c = await make([_Job('约空间', at(12), exact: true)..error = StateError('连不上')]);
    await runDue(c);
    expect((await nextDue(c)).exact!.at, at(12, 1));
  });

  test('刚打开 App：打开以前没做成的马上再试，打开以后没做成的照常等', () async {
    final job = _Job('简报', at(11))..error = StateError('连不上');
    final c = await make([job]);
    await runDue(c);
    now = at(12, 1);
    expect((await runDue(c, awake: true, again: now)).end, DueEnd.failed);
    expect((await runDue(c, awake: true, again: now)).end, DueEnd.idle);
  });

  test('做到一半进程没了也算试过：第四次不再做，直接放手', () async {
    final job = _Job('简报', at(11));
    final c = await make([job]);
    await prefs.setString(
      dueLedgerKey,
      '{"turn":3,"tries":{"test/简报":{"due":"${at(11).toIso8601String()}","tries":3,'
      '"at":"${at(11, 30).toIso8601String()}","retry":"${at(11, 45).toIso8601String()}"}}}',
    );
    expect((await runDue(c)).end, DueEnd.gaveUp);
    expect(job.runs, 0);
    expect(job.gaveUp, isNotNull);
  });

  test('登录过期不算试过，两小时后再看；别的事照做', () async {
    final expired = _Job('任务', at(10))
      ..error = SessionExpired(portalSystem, Uri.parse('https://my.ruc.edu.cn/'), Uri.parse('https://cas.ruc.edu.cn/'));
    final c = await make([expired, _Job('简报', at(11))]);
    for (var i = 0; i < 5; i++) {
      expect((await runDue(c)).end, DueEnd.signInNeeded);
      if (i == 0) expect((await runDue(c)).name, '简报');
      expect((await nextDue(c)).at, now.add(const Duration(hours: 2)));
      now = now.add(const Duration(hours: 2));
    }
    expect(expired.gaveUp, isNull);
  });

  test('要用户先处理的：不算试过，不接着重试，打开 App 再试；别的事照做', () async {
    final job = _Job('简报', at(11), until: at(18))..error = const WaitsForUser('余额不足');
    final c = await make([job, _Job('检查', at(11, 30))]);
    expect((await runDue(c)).end, DueEnd.waiting);
    expect((await runDue(c)).name, '检查');
    expect((await nextDue(c)).at, at(12, 0, 26));
    now = at(17);
    expect((await runDue(c)).end, DueEnd.idle);
    expect((await runDue(c, awake: true, again: now)).end, DueEnd.waiting);
    expect(job.gaveUp, isNull);
  });

  test('马上有准时的：别的让到它后面', () async {
    final c = await make([_Job('检查', at(11)), _Job('约空间', at(12, 3), exact: true)]);
    expect((await runDue(c)).end, DueEnd.idle);
    expect((await nextDue(c)).at, at(12, 3));
    now = at(12, 3);
    expect((await runDue(c, onlyExact: true)).name, '约空间');
    expect((await runDue(c, onlyExact: true)).end, DueEnd.idle);
    expect((await runDue(c)).name, '检查');
  });
}
