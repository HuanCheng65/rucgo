/// 落盘的数据源快照：把取到的东西连同取到的时刻存在本机，冷启动时先读出来用。
///
/// 只给变化不快、旧一点也照样可信的那几样：日程、校历、余额、本月账单、电量、成绩、考试、
/// 评教、办事大厅申请、活动积分、借着的书。预约、通知、食堂、空教室、人流过期了比没有更坏，不落盘
/// （见 [Source.staleIsWorse]）。
///
/// 存的是解析后的样子，格式在这里写死；每份带一个格式号 [snapshotVersion]，格式变了
/// 就加一，旧的读到即丢。读不了的快照（格式变了、文件坏了）写进开发日志、删掉，当作
/// 没有：快照只是让冷启动先有东西可看，丢了照常去取，不该让页面报错。
///
/// 退出登录、换身份时整个清掉：里面是这个人的余额、成绩。
library;

import 'dart:developer' as developer;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/cache.dart';
import '../systems/graduate/grades.dart';
import '../systems/graduate/timetable.dart';
import '../systems/hall/hall.dart';
import '../systems/library/library.dart';
import '../systems/portal/schedule.dart';
import '../systems/smartcard/smartcard.dart';
import '../systems/graduate/evaluation.dart';
import '../systems/undergraduate/evaluation.dart';
import '../systems/undergraduate/exams.dart';
import '../systems/undergraduate/transcript.dart';
import '../systems/activities/activity.dart';
import 'term_calendar.dart' show Milestone, MilestoneKind, TermCalendar;

/// 快照的格式号。任何一种快照的格式改了就加一。
const snapshotVersion = 2;

/// 一种数据怎么存、怎么读回来。
class SnapshotCodec<T> {
  const SnapshotCodec({required this.encode, required this.decode});

  final Object? Function(T value) encode;

  /// 读不懂就抛（类型转换失败、缺字段）。
  final T Function(Object? json) decode;
}

/// 快照存在哪。正式运行时是磁盘上的 [JsonCache]；没给（测试里多数时候）就不落盘。
abstract interface class SnapshotStore {
  Future<Cached<Object?>?> read(String key);
  Future<void> write(String key, Object? body, {required DateTime at});
  Future<void> remove(String key);
  Future<void> clear();
}

class DiskSnapshots implements SnapshotStore {
  DiskSnapshots(this._cache);

  final JsonCache _cache;

  @override
  Future<Cached<Object?>?> read(String key) => _cache.read(key);

  @override
  Future<void> write(String key, Object? body, {required DateTime at}) => _cache.write(key, body, at: at);

  @override
  Future<void> remove(String key) => _cache.remove(key);

  @override
  Future<void> clear() => _cache.clear();
}

/// 没有注入时不落盘。
final snapshotStoreProvider = Provider<SnapshotStore?>((ref) => null, name: 'snapshotStore');

/// 读一份快照：读不了的写进开发日志、删掉，返回 null。
Future<Cached<T>?> readSnapshot<T>(SnapshotStore store, String key, SnapshotCodec<T> codec) async {
  try {
    final cached = await store.read(key);
    if (cached == null) return null;
    final body = cached.value as Map<String, dynamic>;
    if (body['v'] != snapshotVersion) {
      throw FormatException('快照 $key 的格式号是 ${body['v']}，现在是 $snapshotVersion');
    }
    return Cached(value: codec.decode(body['data']), fetchedAt: cached.fetchedAt);
  } on Object catch (error) {
    // 唯一接住错误的地方：快照坏了不影响取数，丢掉它、照常去取。见库的说明。
    developer.log('快照 $key 读不了，丢掉：$error', name: 'snapshots');
    await store.remove(key);
    return null;
  }
}

Future<void> writeSnapshot<T>(SnapshotStore store, String key, SnapshotCodec<T> codec, T value, DateTime at) =>
    store.write(key, {'v': snapshotVersion, 'data': codec.encode(value)}, at: at);

// ---------------------------------------------------------------------------
// 各数据的格式
// ---------------------------------------------------------------------------

String _iso(DateTime t) => t.toIso8601String();
DateTime _at(Object? v) => DateTime.parse(v as String);
DateTime? _atOrNull(Object? v) => v == null ? null : DateTime.parse(v as String);
Map<String, dynamic> _map(Object? v) => v as Map<String, dynamic>;
List<Object?> _list(Object? v) => v as List<Object?>;

Map<String, Object?> _event(ScheduleEvent e) => {
      'title': e.title,
      'location': e.location,
      'note': e.note,
      'category': e.category,
      'categoryId': e.categoryId,
      'from': _iso(e.from),
      'to': _iso(e.to),
    };

