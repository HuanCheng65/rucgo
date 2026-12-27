import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tasks/task.dart';
import 'package:rucgo/agent/tasks/task_chat.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_runner.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/tasks.dart';
import 'package:rucgo/auth/topology.dart' show undergraduateSystem;
import 'package:rucgo/events/event_log.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart' show SessionExpired;
import 'package:rucgo/reminders/reminder_plan.dart' show classEndAt;
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';

import 'fake_data.dart';

// testNow 是 11 月 30 日周一 10:00。
final _l10n = lookupL10n(const Locale('zh'));

class _Budget implements TaskBudget {
  _Budget(this.left);

  int left;
  final noticedOn = <String>{};

  static String _day(DateTime d) => '${d.year}-${d.month}-${d.day}';

  @override
  Future<bool> available(DateTime now) async => left > 0;

  @override
  Future<void> spend(DateTime now) async => left--;

  @override
  Future<bool> noticed(DateTime now) async => noticedOn.contains(_day(now));

  @override
  Future<void> markNoticed(DateTime now) async => noticedOn.add(_day(now));
}

/// 跑任务的环境：通知、后台 Remi 的每次唤醒都记下来。
class _Env {
  _Env({int budget = 20}) : budget = _Budget(budget);

  final _Budget budget;
  final inner = MemoryTaskStore();
  final cancelledFor = <String>[];
  late final store = NoticeCancellingTaskStore(inner, cancel: (t) async => cancelledFor.add(t.id));
  final notices = <TaskNotice>[];
  final blocks = <String>[];
  DateTime? classEnd;
  bool quiet = true;
  DateTime now = testNow;

  /// 后台 Remi 这一次交回来的；默认什么都没说。
  Future<TaskRunResult> Function(AgentTask task, String block) agent =
      (_, _) async => const TaskRunResult(text: '', steps: [], cards: [], acted: 0);

  /// 缓存的课表；为空是还没取到。
  List<ClassSession>? sessions;
  final pending = <int>{};
  final cancelled = <int>[];
  final wakes = <DateTime>[];

  /// 事件记录；等事件的任务的测试才给。
  EventLog? events;

  TaskRunner runner() => TaskRunner(TaskEnv(
        store: store,
        runAgent: (task, block) {
          blocks.add(block);
          return agent(task, block);
        },
        notify: (n) async => notices.add(n),
        budget: budget,
        now: () => now,
        l10n: _l10n,
        classEnd: (at) async => classEnd ?? (sessions == null ? null : classEndAt([for (final s in sessions!) (from: s.from, to: s.to)], at)),
        quietInClass: () => quiet,
        classes: () async => sessions,
        pendingNotices: () async => pending.toList(),
        cancelNotice: (id) async {
          cancelled.add(id);
          pending.remove(id);
        },
        events: events,
      ));

  /// 到点了的做一遍，记下下一次什么时候醒。
  Future<void> pass() async {
    for (final due in (await runner().look()).due) {
      await runner().execute(due);
    }
    final later = [for (final d in (await runner().look()).later) d.at]..sort();
    if (later.firstOrNull case final next?) wakes.add(next);
  }
}

final _said = UserWords(text: '每周二到周五早八点和晚八点看看立德有没有空的研讨室，有就约两小时', at: DateTime(2026, 11, 30, 9, 50));

/// 照原话办的任务：周二至周五 08:00、20:00 醒。
AgentTask _task({TaskActs acts = TaskActs.reversible, DateTime? until, String? note, DateTime? lastWake}) => AgentTask(
      id: '1',
      name: '立德研讨室',
      created: testNow,
      wakes: const [
        AtWake(at: Duration(hours: 8), weekdays: [2, 3, 4, 5]),
        AtWake(at: Duration(hours: 20), weekdays: [2, 3, 4, 5]),
      ],
      instruction: [_said],
      acts: acts,
      until: until,
      note: note,
      lastWake: lastWake,
    );

/// 周二 12 月 1 日 08:00：第一次醒。
final _firstWake = DateTime(2026, 12, 1, 8);

final _booked = BookedRecord(
  place: '立德公寓 · 310',
  date: DateTime(2026, 12, 4),
  from: const Duration(hours: 19),
  to: const Duration(hours: 21),
  reservationId: 'n1',
);

ConfirmRecord _confirm(String intent) => ConfirmRecord(tool: 'space_book', intent: intent, title: '立德公寓 · 310', lines: const ['12月4日 19:00–21:00']);

const _silent = TaskRunResult(text: '', steps: [], cards: [], acted: 0);

