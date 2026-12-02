import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tasks/scope_match.dart';
import 'package:rucgo/agent/tasks/task.dart';
import 'package:rucgo/agent/tasks/task_chat.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_runner.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/tasks.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/auth/topology.dart' show undergraduateSystem;
import 'package:rucgo/net/http_client.dart' show SessionExpired;
import 'package:rucgo/state/evaluation.dart' show EvaluationRound;
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/systems/portal/identity.dart';

import 'fake_data.dart';

final _day = DateTime(2026, 12, 1);

Venue _venue(String name, int order) => Venue(
      site: librarySite,
      id: 'v$order',
      name: name,
      floors: 4,
      opensAt: const Duration(hours: 8),
      closesAt: const Duration(hours: 22),
      order: order,
      campusId: '',
    );

final _mingde = _venue('明德楼', 0);
final _gongjiao = _venue('公共教学楼', 1);

Room _room(Venue venue, String name, {List<({Duration from, Duration to})> blocked = const []}) => Room(
      type: RoomType(venue: venue, id: 't${venue.order}', name: '研讨间', order: 0),
      id: 'r-$name',
      name: name,
      address: '',
      floor: '3',
      capacity: 6,
      policy: const BookPolicy(minDuration: Duration(minutes: 30), maxDuration: Duration(hours: 4), minUsers: 1, maxUsers: 6, openDays: 3),
      availability: DayAvailability(
        date: _day,
        opensAt: const Duration(hours: 8),
        closesAt: const Duration(hours: 22),
        slice: const Duration(minutes: 30),
        blocked: blocked,
      ),
    );

/// 整天都被占着，只留 [free]。
List<({Duration from, Duration to})> _onlyFree(Duration from, Duration to) => [
      (from: const Duration(hours: 8), to: from),
      (from: to, to: const Duration(hours: 22)),
    ];

final _busy = [(from: const Duration(hours: 8), to: const Duration(hours: 22))];

/// 一套可预约空间的假数据：两栋楼各一间，[rooms] 决定这一次查到的样子。
class _Spaces {
  List<Room> mingde = [_room(_mingde, '305', blocked: _busy)];
  List<Room> gongjiao = [_room(_gongjiao, '1203', blocked: _busy)];
  List<Reservation> records = [];
  final booked = <String>[];
  final cancelled = <String>[];
  Object? failSearch;
  Object? failRecords;

  FakeData data() => FakeData(
        level: () async => StudyLevel.undergraduate,
        reservationList: () async {
          if (failRecords case final Object e) throw e;
          return records;
        },
        catalog: () async {
          if (failSearch case final Object e) throw e;
          return SpaceCatalog(campuses: [CampusGroup(name: '中关村校区', venues: [_mingde, _gongjiao])], failures: const {});
        },
        onRoomTypes: (v) async => [RoomType(venue: v, id: 't${v.order}', name: '研讨间', order: 0)],
        onOpenDates: (_) async => [_day.subtract(const Duration(days: 1)), _day],
        onRooms: (type, _) async => type.venue == _mingde ? mingde : gongjiao,
        resources: () async => const [],
        orders: () async => const [],
        onSchedule: (_, _) async => const [],
        onUseTypes: (_) async => const [UseType(id: 'u1', name: '学习讨论', order: 0)],
        onExtraFields: (_) async => const [],
        onRoomForm: (_) async => (useTypes: const [UseType(id: 'u1', name: '学习讨论', order: 0)], extraFields: const <ExtraField>[]),
        onBookingUser: (site, n) async => BookingUser(username: n, fullName: '同学', id: 'id-$n'),
        onBookRoom: (room, d, from, to, _, _, _) async {
          booked.add('${room.name} ${from.inHours}-${to.inHours}');
          records = [
            ...records,
            Reservation(site: librarySite, id: 'n${booked.length}', roomName: room.name, date: d, from: from, to: to, status: 0, statusText: '', signText: ''),
          ];
        },
        onCancelReservation: (r) async {
          cancelled.add(r.id);
          records = [for (final x in records) if (x.id != r.id) x];
        },
      );
}