ScheduleEvent _eventOf(Object? json) {
  final m = _map(json);
  return ScheduleEvent(
    title: m['title'] as String,
    location: m['location'] as String,
    note: m['note'] as String,
    category: m['category'] as String,
    categoryId: m['categoryId'] as int,
    from: _at(m['from']),
    to: _at(m['to']),
  );
}

/// 从 [anchor] 那天起取的一段日程。取的区间跟着日子走（今天到下周日、本周一到周日），
/// 换了一天（一周）存的那段就对不上了：读到别的起点的快照当作读不了。
SnapshotCodec<List<ScheduleDay>> scheduleCodec(DateTime anchor) => SnapshotCodec(
      encode: (days) => {
        'anchor': _iso(anchor),
        'days': [
          for (final d in days) {'day': _iso(d.day), 'events': [for (final e in d.events) _event(e)]},
        ],
      },
      decode: (json) {
        final saved = _at(_map(json)['anchor']);
        if (saved != anchor) throw FormatException('快照是从 $saved 起取的，现在要从 $anchor 起');
        return [
          for (final d in _list(_map(json)['days']))
            ScheduleDay(day: _at(_map(d)['day']), events: [for (final e in _list(_map(d)['events'])) _eventOf(e)]),
        ];
      },
    );

final cardAccountCodec = SnapshotCodec<CardAccount>(
  encode: (a) => {
    'balance': a.balance,
    'statusLabel': a.statusLabel,
    'validUntil': _iso(a.validUntil),
    'lastTradeAt': a.lastTradeAt == null ? null : _iso(a.lastTradeAt!),
    'serial': a.serial,
    'holder': a.holder,
    'kind': a.kind,
  },
  decode: (json) {
    final m = _map(json);
    return CardAccount(
      balance: m['balance'] as int,
      statusLabel: m['statusLabel'] as String,
      validUntil: _at(m['validUntil']),
      lastTradeAt: _atOrNull(m['lastTradeAt']),
      serial: m['serial'] as String,
      holder: m['holder'] as String,
      kind: m['kind'] as String,
    );
  },
);

/// 绑定的宿舍与电量：[DormPower] 在 `state/smartcard.dart`，这里只管它的两半。
typedef DormPowerParts = (MyDorm?, Electricity?);

final dormPowerCodec = SnapshotCodec<DormPowerParts>(
  encode: (p) => {
    'dorm': switch (p.$1) {
      final d? => _dorm(d),
      null => null,
    },
    'power': switch (p.$2) {
      final e? => {'kwh': e.kwh, 'price': e.pricePerKwh},
      null => null,
    },
  },
  decode: (json) {
    final m = _map(json);
    final power = m['power'] == null ? null : _map(m['power']);
    return (
      m['dorm'] == null ? null : _dormOf(m['dorm']),
      power == null
          ? null
          : Electricity(kwh: (power['kwh'] as num).toDouble(), pricePerKwh: (power['price'] as num).toDouble()),
    );
  },
);

final termCalendarCodec = SnapshotCodec<TermCalendar>(
  encode: (c) => {
    'termStart': _iso(c.termStart),
    'breakStart': _iso(c.breakStart),
    'milestones': [
      for (final m in c.milestones)
        {'kind': m.kind.name, 'name': m.name, 'start': _iso(m.start), 'end': _iso(m.end)},
    ],
  },
  decode: (json) {
    final m = _map(json);
    return TermCalendar(
      termStart: _at(m['termStart']),
      breakStart: _at(m['breakStart']),
      milestones: [
        for (final x in _list(m['milestones']).map(_map))
          Milestone(
            kind: MilestoneKind.values.byName(x['kind'] as String),
            name: x['name'] as String,
            start: _at(x['start']),
            end: _at(x['end']),
          ),
      ],
    );
  },
);

final monthlyBillCodec = SnapshotCodec<MonthlyBill>(
  encode: (b) => {
    'total': b.total,
    'items': [for (final i in b.items) {'category': i.category, 'amount': i.amount}],
  },
  decode: (json) => MonthlyBill(
    total: _map(json)['total'] as int,
    items: [
      for (final i in _list(_map(json)['items']).map(_map))
        BillItem(category: i['category'] as String, amount: i['amount'] as int),
    ],
  ),
);

Map<String, Object?> _dorm(MyDorm d) =>
    {'building': d.building.name, 'group': d.building.group, 'floor': d.floor, 'room': d.room.id};

MyDorm _dormOf(Object? json) {
  final m = _map(json);
  return MyDorm(
    building: DormBuilding(name: m['building'] as String, group: m['group'] as String),
    floor: m['floor'] as String,
    room: DormRoom(id: m['room'] as String),
  );
}