void main() {
  group('唤醒时机', () {
    test('固定钟点：只在给的星期几；只一次的过了为空', () {
      const tueToFri = AtWake(at: Duration(hours: 8), weekdays: [2, 3, 4, 5]);
      expect(tueToFri.next(testNow), DateTime(2026, 12, 1, 8));
      expect(tueToFri.next(DateTime(2026, 12, 4, 8)), DateTime(2026, 12, 8, 8));
      const daily = AtWake(at: Duration(hours: 22));
      expect(daily.next(DateTime(2026, 11, 30, 22)), DateTime(2026, 12, 1, 22));
      final once = AtWake(at: const Duration(hours: 20), date: DateTime(2026, 12, 4));
      expect(once.next(testNow), DateTime(2026, 12, 4, 20));
      expect(once.next(DateTime(2026, 12, 4, 20)), isNull);
    });

    test('每隔几小时：落在时段外的挪到下一个时段开头', () {
      const every = EveryWake(hours: 2, from: Duration(hours: 8), to: Duration(hours: 22));
      expect(every.next(DateTime(2026, 12, 1, 10)), DateTime(2026, 12, 1, 12));
      expect(every.next(DateTime(2026, 12, 1, 21)), DateTime(2026, 12, 2, 8));
      expect(every.next(DateTime(2026, 12, 1, 5)), DateTime(2026, 12, 1, 8));
      expect(const EveryWake(hours: 3).next(DateTime(2026, 12, 1, 23)), DateTime(2026, 12, 2, 2));
    });

    test('几条取最早；相对课表的没有课表时跳过', () {
      const wakes = [
        AtWake(at: Duration(hours: 20)),
        ClassWake(ClassTrigger(after: false, minutes: 10)),
      ];
      expect(TaskRunner.nextWake(wakes, testNow, null), DateTime(2026, 11, 30, 20));
      final sessions = [ClassSession(from: DateTime(2026, 11, 30, 13, 30), to: DateTime(2026, 11, 30, 15, 10), course: '数据结构')];
      expect(TaskRunner.nextWake(wakes, testNow, sessions), DateTime(2026, 11, 30, 13, 20));
    });

    test('写给核对模型的一句：同样星期的钟点并在一起', () {
      expect(describeWakes(_task().wakes), '每周二至周五 08:00、20:00（固定钟点）');
      expect(
        describeWakes([
          AtWake(at: const Duration(hours: 20), date: DateTime(2026, 12, 4)),
          const EveryWake(hours: 2, from: Duration(hours: 8), to: Duration(hours: 22)),
          const ClassWake(ClassTrigger(after: false, minutes: 10)),
        ]),
        '12月4日 20:00（只一次）；每 2 小时（08:00–22:00 之间）；相对课表，每节课前 10 分钟（随课表与调课变）',
      );
      expect(weekdaysText(const [1, 3, 5]), '每周一、三、五');
    });

    group('相对课表', () {
      ClassSession lesson(int day, int h, int m, int h2, int m2, String course) =>
          ClassSession(from: DateTime(2026, 11, day, h, m), to: DateTime(2026, 11, day, h2, m2), course: course);
      ClassSession december(int day, int h, int m, int h2, int m2, String course) =>
          ClassSession(from: DateTime(2026, 12, day, h, m), to: DateTime(2026, 12, day, h2, m2), course: course);
      final week = [
        lesson(30, 13, 30, 15, 10, '数据结构'),
        december(1, 8, 0, 9, 35, '高等数学'),
        december(1, 10, 0, 11, 35, '数据结构'),
        december(2, 8, 0, 9, 35, '大学英语'),
        december(2, 13, 30, 15, 10, '高等数学'),
      ];

      test('按课表算时刻：每节课前、某门课下课后、周三第一节课前', () {
        expect(const ClassTrigger(after: false, minutes: 10).times(week), [
          DateTime(2026, 11, 30, 13, 20),
          DateTime(2026, 12, 1, 7, 50),
          DateTime(2026, 12, 1, 9, 50),
          DateTime(2026, 12, 2, 7, 50),
          DateTime(2026, 12, 2, 13, 20),
        ]);
        expect(const ClassTrigger(after: true, minutes: 0, course: '数据结构').times(week),
            [DateTime(2026, 11, 30, 15, 10), DateTime(2026, 12, 1, 11, 35)]);
        expect(const ClassTrigger(after: false, minutes: 0, weekday: 3, first: true).times(week), [DateTime(2026, 12, 2, 8)]);
      });

      AgentTask reminder(ClassTrigger trigger) => AgentTask(
            id: '1',
            name: '课前提醒',
            created: testNow,
            wakes: [ClassWake(trigger)],
            reminder: '带上实验报告',
            until: DateTime(2026, 12, 30),
          );

      test('只提醒的：按课表提前排好各次，编号各不相同、避开排着的', () async {
        final env = _Env()
          ..sessions = week
          ..quiet = false
          ..pending.add(3000000);
        await env.store.put(reminder(const ClassTrigger(after: false, minutes: 10)));
        await env.pass();
        expect([for (final n in env.notices) n.at], const ClassTrigger(after: false, minutes: 10).times(week));
        final ids = [for (final n in env.notices) n.id!];
        expect(ids.toSet(), hasLength(5));
        expect(ids, isNot(contains(3000000)));
        expect(env.notices.first.body, '带上实验报告');
        expect((await env.store.get('1'))!.planned.map((p) => p.id), ids);
        expect(env.blocks, isEmpty);
      });

      test('课表变了：撤掉没响的、按新课表重排；响过的记进任务对话', () async {
        final env = _Env()
          ..sessions = week
          ..quiet = false;
        await env.store.put(reminder(const ClassTrigger(after: false, minutes: 10)));
        await env.pass();
        final first = (await env.store.get('1'))!.planned;
        env
          ..now = DateTime(2026, 12, 1, 9)
          ..sessions = [week[0], week[1], december(1, 14, 0, 15, 35, '数据结构')]
          ..notices.clear();
        await env.runner().planClasses();
        expect(env.cancelled, [for (final p in first) if (p.at.isAfter(env.now)) p.id]);
        expect([for (final n in env.notices) n.at], [DateTime(2026, 12, 1, 13, 50)]);
        final log = await env.store.log('1');
        expect([for (final e in log) e.at], [DateTime(2026, 11, 30, 13, 20), DateTime(2026, 12, 1, 7, 50)]);
        expect([for (final e in log) (e as TaskRunEntry).headline], everyElement('到点提醒'));
      });

      test('上课期间不通知：落在别的课上的推到那节下课；正好上课那一刻不推', () async {
        final env = _Env()..sessions = week;
        await env.store.put(reminder(const ClassTrigger(after: false, minutes: 0, course: '数据结构')));
        await env.pass();
        expect([for (final n in env.notices) n.at], [DateTime(2026, 11, 30, 13, 30), DateTime(2026, 12, 1, 10)]);
      });

      test('照原话办的：没有课表不跑；到了课前那一刻跑一次，叫醒排到下一次', () async {
        final env = _Env();
        await env.store.put(AgentTask(
          id: '1',
          name: '课前看作业',
          created: testNow,
          wakes: const [ClassWake(ClassTrigger(after: false, minutes: 10))],
          instruction: [_said],
        ));
        await env.pass();
        expect(env.blocks, isEmpty);
        expect(env.wakes, isEmpty);
        env
          ..sessions = week
          ..now = DateTime(2026, 11, 30, 13, 20);
        await env.pass();
        expect(env.blocks, hasLength(1));
        expect(env.wakes, [DateTime(2026, 12, 1, 7, 50)]);
      });
    });
  });

  group('后台唤醒', () {
    test('没到唤醒时刻：不调模型、不扣额度；叫醒排到下一次', () async {
      final env = _Env();
      await env.store.put(_task());
      await env.pass();
      expect(env.blocks, isEmpty);
      expect(env.budget.left, 20);
      expect(env.wakes, [_firstWake]);
    });

    test('到点：在任务对话里起后台 Remi，消息里写为什么醒、原话；什么都没说就不记、不通知', () async {
      final env = _Env()..now = _firstWake;
      await env.store.put(_task());
      await env.pass();
      expect(env.blocks.single, '<task_run time="2026-12-01（周二）08:00" run="1">\n'
          '任务：立德研讨室\n'
          '用户原话：\n'
          '- 「${_said.text}」（2026-11-30 09:50）\n'
          '原因：到了用户定的时间（每周二至周五 08:00、20:00）\n'
          '结束：用户没有说明，办完后用 task_done 结束\n'
          '</task_run>');
      expect(env.budget.left, 19);
      final task = (await env.store.get('1'))!;
      expect(task.runs, 1);
      expect(task.lastWake, _firstWake);
      expect(await env.store.log('1'), isEmpty);
      expect(env.notices, isEmpty);
      expect(env.wakes, [DateTime(2026, 12, 1, 20)]);
      // 同一刻再来一遍（打开 App 与后台挨着）：不再醒。
      await env.pass();
      expect(env.blocks, hasLength(1));
    });

    test('约下了：记一次「已办理」，通知写 Remi 的话、带撤销', () async {
      final env = _Env()..now = _firstWake;
      env.agent = (_, _) async => TaskRunResult(
            text: '已约下立德公寓 310，周五 19:00–21:00。',
            steps: const [(text: '预约空间', denied: null)],
            cards: [_booked],
            acted: 1,
          );
      await env.store.put(_task());
      await env.pass();
      final entry = (await env.store.log('1')).single as TaskRunEntry;
      expect(entry.headline, '已办理');
      expect(entry.ok, true);
      expect(entry.cards.single, isA<BookedRecord>());
      expect(env.notices.single.body, '已约下立德公寓 310，周五 19:00–21:00。');
      expect(env.notices.single.undoable, true);
      expect(env.notices.single.at, isNull);
    });

    test('核对没通过、转待确认：待确认多一项，标题「待你确认」', () async {
      final env = _Env()..now = _firstWake;
      env.agent = (_, _) async => TaskRunResult(
            text: '立德 310 有空位，但申请表的主题你没给，放在下面等你确认。',
            steps: const [(text: '提交申请', denied: '没通过核对：主题是编的')],
            cards: [_confirm('提交「立德公寓空间预约」')],
            acted: 0,
          );
      await env.store.put(_task());
      await env.pass();
      expect((await env.store.get('1'))!.pending, 1);
      final entry = (await env.store.log('1')).single as TaskRunEntry;
      expect(entry.headline, '待你确认');
      expect(entry.ok, false);
      expect(entry.steps.single.denied, '没通过核对：主题是编的');
      expect(env.notices.single.undoable, false);
    });

    test('上课期间：通知推到下课', () async {
      final env = _Env()
        ..now = _firstWake
        ..classEnd = DateTime(2026, 12, 1, 9, 35);
      env.agent = (_, _) async => const TaskRunResult(text: '成绩出了一门。', steps: [], cards: [], acted: 0);
      await env.store.put(_task());
      await env.pass();
      expect(env.notices.single.at, DateTime(2026, 12, 1, 9, 35));
      expect((await env.store.log('1')).single.at, _firstWake);
    });

    test('后台 Remi 用 task_done 结束了任务：照样记次数，不把它改回进行中', () async {
      final env = _Env()..now = _firstWake;
      env.agent = (task, _) async {
        await env.store.put(task.copyWith(state: TaskState.ended));
        return const TaskRunResult(text: '已约成，任务结束。', steps: [], cards: [], acted: 0);
      };
      await env.store.put(_task());
      await env.pass();
      final task = (await env.store.get('1'))!;
      expect(task.state, TaskState.ended);
      expect(task.runs, 1);
      expect(env.cancelledFor, contains('1'));
    });

    test('额度用完：这一次跳过、记为醒过，一天只通知一次', () async {
      final env = _Env(budget: 0)..now = _firstWake;
      await env.store.put(_task());
      await env.store.put(AgentTask(id: '2', name: '成绩', created: testNow, wakes: const [AtWake(at: Duration(hours: 8))], instruction: [_said]));
      await env.pass();
      expect(env.blocks, isEmpty);
      expect(env.notices.single.title, '今日后台额度已用完');
      expect((await env.store.get('1'))!.lastWake, _firstWake);
      env.now = DateTime(2026, 12, 1, 20);
      await env.pass();
      expect(env.notices, hasLength(1));
    });

    test('试满了还是不行：会再醒的只说一回，办成一次后重新算', () async {
      final env = _Env();
      env.agent = (_, _) => throw const FormatException('模型答复读不懂');
      await env.store.put(_task());
      for (final at in [_firstWake, DateTime(2026, 12, 1, 20), DateTime(2026, 12, 2, 8)]) {
        env.now = at;
        final due = (await env.runner().look()).due.single;
        expect(due.at, at);
        await expectLater(env.runner().execute(due), throwsFormatException);
        // 没办成的还在名单里，时刻不变。
        expect((await env.runner().look()).due.single.at, at);
        await env.runner().giveUp(due, const FormatException('模型答复读不懂'), tries: 3);
        expect((await env.runner().look()).due, isEmpty);
      }
      expect(env.notices.single.body, contains('3 次'));
      final failed = (await env.store.get('1'))!;
      expect((failed.failures, failed.active), (3, true));
      env
        ..agent = ((_, _) async => _silent)
        ..now = DateTime(2026, 12, 3, 8);
      await env.pass();
      final task = (await env.store.get('1'))!;
      expect(task.failures, 0);
      expect(task.failureNoticed, false);
    });

    test('只办一次的试满了：说清楚没办成，问要不要再试', () async {
      final env = _Env()..now = DateTime(2026, 12, 4, 8);
      env.agent = (_, _) => throw const FormatException('连不上');
      await env.store.put(AgentTask(
        id: '1',
        name: '约立德 310',
        created: testNow,
        wakes: [AtWake(at: const Duration(hours: 8), date: DateTime(2026, 12, 4))],
        instruction: [_said],
        exact: true,
      ));
      final due = (await env.runner().look()).due.single;
      await expectLater(env.runner().execute(due), throwsFormatException);
      await env.runner().giveUp(due, const FormatException('连不上'), tries: 3);
      final entry = (await env.store.log('1')).single as TaskRunEntry;
      expect((entry.headline, entry.end, entry.ok), ('没有办成', TaskRunEnd.failed, false));
      expect((entry.text, entry.error), ('试了 3 次没有办成：App 出错了。', 'FormatException: 连不上'));
      expect(entry.options, ['再试一次', '不用了']);
      expect(env.notices, hasLength(1));
      expect((await env.runner().look()).due, isEmpty);
    });

    test('要准时的晚了才开始：告诉 Remi 晚了多久，也记在这一次里；差两分钟不算', () async {
      for (final (minutes, late) in [(2, null), (17, 17)]) {
        final env = _Env()..now = DateTime(2026, 12, 4, 8, minutes);
        env.agent = (_, _) async => const TaskRunResult(text: '约满了', steps: [], cards: [], acted: 0);
        await env.store.put(AgentTask(
          id: '1',
          name: '约立德 310',
          created: testNow,
          wakes: [AtWake(at: const Duration(hours: 8), date: DateTime(2026, 12, 4))],
          instruction: [_said],
          exact: true,
        ));
        await env.pass();
        expect(env.blocks.single, late == null ? isNot(contains('晚了')) : contains('本该 2026-12-04 08:00 开始，晚了 17 分钟'));
        final entry = (await env.store.log('1')).single as TaskRunEntry;
        expect(entry.late, late);
        expect((TaskLogEntry.fromJson(entry.toJson()) as TaskRunEntry).late, late);
      }
    });

    test('上次以后用户在卡片上撤销、暂不办理的：写进这次唤醒的消息；之后有了对话就不再写', () async {
      final env = _Env()..now = _firstWake;
      await env.store.put(_task());
      final of = DateTime(2026, 11, 30, 20);
      await env.store.append('1', TaskRunEntry(of, run: 1, headline: '已办理', steps: const [], text: '约下了', cards: [
        BookedRecord(place: '立德 310', date: DateTime(2026, 12, 4), from: const Duration(hours: 18), to: const Duration(hours: 20), reservationId: 'r1'),
        const ConfirmRecord(tool: 'booking_reserve', intent: '预约立德 312', title: '立德 312', lines: []),
      ]));
      await env.store.append('1', TaskCardEntry(of.add(const Duration(minutes: 5)), of: of, index: 0, outcome: CardOutcome.undone));
      await env.store.append('1', TaskCardEntry(of.add(const Duration(minutes: 6)), of: of, index: 1, outcome: CardOutcome.declined));
      await env.pass();
      expect(env.blocks.single, endsWith('上次办理以后，用户在卡片上的操作：\n'
          '- 用户撤销了约下的 立德 310 2026-12-04（周五）18:00-20:00\n'
          '- 用户对这一步选了暂不办理：预约立德 312\n'
          '</task_run>'));
      await env.store.append('1', TaskMessagesEntry(_firstWake, [ChatMessage.user('…'), ChatMessage.assistant('好的')]));
      expect(unreportedCardNotes(await env.store.log('1')), isEmpty);
    });

    test('登录态没了：往上抛给这一遍的调用方，不算任务失败', () async {
      final env = _Env()..now = _firstWake;
      env.agent = (_, _) => throw SessionExpired(undergraduateSystem, undergraduateSystem.probe, undergraduateSystem.probe);
      await env.store.put(_task());
      await expectLater(env.pass(), throwsA(isA<SessionExpired>()));
      final task = (await env.store.get('1'))!;
      expect(task.failures, 0);
      expect(task.runs, 0);
    });

    test('过了结束时刻：任务结束、不再醒；只一次的过了也结束', () async {
      final env = _Env()..now = DateTime(2026, 12, 9);
      await env.store.put(_task(until: DateTime(2026, 12, 8, 23, 59), lastWake: DateTime(2026, 12, 8, 20)));
      await env.store.put(AgentTask(
        id: '2',
        name: '周五交评教',
        created: testNow,
        wakes: [AtWake(at: const Duration(hours: 20), date: DateTime(2026, 12, 4))],
        instruction: [_said],
        lastWake: DateTime(2026, 12, 4, 20),
      ));
      await env.pass();
      expect(env.blocks, isEmpty);
      expect((await env.store.get('1'))!.state, TaskState.ended);
      expect((await env.store.get('2'))!.state, TaskState.ended);
      expect(env.cancelledFor, ['1', '2']);
    });

    test('结束前最后一次没赶上（App 没开）：过了结束时刻才醒，那一次照样补跑', () async {
      final env = _Env()..now = DateTime(2026, 12, 4, 21);
      await env.store.put(_task(until: DateTime(2026, 12, 4, 20, 30), lastWake: DateTime(2026, 12, 4, 8)));
      await env.pass();
      expect(env.blocks, hasLength(1));
    });

    test('旧格式的任务：标已失效，撤掉它排着的通知，只通知一次', () async {
      final env = _Env();
      final legacy = AgentTask.fromJson({
        'id': '9',
        'name': '旧任务',
        'created': testNow.toIso8601String(),
        'action': 'auto',
        'state': 'active',
        'planned': [
          {'at': DateTime(2026, 12, 1, 7, 50).toIso8601String(), 'id': 3000123},
        ],
      });
      expect(legacy.state, TaskState.invalid);
      expect(legacy.planned.single.id, 3000123);
      await env.inner.put(legacy);
      // 旧版里已经结束、取消的：不再列出，不通知，连同记录删去。
      for (final (id, state) in [('7', 'ended'), ('8', 'cancelled')]) {
        await env.inner.put(AgentTask.fromJson({'id': id, 'name': '旧的$state', 'created': testNow.toIso8601String(), 'state': state}));
        await env.inner.append(id, TaskRunEntry(testNow, run: 1, headline: '已查看', steps: const [], text: ''));
      }
      await env.pass();
      await env.pass();
      expect(env.notices.single.body, contains('已停止运行'));
      expect([for (final t in await env.store.all()) t.id], ['9']);
      expect(await env.store.log('7'), isEmpty);
      expect(env.cancelledFor, unorderedEquals(['7', '8', '9']));
      expect(env.blocks, isEmpty);
      expect(() => AgentTask.fromJson({..._task().toJson(), 'v': 3}), throwsFormatException);
    });
  });

  group('只发提醒的', () {
    AgentTask reminder({List<TaskWake>? wakes}) => AgentTask(
          id: '1',
          name: '交作业',
          created: testNow,
          wakes: wakes ?? const [AtWake(at: Duration(hours: 20), weekdays: [3])],
          reminder: '今晚交数据结构作业',
        );

    test('提前把下一次交给系统，不调模型；响过以后记进任务对话、排下一次', () async {
      final env = _Env()..quiet = false;
      await env.store.put(reminder());
      await env.pass();
      expect(env.blocks, isEmpty);
      expect(env.notices.single.at, DateTime(2026, 12, 2, 20));
      expect(env.notices.single.body, '今晚交数据结构作业');
      await env.pass();
      expect(env.notices, hasLength(1));
      expect(await env.store.log('1'), isEmpty);
      env.now = DateTime(2026, 12, 3, 9);
      await env.pass();
      expect(env.notices.last.at, DateTime(2026, 12, 9, 20));
      expect((await env.store.log('1')).single.at, DateTime(2026, 12, 2, 20));
    });

    test('只一次的响过就结束；上课时推到下课', () async {
      final env = _Env()..classEnd = DateTime(2026, 12, 4, 21, 35);
      await env.store.put(reminder(wakes: [AtWake(at: const Duration(hours: 20), date: DateTime(2026, 12, 4))]));
      await env.pass();
      expect(env.notices.single.at, DateTime(2026, 12, 4, 21, 35));
      env.now = DateTime(2026, 12, 5);
      await env.pass();
      expect((await env.store.get('1'))!.state, TaskState.ended);
      expect(await env.store.log('1'), hasLength(1));
    });

    test('通知设置变了：排过还没到的那一次重新交', () async {
      final env = _Env()..quiet = false;
      await env.store.put(reminder());
      await env.pass();
      env.notices.clear();
      await env.runner().planNotices();
      expect(env.notices.single.at, DateTime(2026, 12, 2, 20));
    });
  });

  group('task_create', () {
    ToolContext context({DateTime? semesterEnd}) => ToolContext(
          data: FakeData(onSemesterEnd: (_) async => semesterEnd),
          refs: RefTable(),
          now: testNow,
          tasks: MemoryTaskStore(),
          words: [_said, UserWords(text: '到本学期末', at: DateTime(2026, 11, 30, 9, 55), question: '到哪天为止？')],
        );

    Map<String, Object?> create({Object? instruction, String? acts = 'undoable', String? until = 'semester_end'}) => {
          'name': '立德研讨室',
          'instruction': instruction ?? [_said.text, '到本学期末'],
          'wake': [
            {'at': '08:00', 'weekday': [2, 3, 4, 5]},
            {'at': '20:00', 'weekday': [2, 3, 4, 5]},
          ],
          'until': ?until,
          'acts': ?acts,
        };

    test('原话逐字摘自用户说过的话，带上说的时刻与回答的问题；写给核对的一句', () async {
      final c = context(semesterEnd: DateTime(2027, 1, 8, 23, 59));
      final step = await const TaskCreateTool().prepare(args(create()), c) as WriteStep;
      expect(step.intent, '建自动任务：『${_said.text}』『到本学期末』，唤醒：每周二至周五 08:00、20:00（固定钟点），'
          '至 2027年1月8日（学期末），后台会：办理原话要办的事，只做能撤销的（预约、报名这类）。后台每一步办理另行核对');
      expect(step.consequence, isNull);
      await step.execute();
      final task = (await c.tasks.all()).single;
      expect(task.instruction[1].question, '到哪天为止？');
      expect(task.instruction[0].at, _said.at);
      expect(task.until, DateTime(2027, 1, 8, 23, 59));
      expect(task.untilSemesterEnd, true);
    });

    test('改写过的原话不收；撤不回的按撤不回确认；没定结束写由 Remi 判断', () async {
      final c = context(semesterEnd: DateTime(2027, 1, 8, 23, 59));
      await expectLater(
        const TaskCreateTool().prepare(args(create(instruction: ['有空研讨室就帮我约'])), c),
        throwsA(isA<ToolArgumentError>()),
      );
      final step = await const TaskCreateTool().prepare(args(create(acts: 'final', until: null)), c) as WriteStep;
      expect(step.consequence, Consequence.irreversible);
      expect(step.intent, contains('结束：由 Remi 判断办完后结束'));
      expect(step.intent, contains('含撤不回的提交'));
    });

    test('准时：写进任务与核对的一句；只用于固定时间、相对课表，提醒不给', () async {
      final c = context();
      final base = create(until: null);
      final step = await const TaskCreateTool().prepare(args({...base, 'exact': true}), c) as WriteStep;
      expect(step.intent, contains('08:00、20:00（固定钟点），准时开始，结束'));
      await step.execute();
      final task = (await c.tasks.all()).single;
      expect(task.exact, true);
      expect(AgentTask.fromJson(task.toJson()).exact, true);
      for (final wrong in [
        {...base, 'exact': true, 'wake': [{'every_hours': 2}]},
        {...base, 'exact': true, 'wake': [{'at': '08:00'}, {'event': 'grade'}]},
        {'name': '交作业', 'reminder': '今晚交', 'exact': true, 'wake': [{'at': '20:00'}]},
      ]) {
        await expectLater(const TaskCreateTool().prepare(args(wrong), c), throwsA(isA<ToolArgumentError>()));
      }
    });

    test('学期末读不到校历：不猜，交回去问用户', () async {
      await expectLater(const TaskCreateTool().prepare(args(create()), context()), throwsA(isA<ToolUnavailable>()));
    });

    test('只发提醒的：不给 acts；与原话只给一个', () async {
      final c = context();
      final step = await const TaskCreateTool().prepare(
          args({
            'name': '交作业',
            'reminder': '今晚交数据结构作业',
            'wake': [
              {'at': '20:00', 'weekday': 3},
            ],
          }),
          c) as WriteStep;
      expect(step.intent, '建提醒：到点通知「今晚交数据结构作业」，时刻：每周三 20:00（固定钟点），结束：由 Remi 判断办完后结束');
      await expectLater(
        const TaskCreateTool().prepare(args({...create(until: null), 'reminder': '交作业'}), c),
        throwsA(isA<ToolArgumentError>()),
      );
      await expectLater(
        const TaskCreateTool().prepare(
            args({
              'name': '交作业',
              'reminder': '今晚交',
              'acts': 'notify',
              'wake': [
                {'at': '20:00'},
              ],
            }),
            c),
        throwsA(isA<ToolArgumentError>()),
      );
    });

    test('相对课表的唤醒写成人话', () async {
      final step = await const TaskCreateTool().prepare(
          args({
            'name': '课前看作业',
            'instruction': [_said.text],
            'wake': [
              {'edge': 'before', 'minutes': 10, 'course': '数据结构'},
            ],
          }),
          context()) as WriteStep;
      expect(step.intent, contains('唤醒：相对课表，「数据结构」上课前 10 分钟（随课表与调课变）'));
    });
  });

  group('task_next、task_done', () {
    late MemoryTaskStore store;
    late ToolContext c;
    setUp(() async {
      store = MemoryTaskStore();
      await store.put(_task());
      c = ToolContext(data: FakeData(), refs: RefTable(), now: testNow, tasks: store, taskId: '1');
    });

    Future<ToolOutput> next(String at, {String reason = '放号后再查周五的研讨室'}) =>
        const TaskNextTool().run(args({'at': at, 'reason': reason}), c);

    test('再定一次替换上一次的，用户定的时间不变', () async {
      await next('2026-11-30 12:00');
      await next('2026-11-30 18:00');
      final task = (await store.get('1'))!;
      expect((task.next!.at, task.next!.reason), (DateTime(2026, 11, 30, 18), '放号后再查周五的研讨室'));
      expect(task.wakes, _task().wakes);
      final read = AgentTask.fromJson(task.toJson());
      expect((read.next!.at, read.next!.reason), (task.next!.at, task.next!.reason));
      expect(TaskRunner.upcoming(task), DateTime(2026, 11, 30, 18));
    });

    test('太近的、晚于结束时间的、写法不对的不收；用户取消了的不能自己定', () async {
      await expectLater(next('2026-11-30 10:10'), throwsA(isA<ToolArgumentError>()));
      await expectLater(next('明天早上'), throwsA(isA<ToolArgumentError>()));
      await expectLater(next('2026-11-30 12:00', reason: ''), throwsA(isA<ToolArgumentError>()));
      await store.put(_task(until: DateTime(2026, 12, 2)));
      await expectLater(next('2026-12-03 08:00'), throwsA(isA<ToolArgumentError>()));
      await store.put(_task().copyWith(state: TaskState.cancelled));
      await expectLater(next('2026-11-30 12:00'), throwsA(isA<ToolUnavailable>()));
    });

    test('已经结束的只多办这一次，原来的时间不恢复', () async {
      await store.put(_task().copyWith(state: TaskState.ended));
      await next('2026-12-05 08:00');
      final task = (await store.get('1'))!;
      expect(task.wakes, isEmpty);
      expect((task.active, task.next!.at), (true, DateTime(2026, 12, 5, 8)));
    });

    test('task_done 连同定好的下一次一起结束；都只在任务对话里能用', () async {
      await next('2026-11-30 12:00');
      await const TaskDoneTool().run(args({'reason': '约成了'}), c);
      final task = (await store.get('1'))!;
      expect((task.state, task.next), (TaskState.ended, null));
      c = ToolContext(data: FakeData(), refs: RefTable(), now: testNow, tasks: store);
      await expectLater(next('2026-11-30 12:00'), throwsA(isA<ToolUnavailable>()));
      await expectLater(const TaskDoneTool().run(args(const {}), c), throwsA(isA<ToolUnavailable>()));
    });
  });

  group('task_update', () {
    late MemoryTaskStore store;
    final later = UserWords(text: '改成每天晚上九点，只要德馨楼的', at: DateTime(2026, 11, 30, 9, 58));
    ToolContext context({String? taskId}) =>
        ToolContext(data: FakeData(), refs: RefTable(), now: testNow, tasks: store, taskId: taskId, words: [_said, later]);

    setUp(() async {
      store = MemoryTaskStore();
      await store.put(_task(until: DateTime(2027, 1, 8, 23, 59)));
    });

    test('在原来的任务上改：新要求接在原话后面，新时间从现在算起，没传的不动', () async {
      final c = context();
      final id = c.refs.put('tk', '1', (await store.get('1'))!);
      final step = await const TaskUpdateTool().prepare(
          args({
            'task': id,
            'instruction': [later.text],
            'wake': [
              {'at': '21:00'},
            ],
          }),
          c) as WriteStep;
      expect(step.intent, contains('修改任务「立德研讨室」'));
      expect(step.intent, contains(later.text));
      expect(step.intent, contains('21:00'));
      expect(step.consequence, isNull);
      await step.execute();
      final task = (await store.all()).single;
      expect(task.id, '1');
      expect([for (final w in task.instruction) w.text], [_said.text, later.text]);
      expect((task.name, task.until, task.acts), ('立德研讨室', DateTime(2027, 1, 8, 23, 59), TaskActs.reversible));
      expect(TaskRunner.upcoming(task), DateTime(2026, 11, 30, 21));
    });

    test('在任务自己的对话中不用给编号；已经结束的，定了新时间重新开始', () async {
      await store.put(_task().copyWith(state: TaskState.ended));
      final step = await const TaskUpdateTool().prepare(
          args({
            'wake': [
              {'at': '21:00'},
            ],
          }),
          context(taskId: '1')) as WriteStep;
      await step.execute();
      expect((await store.get('1'))!.active, true);
    });

    test('改写过的原话、什么都没改、没给编号的不收；会做撤不回的事的按撤不回核对', () async {
      final c = context(taskId: '1');
      Future<Prepared> prepare(Map<String, Object?> a, [ToolContext? at]) => const TaskUpdateTool().prepare(args(a), at ?? c);
      await expectLater(prepare({'instruction': ['只看德馨']}), throwsA(isA<ToolArgumentError>()));
      await expectLater(prepare(const {}), throwsA(isA<ToolArgumentError>()));
      await expectLater(prepare({'name': 'x'}, context()), throwsA(isA<ToolArgumentError>()));
      await expectLater(prepare({'reminder': '今晚交'}), throwsA(isA<ToolArgumentError>()));
      await store.put(_task(acts: TaskActs.irreversible));
      expect((await prepare({'instruction': [later.text]}) as WriteStep).consequence, Consequence.irreversible);
      expect((await prepare({'name': 'x'}) as WriteStep).consequence, isNull);
    });

    test('只发提醒的改时间：排给系统的旧通知撤掉，按新时间重新排', () async {
      final env = _Env()..quiet = false;
      await env.store.put(AgentTask(
          id: '1', name: '交作业', created: testNow, wakes: const [AtWake(at: Duration(hours: 20))], reminder: '今晚交作业'));
      await env.pass();
      final c = ToolContext(data: FakeData(), refs: RefTable(), now: testNow, tasks: env.store, taskId: '1');
      final step = await const TaskUpdateTool().prepare(
          args({
            'reminder': '今晚交两份作业',
            'wake': [
              {'at': '18:00'},
            ],
          }),
          c) as WriteStep;
      await step.execute();
      expect(env.cancelledFor, ['1']);
      env.notices.clear();
      await env.pass();
      expect((env.notices.single.at, env.notices.single.body), (DateTime(2026, 11, 30, 18), '今晚交两份作业'));
    });
  });

  group('自己定的下一次', () {
    test('到点办一次，消息里写当时的原因；用过就清掉，用户定的时间照旧', () async {
      final env = _Env();
      await env.store.put(_task().copyWith(next: TaskNext(DateTime(2026, 11, 30, 18), '放号后再查周五的研讨室')));
      await env.pass();
      expect(env.blocks, isEmpty);
      expect(env.wakes.last, DateTime(2026, 11, 30, 18));
      env.now = DateTime(2026, 11, 30, 18);
      await env.pass();
      expect(env.blocks.single, contains('你上次定的，放号后再查周五的研讨室'));
      final task = (await env.store.get('1'))!;
      expect((task.next, task.active), (null, true));
      expect(env.wakes.last, _firstWake);
    });

    test('没有别的时间的，办完就结束；途中又定了一次的接着等', () async {
      final env = _Env()..now = DateTime(2026, 12, 5, 8);
      final task = AgentTask(id: '1', name: '讲座', created: testNow, wakes: const [], instruction: [_said])
          .copyWith(state: TaskState.active, next: TaskNext(DateTime(2026, 12, 5, 8), '看看有没有新的'));
      await env.store.put(task);
      final again = TaskNext(DateTime(2026, 12, 6, 8), '再看一次');
      env.agent = (task, _) async {
        final now = (await env.store.get('1'))!;
        if (env.blocks.length == 1) await env.store.put(now.copyWith(next: again));
        return const TaskRunResult(text: '', steps: [], cards: [], acted: 0);
      };
      await env.pass();
      expect((await env.store.get('1'))!.next?.at, again.at);
      env.now = again.at;
      await env.pass();
      await env.pass();
      expect(env.blocks, hasLength(2));
      final ended = (await env.store.get('1'))!;
      expect((ended.active, ended.next), (false, null));
    });

    test('当天额度用完：挪到第二天，不丢', () async {
      final env = _Env(budget: 0)..now = DateTime(2026, 11, 30, 18);
      await env.store.put(_task().copyWith(next: TaskNext(DateTime(2026, 11, 30, 18), '再查一次')));
      await env.pass();
      expect(env.blocks, isEmpty);
      expect((await env.store.get('1'))!.next!.at, DateTime(2026, 12));
    });
  });

  group('任务对话的授权', () {
    WriteStep step(String intent, {bool needsUser = false}) => WriteStep(
          intent: intent,
          execute: () async => const ToolOutput(data: null),
          card: (_) => const ToolOutput(data: null),
          needsUser: needsUser,
        );

    test('核对记录：原话（回答的连同问题）、用户在任务对话里补的话、最近 30 步已办理', () {
      final log = <TaskLogEntry>[
        for (var i = 0; i < 32; i++) TaskDoneEntry(testNow, '预约第 $i 次'),
        TaskAskEntry(DateTime(2026, 12, 1, 9), question: '以后也可以约 309', answer: '好的'),
      ];
      final text = taskCheckRecord(
        AgentTask(id: '1', name: 'x', created: testNow, wakes: _task().wakes, instruction: [
          _said,
          UserWords(text: '到本学期末', at: DateTime(2026, 11, 30, 9, 55), question: '到哪天为止？'),
        ]),
        log,
      ).text;
      expect(text, contains(_said.text));
      expect(text, contains('【助手的提问，仅用来读懂下一条回答】到哪天为止？'));
      expect(text, contains('以后也可以约 309'));
      expect(text, isNot(contains('预约第 1 次')));
      expect(text, contains('预约第 2 次'));
      expect(text, contains('预约第 31 次'));
    });

    test('按「办理」确认过的那一步：一字不差放行一次（每次确认档也是）；变了的再做卡；用了就作废', () async {
      final auth = testAuthSession(MemoryAuthStore(const AuthSettings(mode: AuthMode.ask)));
      const intent = '预约 立德公寓 310，2026-12-04（周五）19:00-21:00';
      auth.confirmOnce(tool: 'space_book', intent: intent);
      expect(await auth.decide(tool: 'space_book', consequence: Consequence.reversible, step: step(intent)),
          isA<Allowed>().having((a) => a.confirmed, 'confirmed', true));
      expect(await auth.decide(tool: 'space_book', consequence: Consequence.reversible, step: step(intent)),
          isA<ToCard>().having((c) => c.reason, 'reason', CardReason.mode));
      auth.confirmOnce(tool: 'space_book', intent: intent);
      expect(await auth.decide(tool: 'space_book', consequence: Consequence.reversible, step: step('预约 立德公寓 309，2026-12-04（周五）19:00-21:00')),
          isA<ToCard>().having((c) => c.reason, 'reason', CardReason.changed).having((c) => c.detail, 'detail', intent));
      // 别的工具不认这次确认；本身要用户看过的照样做卡。
      auth.confirmOnce(tool: 'space_book', intent: intent);
      expect(await auth.decide(tool: 'hall_submit', consequence: Consequence.irreversible, step: step(intent)), isA<ToCard>());
      expect(await auth.decide(tool: 'space_book', consequence: Consequence.reversible, step: step(intent, needsUser: true)),
          isA<ToCard>().having((c) => c.reason, 'reason', CardReason.needsUser));
      auth
        ..confirmOnce(tool: 'space_book', intent: intent)
        ..clearConfirmed();
      expect(await auth.decide(tool: 'space_book', consequence: Consequence.reversible, step: step(intent)), isA<ToCard>());
    });

    test('办成一步立刻交出去（后台记进任务记录）', () {
      final done = <String>[];
      final auth = AuthSession(
        store: MemoryAuthStore(const AuthSettings(mode: AuthMode.all)),
        connect: (_) => const NoCheckModel(),
        defaultModel: () => 'test-model',
        now: () => testNow,
        onExecuted: done.add,
      );
      auth.executed('预约 立德公寓 310');
      expect(done, ['预约 立德公寓 310']);
    });
  });

  test('只读记录末尾：从最后一条满足的起，跨过几块也不丢字', () async {
    final dir = Directory.systemTemp.createTempSync('tail');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = FileTaskStore(dir);
    await store.put(_task());
    TaskRunEntry run(int n, String text) =>
        TaskRunEntry(DateTime(2026, 12, 2, n), run: n, headline: '', steps: const [], text: text);
    await store.append('1', run(1, '第一次'));
    await store.append('1', run(2, '研讨室' * 30000));
    await store.append('1', TaskReviewedEntry(DateTime(2026, 12, 2, 3)));
    final last = await store.tail('1', (e) => e is TaskRunEntry);
    expect((last.length, (last.first as TaskRunEntry).run), (2, 2));
    expect((last.first as TaskRunEntry).text, '研讨室' * 30000);
    expect(await store.tail('1', (_) => false), hasLength(3));
    expect(await store.tail('没有', (_) => true), isEmpty);
  });

  test('没有办成的那次说过的话，下次带上；已经进了对话的不重复', () {
    UserWords words(String text) => UserWords(text: text, at: DateTime(2026, 12, 2, 9));
    TaskRunEntry run(int n, TaskRunEnd end, String said) =>
        TaskRunEntry(DateTime(2026, 12, 2, n), run: n, headline: '', steps: const [], text: '', end: end, said: words(said));
    final log = [run(1, TaskRunEnd.failed, '早的'), run(2, TaskRunEnd.done, '办好的'), run(3, TaskRunEnd.failed, '周五'), run(4, TaskRunEnd.failed, '六个人')];
    expect([for (final e in unheardWords(log)) e.said!.text], ['周五', '六个人']);
    final heard = [log[2], TaskMessagesEntry(DateTime(2026, 12, 2, 4), [ChatMessage.user('六个人')]), log[3]];
    expect(unheardWords(heard), isEmpty);
  });

  group('任务对话的卡片', () {
    test('待确认卡：按「办理」交给办它的 Agent，记下结局、待确认少一项', () async {
      final store = MemoryTaskStore();
      await store.put(_task().copyWith(pending: 1));
      final card = await rebuildCard(_confirm('预约 立德公寓 310'),
          task: _task(), of: _firstWake, index: 0, store: store, context: contextWith(FakeData()), outcome: null, l10n: _l10n);
      final confirm = (card as TaskConfirmCard).confirm;
      final sent = <String>[];
      confirm.press((c) => sent.add(c.intent));
      expect(sent, ['预约 立德公寓 310']);
      expect(confirm.state, TaskConfirmState.pressed);
      await pumpEventQueue();
      expect((await store.get('1'))!.pending, 0);
      expect((await store.log('1')).single, isA<TaskCardEntry>().having((e) => e.outcome, 'outcome', CardOutcome.done));
    });

    test('处理过的重开时停在当时的状态', () async {
      final card = await rebuildCard(_confirm('x'),
          task: _task(), of: _firstWake, index: 0, store: MemoryTaskStore(), context: contextWith(FakeData()), outcome: CardOutcome.declined, l10n: _l10n);
      expect((card as TaskConfirmCard).confirm.state, TaskConfirmState.declined);
    });

    test('后台约下的：撤销时按预约号取消那一条，记下结局；重开时显示已撤销', () async {
      final store = MemoryTaskStore();
      final cancelled = <String>[];
      final reservation = Reservation(
          site: librarySite, id: 'n1', roomName: '310', date: DateTime(2026, 12, 4), from: const Duration(hours: 19), to: const Duration(hours: 21), status: 0, statusText: '', signText: '');
      final data = FakeData(reservationList: () async => [reservation], onCancelReservation: (r) async => cancelled.add(r.id));
      final card = await rebuildCard(_booked,
          task: _task(), of: _firstWake, index: 0, store: store, context: contextWith(data), outcome: null, l10n: _l10n);
      final result = (card as ActionResultCard).result;
      await result.undo!();
      expect(cancelled, ['n1']);
      expect((await store.log('1')).single, isA<TaskCardEntry>().having((e) => e.outcome, 'outcome', CardOutcome.undone));
      final again = await rebuildCard(_booked,
          task: _task(), of: _firstWake, index: 0, store: store, context: contextWith(data), outcome: CardOutcome.undone, l10n: _l10n);
      expect((again as ActionResultCard).result.state, ActionResultState.undone);
    });

    test('只由记录重建的卡放出来就是错', () {
      expect(() => TaskConfirmCard(TaskConfirm(tool: 't', intent: 'i', title: 't', lines: const [])).taskRecord('t'), throwsStateError);
    });
  });

  test('存取：任务与记录写进盘再读出来一样；发给模型的历史从压缩处算起', () async {
    final dir = await Directory.systemTemp.createTemp('tasks');
    addTearDown(() => dir.delete(recursive: true));
    final store = FileTaskStore(dir);
    final task = _task(until: DateTime(2027, 1, 8, 23, 59), note: '已看过').copyWith(scheduled: DateTime(2026, 12, 2, 20));
    await store.put(task);
    expect(jsonEncode((await store.get('1'))!.toJson()), jsonEncode(task.toJson()));
    final entries = <TaskLogEntry>[
      TaskMessagesEntry(testNow, [ChatMessage.user('<task_run>…</task_run>'), ChatMessage.assistant('已约下', reasoning: '想了想')]),
      TaskDoneEntry(testNow, '预约 立德公寓 310'),
      TaskCompactedEntry(testNow, [ChatMessage.user('摘要')]),
      TaskMessagesEntry(testNow, [ChatMessage.user('第二次')]),
      TaskRunEntry(_firstWake, run: 1, headline: '已办理', steps: const [(text: '预约空间', denied: null)], text: '已约下', cards: [_booked, _confirm('x')]),
      TaskCardEntry(testNow, of: _firstWake, index: 1, outcome: CardOutcome.declined),
    ];
    for (final e in entries) {
      await store.append('1', e);
    }
    final log = await store.log('1');
    expect([for (final e in log) jsonEncode(e.toJson())], [for (final e in entries) jsonEncode(e.toJson())]);
    expect([for (final m in taskHistory(log)) m.content], ['摘要', '第二次']);
    expect(taskHistory(log.take(1).toList())[1].reasoning, '想了想');
    expect(() => TaskLogEntry.fromJson({...entries.first.toJson(), 'v': 1}), throwsFormatException);
  });

  group('按新记录叫醒', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('task-events'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('建任务以后的新流水、满足筛选的才叫醒；读过的不再叫醒', () async {
      var clock = testNow.subtract(const Duration(hours: 1));
      final log = EventLog(() async => tmp, now: () => clock);
      final env = _Env()..events = log;
      EventDraft trade(String key, int amount) =>
          (key: key, at: clock, data: {'merchant': '东区食堂', 'kind': '持卡人消费', 'amount': amount});
      await log.add(EventKinds.cardTrade, const []);
      await log.add(EventKinds.cardTrade, [trade('before', -9000)]);
      await env.store.put(AgentTask(
        id: '7',
        name: '大额消费',
        created: testNow,
        wakes: const [EventWake(event: EventKinds.cardTrade, filter: {'amount': {'max': -5000}})],
        instruction: [UserWords(text: '每笔超过50元的消费告诉我', at: testNow)],
        acts: TaskActs.notify,
      ));
      clock = testNow.add(const Duration(hours: 1));
      await log.add(EventKinds.cardTrade, [trade('big', -6000), trade('small', -100)]);
      await env.pass();
      expect(env.blocks, hasLength(1));
      expect(env.blocks.single, contains('有新的校园卡流水'));
      expect(env.blocks.single, contains('-6000'));
      expect(env.blocks.single, isNot(contains('-9000')));
      expect(env.blocks.single, isNot(contains('-100,')));
      final saved = await env.store.get('7');
      expect((saved!.wakes.single as EventWake).after, 3);
      await env.pass();
      expect(env.blocks, hasLength(1));
      // 别的类别有新记录不叫醒它。
      await env.pass();
      expect(env.blocks, hasLength(1));
      expect(describeWakes(saved.wakes), contains('有新的校园卡流水时'));
    });
  });
}