class _Budget implements TaskBudget {
  _Budget(this.left);

  int left;

  @override
  Future<bool> available(DateTime now) async => left > 0;

  @override
  Future<void> spend(DateTime now) async => left--;
}

/// 跑任务的环境：通知、模型调用都记下来。
class _Env {
  _Env(this.spaces, {int budget = 20, this.classEnd}) : budget = _Budget(budget);

  final _Spaces spaces;
  final _Budget budget;
  final store = MemoryTaskStore();
  final notices = <TaskNotice>[];
  final reviews = <String>[];
  DateTime? classEnd;
  bool quiet = true;
  String? reviewAnswer = '值得一说。';

  late final l10n = lookupL10n(const Locale('zh'));

  TaskRunner runner() => TaskRunner(TaskEnv(
        store: store,
        context: () => contextWith(spaces.data()),
        campusSearch: () => throw StateError('不该用到 campus_search'),
        notify: (n) async => notices.add(n),
        budget: budget,
        review: (task, note) async {
          reviews.add(note);
          return reviewAnswer;
        },
        now: () => testNow,
        l10n: l10n,
        classEnd: (_) async => classEnd,
        quietInClass: () => quiet,
      ));
}

const _check = TaskCheck(tool: 'space_search', args: {'date': '2026-12-01', 'from': '14:00', 'to': '17:00'});

BookScope _scope({int uses = 1}) => BookScope(
      places: const ['明德楼'],
      dates: [_day],
      from: const Duration(hours: 14),
      to: const Duration(hours: 17),
      minutes: 120,
      participants: const [],
      purpose: '学习讨论',
      uses: uses,
    );

AgentTask _task({TaskAction action = TaskAction.auto, BookScope? scope, List<String> baseline = const [], DateTime? until}) => AgentTask(
      id: '1',
      name: '明德楼研讨室空位预约',
      created: testNow,
      action: action,
      check: _check,
      scope: action == TaskAction.auto ? scope ?? _scope() : null,
      until: until ?? _day.add(const Duration(hours: 14)),
      usesLeft: action == TaskAction.auto ? (scope ?? _scope()).uses : 0,
      baseline: baseline,
    );

SpaceCandidate _candidate({String building = '明德楼', DateTime? date, List<(Duration, Duration)>? free}) => SpaceCandidate(
      ref: 'sp1',
      place: '$building · 305',
      building: building,
      date: date ?? _day,
      free: free ?? const [(Duration(hours: 14), Duration(hours: 17))],
    );

