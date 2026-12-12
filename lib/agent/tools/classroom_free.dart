import '../../systems/undergraduate/free_rooms.dart';
import '../places/nearby.dart';
import '../results.dart';
import '../tool.dart';
import 'format.dart';

/// 空教室：某天某个大节各教学楼空着几间，或某栋楼空着哪几间。
class ClassroomFreeTool extends AgentTool {
  const ClassroomFreeTool();

  /// 某栋楼最多列几间。
  static const maxRooms = 30;

  @override
  String get name => 'classroom_free';

  @override
  String get returns => '{date: string, results: ({period: string, building: string, free: number, rooms: string[]} | {period: string, buildings: {name: string, campus: string, free: number}[]})[]}（给了 building 是前一种，没给是后一种）';

  @override
  String get description => '查空教室（上自习用，不需要预约）。问「现在哪有空教室」「明天上午公教一楼有没有空教室」时用。'
      'date 是哪一天（YYYY-MM-DD），不给就是今天；period 是第几大节（从 1 起）；'
      '不给 period 时，查今天就从还没结束的下一个大节查起，查别的日子就查全天每个大节。'
      'building 是教学楼名称里的关键字，给了就列出那栋楼空着的教室，不给就列出各楼空几间。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'date': {'type': 'string', 'description': '哪一天，YYYY-MM-DD'},
          'period': {'type': 'integer', 'description': '第几大节，从 1 起'},
          'building': {'type': 'string', 'description': '教学楼名称里的关键字'},
        },
      };

  @override
  Set<String> get sites => {Sites.undergraduate};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => ClassroomsTopic(args.date('date') ?? context.today);

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final date = args.date('date') ?? context.today;
    final period = args.integer('period');
    final building = args.string('building');
    final data = context.data;
    final term = await data.roomTerm();
    if (term.slotOf(date) == null) {
      throw ToolUnavailable('${ymd(date)} 不在本学期（${term.code}，${ymd(term.firstMonday)} 起 ${term.weeks} 周）的教学周里，没有空教室可查。');
    }
    final periods = term.periods;
    final List<int> indices;
    if (period != null) {
      if (period < 1 || period > periods.length) {
        throw ToolArgumentError('period 应在 1 到 ${periods.length} 之间：'
            '${[for (final (i, p) in periods.indexed) '${i + 1} ${p.name}'].join('、')}');
      }
      indices = [period - 1];
    } else if (date == context.today) {
      final now = context.now.difference(context.today);
      final next = periods.indexWhere((p) => p.to > now);
      if (next < 0) throw const ToolUnavailable('今天的大节都已经结束了。可以查明天。');
      indices = [next];
    } else {
      indices = [for (var i = 0; i < periods.length; i++) i];
    }

    // 查今天时按离用户多远排：别的日子此刻的位置没有意义。
    final near = date == context.today ? await Nearby.of(context) : null;
    double? meters(BuildingVacancy b) => near?.metersTo([b.name]);
    String label(RoomPeriod p) => '${p.name} ${clockOf(p.from)}-${clockOf(p.to)}';
    final result = <Map<String, Object?>>[];
    var total = 0;
    for (final i in indices) {
      final p = periods[i];
      final vacancies = await data.vacancies(date, i);
      if (building == null) {
        result.add({
          'period': label(p),
          'buildings': [
            for (final b in near == null ? vacancies : near.sort(vacancies, meters))
              if (b.free > 0)
                {
                  'name': b.name,
                  if (b.campus.isNotEmpty) 'campus': b.campus,
                  'free': b.free,
                  ...?near?.fields(meters(b)),
                },
          ],
        });
        total += vacancies.fold(0, (sum, b) => sum + b.free);
        continue;
      }
      final hits = vacancies.where((b) => b.name.contains(building)).toList();
      if (hits.isEmpty) {
        throw ToolArgumentError('没有名称含「$building」的教学楼。有：${[for (final b in vacancies) b.name].join('、')}');
      }
      for (final b in hits) {
        final rooms = await data.freeRooms(date, i, b);
        total += rooms.length;
        result.add({
          'period': label(p),
          'building': b.name,
          ...?near?.fields(meters(b)),
          'free': rooms.length,
          'rooms': [for (final r in rooms.take(maxRooms)) r.type.isEmpty ? r.name : '${r.name}（${r.type}）'],
        });
      }
    }
    return ToolOutput(
      data: {
        'date': '${ymd(date)}（${weekdayName(date)}）',
        if (near != null) 'distance': near.basis,
        'results': result,
      },
      counts: {DataKind.classrooms: total},
      location: near?.use,
    );
  }
}