final dormCodec = SnapshotCodec<MyDorm>(encode: _dorm, decode: _dormOf);

Map<String, Object?> _term(Term t) => {'code': t.code, 'name': t.name};
Term _termOf(Object? json) => Term(code: _map(json)['code'] as String, name: _map(json)['name'] as String);

/// 研究生的全部成绩。
final graduateGradesCodec = SnapshotCodec<List<(Term, List<Grade>)>>(
  encode: (terms) => [
    for (final (term, grades) in terms)
      {
        'term': _term(term),
        'grades': [
          for (final g in grades)
            {
              'term': _term(g.term),
              'code': g.code,
              'course': g.course,
              'category': g.category,
              'credits': g.credits,
              'score': g.score,
              'scale': g.scale,
              'passed': g.passed,
              'attempt': g.attempt,
              'teacher': g.teacher,
              'percent': g.percent,
              'gradePoint': g.gradePoint,
            },
        ],
      },
  ],
  decode: (json) => [
    for (final t in _list(json))
      (
        _termOf(_map(t)['term']),
        [
          for (final g in _list(_map(t)['grades']))
            Grade(
              term: _termOf(_map(g)['term']),
              code: _map(g)['code'] as String,
              course: _map(g)['course'] as String,
              category: _map(g)['category'] as String,
              credits: (_map(g)['credits'] as num).toDouble(),
              score: _map(g)['score'] as String,
              scale: _map(g)['scale'] as String,
              passed: _map(g)['passed'] as bool,
              attempt: _map(g)['attempt'] as String,
              teacher: _map(g)['teacher'] as String,
              percent: _map(g)['percent'] as num?,
              gradePoint: _map(g)['gradePoint'] as num?,
            ),
        ],
      ),
  ],
);

/// 本科的全部成绩。
final transcriptCodec = SnapshotCodec<UndergradTranscript>(
  encode: (t) => {
    'withheld': t.withheld,
    'terms': [
      for (final term in t.terms)
        {
          'name': term.name,
          'earnedCredits': term.earnedCredits,
          'gpa': term.gpa,
          'gradedCredits': term.gradedCredits,
          'gradedPoints': term.gradedPoints,
          'courses': [
            for (final c in term.courses)
              {
                'name': c.name,
                'category': c.category,
                'nature': c.nature,
                'credits': c.credits,
                'score': c.score,
                'gradePoint': c.gradePoint,
                'teacher': c.teacher,
                'department': c.department,
                'exam': c.exam,
                'flag': c.flag,
                'components': [for (final (a, b) in c.components) [a, b]],
              },
          ],
        },
    ],
  },
  decode: (json) {
    final m = _map(json);
    return UndergradTranscript(
      [
        for (final t in _list(m['terms']))
          UndergradTerm(
            name: _map(t)['name'] as String,
            earnedCredits: _map(t)['earnedCredits'] as num,
            gpa: _map(t)['gpa'] as String,
            gradedCredits: _map(t)['gradedCredits'] as num,
            gradedPoints: _map(t)['gradedPoints'] as num,
            courses: [
              for (final c in _list(_map(t)['courses']))
                UndergradCourse(
                  name: _map(c)['name'] as String,
                  category: _map(c)['category'] as String,
                  nature: _map(c)['nature'] as String,
                  credits: _map(c)['credits'] as num,
                  score: _map(c)['score'] as String,
                  gradePoint: _map(c)['gradePoint'] as num?,
                  teacher: _map(c)['teacher'] as String,
                  department: _map(c)['department'] as String,
                  exam: _map(c)['exam'] as String,
                  flag: _map(c)['flag'] as String,
                  components: [
                    for (final p in _list(_map(c)['components'])) (_list(p)[0] as String, _list(p)[1] as String),
                  ],
                ),
            ],
          ),
      ],
      withheld: m['withheld'] as int,
    );
  },
);

final examsCodec = SnapshotCodec<List<(ExamBatch, List<Exam>)>>(
  encode: (batches) => [
    for (final (b, exams) in batches)
      {
        'batch': {'id': b.id, 'term': b.term, 'name': b.name, 'note': b.note},
        'exams': [
          for (final e in exams)
            {
              'course': e.course,
              'time': e.time,
              'session': e.session,
              'weekday': e.weekday,
              'room': e.room,
              'seat': e.seat,
              'className': e.className,
              'conflict': e.conflict,
            },
        ],
      },
  ],
  decode: (json) => [
    for (final item in _list(json))
      (
        ExamBatch(
          id: _map(_map(item)['batch'])['id'] as String,
          term: _map(_map(item)['batch'])['term'] as String,
          name: _map(_map(item)['batch'])['name'] as String,
          note: _map(_map(item)['batch'])['note'] as String?,
        ),
        [
          for (final e in _list(_map(item)['exams']))
            Exam(
              course: _map(e)['course'] as String,
              time: _map(e)['time'] as String,
              session: _map(e)['session'] as String,
              weekday: _map(e)['weekday'] as int,
              room: _map(e)['room'] as String?,
              seat: _map(e)['seat'] as String?,
              className: _map(e)['className'] as String?,
              conflict: _map(e)['conflict'] as bool,
            ),
        ],
      ),
  ],
);