void main() {
  group('比对授权范围', () {
    test('楼、日子、时段都对得上：在范围内，从时间窗开头约够时长', () {
      final m = matchBooking(_scope(), _candidate());
      expect(m, isA<InScope>());
      expect((m as InScope).from, const Duration(hours: 14));
      expect(m.to, const Duration(hours: 16));
    });

    test('空出来的晚于时间窗开头：从空出来的那一刻起约', () {
      final m = matchBooking(_scope(), _candidate(free: const [(Duration(hours: 15), Duration(hours: 18))]));
      expect(((m as InScope).from, m.to), (const Duration(hours: 15), const Duration(hours: 17)));
    });

    test('楼不在范围里：超出授权，原因写明限定的楼与实际的楼', () {
      final m = matchBooking(_scope(), _candidate(building: '公共教学楼'));
      expect(m, isA<OutOfScope>());
      expect((m as OutOfScope).field, '地点');
      expect(m.reason, '任务限定明德楼，该空间位于公共教学楼');
    });

    test('日子不在范围里、凑不出够长的一段：与任务无关', () {
      expect(matchBooking(_scope(), _candidate(date: DateTime(2026, 12, 2))), isA<NotRelevant>());
      expect(matchBooking(_scope(), _candidate(free: const [(Duration(hours: 14), Duration(hours: 15, minutes: 30))])), isA<NotRelevant>());
      expect(matchBooking(_scope(), _candidate(free: const [(Duration(hours: 16), Duration(hours: 20))])), isA<NotRelevant>());
      // 时段不对时，就算楼也不对，也不算超出授权：不该为别的时段打扰用户。
      expect(matchBooking(_scope(), _candidate(building: '公共教学楼', date: DateTime(2026, 12, 2))), isA<NotRelevant>());
    });

    test('活动：名称不含关键字无关；类别不同超出授权', () {
      const scope = JoinScope(keyword: '讲座', kindName: '学术', uses: 1);
      ActivityCandidate a(String name, String? kind) => ActivityCandidate(ref: 'ac1', name: name, begin: _day, kindName: kind);
      expect(matchJoin(scope, a('篮球赛', '体育')), isA<NotRelevant>());
      expect(matchJoin(scope, a('人工智能讲座', '学术')), isA<InScope>());
      expect((matchJoin(scope, a('读书讲座', '文化')) as OutOfScope).reason, '任务限定学术类活动，该活动属于文化');
    });
  });

  group('后台跑任务', () {
    test('没有新出现的：不通知、不调模型、不扣额度', () async {
      final spaces = _Spaces();
      final env = _Env(spaces);
      await env.store.put(_task(action: TaskAction.review));
      await env.runner().run('1');
      expect(env.notices, isEmpty);
      expect(env.reviews, isEmpty);
      expect(env.budget.left, 20);
      expect((await env.store.get('1'))!.lastCheck, testNow);
    });

    test('仅通知：新空出来的直接通知，同一处下次不再说', () async {
      final spaces = _Spaces()..mingde = [_room(_mingde, '305', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final env = _Env(spaces);
      await env.store.put(_task(action: TaskAction.notify));
      await env.runner().run('1');
      expect(env.notices.single.body, contains('305'));
      expect(env.reviews, isEmpty);
      await env.runner().run('1');
      expect(env.notices, hasLength(1));
    });

    test('由助手查看：额度用完这次不看也不记为说过；有额度才调模型', () async {
      final spaces = _Spaces()..mingde = [_room(_mingde, '305', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final env = _Env(spaces, budget: 0);
      await env.store.put(_task(action: TaskAction.review));
      await env.runner().run('1');
      expect(env.reviews, isEmpty);
      expect(env.notices, isEmpty);
      expect((await env.store.get('1'))!.surfaced, isEmpty);

      env.budget.left = 1;
      await env.runner().run('1');
      expect(env.reviews.single, startsWith('<task_run>\n任务：明德楼研讨室空位预约\n'));
      expect(env.notices.single.body, '值得一说。');
      expect(env.budget.left, 0);
    });

    test('由助手查看说不值得：不通知，下次不再看同一处', () async {
      final spaces = _Spaces()..mingde = [_room(_mingde, '305', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final env = _Env(spaces)..reviewAnswer = null;
      await env.store.put(_task(action: TaskAction.review));
      await env.runner().run('1');
      await env.runner().run('1');
      expect(env.reviews, hasLength(1));
      expect(env.notices, isEmpty);
    });

    test('自动预约：范围内的约下，次数用完任务结束，通知带撤销；撤销后次数退回、任务继续', () async {
      final spaces = _Spaces()..mingde = [_room(_mingde, '305', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final env = _Env(spaces);
      await env.store.put(_task());
      await env.runner().run('1');
      expect(spaces.booked, ['305 14-16']);
      final task = (await env.store.get('1'))!;
      expect(task.usesLeft, 0);
      expect(task.state, TaskState.ended);
      expect(env.notices.single.undoable, true);
      // 原型：标题写结果，正文写时间与人数。
      expect(env.notices.single.title, '已预约明德楼 · 305');
      expect(env.notices.single.body, endsWith(' 14:00–16:00 · 1 人'));

      final run = (await env.store.log('1')).single as TaskRunEntry;
      expect(run.card, isA<BookedRecord>());
      expect(jsonDecode(jsonEncode(run.toJson())), run.toJson());
      final card = rebuildCard(run, task: task, store: env.store, context: contextWith(spaces.data()), outcome: null) as ActionResultCard;
      await card.result.undo!();
      expect(spaces.cancelled, ['n1']);
      final after = (await env.store.get('1'))!;
      expect(after.usesLeft, 1);
      expect(after.state, TaskState.active);
      // 撤销的那一处不再算办过；同一处同一段还空着时会再约。
      expect(after.attempts.single.undone, true);
    });

    test('超出授权：别的楼空出来不约，做成待确认卡，原范围继续检查', () async {
      final spaces = _Spaces()..gongjiao = [_room(_gongjiao, '1203', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final env = _Env(spaces);
      await env.store.put(_task());
      await env.runner().run('1');
      expect(spaces.booked, isEmpty);
      final task = (await env.store.get('1'))!;
      expect(task.pending, 1);
      expect(task.usesLeft, 1);
      expect(task.state, TaskState.active);
      final run = (await env.store.log('1')).single as TaskRunEntry;
      expect(run.ok, false);
      expect(run.steps.map((s) => s.denied).nonNulls, ['任务限定明德楼，该空间位于公共教学楼']);
      expect(env.notices.single.undoable, false);

      // 待确认卡上按「预约」：现查现约，待确认的少一项；授权关的「始终允许」范围来自这一处。
      final record = run.card as PendingRecord;
      expect(record.allow, isNotNull);
      final card = rebuildCard(run, task: task, store: env.store, context: contextWith(spaces.data()), outcome: null) as PendingActionCard;
      await card.action.run();
      expect(spaces.booked, ['1203 14-16']);
      expect((await env.store.get('1'))!.pending, 0);
    });

    test('全局「始终允许」规则不放宽后台：别的楼照样转待确认', () async {
      final spaces = _Spaces()..gongjiao = [_room(_gongjiao, '1203', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      // 先拿到这一处的「始终允许」范围，记成全局规则。
      final probe = _Env(spaces);
      await probe.store.put(_task());
      await probe.runner().run('1');
      final allow = ((await probe.store.log('1')).single as TaskRunEntry).card! as PendingRecord;
      final auth = MemoryAuthStore(AuthSettings(mode: AuthMode.all, rules: [AllowRule(scope: allow.allow!, added: testNow)]));

      final env = _Env(spaces);
      await env.store.put(_task());
      await TaskRunner(TaskEnv(
        store: env.store,
        context: () => contextWith(spaces.data(), auth: auth),
        campusSearch: () => throw StateError('不该用到'),
        notify: (n) async => env.notices.add(n),
        budget: env.budget,
        review: (_, _) => throw StateError('不该调模型'),
        now: () => testNow,
        l10n: env.l10n,
        classEnd: (_) async => null,
        quietInClass: () => false,
      )).run('1');
      expect(spaces.booked, isEmpty);
      expect((await env.store.get('1'))!.pending, 1);
    });

    test('连续三次没查成：只通知一次；查成一次后重新计数', () async {
      final spaces = _Spaces()..failSearch = StateError('网关超时');
      final env = _Env(spaces);
      await env.store.put(_task(action: TaskAction.notify));
      for (var i = 0; i < 5; i++) {
        await env.runner().run('1');
      }
      expect(env.notices, hasLength(1));
      expect(env.notices.single.body, contains('连续 3 次'));
      expect((await env.store.get('1'))!.failures, 5);
      spaces.failSearch = null;
      await env.runner().run('1');
      expect((await env.store.get('1'))!.failures, 0);
      expect(spaces.booked, isEmpty);
    });

    test('上课期间：通知推迟到下课，自动预约照办', () async {
      final spaces = _Spaces()..mingde = [_room(_mingde, '305', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final end = DateTime(2026, 11, 30, 11, 35);
      final env = _Env(spaces, classEnd: end);
      await env.store.put(_task());
      await env.runner().run('1');
      expect(spaces.booked, hasLength(1));
      expect(env.notices.single.at, end);

      env.quiet = false;
      await env.store.put(_task(action: TaskAction.notify).copyWith(surfaced: const []));
      spaces.mingde = [_room(_mingde, '306', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      await env.runner().run('1');
      expect(env.notices.last.at, isNull);
    });

    test('过了结束时刻：任务结束，不再检查；自动办理还没办成的告诉一声', () async {
      final spaces = _Spaces()..failSearch = StateError('不该查');
      final env = _Env(spaces);
      await env.store.put(_task(until: testNow));
      await env.runner().run('1');
      expect((await env.store.get('1'))!.state, TaskState.ended);
      expect(env.notices.single.body, '任务已到结束时间，没有办成，已停止检查。');

      final quiet = _Env(spaces);
      await quiet.store.put(_task(action: TaskAction.notify, until: testNow));
      await quiet.runner().run('1');
      expect((await quiet.store.get('1'))!.state, TaskState.ended);
      expect(quiet.notices, isEmpty);
    });

    test('撤销后同一处同一段还空着：不再约它', () async {
      final spaces = _Spaces()..mingde = [_room(_mingde, '305', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final env = _Env(spaces);
      await env.store.put(_task());
      await env.runner().run('1');
      final task = (await env.store.get('1'))!;
      final run = (await env.store.log('1')).single as TaskRunEntry;
      final card = rebuildCard(run, task: task, store: env.store, context: contextWith(spaces.data()), outcome: null) as ActionResultCard;
      await card.result.undo!();
      await env.runner().run('1');
      expect(spaces.booked, hasLength(1));
      // 撤销记进记录：重开任务对话时卡片照撤销过的样子重建。
      final outcome = (await env.store.log('1')).whereType<TaskCardEntry>().single;
      expect((outcome.of, outcome.outcome), (run.at, CardOutcome.undone));
      final rebuilt = rebuildCard(run, task: task, store: env.store, context: contextWith(spaces.data()), outcome: outcome.outcome) as ActionResultCard;
      expect(rebuilt.result.canUndo, false);
    });

    test('待确认卡按「暂不预约」：待确认的少一项，记下结局', () async {
      final spaces = _Spaces()..gongjiao = [_room(_gongjiao, '1203', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final env = _Env(spaces);
      await env.store.put(_task());
      await env.runner().run('1');
      final run = (await env.store.log('1')).single as TaskRunEntry;
      final card = rebuildCard(run, task: (await env.store.get('1'))!, store: env.store, context: contextWith(spaces.data()), outcome: null)
          as PendingActionCard;
      card.action.decline();
      await pumpEventQueue();
      expect((await env.store.get('1'))!.pending, 0);
      expect((await env.store.log('1')).whereType<TaskCardEntry>().single.outcome, CardOutcome.declined);
    });

    test('核对上次的预约时登录态没了：往上抛给这一遍的调用方，不算任务失败，也不约新的', () async {
      final spaces = _Spaces()
        ..mingde = [_room(_mingde, '305', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))]
        ..failRecords = SessionExpired(undergraduateSystem, undergraduateSystem.probe, undergraduateSystem.probe);
      final env = _Env(spaces);
      await env.store.put(_task().copyWith(attempts: [TaskAttempt(key: 'space:x', at: testNow)]));
      await expectLater(env.runner().run('1'), throwsA(isA<SessionExpired>()));
      expect((await env.store.get('1'))!.failures, 0);
    });

    test('上次约到一半进程没了：按预约记录核对，约上了算办成，不重约', () async {
      final spaces = _Spaces()
        ..mingde = [_room(_mingde, '305', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))]
        ..records = [Reservation(site: librarySite, id: 'x', roomName: '305', date: _day, from: const Duration(hours: 14), to: const Duration(hours: 16), status: 0, statusText: '', signText: '')];
      final env = _Env(spaces);
      final key = _candidate().key;
      await env.store.put(_task().copyWith(usesLeft: 0, attempts: [TaskAttempt(key: key, at: testNow)]));
      await env.runner().run('1');
      expect(spaces.booked, isEmpty);
      expect((await env.store.get('1'))!.attempts.single.done, true);
    });
  });

  group('定时任务', () {
    test('到点只通知：提前排好那一刻的通知，排过的不重排', () async {
      final env = _Env(_Spaces());
      await env.store.put(AgentTask(
        id: '1',
        name: '调课检查',
        created: testNow,
        action: TaskAction.notify,
        schedule: const TaskSchedule(at: Duration(hours: 8), weekday: 1),
        message: '看看有没有调课',
      ));
      await env.runner().run('1');
      await env.runner().run('1');
      expect(env.notices.single.at, DateTime(2026, 12, 7, 8));
      expect(env.notices.single.body, '看看有没有调课');
    });

    EvaluationCourse course(String id, String name, {bool saved = true}) =>
        EvaluationCourse({'ids': id, 'kc_name': name, 'teacher_name': '', 'sfsavecode': saved ? '1' : '0', 'sfsubmitcode': '0'});
    final batch = EvaluationBatch({'id': 'b1', 'pjpc_name': '2026-2027学年秋季学期期末评教', 'kssj': '2026-11-20 00:00:00', 'jssj': '2026-12-27 00:00:00', 'pjdffscode': '1', 'sfxxbt': '0'});

    FakeData evaluations(List<String> submitted) => FakeData()
      ..onEvaluationBatches = (() async => [batch])
      ..onEvaluationWindowOpen = ((_) async => true)
      ..onEvaluationRound = ((b) async => EvaluationRound(batch: b, forbidden: false, courses: [course('1', '数据结构'), course('2', '高等数学')]))
      ..onEvaluationForm = ((b, c) async => (Questionnaire({'tmdata': []}), EvaluationAnswers(single: const {})))
      ..onSubmitEvaluations = ((b, cs) async => submitted.addAll([for (final c in cs) c.name]));

    AgentTask evaluationTask(String batchName, List<String> courses) => AgentTask(
          id: '1',
          name: '交评教',
          created: DateTime(2026, 11, 30, 9),
          action: TaskAction.auto,
          schedule: TaskSchedule(at: const Duration(hours: 9, minutes: 30), date: DateTime(2026, 11, 30)),
          scope: EvaluationScope(batch: batchName, courses: courses),
          usesLeft: 1,
        );

    TaskRunner runnerFor(_Env env, FakeData data) => TaskRunner(TaskEnv(
          store: env.store,
          context: () => contextWith(data),
          campusSearch: () => throw StateError('不该用到'),
          notify: (n) async => env.notices.add(n),
          budget: env.budget,
          review: (_, _) => throw StateError('不该调模型'),
          now: () => testNow,
          l10n: env.l10n,
          classEnd: (_) async => null,
          quietInClass: () => false,
        ));

    test('到点提交评教：只交授权里的那几门，已保存的别的课不交', () async {
      final submitted = <String>[];
      final env = _Env(_Spaces());
      await env.store.put(evaluationTask('2026-2027学年秋季学期期末评教', ['数据结构']));
      await runnerFor(env, evaluations(submitted)).run('1');
      expect(submitted, ['数据结构']);
      expect((await env.store.get('1'))!.state, TaskState.ended);
      expect(env.notices.single.body, contains('已提交'));
    });

    test('开着的批次与授权的不是同一批：不交，告诉用户', () async {
      final submitted = <String>[];
      final env = _Env(_Spaces());
      await env.store.put(evaluationTask('2025-2026学年春季学期期末评教', const []));
      await runnerFor(env, evaluations(submitted)).run('1');
      expect(submitted, isEmpty);
      final run = (await env.store.log('1')).single as TaskRunEntry;
      expect(run.ok, false);
      expect(run.steps.single.text, contains('开着的是'));
    });

    test('过了结束时刻才醒：结束前该办的那一次先补办', () async {
      final submitted = <String>[];
      final env = _Env(_Spaces());
      final task = evaluationTask('2026-2027学年秋季学期期末评教', const []);
      await env.store.put(AgentTask.fromJson({...task.toJson(), 'until': DateTime(2026, 11, 30, 9, 45).toIso8601String()}));
      await runnerFor(env, evaluations(submitted)).run('1');
      expect(submitted, ['数据结构', '高等数学']);
      expect((await env.store.get('1'))!.state, TaskState.ended);
    });
  });

  test('FileTaskStore：任务与记录写进盘再读出来一样；清空后都没了', () async {
    final dir = await Directory.systemTemp.createTemp('tasks');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final store = FileTaskStore(dir);
    final task = _task().copyWith(surfaced: const ['a']);
    await store.put(task);
    await store.append('1', TaskAskEntry(testNow, question: '约到了吗', answer: '没有'));
    await store.append('1', TaskCardEntry(testNow, of: testNow, outcome: CardOutcome.declined));
    final again = FileTaskStore(dir);
    expect((await again.get('1'))!.toJson(), task.toJson());
    expect([for (final e in await again.log('1')) e.toJson()], [for (final e in await store.log('1')) e.toJson()]);
    await again.clear();
    expect(await again.all(), isEmpty);
    expect(await again.log('1'), isEmpty);
  });

  group('task_create', () {
    Future<Prepared> prepare(_Spaces spaces, Map<String, Object?> args) =>
        TaskCreateTool(campusSearch: () => throw StateError('不该用到')).prepare(ToolArgs(args), contextWith(spaces.data()));

    final autoArgs = {
      'name': '明德楼研讨室空位预约',
      'action': 'auto',
      'check': {'tool': 'space_search', 'args': _check.args},
      'scope': {
        'kind': 'book',
        'places': ['明德楼'],
        'dates': ['2026-12-01'],
        'from': '14:00',
        'to': '17:00',
        'minutes': 120,
        'purpose': '学习讨论',
      },
    };

    test('现在就有范围内的空位：不建任务，交回去直接约', () async {
      final spaces = _Spaces()..mingde = [_room(_mingde, '305', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final prepared = await prepare(spaces, autoArgs);
      expect(prepared, isA<NoAction>());
      final data = (prepared as NoAction).output.data as Map;
      expect(data['created'], false);
      expect((data['already'] as List).single['title'], contains('305'));
    });

    test('「有空告诉我」现在就空着：同样不建，现在就说', () async {
      final spaces = _Spaces()..mingde = [_room(_mingde, '305', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final prepared = await prepare(spaces, {
        'name': '明德楼研讨室空位',
        'action': 'notify',
        'check': {'tool': 'space_search', 'args': _check.args},
      });
      expect(prepared, isA<NoAction>());
    });

    test('还没满足：建任务，这一次查到的（范围外的）当作起点；结束默认到所约那段开始前', () async {
      final spaces = _Spaces()..gongjiao = [_room(_gongjiao, '1203', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final context = contextWith(spaces.data());
      final prepared = await TaskCreateTool(campusSearch: () => throw StateError('不该用到')).prepare(ToolArgs(autoArgs), context);
      final step = prepared as WriteStep;
      expect(step.consequence, isNull);
      expect(step.intent, allOf(contains('自动预约 1 次'), contains('明德楼')));
      // 每次确认时放到卡片上的几行给人看：不带工具名与参数。
      final pending = step.card(PendingConfirm(intent: step.intent)).cards.single as PendingActionCard;
      expect(pending.action.lines, [
        '检查：查12月1日 14:00–17:00的空位，约每 2 小时一次',
        '执行：自动预约 1 次，明德楼，12月1日 14:00–17:00 内的 2 小时，用途：学习讨论',
        '结束：12月1日 14:00',
      ]);
      final out = await step.execute();
      expect((out.data as Map)['created'], true);
      final task = (await context.tasks.all()).single;
      expect(task.baseline.single, contains('1203'));
      expect(task.until, DateTime(2026, 12, 1, 14));
      expect(task.usesLeft, 1);
      expect(out.cards.single, isA<TaskCard>());
    });

    test('改任务（replaces）：新任务建好时删掉原任务；现在就满足、不建时原任务照旧', () async {
      final spaces = _Spaces()..gongjiao = [_room(_gongjiao, '1203', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final context = contextWith(spaces.data());
      final old = _task();
      await context.tasks.put(old);
      final ref = context.refs.put('tk', old.id, old);
      final tool = TaskCreateTool(campusSearch: () => throw StateError('不该用到'));
      final step = await tool.prepare(ToolArgs({...autoArgs, 'replaces': ref}), context) as WriteStep;
      expect(step.intent, contains('建好后删除原任务「${old.name}」'));
      final pending = step.card(PendingConfirm(intent: step.intent)).cards.single as PendingActionCard;
      expect(pending.action.lines.last, '替换：建好后删除原任务「${old.name}」');
      // 放卡片时还没删：用户按「建立任务」才删。
      expect((await context.tasks.get(old.id))!.state, TaskState.active);
      final out = await step.execute();
      expect((out.data as Map)['replaced'], contains(old.name));
      expect((await context.tasks.get(old.id))!.state, TaskState.cancelled);
      expect([for (final t in await context.tasks.all()) if (t.active) t.name], [autoArgs['name']]);

      final free = _Spaces()..mingde = [_room(_mingde, '305', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final context2 = contextWith(free.data());
      await context2.tasks.put(old);
      final ref2 = context2.refs.put('tk', old.id, old);
      final none = await tool.prepare(ToolArgs({...autoArgs, 'replaces': ref2}), context2) as NoAction;
      expect((none.output.data as Map)['replaces'], contains('没有删除'));
      expect((await context2.tasks.get(old.id))!.state, TaskState.active);
    });

    test('自动提交评教：后果按撤不回算；要带 schedule、不带 check', () async {
      final spaces = _Spaces();
      final args = {
        'name': '周五交评教',
        'action': 'auto',
        'schedule': {'at': '20:00', 'date': '2026-12-04'},
        'scope': {'kind': 'evaluation', 'batch': '2026-2027 学年秋季学期', 'courses': ['数据结构']},
      };
      final step = await prepare(spaces, args) as WriteStep;
      expect(step.consequence, Consequence.irreversible);
      await expectLater(prepare(spaces, {...args, 'check': {'tool': 'grades_search', 'args': {}}}), throwsA(isA<ToolArgumentError>()));
      await expectLater(prepare(spaces, {...args, 'schedule': null}), throwsA(isA<ToolArgumentError>()));
    });

    test('参数不对：检查工具不在名单里、仅通知却给授权范围、预约授权的时间窗放不下时长', () async {
      final spaces = _Spaces();
      await expectLater(
          prepare(spaces, {'name': 'x', 'action': 'notify', 'check': {'tool': 'space_book', 'args': {}}}), throwsA(isA<ToolArgumentError>()));
      await expectLater(prepare(spaces, {...autoArgs, 'action': 'notify'}), throwsA(isA<ToolArgumentError>()));
      await expectLater(
          prepare(spaces, {
            ...autoArgs,
            'scope': {...autoArgs['scope']! as Map, 'minutes': 240},
          }),
          throwsA(isA<ToolArgumentError>()));
    });
  });

  test('任务与记录存取：写进去读出来一样', () async {
    final store = MemoryTaskStore();
    final task = _task().copyWith(surfaced: const ['a'], attempts: [TaskAttempt(key: 'k', at: testNow, done: true)]);
    final round = AgentTask.fromJson(jsonDecode(jsonEncode(task.toJson())) as Map<String, dynamic>);
    expect(round.toJson(), task.toJson());
    await store.put(task);
    await store.append('1', TaskAskEntry(testNow, question: '约到了吗', answer: '约到了'));
    final history = taskHistory(await store.log('1'));
    expect([for (final m in history) m.content], ['约到了吗', '约到了']);
  });

  test('任务卡的删除：任务记为已取消', () async {
    final store = MemoryTaskStore();
    final task = _task();
    await store.put(task);
    final handle = TaskHandle(task: task, store: store);
    await handle.delete();
    expect((await store.get('1'))!.state, TaskState.cancelled);
    expect(handle.deleted, true);
  });
}
