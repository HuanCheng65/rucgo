/// 学校数据的服务：课表、日程、校园卡、成绩。插件包住它们，就改了全 App 看到的那一份——
/// 页面、磁贴、提醒、小组件、系统日历、Remi、迷你应用都从这里取（见 lib/state/plugged.dart）。
///
/// 缓存与快照里存的始终是学校给的原样，插件的改动在取出时才套上：停用插件立刻恢复，
/// 不用重新联网。
///
/// 课表是课的来源：插件改了课表，日程里对应的课自动跟着改（见 calendar/schedule_fill.dart 的
/// followTimetable），不用两处各改一遍。
///
/// 交给迷你应用的样子沿用能力层的，每一项另带 id：App 靠它认出是原来的哪一项，把没交给
/// 应用的字段（教室代码、班级全称这些）补回来。新加的一项不写 id。
library;

import '../capabilities/campus/academic.dart' show timetableJson;
import '../capabilities/campus/common.dart' show local, ymd;
import '../state/smartcard.dart' show DormPower;
import '../systems/graduate/course_tints.dart' show CourseTints;
import '../systems/graduate/grades.dart';
import '../systems/graduate/timetable.dart';
import '../systems/portal/schedule.dart';
import '../systems/smartcard/smartcard.dart';
import '../systems/undergraduate/transcript.dart';
import 'hook_trial.dart' show AskedData;
import 'js_plugin.dart';
import 'kernel.dart';

/// 取一份数据：[args] 是取哪一份，[school] 是学校给的那份。换掉来源的插件不等 [school]。
class DataRequest<A, T> {
  const DataRequest(this.args, this.school);

  final A args;
  final Future<T> school;
}

typedef DataService<A, T> = Method<DataRequest<A, T>, T>;

/// 应用的后台那份可能要现起（引擎加应用，云端约 0.2 秒，手机更慢），时限放宽。超时就用学校的。
const _policy = ServicePolicy(provide: Trust.user, timeout: Duration(seconds: 3));

/// 某个学期的课表。
const timetableData = DataService<Term, Timetable>('data.timetable@1', policy: _policy);

/// 一段日子（两端都含）的日程：课、校历、个人日程。课已经跟着 [timetableData] 改过。
const scheduleData = DataService<({DateTime from, DateTime to}), List<ScheduleDay>>('data.schedule@1', policy: _policy);

const cardAccountData = DataService<void, CardAccount>('data.card.account@1', policy: _policy);

/// 某个月的流水，键是那个月的头一天与类别。
const cardTradesData = DataService<(DateTime, TradeKind), List<Trade>>('data.card.trades@1', policy: _policy);

const dormPowerData = DataService<void, DormPower>('data.card.dorm@1', policy: _policy);

/// 全部成绩。研究生与本科来自两个系统，各是一种。
sealed class GradesData {
  const GradesData();
}

class GraduateGrades extends GradesData {
  const GraduateGrades(this.terms);

  final List<(Term, List<Grade>)> terms;
}

class UndergraduateGrades extends GradesData {
  const UndergraduateGrades(this.transcript);

  final UndergradTranscript transcript;
}

const gradesData = DataService<void, GradesData>('data.grades@1', policy: _policy);

/// App 自带的实现：学校给什么就是什么。
class SchoolDataPlugin extends Plugin {
  SchoolDataPlugin({this.asked});

  /// 记下每次的输入，试跑应用的改动用。
  final AskedData? asked;

  @override
  String get id => 'builtin.data';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) {
    void provide<A, T>(DataService<A, T> service) => scope.provide(service, (r) {
      asked?.data(service, r);
      return r.school;
    });
    provide(timetableData);
    provide(scheduleData);
    provide(cardAccountData);
    provide(cardTradesData);
    provide(dormPowerData);
    provide(gradesData);
  }
}

// ---------------------------------------------------------------------------
// 交给迷你应用的样子
// ---------------------------------------------------------------------------

typedef _Json = Map<String, Object?>;

List<_Json> _list(Object? json) => [for (final x in json! as List<Object?>) (x! as Map).cast<String, Object?>()];

