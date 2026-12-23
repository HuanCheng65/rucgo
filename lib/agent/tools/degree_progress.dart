import '../../systems/graduate/study_plan.dart';
import '../../systems/portal/identity.dart';
import '../results.dart';
import '../tool.dart';

/// 学分进度与培养方案：各类别要求多少学分、修了多少、在修多少、方案里还有哪些课。
class DegreeProgressTool extends AgentTool {
  const DegreeProgressTool();

  /// 每一类里还没修的课最多列几门。选修类往往有几十门，全列出来模型也用不上。
  static const openCount = 12;

  @override
  String get name => 'degree_progress';

  @override
  String get returns => '{total: {required: string, earned: string, studying: string, remaining: string, remaining_after_this_term: string}, categories: {names: string[], required: string, earned: string, studying: string, remaining: string, earned_courses: string[], studying_courses: string[], open: string[], note?: string}[], note: string}（学分都是字符串）';

  @override
  String get description => '''
查询学分进度：按培养方案的课程类别，返回最低要求、已修、在修和剩余学分，以及尚未修读的课程。目前仅支持研究生。
学分由 App 推算，以学校审核为准。''';

  @override
  Map<String, Object?> get parameters => const {'type': 'object', 'properties': <String, Object?>{}};

  @override
  Set<String> get sites => {Sites.graduate};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const CreditProgressTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    switch (await context.data.studyLevel()) {
      case StudyLevel.graduate:
        break;
      case StudyLevel.undergraduate:
        throw const ToolUnavailable(
          '本科生的学分进度与培养方案只在本科教务的网页上，App 查不到具体数字。'
          '告诉用户在 App 的「学分进度」里打开教务网页查看，回答里放 <open to="creditProgress"/>。',
        );
      case final level:
        throw ToolUnavailable('当前身份不是学生（培养层次：${level?.name ?? '未知'}），没有培养方案。请告诉用户切换到学生身份后再查。');
    }
    final progress = await context.data.creditProgress();
    String n(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
    double left(double minimum, double earned) => minimum > earned ? minimum - earned : 0;
    List<String> names(ProgressRow row, CourseState state) => [
      for (final c in row.courses)
        if (c.state == state) '${c.name}（${n(c.credits)} 学分）',
    ];
    return ToolOutput(
      data: {
        'total': {
          'required': n(progress.total),
          'earned': n(progress.earned),
          'studying': n(progress.studying),
          'remaining': n(left(progress.total, progress.earned)),
          'remaining_after_this_term': n(left(progress.total, progress.earned + progress.studying)),
        },
        'categories': [
          for (final row in progress.rows)
            {
              'names': row.names,
              if (row.names.length > 1) 'note': '这几类合起来算一个最低学分',
              if (row.names.isEmpty) 'note': '方案外修的课',
              'required': n(row.minimum),
              'earned': n(row.earned),
              'studying': n(row.studying),
              'remaining': n(left(row.minimum, row.earned)),
              'earned_courses': names(row, CourseState.earned),
              'studying_courses': names(row, CourseState.studying),
              'open': names(row, CourseState.open).take(openCount).toList(),
              if (names(row, CourseState.open).length > openCount)
                'open_more': names(row, CourseState.open).length - openCount,
            },
        ],
        'note': '学分按 App 里的成绩与本学期课表推算，以学校审核为准。',
      },
      counts: {DataKind.creditRows: progress.rows.length},
    );
  }
}
