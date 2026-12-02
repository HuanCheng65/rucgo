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
import 'package:rucgo/reminders/reminder_plan.dart' show classEndAt;
import 'package:rucgo/auth/topology.dart' show undergraduateSystem;
import 'package:rucgo/net/http_client.dart' show SessionExpired;
import 'package:rucgo/state/evaluation.dart' show EvaluationRound;
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/agent/hall_filling.dart';
import 'package:rucgo/agent/views.dart' show SpacePlatform;

import '../support/hall_engine.dart';
import '../support/hall_forms.dart';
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
  _Env(this.spaces, {int budget = 20, this.classEnd, this.data, AuthStore? auth})
      : budget = _Budget(budget),
        auth = auth ?? MemoryAuthStore(const AuthSettings(mode: AuthMode.reversible));

  final _Spaces spaces;
  final FakeData Function()? data;
  final AuthStore auth;
  final _Budget budget;
  final store = MemoryTaskStore();
  final notices = <TaskNotice>[];
  final reviews = <String>[];
  DateTime? classEnd;
  bool quiet = true;
  DateTime now = testNow;

  /// 缓存的课表；为空是还没取到。
  List<ClassSession>? sessions;
  final pending = <int>{};
  final cancelled = <int>[];
  final wakes = <DateTime>[];
  String? reviewAnswer = '值得一说。';

  late final l10n = lookupL10n(const Locale('zh'));

  TaskRunner runner() => TaskRunner(TaskEnv(
        store: store,
        context: () => contextWith((data ?? spaces.data)(), auth: auth),
        campusSearch: () => throw StateError('不该用到 campus_search'),
        notify: (n) async => notices.add(n),
        budget: budget,
        review: (task, note) async {
          reviews.add(note);
          return reviewAnswer;
        },
        now: () => now,
        l10n: l10n,
        // 给了固定的下课时刻就用它；否则按课表，与 App 里同一条规则。
        classEnd: (at) async => classEnd ?? (sessions == null ? null : classEndAt([for (final s in sessions!) (from: s.from, to: s.to)], at)),
        quietInClass: () => quiet,
        classes: () async => sessions,
        pendingNotices: () async => pending.toList(),
        cancelNotice: (id) async {
          cancelled.add(id);
          pending.remove(id);
        },
        wakeAt: (at) async => wakes.add(at),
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

SpaceCandidate _candidate({
  String building = '明德楼',
  DateTime? date,
  List<(Duration, Duration)>? free,
  SpacePlatform platform = SpacePlatform.rooms,
  String? category,
  ReserveApproval? approval,
}) =>
    SpaceCandidate(
      ref: 'sp1',
      place: '$building · 305',
      building: building,
      date: date ?? _day,
      free: free ?? const [(Duration(hours: 14), Duration(hours: 17))],
      platform: platform,
      category: category,
      approval: approval,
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
      final card = await rebuildCard(run, task: task, store: env.store, context: contextWith(spaces.data()), outcome: null, l10n: env.l10n) as ActionResultCard;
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
      final card = await rebuildCard(run, task: task, store: env.store, context: contextWith(spaces.data()), outcome: null, l10n: env.l10n) as PendingActionCard;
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
        classes: () async => null,
        pendingNotices: () async => const [],
        cancelNotice: (_) => throw StateError('不该撤通知'),
        wakeAt: (_) async {},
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
      final card = await rebuildCard(run, task: task, store: env.store, context: contextWith(spaces.data()), outcome: null, l10n: env.l10n) as ActionResultCard;
      await card.result.undo!();
      await env.runner().run('1');
      expect(spaces.booked, hasLength(1));
      // 撤销记进记录：重开任务对话时卡片照撤销过的样子重建。
      final outcome = (await env.store.log('1')).whereType<TaskCardEntry>().single;
      expect((outcome.of, outcome.outcome), (run.at, CardOutcome.undone));
      final rebuilt = await rebuildCard(run, task: task, store: env.store, context: contextWith(spaces.data()), outcome: outcome.outcome, l10n: env.l10n) as ActionResultCard;
      expect(rebuilt.result.canUndo, false);
    });

    test('待确认卡按「暂不预约」：待确认的少一项，记下结局', () async {
      final spaces = _Spaces()..gongjiao = [_room(_gongjiao, '1203', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final env = _Env(spaces);
      await env.store.put(_task());
      await env.runner().run('1');
      final run = (await env.store.log('1')).single as TaskRunEntry;
      final card = await rebuildCard(run, task: (await env.store.get('1'))!, store: env.store, context: contextWith(spaces.data()), outcome: null, l10n: env.l10n) as PendingActionCard;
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

  group('成长空间自动预约', () {
    // 立德公寓 310（小型研讨室，备案制）与 224（团体活动室，审批制），12月1日 20–23 点三格空着。
    ReserveResource res(int id, String name, String category) => ReserveResource(
        hallId: 3, id: id, name: name, campus: '中关村校区', building: '东南社区', address: name.split('-').last,
        capacity: 8, department: '', category: category, daysAhead: (0, 2));
    ReserveSlot slot(int h) => ReserveSlot(
        timeId: h, date: _day, label: '$h:00-${h + 1}:00', from: Duration(hours: h), to: Duration(hours: h + 1),
        status: 1, margin: 1, total: 1, opensOn: null);
    ReserveResourceDetail detail(int id) => ReserveResourceDetail(
        id: id, name: '', campus: '', building: '', address: '', capacity: 8, notice: '', subType: 0,
        needsReason: false, needsTeamSize: false, needsCaptcha: false, rangeType: 'd', daysAhead: (0, 2), slotLimit: 2,
        relatedMatterId: id == 237 ? 546 : 543,
        relatedMatterName: id == 237 ? '申请表-小型研讨室（备案制）' : '申请表-大型研讨室（审批制）');
    HallLaunch launch(HallFormMatter m) => HallLaunch(
          appId: m.id,
          name: m.name,
          forms: [
            HallLaunchForm(
              form: parseHallForm(
                  syntheticForm([
                    {'key': 'Input_1', 'type': 'dInput', 'label': '用途', 'init': '', 'required': true, 'data': {'value': '0'}},
                    {'key': 'Input_2', 'type': 'dInput', 'label': '参与人姓名学号', 'init': '', 'required': true, 'data': {'value': '0'}},
                  ], id: 2001),
                  const {}),
              prefill: const {},
            ),
          ],
          submitText: '',
          successText: '',
          departId: 1,
          entry: Uri.parse('https://service.ruc.edu.cn/v2/matter/m_start?id=${m.id}'),
        );

    late List<ReserveResource> free;
    late List<String> booked;
    late List<Map<int, Map<String, Object?>>> submitted;
    late List<ReserveOrder> orders;
    setUp(() {
      free = [res(237, '研讨室-立德公寓310', '小型研讨室')];
      booked = [];
      submitted = [];
      orders = [];
    });

    FakeData data() => FakeData(
          reservationList: () async => const [],
          onSchedule: (_, _) async => const [],
          resources: () async => free,
          onSlots: (_, _) async => [slot(20), slot(21), slot(22)],
          onCommunityDetail: (id) async => detail(id),
          orders: () async => orders,
          onBookCommunity: (id, slots) async {
            booked.add('$id ${[for (final s in slots) s.from.inHours].join(',')}');
            orders = [ReserveOrder(id: 88, resourceId: id, resourceName: free.firstWhere((r) => r.id == id).name, address: '', periodText: '', statusText: '待提交申请', cancellable: true)];
            return const ReserveNeedsApplication(88);
          },
          onHallLaunch: (m) async => launch(m),
          onHallDraft: (l) async => HallDraft.start(
            await startTestEngine(),
            [for (final f in l.forms) f.form as HallForm],
            {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
            appId: l.appId,
          ),
          applications: () async => const [],
          onHallSubmit: (_, payload) async {
            submitted.add(payload);
            return HallSubmitOutcome.done;
          },
        );

    const check = TaskCheck(tool: 'space_search', args: {'date': '2026-12-01', 'from': '20:00', 'to': '23:00', 'platform': '成长空间'});
    BookScope scope({Map<String, Object?> form = const {}, List<String> categories = const []}) => BookScope(
          places: const ['立德公寓'],
          dates: [_day],
          from: const Duration(hours: 20, minutes: 30),
          to: const Duration(hours: 23),
          minutes: 120,
          participants: const [],
          purpose: null,
          uses: 1,
          platform: SpacePlatform.community,
          categories: categories,
          form: form,
        );
    AgentTask task(BookScope s) => AgentTask(
          id: '1', name: '立德公寓研讨室预约', created: testNow, action: TaskAction.auto, check: check, scope: s,
          until: _day.add(const Duration(hours: 20)), usesLeft: 1);
    AuthStore submittedBefore() => MemoryAuthStore(const AuthSettings(mode: AuthMode.reversible, submitted: {546, 543}));

    test('授权里写明约下后交表、内容齐全：约下整格的两小时，交上申请表，通知写结果', () async {
      final env = _Env(_Spaces(), data: data, auth: submittedBefore());
      await env.store.put(task(scope(form: {'用途': '排练', '参与人姓名学号': '李四 2023000001'})));
      await env.runner().run('1');
      // 时间窗从 20:30 起：按整格约，取 21–23 点。
      expect(booked, ['237 21,22']);
      expect(submitted, hasLength(1));
      expect('${submitted.single}', allOf(contains('排练'), contains('李四 2023000001')));
      final after = (await env.store.get('1'))!;
      expect((after.state, after.usesLeft, after.pending), (TaskState.ended, 0, 0));
      expect(env.notices.single.title, '已预约研讨室-立德公寓310');
      expect(env.notices.single.body, '12月1日 周二 21:00–23:00 · 已提交申请表');
      expect(env.notices.single.undoable, false);
      final run = (await env.store.log('1')).single as TaskRunEntry;
      expect(run.headline, '发现空位，已约下并提交申请表');
      expect((run.card as BookedRecord).reservationId, isNull);
    });

    test('申请表缺栏：占下后不交，转待确认卡；重开任务对话时带着预约号打开那张表，补好按提交', () async {
      final env = _Env(_Spaces(), data: data, auth: submittedBefore());
      await env.store.put(task(scope(form: {'用途': '排练'})));
      await env.runner().run('1');
      expect(booked, hasLength(1));
      expect(submitted, isEmpty);
      final after = (await env.store.get('1'))!;
      expect(after.pending, 1);
      expect(env.notices.single.title, '已占下研讨室-立德公寓310');
      expect(env.notices.single.body, '申请表还缺参与人姓名学号。补好并提交后才算约成。');
      final run = (await env.store.log('1')).single as TaskRunEntry;
      final record = run.card as ApplicationRecord;
      expect((record.matterId, record.appointmentId), (546, 88));
      expect(record.form, {'用途': '排练'});
      expect(jsonDecode(jsonEncode(run.toJson())), run.toJson());

      final fillings = HallFillings();
      addTearDown(fillings.dispose);
      final context = contextWith(data(), fillings: fillings, auth: env.auth);
      final card = await rebuildCard(run, task: after, store: env.store, context: context, outcome: null, l10n: env.l10n) as HallFillCard;
      final filling = card.filling;
      expect(filling.reserveId, 88);
      expect(filling.textOf(filling.fieldNamed('用途')), '排练');
      expect(fillings.open(546), same(filling));
      expect(context.refs.idOf('m', 'false:546'), isNotNull);
      await filling.fill(filling.fieldNamed('参与人姓名学号'), '李四 2023000001');
      await filling.submit();
      await pumpEventQueue();
      expect(submitted, hasLength(1));
      expect((await env.store.get('1'))!.pending, 0);
      expect((await env.store.log('1')).whereType<TaskCardEntry>().single.outcome, CardOutcome.done);
    });

    test('这个事项从没经助手交过：照样占下，申请表转待确认，不在后台第一次就交', () async {
      final env = _Env(_Spaces(), data: data);
      await env.store.put(task(scope(form: {'用途': '排练', '参与人姓名学号': '李四 2023000001'})));
      await env.runner().run('1');
      expect(submitted, isEmpty);
      expect(env.notices.single.body, startsWith('这个事项第一次由助手提交，要你看过再交'));
    });

    test('审批制的类别没写进授权不约；写进了才约，通知写「等待审批」', () async {
      free = [res(285, '团体活动室-立德公寓224', '大型活动室')];
      final env = _Env(_Spaces(), data: data, auth: submittedBefore());
      await env.store.put(task(scope(form: {'用途': '排练', '参与人姓名学号': '李四 2023000001'})));
      await env.runner().run('1');
      expect(booked, isEmpty);
      expect(env.notices, isEmpty);

      final env2 = _Env(_Spaces(), data: data, auth: submittedBefore());
      await env2.store.put(task(scope(form: {'用途': '排练', '参与人姓名学号': '李四 2023000001'}, categories: ['大型活动室'])));
      await env2.runner().run('1');
      expect(booked, ['285 21,22']);
      expect(env2.notices.single.title, '已申请团体活动室-立德公寓224');
      expect(env2.notices.single.body, '12月1日 周二 21:00–23:00 · 申请表已提交，等待审批');
    });

    test('平台不对的不约：只授权空间预约时，成长空间空出来与任务无关', () async {
      final env = _Env(_Spaces(), data: data, auth: submittedBefore());
      final rooms = BookScope(
          places: const ['立德公寓'], dates: [_day], from: const Duration(hours: 20), to: const Duration(hours: 23), minutes: 120,
          participants: const [], purpose: null, uses: 1, platform: SpacePlatform.rooms);
      await env.store.put(task(rooms));
      await env.runner().run('1');
      expect(booked, isEmpty);
      expect(env.notices, isEmpty);
    });

    test('整格对齐：从时间窗里最早的整格起，够时长、不超过一次可约的格数；避开课的那格不算', () {
      final s = scope();
      final slots = [slot(20), slot(21), slot(22)];
      const all = [(Duration(hours: 20), Duration(hours: 23))];
      expect(alignCommunity(s, slots, all, slotLimit: 2), (const Duration(hours: 21), const Duration(hours: 23)));
      expect(alignCommunity(s, slots, all, slotLimit: 1), isNull);
      // 21 点那格有课（不在候选的空闲时段里）：凑不出连着的两小时。
      expect(alignCommunity(s, slots, const [(Duration(hours: 20), Duration(hours: 21)), (Duration(hours: 22), Duration(hours: 23))], slotLimit: 2), isNull);
    });

    test('认不出审批制还是备案制：这一次不约，按失败记，不当作说过', () {
      expect(
        () => matchBooking(scope(), _candidate(building: '立德公寓', platform: SpacePlatform.community, category: '小型研讨室', free: const [(Duration(hours: 20), Duration(hours: 23))])),
        throwsA(isA<ApprovalUnknown>()),
      );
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

    test('通知设置变了：排过还没到的定时通知重新交一次，不跳过；改了上课免打扰按新设置推迟', () async {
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
      // 关着通知时这一次被撤掉了；重新打开，还是 12月7日 8 点那一次，不往后挪。
      env.notices.clear();
      await env.runner().planNotices();
      expect(env.notices.single.at, DateTime(2026, 12, 7, 8));
      expect((await env.store.get('1'))!.lastCheck, DateTime(2026, 12, 7, 8));
      expect((await env.store.log('1')).length, 1);

      env.notices.clear();
      env.classEnd = DateTime(2026, 12, 7, 9, 35);
      await env.runner().planNotices();
      expect(env.notices.single.at, DateTime(2026, 12, 7, 9, 35));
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
          classes: () async => null,
          pendingNotices: () async => const [],
          cancelNotice: (_) => throw StateError('不该撤通知'),
          wakeAt: (_) async {},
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
        'platform': '空间预约',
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
        '执行：自动预约 1 次，空间预约 明德楼，12月1日 14:00–17:00 内的 2 小时，用途：学习讨论',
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

    test('成长空间：授权写明约下后提交申请表，按撤不回确认；平台必填，用途、参与人写在 form 里', () async {
      final spaces = _Spaces();
      final community = {
        'name': '立德公寓研讨室预约',
        'action': 'auto',
        'check': {'tool': 'space_search', 'args': {'date': '2026-12-01', 'from': '20:00', 'to': '23:00', 'platform': '成长空间'}},
        'scope': {
          'kind': 'book',
          'platform': '成长空间',
          'places': ['立德公寓'],
          'categories': ['小型研讨室'],
          'dates': ['2026-12-01'],
          'from': '20:00',
          'to': '23:00',
          'minutes': 120,
          'form': {'用途': '排练'},
        },
      };
      final step = await prepare(spaces, community) as WriteStep;
      expect(step.consequence, Consequence.irreversible);
      expect(step.intent, allOf(contains('成长空间 立德公寓（小型研讨室）'), contains('约下后提交申请表（撤不回）'), contains('用途：排练')));
      final pending = step.card(PendingConfirm(intent: step.intent)).cards.single as PendingActionCard;
      expect(pending.action.lines[1], '执行：自动预约 1 次，成长空间 立德公寓（小型研讨室），12月1日 20:00–23:00 内的 2 小时，约下后提交申请表，用途：排练，提交后不能撤回');
      final scope = community['scope']! as Map;
      Future<void> refused(Map<String, Object?> change) =>
          expectLater(prepare(spaces, {...community, 'scope': {...scope, ...change}}), throwsA(isA<ToolArgumentError>()));
      await refused({'platform': null});
      await refused({'purpose': '讨论'});
      await refused({'minutes': 180, 'to': '23:30', 'from': '20:00'});
      await refused({'categories': ['研讨室']});
      await expectLater(
          prepare(spaces, {
            ...community,
            'check': {'tool': 'space_search', 'args': {'date': '2026-12-01', 'platform': '空间预约'}},
          }),
          throwsA(isA<ToolArgumentError>()));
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

  group('相对课表', () {
    // testNow 是 11 月 30 日周一 10:00。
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

    test('按课表算时刻：每节课前、某门课下课后、周三第一节课前、每天第一节', () {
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
      expect(const ClassTrigger(after: false, minutes: 5, first: true).times(week),
          [DateTime(2026, 11, 30, 13, 25), DateTime(2026, 12, 1, 7, 55), DateTime(2026, 12, 2, 7, 55)]);
    });

    test('写给人看的一句与存取', () {
      const triggers = [
        ClassTrigger(after: false, minutes: 10),
        ClassTrigger(after: true, minutes: 0, course: '数据结构'),
        ClassTrigger(after: false, minutes: 0, weekday: 3, first: true),
      ];
      expect([for (final t in triggers) t.describe()], ['每节课前 10 分钟', '「数据结构」下课后', '每周三第一节课前']);
      for (final t in triggers) {
        expect(ClassTrigger.fromJson(jsonDecode(jsonEncode(t.toJson())) as Map<String, dynamic>).toJson(), t.toJson());
      }
    });

    AgentTask classTask(TaskAction action, ClassTrigger trigger, {TaskCheck? check}) => AgentTask(
          id: '1',
          name: '课前提醒',
          created: testNow,
          action: action,
          check: check,
          classTrigger: trigger,
          message: action == TaskAction.notify ? '带上实验报告' : null,
          until: DateTime(2026, 12, 30),
        );

    test('只通知：按课表提前排好各次，编号各不相同、避开排着的', () async {
      final env = _Env(_Spaces())
        ..sessions = week
        ..quiet = false
        ..pending.add(3000000);
      await env.store.put(classTask(TaskAction.notify, const ClassTrigger(after: false, minutes: 10)));
      await env.runner().run('1');
      expect([for (final n in env.notices) n.at], const ClassTrigger(after: false, minutes: 10).times(week));
      final ids = [for (final n in env.notices) n.id!];
      expect(ids.toSet(), hasLength(5));
      expect(ids, everyElement(allOf(greaterThanOrEqualTo(TaskRunner.classNoticeBase), lessThan(TaskRunner.classNoticeBase + TaskRunner.classNoticeRange))));
      expect(ids, isNot(contains(3000000)));
      expect(env.notices.first.body, '带上实验报告');
      expect((await env.store.get('1'))!.planned.map((p) => p.id), ids);
      expect(env.wakes, isEmpty);
    });

    test('课表变了（调课）：撤掉没响的、按新课表重排；响过的记进任务对话', () async {
      final env = _Env(_Spaces())
        ..sessions = week
        ..quiet = false;
      await env.store.put(classTask(TaskAction.notify, const ClassTrigger(after: false, minutes: 10)));
      await env.runner().run('1');
      final first = [for (final n in env.notices) n.id!];
      for (final n in env.notices) {
        env.pending.add(n.id!);
      }
      env.notices.clear();

      // 周三下午的高等数学调到周四；时间过了周一那节。
      env
        ..sessions = [...week.take(4), december(3, 13, 30, 15, 10, '高等数学')]
        ..now = DateTime(2026, 11, 30, 16);
      await env.runner().planClasses();
      expect(env.cancelled, first.skip(1));
      expect([for (final n in env.notices) n.at],
          [DateTime(2026, 12, 1, 7, 50), DateTime(2026, 12, 1, 9, 50), DateTime(2026, 12, 2, 7, 50), DateTime(2026, 12, 3, 13, 20)]);
      final log = await env.store.log('1');
      expect(log.whereType<TaskRunEntry>().single.at, DateTime(2026, 11, 30, 13, 20));
    });

    test('上课期间不通知：落在别的课上的推到那节下课；正好上课那一刻不推', () async {
      final env = _Env(_Spaces())..sessions = week;
      // 周二 10:00 的数据结构前 30 分钟是 9:30，还在 8:00–9:35 的高等数学上。
      await env.store.put(classTask(TaskAction.notify, const ClassTrigger(after: false, minutes: 30, course: '数据结构')));
      await env.runner().run('1');
      expect([for (final n in env.notices) n.at], [DateTime(2026, 11, 30, 13), DateTime(2026, 12, 1, 9, 35)]);

      final start = _Env(_Spaces())..sessions = week;
      await start.store.put(classTask(TaskAction.notify, const ClassTrigger(after: false, minutes: 0, weekday: 3, first: true)));
      await start.runner().run('1');
      expect(start.notices.single.at, DateTime(2026, 12, 2, 8));
    });

    test('打开 App 时课表还没回来、跳过了到点的：课表取到时补跑', () async {
      final env = _Env(_Spaces())..now = DateTime(2026, 11, 30, 13, 21);
      await env.store.put(classTask(TaskAction.review, const ClassTrigger(after: false, minutes: 10)));
      await env.runner().runAll();
      expect(env.reviews, isEmpty);
      env.sessions = week;
      await env.runner().planClasses();
      expect(env.reviews, hasLength(1));
    });

    test('课表还没取到：不排、不跑，等取到再说', () async {
      final env = _Env(_Spaces());
      await env.store.put(classTask(TaskAction.notify, const ClassTrigger(after: false, minutes: 10)));
      await env.runner().runAll();
      expect(env.notices, isEmpty);
      expect((await env.store.get('1'))!.planned, isEmpty);
    });

    test('由助手查看：没到点不看、排叫醒；到点看一次，叫醒挪到下一次', () async {
      final env = _Env(_Spaces())..sessions = week;
      await env.store.put(classTask(TaskAction.review, const ClassTrigger(after: false, minutes: 10)));
      await env.runner().runAll();
      expect(env.reviews, isEmpty);
      expect(env.wakes, [DateTime(2026, 11, 30, 13, 20)]);

      env.now = DateTime(2026, 11, 30, 13, 21);
      await env.runner().runAll();
      expect(env.reviews, hasLength(1));
      expect(env.notices.single.body, '值得一说。');
      expect(env.wakes.last, DateTime(2026, 12, 1, 7, 50));

      await env.runner().runAll();
      expect(env.reviews, hasLength(1));
    });

    test('带检查的：在课表时刻查，不按两小时一次', () async {
      final spaces = _Spaces()..gongjiao = [_room(_gongjiao, '1203', blocked: _onlyFree(const Duration(hours: 14), const Duration(hours: 17)))];
      final env = _Env(spaces)..sessions = week;
      await env.store.put(classTask(TaskAction.notify, const ClassTrigger(after: true, minutes: 0, course: '数据结构'), check: _check));
      await env.runner().runAll();
      expect((await env.store.get('1'))!.lastCheck, isNull);
      expect(env.wakes, [DateTime(2026, 11, 30, 15, 10)]);
      env.now = DateTime(2026, 11, 30, 15, 12);
      await env.runner().run('1');
      expect((await env.store.get('1'))!.lastCheck, env.now);
    });

    test('任务结束时撤掉排好的各次', () async {
      final cancelled = <AgentTask>[];
      final store = NoticeCancellingTaskStore(MemoryTaskStore(), cancel: (t) async => cancelled.add(t));
      final task = classTask(TaskAction.notify, const ClassTrigger(after: false, minutes: 10))
          .copyWith(planned: [PlannedNotice(DateTime(2026, 12, 1, 7, 50), 3000007)]);
      await store.put(task);
      await store.delete('1');
      expect(cancelled.single.planned.single.id, 3000007);
    });

    Future<Prepared> prepare(Map<String, Object?> args) =>
        TaskCreateTool(campusSearch: () => throw StateError('不该用到')).prepare(ToolArgs(args), contextWith(_Spaces().data()));

    test('task_create：相对课表的时刻，卡上写成人话', () async {
      final step = await prepare({
        'name': '课前提醒',
        'action': 'notify',
        'message': '带上实验报告',
        'class_trigger': {'edge': 'before', 'minutes': 10},
      }) as WriteStep;
      final pending = step.card(PendingConfirm(intent: step.intent)).cards.single as PendingActionCard;
      expect(pending.action.lines.first, '时间：每节课前 10 分钟（按课表，调课后自动重算）');
      expect(step.intent, contains('相对课表 每节课前 10 分钟'));
      await step.execute();
    });

    test('task_create：与 schedule 只给一个；评教不按课表；参数不对的不收', () async {
      const trigger = {'edge': 'before', 'minutes': 10};
      await expectLater(
          prepare({'name': 'x', 'action': 'notify', 'message': 'm', 'class_trigger': trigger, 'schedule': {'at': '08:00'}}),
          throwsA(isA<ToolArgumentError>()));
      await expectLater(
          prepare({
            'name': 'x',
            'action': 'auto',
            'class_trigger': trigger,
            'scope': {'kind': 'evaluation', 'batch': 'b', 'courses': ['数据结构']},
          }),
          throwsA(isA<ToolArgumentError>()));
      await expectLater(prepare({'name': 'x', 'action': 'notify', 'message': 'm', 'class_trigger': {'edge': 'during'}}),
          throwsA(isA<ToolArgumentError>()));
      await expectLater(prepare({'name': 'x', 'action': 'notify', 'message': 'm', 'class_trigger': {'edge': 'after', 'weekday': 8}}),
          throwsA(isA<ToolArgumentError>()));
    });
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