/// 应用交回的几项还原成 Dart 的：内容没变的用回原来那个，改过的由 [build] 照原来那个补齐，
/// 没有 id 的是新加的。
List<T> _items<T>(Object? json, Map<String, (T, _Json)> before, T Function(_Json json, T? original) build) => [
  for (final item in _list(json))
    if (item['id'] case final String id)
      switch (before[id]) {
        (final original, final was) => _same(item, was) ? original : build(item, original),
        null => throw FormatException('没有 id 是 $id 的一项；新加的不要写 id'),
      }
    else
      build(item, null),
];

bool _same(Object? a, Object? b) => switch ((a, b)) {
  (final Map<Object?, Object?> a, final Map<Object?, Object?> b) =>
    {...a.keys, ...b.keys}.every((k) => _same(a[k], b[k])),
  (final List<Object?> a, final List<Object?> b) =>
    a.length == b.length && a.indexed.every((e) => _same(e.$2, b[e.$1])),
  _ => a == b,
};

Map<String, (T, _Json)> _byId<T>(List<T> items, List<_Json> json) => {
  for (final (i, item) in items.indexed) json[i]['id']! as String: (item, json[i]),
};

// 课表 ----------------------------------------------------------------------

/// 课表交给插件的样子：能力层的那份（见 timetableJson），课与每次上课各带 id。
Map<String, Object?> timetableDataJson(Timetable t) {
  final json = timetableJson(t);
  return {
    ...json,
    'courses': [
      for (final c in _list(json['courses']))
        {
          ...c,
          'meetings': [
            for (final (n, m) in _list(c['meetings']).indexed) {'id': '$n', ...m},
          ],
        },
    ],
  };
}

Timetable timetableFromData(Object? json, Timetable inner) {
  final was = timetableDataJson(inner);
  final wasCourses = {for (final c in _list(was['courses'])) c['id']! as String: c};
  final courses = <CourseTask>[];
  final meetings = <Meeting>[];
  // 第几周到第几周的位图：插件排到了原来没有的周次，就跟着加长。
  final got = _list((json! as Map)['courses']);
  final weekCount = [
    inner.weekCount,
    for (final c in got)
      for (final m in _list(c['meetings']))
        for (final w in m['weeks']! as List<Object?>) (w! as num).toInt(),
  ].reduce((a, b) => a > b ? a : b);
  for (final (i, c) in got.indexed) {
    final id = c['id'] as String?;
    final original = id == null
        ? null
        : inner.courses.where((o) => o.classCode == id).firstOrNull ??
              (throw FormatException('没有 id 是 $id 的课；新加的不要写 id'));
    final own = original == null ? const <Meeting>[] : inner.meetingsOf(original);
    final classCode = original?.classCode ?? 'plugin:$i:${c['name']}';
    final built = _items<Meeting>(
      c['meetings'],
      _byId(own, original == null ? const [] : _list(wasCourses[id]!['meetings'])),
      (m, o) => _meeting(m, o, classCode: classCode, inner: inner, weekCount: weekCount),
    );
    meetings.addAll(built);
    courses.add(_course(
      c,
      original,
      classCode: classCode,
      sameMeetings: original != null && built.length == own.length && built.indexed.every((e) => identical(e.$2, own[e.$1])),
    ));
  }
  meetings.sort(
    (a, b) => a.weekday != b.weekday ? a.weekday.compareTo(b.weekday) : a.fromPeriod.compareTo(b.fromPeriod),
  );
  return Timetable(
    term: inner.term,
    courses: courses,
    meetings: meetings,
    periodPlans: inner.periodPlans,
    firstMonday: inner.firstMonday,
  );
}

CourseTask _course(_Json c, CourseTask? o, {required String classCode, required bool sameMeetings}) {
  final name = c['name']! as String;
  return CourseTask(
    classCode: classCode,
    courseCode: c['code'] as String? ?? '',
    courseName: name,
    className: c['className'] as String? ?? name,
    teachers: c['teachers'] as String? ?? '',
    department: o?.department ?? '',
    campus: c['campus'] as String? ?? '',
    mode: o?.mode ?? '',
    // 学校写的上课安排原文：上课时间变过的就不再对，留空，界面照 meetings 写。
    placement: sameMeetings ? o!.placement : '',
    firstDay: o?.firstDay,
    remark: o?.remark ?? '',
  );
}

