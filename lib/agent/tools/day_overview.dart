import '../../agenda/agenda.dart';
import '../../systems/portal/schedule.dart';
import '../../systems/undergraduate/exams.dart';
import '../actions.dart';
import '../assistant_data.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'agenda.dart';
import 'format.dart';

/// 某一天或几天要做什么：课、校历里的调课与放假、个人日程、考试、已有的预约、截止的待办。
class DayOverviewTool extends AgentTool {
  const DayOverviewTool();

  /// 一次最多看几天。日程要按周取，再长就是好几次请求，也很少有人这样问。
  static const maxDays = 14;

  /// 范围不超过这几天时才配课程卡：一周七张卡片排下来，比文字还难读。
  static const cardDays = 3;

  static const _parts = {'courses', 'calendar', 'events', 'exams', 'reservations', 'todos'};

  @override
  String get name => 'day_overview';

  @override
  String get description => '''
查询某天或某几天的安排，包括课程、校历、个人日程、考试、预约和当天截止的待办。没有交的作业也在待办中。
- 查一天传 date，查一段传 from 和 to，最多 14 天；都不传时查今天。范围包含今天时，附带已过期的待办。
- 查全部考试或全部待办：include 只传 exams 或 todos，不传日期。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'date': {'type': 'string', 'description': '查哪一天，YYYY-MM-DD'},
          'from': {'type': 'string', 'description': '一段的第一天，YYYY-MM-DD'},
          'to': {'type': 'string', 'description': '一段的最后一天（含），YYYY-MM-DD'},
          'include': {
            'type': 'array',
            'items': {'type': 'string', 'enum': _parts.toList()},
            'description': '只需要其中几类时传入：courses 课程、calendar 校历、events 个人日程、exams 考试、'
                'reservations 预约、todos 待办。不给就全要。',
          },
        },
      };

  @override
  Set<String> get sites => {Sites.portal, Sites.undergraduate, Sites.booking, Sites.hall};

  /// 只要考试：考试一次就取回全部，不按天取，范围不设上限。
  static bool _examsOnly(Set<String> parts) => parts.length == 1 && parts.single == 'exams';

  /// 只要待办又没给日期：不按天列，没有截止的也在内。
  static bool _todosOnly(Set<String> parts, ToolArgs args) =>
      parts.length == 1 &&
      parts.single == 'todos' &&
      args.raw['date'] == null &&
      args.raw['from'] == null &&
      args.raw['to'] == null;

  (DateTime, DateTime) _range(ToolArgs args, DateTime today, {bool examsOnly = false}) {
    final date = args.date('date');
    final from = args.date('from');
    final to = args.date('to');
    if (date != null) return (date, date);
    if (from == null && to == null) return (today, today);
    final start = from ?? to!;
    final end = to ?? from!;
    if (end.isBefore(start)) throw const ToolArgumentError('to 不能早于 from');
    if (!examsOnly && end.difference(start).inDays >= maxDays) {
      throw const ToolArgumentError('一次最多查 $maxDays 天，请把范围缩小或分几次查；只查考试时 include 只给 exams，不限天数');
    }
    return (start, end);
  }

  /// 只查考试时的范围：给了日期按日期，都没给为空（全部）。
  (DateTime, DateTime)? _examRange(ToolArgs args, DateTime today) =>
      args.raw['date'] == null && args.raw['from'] == null && args.raw['to'] == null
          ? null
          : _range(args, today, examsOnly: true);

  @override
  StepTopic topic(ToolArgs args, ToolContext context) {
    final parts = args.choices('include', _parts) ?? _parts;
    if (_examsOnly(parts)) {
      final range = _examRange(args, context.today);
      return ExamsTopic(range?.$1, range?.$2);
    }
    if (_todosOnly(parts, args)) return const TodosTopic();
    final (from, to) = _range(args, context.today);
    return DayTopic(from, to);
  }

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final parts = args.choices('include', _parts) ?? _parts;
    if (_examsOnly(parts)) return _exams(context, _examRange(args, context.today));
    if (_todosOnly(parts, args)) return _allTodos(context);
    final (from, to) = _range(args, context.today);
    final data = context.data;
    final missing = <Map<String, Object?>>[];
    final missingKinds = <DataKind>{};

    final days = <DateTime, Map<String, Object?>>{
      for (final d in daysBetween(from, to)) d: {'date': ymd(d), 'weekday': weekdayName(d)},
    };
    List<Object?> listOf(DateTime day, String key) =>
        (days[dayOf(day)]![key] ??= <Object?>[]) as List<Object?>;

    final counts = <DataKind, int>{};
    void count(DataKind kind) => counts[kind] = (counts[kind] ?? 0) + 1;
    final cards = <AssistantCard>[];
    final items = <String, ViewItem>{};
    // 每天上了时间线的几条，按时刻排成默认写法。
    final placed = <DateTime, List<(String, ViewItem)>>{};
    String give(String id, ViewItem item, DateTime day) {
      items[id] = item;
      (placed[dayOf(day)] ??= []).add((id, item));
      return id;
    }

    // 日程：课、校历、个人日程都在这一份里，按周取（区间长了课会整类消失）。
    if (parts.contains('courses') || parts.contains('calendar') || parts.contains('events')) {
      try {
        final schedule = <ScheduleDay>[];
        for (var start = from; !start.isAfter(to); start = DateTime(start.year, start.month, start.day + 7)) {
          final end = DateTime(start.year, start.month, start.day + 6);
          schedule.addAll(await data.schedule(start, end.isAfter(to) ? to : end));
        }
        // 班级名换成课程名、配上课程色，只读本机的课表缓存。取不到时课照样列出，用
        // 日程里的班级名，并在 missing 里说明。
        Map<String, ({String course, int tint})> tints = const {};
        if (parts.contains('courses')) {
          try {
            tints = await data.courseTints();
          } on Object catch (error) {
            missing.add(failureEntry('课程名与配色（课程以班级名列出）', error));
          }
        }
        for (final day in schedule) {
          if (!days.containsKey(day.day)) continue;
          final courses = <CourseEntry>[];
          final notes = <String>[];
          for (final e in day.events) {
            switch (e.categoryId) {
              case -2 when parts.contains('courses'):
                final name = tints[e.title]?.course ?? e.title;
                final course = CourseEntry(
                    name: name, location: e.location, from: e.from, to: e.to, tint: tints[e.title]?.tint);
                listOf(day.day, 'courses').add({
                  'id': give(context.refs.name('c', '${e.from.toIso8601String()} $name'), CourseItem(course), day.day),
                  'time': '${hm(e.from)}-${hm(e.to)}',
                  'name': name,
                  if (e.location.isNotEmpty) 'place': e.location,
                  if (_teacher(e.note) case final String teacher) 'teacher': teacher,
                });
                count(DataKind.courses);
                courses.add(course);
              case CalendarNotes.category when parts.contains('calendar'):
                listOf(day.day, 'calendar').add(e.title);
                notes.add(e.title);
                count(DataKind.calendar);
              case -2 || CalendarNotes.category:
                break;
              default:
                if (!parts.contains('events')) break;
                listOf(day.day, 'events').add({
                  'id': give(
                    context.refs.name('ev', '${e.from.toIso8601String()} ${e.title}'),
                    EventItem(title: e.title, place: e.location, from: e.from, to: e.to, allDay: e.allDay),
                    day.day,
                  ),
                  'time': e.allDay ? '全天' : '${hm(e.from)}-${hm(e.to)}',
                  'title': e.title,
                  if (e.location.isNotEmpty) 'place': e.location,
                });
                count(DataKind.events);
            }
          }
          if (parts.contains('courses') && days.length <= cardDays && courses.isNotEmpty) {
            cards.add(CoursesCard(day: day.day, courses: courses, notes: notes));
          }
        }
      } on Object catch (error) {
        missing.add(failureEntry('课程、校历与个人日程', error));
        missingKinds.addAll([DataKind.courses, DataKind.calendar, DataKind.events]);
      }
    }

    if (parts.contains('events')) {
      try {
        for (final e in await data.ownEvents(from, to)) {
          // 跨天的每天都列，与门户日程的写法一样。
          for (final day in days.keys) {
            if (!e.on(day)) continue;
            final own = describeOwnEvent(e, context);
            give(own.id, own.item, day);
            listOf(day, 'events').add(own.data);
            count(DataKind.events);
          }
        }
      } on Object catch (error) {
        missing.add(failureEntry('自己添加的日程', error));
        missingKinds.add(DataKind.events);
      }
    }

    final overdue = <Object?>[];
    final todoIds = <String>[];
    if (parts.contains('todos')) {
      try {
        final todos = await data.agendaTodos();
        for (final todo in todos.open) {
          final day = todo.due?.date;
          if (day == null || day.isAfter(to)) continue;
          final late = day.isBefore(from);
          // 过了期还没做的，只在问到今天时提。
          if (late && !days.containsKey(context.today)) continue;
          final d = describeTodo(todo, context);
          items[d.id] = d.item;
          todoIds.add(d.id);
          (late ? overdue : listOf(day, 'todos')).add(d.data);
          count(DataKind.todos);
        }
        missing.addAll(_failed(todos.failed));
      } on Object catch (error) {
        missing.add(failureEntry('待办', error));
        missingKinds.add(DataKind.todos);
      }
    }

    final undated = <Object?>[];
    if (parts.contains('exams')) {
      try {
        for (final (batch, exams) in await data.exams()) {
          for (final exam in exams) {
            final id = context.refs.name('ex', '${exam.course} ${exam.time}');
            items[id] = ExamItem(course: exam.course, time: exam.time, place: exam.room, seat: exam.seat);
            final entry = {
              'id': id,
              'course': exam.course,
              'time': exam.time,
              ..._examEnd(exam),
              'batch': batch.name,
              'place': ?exam.room,
              'seat': ?exam.seat,
              if (exam.conflict) 'conflict': '与其他考试时间冲突',
            };
            final day = exam.slot?.day;
            if (day == null) {
              undated.add(entry);
            } else if (days.containsKey(day)) {
              (placed[day] ??= []).add((id, items[id]!));
              listOf(day, 'exams').add(entry);
              count(DataKind.exams);
            }
          }
        }
      } on Object catch (error) {
        missing.add(failureEntry('考试', error));
        missingKinds.add(DataKind.exams);
      }
    }

    final community = <Object?>[];
    if (parts.contains('reservations')) {
      try {
        for (final r in await data.reservations()) {
          if (!r.active || !days.containsKey(r.date)) continue;
          // 与 booking_cancel 同一种编号：要取消时直接交给它。
          final id = context.refs.put('bk', 'room:${r.site.system.id.name}:${r.id}', RoomRecord(r));
          give(id, ReservationItem(place: r.roomName, status: r.statusText, date: r.date, from: r.from, to: r.to), r.date);
          listOf(r.date, 'reservations').add({
            'id': id,
            'time': '${clockOf(r.from)}-${clockOf(r.to)}',
            'place': r.roomName,
            'status': r.statusText,
            if (r.signText.isNotEmpty) 'sign': r.signText,
          });
          count(DataKind.reservations);
        }
      } on Object catch (error) {
        missing.add(failureEntry('空间预约', error));
        missingKinds.add(DataKind.reservations);
      }
      try {
        // 成长空间的记录只有一句拼好的时段，不带日期，分不到某一天，单列。
        for (final o in await data.communityOrders()) {
          if (!o.cancellable) continue;
          final id = context.refs.put('bk', 'community:${o.id}', CommunityRecord(o));
          items[id] = ReservationItem(place: o.resourceName, status: o.statusText, periodText: o.periodText);
          community.add({'id': id, 'place': o.resourceName, 'period': o.periodText, 'status': o.statusText});
          count(DataKind.communityReservations);
        }
      } on Object catch (error) {
        missing.add(failureEntry('成长空间预约', error));
        missingKinds.add(DataKind.communityReservations);
      }
    }

    // 默认写法：范围不长时每天一条时间线，按时刻排；没有确切时刻的（全天日程、认不
    // 出时刻的考试）排在最后。
    final view = [
      if (days.length <= cardDays)
        for (final day in days.keys)
          if (placed[day] case final List<(String, ViewItem)> list when list.isNotEmpty)
            viewLine(
              ViewLayout.timeline,
              [for (final (id, _) in ([...list]..sort(_byStart))) id],
              title: dayTitle(day),
            ),
      if (days.length <= cardDays && todoIds.isNotEmpty) viewLine(ViewLayout.list, todoIds, title: '待办'),
    ];
    return ToolOutput(
      items: items,
      data: {
        if (view.isNotEmpty) 'view': view.join('\n'),
        'days': days.values.toList(),
        if (overdue.isNotEmpty) 'overdue_todos': overdue,
        if (undated.isNotEmpty) 'exams_without_date': {'note': '学校系统给的考试时间里认不出日期，或日期与星期对不上，原样列出', 'items': undated},
        if (community.isNotEmpty)
          'community_reservations': {'note': '成长空间的预约记录不带日期，这里是还在生效的几条', 'items': community},
        if (missing.isNotEmpty) 'unavailable': missing,
      },
      counts: counts,
      missing: missingKinds,
      cards: cards,
    );
  }

  static List<Map<String, Object?>> _failed(List<SourceState> sources) => [
        for (final s in sources)
          failureEntry(switch (s.source) {
            AgendaSource.evaluation => '评教（待办的一个来源）',
            AgendaSource.fees => '缴费（待办的一个来源）',
            AgendaSource.repair => '报修（待办的一个来源）',
            _ => '待办',
          }, s.error ?? '没有取到'),
      ];

  /// 全部没做完的，与最近做完的几件。
  Future<ToolOutput> _allTodos(ToolContext context) async {
    final AgendaTodoList todos;
    try {
      todos = await context.data.agendaTodos();
    } on Object catch (error) {
      return ToolOutput(data: {'unavailable': [failureEntry('待办', error)]}, missing: {DataKind.todos});
    }
    final open = [for (final t in todos.open) describeTodo(t, context)];
    final done = [for (final t in todos.done.take(10)) describeTodo(t, context)];
    return ToolOutput(
      items: {for (final d in [...open, ...done]) d.id: d.item},
      data: {
        if (open.isNotEmpty) 'view': viewLine(ViewLayout.list, [for (final d in open) d.id], title: '待办'),
        'todos': [for (final d in open) d.data],
        if (done.isNotEmpty) 'recently_done': [for (final d in done) d.data],
        if (todos.failed.isNotEmpty) 'unavailable': _failed(todos.failed),
      },
      counts: {DataKind.todos: open.length},
      missing: {if (todos.failed.isNotEmpty) DataKind.todos},
    );
  }

  /// 只查考试：按日期排成一列，认不出日期的排在后面。[range] 为空是全部。
  Future<ToolOutput> _exams(ToolContext context, (DateTime, DateTime)? range) async {
    final List<(ExamBatch, List<Exam>)> batches;
    try {
      batches = await context.data.exams();
    } on Object catch (error) {
      return ToolOutput(
        data: {'unavailable': [failureEntry('考试', error)]},
        missing: {DataKind.exams},
      );
    }
    final dated = <(DateTime, String, Map<String, Object?>)>[];
    final undated = <Map<String, Object?>>[];
    final items = <String, ViewItem>{};
    for (final (batch, exams) in batches) {
      for (final exam in exams) {
        final day = exam.slot?.day;
        if (day != null && range != null && (day.isBefore(range.$1) || day.isAfter(range.$2))) continue;
        final id = context.refs.name('ex', '${exam.course} ${exam.time}');
        items[id] = ExamItem(course: exam.course, time: exam.time, place: exam.room, seat: exam.seat);
        final entry = {
          'id': id,
          'course': exam.course,
          if (day != null) 'date': '${ymd(day)}（${weekdayName(day)}）',
          'time': exam.time,
          ..._examEnd(exam),
          'batch': batch.name,
          'place': ?exam.room,
          'seat': ?exam.seat,
          if (exam.conflict) 'conflict': '与其他考试时间冲突',
        };
        if (day == null) {
          undated.add(entry);
        } else {
          dated.add((day, exam.time, entry));
        }
      }
    }
    dated.sort((a, b) {
      final byDay = a.$1.compareTo(b.$1);
      return byDay != 0 ? byDay : a.$2.compareTo(b.$2);
    });
    final ids = [for (final (_, _, e) in dated) e['id']! as String, for (final e in undated) e['id']! as String];
    final total = dated.length + undated.length;
    return ToolOutput(
      items: items,
      data: {
        if (range != null) 'range': '${ymd(range.$1)} 至 ${ymd(range.$2)}',
        if (ids.isNotEmpty) 'view': viewLine(ViewLayout.list, ids, title: '考试安排'),
        'exams': [for (final (_, _, e) in dated) e],
        if (undated.isNotEmpty) 'exams_without_date': {'note': '学校系统给的考试时间里认不出日期，或日期与星期对不上，原样列出', 'items': undated},
        if (total == 0)
          'note': range == null
              ? '学校系统里还没有排出考试'
              : '这段时间里没有考试',
      },
      counts: {DataKind.exams: total},
    );
  }

  static int _byStart((String, ViewItem) a, (String, ViewItem) b) {
    final x = a.$2.start, y = b.$2.start;
    if (x == null) return y == null ? 0 : 1;
    if (y == null) return -1;
    return x.compareTo(y);
  }

  /// 课表同步过来的说明形如「课程:网络与通信01;上课时间：星期1 第7～9节;老师:鄂金龙」。
  static String? _teacher(String note) =>
      RegExp(r'老师[:：]\s*([^;；]+)').firstMatch(note)?.group(1)?.trim();

  /// 学校不给结束时间的，告诉模型这半天按占用算，免得它推算几点考完、把后面当成空闲。
  static Map<String, Object?> _examEnd(Exam exam) => switch (exam.slot) {
        (:final to, endKnown: false, day: _, from: _) => {
            'end': '学校未公布，以老师通知为准；${clockOf(to)} 前按占用处理',
          },
        _ => const {},
      };
}