final loansCodec = SnapshotCodec<LibraryLoans>(
  encode: (l) => {
    'remaining': l.remaining,
    'loans': [for (final loan in l.loans) loan.toJson()],
  },
  decode: (json) => LibraryLoans(
    loans: [for (final loan in _list(_map(json)['loans'])) LibraryLoan.fromJson(_map(loan))],
    remaining: _map(json)['remaining'] as int?,
  ),
);

/// 评教的批次与课程本来就是接口原文包一层，存原文。原文出自哪个系统，看有没有研究生
/// 系统的批次号 `PCWID`。
EvaluationBatch _evaluationBatch(Map<String, dynamic> raw) =>
    raw.containsKey('PCWID') ? gsappBatch(raw) : jwBatch(raw);

EvaluationCourse _evaluationCourse(Map<String, dynamic> raw) =>
    raw.containsKey('PCWID') ? gsappCourse(raw) : jwCourse(raw);

final evaluationBatchesCodec = SnapshotCodec<List<EvaluationBatch>>(
  encode: (batches) => [for (final b in batches) b.raw],
  decode: (json) => [for (final b in _list(json)) _evaluationBatch(_map(b))],
);

/// 一个批次里本人的情况：[EvaluationRound] 在 `state/evaluation.dart`，这里只管它的
/// 两项（被禁评、各门课的原文）。批次本身是 provider 的参数，不另存。
typedef EvaluationRoundParts = (bool, List<EvaluationCourse>);

final evaluationRoundCodec = SnapshotCodec<EvaluationRoundParts>(
  encode: (r) => {'forbidden': r.$1, 'courses': [for (final c in r.$2) c.raw]},
  decode: (json) => (
    _map(json)['forbidden'] as bool,
    [for (final c in _list(_map(json)['courses'])) _evaluationCourse(_map(c))],
  ),
);

final hallApplicationsCodec = SnapshotCodec<List<HallApplication>>(
  encode: (apps) => [
    for (final a in apps)
      {
        'instId': a.instId,
        'appId': a.appId,
        'name': a.name,
        'status': a.status,
        'statusText': a.statusText,
        'node': a.node,
        'created': _iso(a.created),
        'finished': a.finished == null ? null : _iso(a.finished!),
        'viewPage': '${a.viewPage}',
        'thirdParty': a.thirdParty,
      },
  ],
  decode: (json) => [
    for (final a in _list(json))
      HallApplication(
        instId: _map(a)['instId'] as int,
        appId: _map(a)['appId'] as int,
        name: _map(a)['name'] as String,
        status: _map(a)['status'] as int,
        statusText: _map(a)['statusText'] as String,
        node: _map(a)['node'] as String?,
        created: _at(_map(a)['created']),
        finished: _atOrNull(_map(a)['finished']),
        viewPage: Uri.parse(_map(a)['viewPage'] as String),
        thirdParty: _map(a)['thirdParty'] as bool,
      ),
  ],
);

/// 活动积分：每条记录与它归的类。[ScoreBreakdown] 在 `state/activities.dart`。
typedef ScoreParts = List<({ScoreRecord record, ActivityKind kind})>;

final scoresCodec = SnapshotCodec<ScoreParts>(
  encode: (records) => [
    for (final (:record, :kind) in records)
      {
        'activityId': record.activityId,
        'activity': record.activity,
        'smallType': record.smallType,
        'category': record.category,
        'kind': record.kind,
        'score': record.score,
        'time': _iso(record.time),
        'level': kind.level,
        'kindId': kind.id,
      },
  ],
  decode: (json) => [
    for (final r in _list(json))
      (
        record: ScoreRecord(
          activityId: _map(r)['activityId'] as int,
          activity: _map(r)['activity'] as String,
          smallType: _map(r)['smallType'] as int,
          category: _map(r)['category'] as String,
          kind: _map(r)['kind'] as String,
          score: _map(r)['score'] as int,
          time: _at(_map(r)['time']),
        ),
        kind: ActivityKind(_map(r)['level'] as int, _map(r)['kindId'] as int),
      ),
  ],
);