Meeting _meeting(
  _Json m,
  Meeting? o, {
  required String classCode,
  required Timetable inner,
  required int weekCount,
}) {
  final planCode = o?.planCode ?? inner.meetings.firstOrNull?.planCode ?? inner.periodPlans.keys.first;
  final weekday = (m['weekday']! as num).toInt();
  final from = (m['fromPeriod']! as num).toInt();
  final to = (m['toPeriod']! as num).toInt();
  final periods = {for (final p in inner.periodPlans[planCode]!) p.index};
  if (weekday < 1 || weekday > 7) throw FormatException('weekday 要在 1 到 7 之间，给的是 $weekday');
  if (from > to || !periods.contains(from) || !periods.contains(to)) {
    throw FormatException('没有第 $from 到第 $to 节');
  }
  final weeks = {for (final w in m['weeks']! as List<Object?>) (w! as num).toInt()};
  if (weeks.isEmpty || weeks.any((w) => w < 1)) throw const FormatException('weeks 要写有课的周次；这次课不上了就把它从 meetings 里去掉');
  final room = m['room'] as String? ?? '';
  return Meeting(
    classCode: classCode,
    weekday: weekday,
    fromPeriod: from,
    toPeriod: to,
    room: room,
    // 换了教室：课表里别处出现过的认得出代码，没见过的留空。
    roomCode: room == o?.room ? o!.roomCode : inner.meetings.where((x) => x.room == room).firstOrNull?.roomCode ?? '',
    weeksLabel: weeksLabel(weeks),
    weeks: [for (var w = 1; w <= weekCount; w++) weeks.contains(w) ? '1' : '0'].join(),
    planCode: planCode,
  );
}

/// 周次写成学校那样的「1-4,6-16」。
String weeksLabel(Set<int> weeks) {
  final sorted = weeks.toList()..sort();
  final out = <String>[];
  for (var i = 0; i < sorted.length;) {
    var j = i;
    while (j + 1 < sorted.length && sorted[j + 1] == sorted[j] + 1) {
      j++;
    }
    out.add(i == j ? '${sorted[i]}' : '${sorted[i]}-${sorted[j]}');
    i = j + 1;
  }
  return out.join(',');
}

/// 插件新加的课挑一个没人用的颜色，原来的不动。只在取出时算，不写回磁盘。
CourseTints tintsFor(Timetable timetable, CourseTints tints, {required int slots}) =>
    timetable.courses.every((c) => tints.slots.containsKey(c.classCode))
    ? tints
    : tints.reconcile([for (final c in timetable.courses) c.classCode], slotCount: slots);

final timetableDataJs = JsCodec<DataRequest<Term, Timetable>, Timetable>(
  method: timetableData,
  kept: true,
  encodeArgs: (r) => {'term': r.args.code},
  decodeArgs: (_, original) => original,
  encodeResult: timetableDataJson,
  decodeResult: timetableFromData,
);

// 日程 ----------------------------------------------------------------------

/// 日程交给应用的样子，日历能力（calendar.events.list）与插件共用。
List<Map<String, Object?>> scheduleJson(List<ScheduleDay> days) => [
  for (final day in days)
    for (final e in day.events)
      {
        'date': ymd(day.day),
        'title': e.title,
        'location': e.location,
        'note': e.note,
        'category': e.category,
        'start': local(e.from),
        'end': local(e.to),
        'allDay': e.allDay,
      },
];

List<_Json> _scheduleItems(List<ScheduleDay> days) => [
  for (final (i, e) in scheduleJson(days).indexed) {'id': '$i', ...e},
];

List<ScheduleDay> scheduleFromData(Object? json, List<ScheduleDay> inner) {
  final events = [for (final d in inner) ...d.events];
  final dates = <String, List<ScheduleEvent>>{for (final d in inner) ymd(d.day): []};
  final got = _list(json);
  final built = _items<ScheduleEvent>(json, _byId(events, _scheduleItems(inner)), _event);
  for (final (i, e) in built.indexed) {
    // 挪到了这一段以外的日子：这里不显示，取到那段日子时插件会再改一次。
    dates[got[i]['date']]?.add(e);
  }
  return [
    for (final d in inner)
      ScheduleDay(
        day: d.day,
        events: dates[ymd(d.day)]!
          ..sort((a, b) => a.allDay != b.allDay ? (a.allDay ? -1 : 1) : a.from.compareTo(b.from)),
      ),
  ];
}

