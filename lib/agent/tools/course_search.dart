import '../../systems/course_catalog.dart';
import '../../systems/graduate/timetable.dart';
import '../results.dart';
import '../terms.dart';
import '../tool.dart';

/// 全校开课：某门课哪个学期开、谁教、什么时候在哪上、选了多少人。按身份查本科教务
/// 或研究生系统，与 App 的「全校课程」同一个来源。
class CourseSearchTool extends AgentTool {
  const CourseSearchTool();

  static const _weekdays = ['一', '二', '三', '四', '五', '六', '日'];

  @override
  String get name => 'course_search';

  @override
  String get description => '''
查询全校开课，不限于用户的课表。每个教学班一条，包括教师、时间和教室。
- query：课程名关键字。研究生还可以用课程代码、教师或教室查询；本科生只能按课程名查询，因此必须传。
- teacher：只保留这位教师的课程。
- term：不传时是学校系统的默认学期，选课期间可能是下学期。
- 结果中 more 为 true 时，用 page 查询下一页。''';

  @override
  Map<String, Object?> get parameters => {
    'type': 'object',
    'properties': {
      'query': {'type': 'string', 'description': '课程名关键词（研究生系统也可以是教师名、课程代码）'},
      'teacher': {'type': 'string', 'description': '只要这位老师开的'},
      'term': {'type': 'string', 'description': '学期代码，如 2026-2027-2；不传时是默认学期'},
      'page': {'type': 'integer', 'description': '第几页，从 1 起，默认 1'},
    },
  };

  @override
  Set<String> get sites => {Sites.undergraduate, Sites.graduate};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) =>
      CourseSearchTopic(args.string('query') ?? args.string('teacher'));

  /// 统一代码或学校原名换成课程查询自己的学期。
  static Term? _termOf(String given, List<Term> terms) => terms
      .where(
        (t) =>
            undergradTermCode(t) == given ||
            graduateTermCode(t) == given ||
            sameTermName(t.name, given) ||
            t.code == given,
      )
      .firstOrNull;

  static String _code(Term t) => undergradTermCode(t) ?? graduateTermCode(t) ?? t.name;

  static String _session(CourseSession s) => [
    s.span,
    if (s.slot case final slot?) ...[
      '星期${_weekdays[slot.weekday - 1]}',
      slot.firstPeriod == slot.lastPeriod ? '第${slot.firstPeriod}节' : '第${slot.firstPeriod}-${slot.lastPeriod}节',
    ],
    if (s.room.isNotEmpty) s.room,
  ].join(' ');

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final query = args.string('query');
    final teacher = args.string('teacher');
    final page = args.integer('page') ?? 1;
    if (page < 1) throw const ToolArgumentError('page 从 1 起');
    final data = context.data;
    final matchesTeacher = await data.courseKeywordMatchesTeacher();
    // 研究生系统的关键字本来就匹配教师：只给老师时拿它当关键字，到学校那边去筛。
    final keyword = query ?? (matchesTeacher ? teacher : null);
    if (keyword == null) {
      throw ToolArgumentError(
        teacher == null ? '要给 query（课程名关键字）' : '本科教务只能按课程名查，只给老师查不了。请给 query：用户提到的课程名，或按用户的专业推测的课程名关键字',
      );
    }

    final book = await data.courseTerms();
    final given = args.string('term');
    final term = given == null ? book.initial : _termOf(given, book.terms);
    if (term == null) {
      throw ToolArgumentError('没有学期 $given。可查的学期：${book.terms.take(8).map(_code).join('、')}');
    }

    final result = await data.searchCourses(term, keyword, page: page);
    final rows = [
      for (final c in result.courses)
        if (teacher == null || c.teacher.contains(teacher)) c,
    ];
    final more = result.total > page * coursePageSize;
    return ToolOutput(
      data: {
        'term': _code(term),
        'term_name': term.name,
        'total': result.total,
        'page': page,
        if (more) 'more': '还有更多，用更具体的关键词再查。',
        if (teacher != null && rows.length < result.courses.length)
          'filtered': '这一页 ${result.courses.length} 条里，$teacher 开的有 ${rows.length} 条${more ? '；其余几页还没看' : ''}',
        'courses': [
          for (final c in rows)
            {
              'name': c.name,
              if (c.className.isNotEmpty && c.className != c.name) 'class': c.className,
              'code': c.code,
              'teacher': c.teacher,
              'department': c.department,
              if (c.category.isNotEmpty) 'category': c.category,
              'credits': c.credits == c.credits.roundToDouble() ? c.credits.toInt() : c.credits,
              if (c.hours > 0) 'hours': c.hours,
              if (c.campus.isNotEmpty) 'campus': c.campus,
              'times': [for (final s in c.sessions) _session(s)],
              'enrolled': c.enrolled,
              'capacity': ?c.capacity,
            },
        ],
        if (result.total == 0) 'note': '${term.name}没有名字含「$keyword」的课',
      },
      counts: {DataKind.offerings: rows.length},
    );
  }
}
