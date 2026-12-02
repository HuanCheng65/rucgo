/// 任务的检查：跑一个只读工具，从结果里由代码取出候选。每个能用的工具各有一份取法，
/// 不认的工具在建任务时就拒掉（见 [TaskCheck.tools]）。
library;

import '../results.dart';
import '../tool.dart';
import '../tools/activities.dart';
import '../tools/grades_search.dart';
import '../tools/hall_status.dart';
import '../tools/space_search.dart';
import '../views.dart';
import '../tools/format.dart';
import 'scope_match.dart';
import 'task.dart';

/// 检查用的只读工具。campus_search 要站点目录，由调用方给。
AgentTool checkTool(String name, {required AgentTool Function() campusSearch}) => switch (name) {
      'space_search' => const SpaceSearchTool(),
      'grades_search' => const GradesSearchTool(),
      'hall_status' => const HallStatusTool(),
      'activity_search' => const ActivitySearchTool(),
      'campus_search' => campusSearch(),
      _ => throw ToolArgumentError('检查只能用 ${TaskCheck.tools.join('、')}，收到的是「$name」'),
    };

/// 一个候选：值得说的一条（一处空位、一门新成绩、一条有了结果的申请、一条新通知）。
class Candidate {
  const Candidate({required this.key, required this.title, this.space, this.activity});

  /// 认同一条用的指纹：同一条在下一次检查里还是这个。
  final String key;

  /// 写给用户的一句（「明德楼 · 305 12月4日 14:00–17:00 空着」）。
  final String title;

  /// 空间候选的真实数据，自动预约比对授权用。
  final SpaceCandidate? space;

  /// 活动候选，自动报名比对授权用。
  final ActivityCandidate? activity;
}

/// 跑一次检查，取出候选。[output] 是工具的原样结果，交给「由助手查看」时用。
Future<({List<Candidate> candidates, ToolOutput output})> runCheck(
  TaskCheck check,
  ToolContext context, {
  required AgentTool Function() campusSearch,
}) async {
  final tool = checkTool(check.tool, campusSearch: campusSearch);
  final output = await tool.run(ToolArgs(Map<String, dynamic>.from(check.args)), context);
  // 工具自己报的「这一类没取到」：当作这次检查失败，不能拿缺了的结果去比。
  if (output.missing.isNotEmpty) {
    throw CheckIncomplete([for (final k in output.missing) k.name].join('、'));
  }
  return (candidates: candidatesOf(check.tool, output), output: output);
}

/// 检查的结果缺了一类（取数失败）。按失败记。
class CheckIncomplete implements Exception {
  const CheckIncomplete(this.what);

  final String what;

  @override
  String toString() => '没取到：$what';
}

/// 由代码从一次工具结果里取候选。
List<Candidate> candidatesOf(String tool, ToolOutput output) {
  final data = output.data is Map ? output.data as Map : const {};
  switch (tool) {
    case 'space_search':
      final buildings = {
        for (final c in (data['candidates'] as List? ?? const []).cast<Map>()) '${c['id']}': '${c['building'] ?? ''}',
      };
      return [
        for (final MapEntry(key: ref, :value) in output.items.entries)
          if (value case SpaceItem(:final place, :final date, :final free, :final platform, :final category, :final approval)
              when free.isNotEmpty)
            () {
              final space = SpaceCandidate(
                ref: ref,
                place: place,
                building: buildings[ref] ?? (throw StateError('space_search 的 candidates 里没有 $ref 的 building')),
                date: date,
                free: free,
                platform: platform,
                category: category,
                approval: approval,
              );
              return Candidate(
                key: space.key,
                title: '$place ${date.month}月${date.day}日 ${[for (final (a, b) in free) '${clockOf(a)}–${clockOf(b)}'].join('、')}',
                space: space,
              );
            }(),
      ];
    case 'grades_search':
      return [
        for (final v in output.items.values)
          if (v case GradeItem(:final term, :final row)) Candidate(key: 'grade:$term:${row.course}:${row.score}', title: row.course),
      ];
    case 'hall_status':
      return [
        for (final v in output.items.values)
          if (v case ApplicationItem(:final application))
            Candidate(
              key: 'application:${application.instId}:${application.statusText}',
              title: '${application.name}：${application.statusText}',
            ),
      ];
    case 'campus_search':
      return [
        for (final v in output.items.values)
          switch (v) {
            NoticeItem(:final notice) => Candidate(key: 'notice:${notice.id}', title: notice.title),
            PageItem(:final page) => Candidate(key: 'page:${page.url}', title: page.title),
            _ => null,
          },
      ].nonNulls.toList();
    case 'activity_search':
      final kinds = {for (final a in (data['activities'] as List? ?? const []).cast<Map>()) '${a['id']}': a['kind'] as String?};
      return [
        for (final MapEntry(key: ref, :value) in output.items.entries)
          if (value case ActivityItem(:final name, :final begin))
            () {
              final activity = ActivityCandidate(ref: ref, name: name, begin: begin, kindName: kinds[ref]);
              return Candidate(key: activity.key, title: '$name ${begin.month}月${begin.day}日 ${hm(begin)}', activity: activity);
            }(),
      ];
    default:
      throw ArgumentError.value(tool, 'tool', '不是检查用的工具');
  }
}