ScheduleEvent _event(_Json e, ScheduleEvent? o) {
  final day = DateTime.parse(e['date']! as String);
  // 整天的事在 App 里写成 00:00 到 23:59（见 [ScheduleEvent.allDay]）。
  final allDay = e['allDay'] == true;
  final category = e['category'] as String? ?? '';
  DateTime at(String key) {
    final t = DateTime.parse(e[key]! as String).toLocal();
    return DateTime(day.year, day.month, day.day, t.hour, t.minute, t.second);
  }

  final from = allDay ? day : at('start');
  final to = allDay ? DateTime(day.year, day.month, day.day, 23, 59) : at('end');
  if (to.isBefore(from)) throw FormatException('「${e['title']}」结束早于开始');
  return ScheduleEvent(
    title: e['title']! as String,
    location: e['location'] as String? ?? '',
    note: e['note'] as String? ?? '',
    category: category,
    categoryId: o != null && o.category == category
        ? o.categoryId
        : switch (category) {
            '课表' => ScheduleEvent.courseCategory,
            '校历' => -5,
            _ => 0,
          },
    from: from,
    to: to,
  );
}

final scheduleDataJs = JsCodec<DataRequest<({DateTime from, DateTime to}), List<ScheduleDay>>, List<ScheduleDay>>(
  method: scheduleData,
  kept: true,
  encodeArgs: (r) => {'from': ymd(r.args.from), 'to': ymd(r.args.to)},
  decodeArgs: (_, original) => original,
  encodeResult: _scheduleItems,
  decodeResult: scheduleFromData,
);

// 校园卡 --------------------------------------------------------------------

final cardAccountDataJs = JsCodec<DataRequest<void, CardAccount>, CardAccount>(
  method: cardAccountData,
  kept: true,
  encodeArgs: (_) => const {},
  decodeArgs: (_, original) => original,
  encodeResult: cardAccountJson,
  decodeResult: (json, inner) {
    final m = (json! as Map).cast<String, Object?>();
    return CardAccount(
      balance: (m['balance']! as num).round(),
      statusLabel: m['status']! as String,
      validUntil: DateTime.parse(m['validUntil']! as String),
      lastTradeAt: switch (m['lastTradeAt']) {
        final String at => DateTime.parse(at),
        _ => null,
      },
      serial: inner.serial,
      holder: inner.holder,
      kind: inner.kind,
    );
  },
);

Map<String, Object?> cardAccountJson(CardAccount a) => {
  'balance': a.balance,
  'status': a.statusLabel,
  'validUntil': ymd(a.validUntil),
  if (a.lastTradeAt case final at?) 'lastTradeAt': local(at),
};

Map<String, Object?> dormJson(DormPower d) => {
  if (d.dorm case final dorm?) ...{'building': dorm.building.name, 'room': dorm.room.number},
  if (d.power case final power?) ...{'kwh': power.kwh, 'pricePerKwh': power.pricePerKwh},
};

List<_Json> _tradesJson(List<Trade> trades) => [
  for (final (i, t) in trades.indexed) {'id': '$i', ...tradeJson(t)},
];

Map<String, Object?> tradeJson(Trade t) => {'at': local(t.at), 'merchant': t.merchant, 'kind': t.kind, 'amount': t.amount};

final cardTradesDataJs = JsCodec<DataRequest<(DateTime, TradeKind), List<Trade>>, List<Trade>>(
  method: cardTradesData,
  kept: true,
  encodeArgs: (r) => {'month': ymd(r.args.$1).substring(0, 7), 'only': r.args.$2.name},
  decodeArgs: (_, original) => original,
  encodeResult: _tradesJson,
  decodeResult: (json, inner) => _items<Trade>(
    json,
    _byId(inner, _tradesJson(inner)),
    (t, o) => Trade(
      merchant: t['merchant']! as String,
      kind: t['kind'] as String? ?? '',
      amount: (t['amount']! as num).round(),
      at: DateTime.parse(t['at']! as String),
      terminal: o?.terminal ?? '',
    ),
  ),
);

