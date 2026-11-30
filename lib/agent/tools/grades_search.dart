import '../../systems/portal/identity.dart';
import '../results.dart';
import '../tool.dart';

/// 成绩与绩点。本科生查本科教务，研究生查研究生系统，按身份自动选。
class GradesSearchTool extends AgentTool {
  const GradesSearchTool();

  @override
  String get name => 'grades_search';

  @override
  String get description => '查成绩与绩点。问「成绩出了吗」「这学期绩点多少」「某门课考了多少」时用。'
      'term 是学期名里的关键字，如「2026-2027」「秋季」「第一学期」；不给就返回最近一个有成绩的学期。'
      'term 给「全部」返回所有学期的汇总（每学期的门数、学分、绩点），不列逐门成绩。'
      'course 是课程名里的关键字，给了就在所有学期里找这门课。'
      '本科生的平均学分绩点照学校系统的算法给出；研究生系统只给逐门的绩点，没有平均绩点，不要自己计算。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'term': {'type': 'string', 'description': '学期名里的关键字，或「全部」'},
          'course': {'type': 'string', 'description': '课程名里的关键字'},
        },
      };

  @override
  Set<String> get sites => {Sites.portal, Sites.undergraduate, Sites.graduate};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const GradesTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final term = args.string('term');
    final course = args.string('course');
    final level = await context.data.studyLevel();
    final transcript = level == StudyLevel.undergraduate ? await context.data.undergraduateTranscript() : null;
    final terms = switch (level) {
      StudyLevel.undergraduate => [
          for (final t in transcript!.terms)
            _Term(
              name: t.name,
              gpa: t.gpa.trim().isEmpty ? null : t.gpa.trim(),
              rows: [for (final c in t.courses) _Row(c.name, c.credits, c.score, c.gradePoint, c.nature)],
            ),
        ],
      StudyLevel.graduate => [
          for (final (t, grades) in await context.data.graduateGrades())
            _Term(
              name: t.name,
              gpa: null,
              rows: [for (final g in grades) _Row(g.course, g.credits, g.score, g.gradePoint, g.category)],
            ),
        ],
      StudyLevel.other || null => throw ToolUnavailable(
          '当前身份不是本科生或研究生（培养层次：${level?.name ?? '未知'}），学校系统里没有可查的成绩。请告诉用户切换到学生身份后再查。'),
    };
    final overall = transcript?.gpa?.toStringAsFixed(2);
    // 没评教的课学校不给成绩，也不在这份清单里。
    final hidden = transcript?.withheld ?? 0;
    final withheld = hidden == 0 ? null : '另有 $hidden 门课还没评教，学校暂不给出成绩；用户可在 App 的「评教」里完成';

    if (terms.isEmpty) {
      return ToolOutput(data: {'terms': const [], 'note': '学校系统里还没有任何成绩', 'withheld': ?withheld});
    }

    if (course != null) {
      final hits = [
        for (final t in terms)
          for (final r in t.rows)
            if (r.course.contains(course)) {'term': t.name, ...r.json},
      ];
      return ToolOutput(
        data: {
          'course_query': course,
          'matches': hits,
          if (hits.isEmpty) 'note': '所有学期里都没有名字含「$course」的课',
          'withheld': ?withheld,
        },
        counts: {DataKind.grades: hits.length},
      );
    }

    if (term == '全部') {
      return ToolOutput(
        data: {
          'overall_gpa': ?overall,
          'terms': [
            for (final t in terms)
              {
                'term': t.name,
                'courses': t.rows.length,
                'credits': t.rows.fold<num>(0, (sum, r) => sum + r.credits),
                'gpa': ?t.gpa,
              },
          ],
          'withheld': ?withheld,
        },
        counts: {DataKind.grades: terms.fold(0, (sum, t) => sum + t.rows.length)},
      );
    }

    final picked = term == null ? terms.first : terms.where((t) => t.name.contains(term)).firstOrNull;
    if (picked == null) {
      throw ToolArgumentError('没有名字含「$term」的学期。有成绩的学期是：${[for (final t in terms) t.name].join('、')}');
    }
    return ToolOutput(
      data: {
        'term': picked.name,
        'gpa': ?picked.gpa,
        'overall_gpa': ?overall,
        'courses': [for (final r in picked.rows) r.json],
        'note': '这里只有已经登分的课；本学期选了但不在列表里的，就是还没出成绩',
        'withheld': ?withheld,
      },
      counts: {DataKind.grades: picked.rows.length},
      cards: [
        GradesCard(
          term: picked.name,
          gpa: picked.gpa,
          rows: [for (final r in picked.rows) GradeRow(course: r.course, credits: r.credits, score: r.score)],
        ),
      ],
    );
  }
}

class _Term {
  const _Term({required this.name, required this.gpa, required this.rows});

  final String name;
  final String? gpa;
  final List<_Row> rows;
}

class _Row {
  const _Row(this.course, this.credits, this.score, this.gradePoint, this.category);

  final String course;
  final num credits;
  final String score;
  final num? gradePoint;
  final String category;

  Map<String, Object?> get json => {
        'course': course,
        'credits': credits,
        'score': score,
        'grade_point': ?gradePoint,
        if (category.isNotEmpty) 'category': category,
      };
}