final dormPowerDataJs = JsCodec<DataRequest<void, DormPower>, DormPower>(
  method: dormPowerData,
  kept: true,
  encodeArgs: (_) => const {},
  decodeArgs: (_, original) => original,
  encodeResult: dormJson,
  decodeResult: (json, inner) {
    final m = (json! as Map).cast<String, Object?>();
    return DormPower(inner.dorm, switch ((m['kwh'], m['pricePerKwh'])) {
      (final num kwh, final num price) => Electricity(kwh: kwh.toDouble(), pricePerKwh: price.toDouble()),
      _ => null,
    });
  },
);

// 成绩 ----------------------------------------------------------------------

/// 一门课的成绩，两种来源共有的几项。
Map<String, Object?> gradeJson(Object course, String term) {
  final (name, category, credits, score, point, teacher) = switch (course) {
    final Grade g => (g.course, g.category, g.credits as num, g.score, g.gradePoint, g.teacher),
    final UndergradCourse c => (c.name, c.category, c.credits, c.score, c.gradePoint, c.teacher),
    _ => throw ArgumentError('不认识的成绩：$course'),
  };
  return {
    'term': term,
    'course': name,
    'category': category,
    'credits': credits,
    'score': score,
    'gradePoint': ?point,
    'teacher': teacher,
  };
}

List<(String, Object)> _courses(GradesData data) => switch (data) {
  GraduateGrades(:final terms) => [
    for (final (term, grades) in terms)
      for (final g in grades) (term.name, g),
  ],
  UndergraduateGrades(:final transcript) => [
    for (final term in transcript.terms)
      for (final c in term.courses) (term.name, c),
  ],
};

List<_Json> _gradesJson(GradesData data) => [
  for (final (i, (term, course)) in _courses(data).indexed) {'id': '$i', ...gradeJson(course, term)},
];

GradesData gradesFromData(Object? json, GradesData inner) {
  final got = _list(json);
  final before = _byId([for (final (_, c) in _courses(inner)) c], _gradesJson(inner));
  // 按学期归拢：原有学期的先后不变，新出现的排在最前（学期一向是新的在前）。
  List<(String, List<T>)> grouped<T>(List<T> items, List<String> known) {
    final by = <String, List<T>>{};
    for (final (i, item) in items.indexed) {
      (by[got[i]['term']! as String] ??= []).add(item);
    }
    return [
      for (final name in [for (final n in by.keys) if (!known.contains(n)) n, ...known]) (name, by[name] ?? const []),
    ];
  }

  switch (inner) {
    case GraduateGrades(:final terms):
      final byName = {for (final (t, _) in terms) t.name: t};
      Term term(String name) => byName[name] ?? Term(code: '', name: name);
      final grades = _items<Object>(json, before, (g, o) {
        o as Grade?;
        return Grade(
          term: term(g['term']! as String),
          code: o?.code ?? '',
          course: g['course']! as String,
          category: g['category'] as String? ?? '',
          credits: (g['credits']! as num).toDouble(),
          score: g['score']! as String,
          scale: o?.scale ?? '',
          passed: o?.passed ?? true,
          attempt: o?.attempt ?? '',
          teacher: g['teacher'] as String? ?? '',
          percent: o?.percent,
          gradePoint: g['gradePoint'] as num?,
        );
      });
      return GraduateGrades([
        for (final (name, rows) in grouped(grades.cast<Grade>(), [...byName.keys]))
          if (rows.isNotEmpty) (term(name), rows),
      ]);
    case UndergraduateGrades(:final transcript):
      final byName = {for (final t in transcript.terms) t.name: t};
      final courses = _items<Object>(json, before, (g, o) {
        o as UndergradCourse?;
        return UndergradCourse(
          name: g['course']! as String,
          category: g['category'] as String? ?? '',
          nature: o?.nature ?? '',
          credits: g['credits']! as num,
          score: g['score']! as String,
          gradePoint: g['gradePoint'] as num?,
          teacher: g['teacher'] as String? ?? '',
          department: o?.department ?? '',
          exam: o?.exam ?? '',
          flag: o?.flag ?? '',
          components: o?.components ?? const [],
        );
      });
      return UndergraduateGrades(
        UndergradTranscript([
          for (final (name, rows) in grouped(courses.cast<UndergradCourse>(), [...byName.keys]))
            // 已得学分、平均绩点是学校算好的，不跟着改。
            if (rows.isNotEmpty || byName[name]!.courses.isEmpty)
              UndergradTerm(
                name: name,
                earnedCredits: byName[name]?.earnedCredits ?? 0,
                gpa: byName[name]?.gpa ?? '',
                gradedCredits: byName[name]?.gradedCredits ?? 0,
                gradedPoints: byName[name]?.gradedPoints ?? 0,
                courses: rows,
              ),
        ], withheld: transcript.withheld),
      );
  }
}

final gradesDataJs = JsCodec<DataRequest<void, GradesData>, GradesData>(
  method: gradesData,
  kept: true,
  encodeArgs: (_) => const {},
  decodeArgs: (_, original) => original,
  encodeResult: _gradesJson,
  decodeResult: gradesFromData,
);

/// 开放给迷你应用的数据服务。
final dataServiceCodecs = <String, JsCodec<dynamic, dynamic>>{
  for (final JsCodec<dynamic, dynamic> c in [
    timetableDataJs,
    scheduleDataJs,
    cardAccountDataJs,
    cardTradesDataJs,
    dormPowerDataJs,
    gradesDataJs,
  ])
    c.method.name: c,
};

// 形状（SDK 的类型由它们生成，见 plugin_types.dart）--------------------------

const _id = {
  'optional': {'string': '编号，改了别的也照原样留着；新加的不写'},
};

const _optionalText = {'optional': 'string'};

const timetableMeetingShape = {
  'id': _id,
  'weekday': {'number': '星期几，1 是星期一'},
  'fromPeriod': {'number': '从第几节'},
  'toPeriod': {'number': '到第几节'},
  'start': {
    'optional': {'string': 'HH:mm。由节次算出，改它不起作用，改节次'},
  },
  'end': _optionalText,
  'room': 'string',
  'weeks': {'list': 'number'},
};

const timetableCourseShape = {
  'id': _id,
  'code': _optionalText,
  'name': 'string',
  'className': {
    'optional': {'string': '班级名，带班号'},
  },
  'teachers': _optionalText,
  'campus': _optionalText,
  'meetings': {
    'list': {'ref': 'CourseMeeting'},
  },
};

const timetableDataShape = {
  'term': {'code': 'string', 'name': 'string'},
  'firstMonday': {
    'optional': {'string': '第一周的星期一，YYYY-MM-DD；推不出时没有'},
  },
  'weeks': {'number': '这学期几周'},
  'courses': {
    'list': {'ref': 'TimetableCourse'},
  },
};

const scheduleItemShape = {
  'id': _id,
  'date': {'string': '哪一天，YYYY-MM-DD'},
  'title': 'string',
  'location': _optionalText,
  'note': _optionalText,
  'category': {
    'optional': {'string': '「课表」「校历」，自己加的写什么都行'},
  },
  'start': {'string': '本地时间，YYYY-MM-DDTHH:mm:ss'},
  'end': 'string',
  'allDay': {'optional': 'boolean'},
};

const cardAccountShape = {
  'balance': {'number': '余额，单位分'},
  'status': 'string',
  'validUntil': 'string',
  'lastTradeAt': _optionalText,
};

const tradeItemShape = {
  'id': _id,
  'at': {'string': '本地时间，YYYY-MM-DDTHH:mm:ss'},
  'merchant': 'string',
  'kind': _optionalText,
  'amount': {'number': '单位分，支出为负'},
};

const dormShape = {
  'building': {
    'optional': {'string': '没绑宿舍时没有。改它不起作用'},
  },
  'room': _optionalText,
  'kwh': {
    'optional': {'number': '剩余电量，取不到时没有'},
  },
  'pricePerKwh': {'optional': 'number'},
};

const gradeItemShape = {
  'id': _id,
  'term': {'string': '学期名'},
  'course': 'string',
  'category': _optionalText,
  'credits': 'number',
  'score': {'string': '学校给的原文，可能是「优秀」「通过」'},
  'gradePoint': {'optional': 'number'},
  'teacher': _optionalText,
};
