import '../../systems/graduate/timetable.dart';
import '../../systems/portal/identity.dart';
import '../results.dart';
import '../terms.dart';
import '../tool.dart';
import '../views.dart';

/// 成绩与绩点。本科生查本科教务，研究生查研究生系统，按身份自动选。
class GradesSearchTool extends AgentTool {
  const GradesSearchTool();

  @override
  String get name => 'grades_search';

  @override
  String get description => '查成绩与绩点。问「成绩出了吗」「这学期绩点多少」「某门课考了多少」时用。'
      'term 是学期代码，写法同 <context> 里的本学期：学年加序号，1 秋季学期或研究生第一学期，2 春季学期或研究生第二学期，3 寒假，4 国际小学期（如 2026-2027-1）。'
      '不给就是本学期，本学期还没有成绩时如实返回 0 门；不在读时是最近一个有成绩的学期。'
      '结果里的 term 就是学期代码，要查别的学期时照抄；个别学期换不成代码，term 为 null，这时 term 给它的 term_name。'
      'term 给「全部」返回所有学期的汇总（每学期的门数、学分、绩点），不列逐门成绩。'
      'course 是课程名里的关键字，给了就在所有学期里找这门课。'
      '本学期的结果带 pending：本学期课表里有、还没登分的课；只按它说哪些课还没出成绩。'
      '本科生的平均学分绩点照学校系统的算法给出；研究生系统只给逐门的绩点，没有平均绩点，不要自己计算。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'term': {'type': 'string', 'description': '学期代码，如 2026-2027-1；没有代码的学期给 term_name；或「全部」'},
          'course': {'type': 'string', 'description': '课程名里的关键字'},
        },
      };

  @override
  Set<String> get sites => {Sites.portal, Sites.undergraduate, Sites.graduate};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const GradesTopic();

  /// 合并同一轮的调用时用：不给学期换成本学期的代码，给了学校原名的换成代码。这样
  /// 「不给」与「给本学期代码」、「给代码」与「给原名」认作同一次调用。
  @override
  Future<Map<String, Object?>> normalize(ToolArgs args, ToolContext context) async {
    final term = args.string('term');
    if (args.string('course') != null || term == '全部' || (term != null && isTermCode(term))) return args.raw;
    final level = await context.data.studyLevel();
    final book = await context.data.timetableTerms(context.today);
    String? code(Term t) => level == StudyLevel.undergraduate ? undergradTermCode(t) : graduateTermCode(t);
    final unified = switch (term) {
      null => book.current == null ? null : code(book.current!),
      final String name => book.terms.where((t) => sameTermName(t.name, name)).map(code).firstOrNull,
    };
    return unified == null ? args.raw : {...args.raw, 'term': unified};
  }

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final term = args.string('term');
    final course = args.string('course');
    final data = context.data;
    final level = await data.studyLevel();
    if (level != StudyLevel.undergraduate && level != StudyLevel.graduate) {
      throw ToolUnavailable(
          '当前身份不是本科生或研究生（培养层次：${level?.name ?? '未知'}），学校系统里没有可查的成绩。请告诉用户切换到学生身份后再查。');
    }
    final missing = <Map<String, Object?>>[];

    // 课表的学期清单：本学期从它来；本科成绩只有学期名，也靠它换成学期代码。取不到时
    // 成绩照给，只是认不出本学期，本科的学期没有代码。
    ({List<Term> terms, Term? current})? book;
    try {
      book = await data.timetableTerms(context.today);
    } on Object catch (error) {
      missing.add(failureEntry('学期清单（认不出本学期，判断不了哪些课还没出成绩${level == StudyLevel.undergraduate ? '，学期没有代码' : ''}）', error));
    }

    final transcript = level == StudyLevel.undergraduate ? await data.undergraduateTranscript() : null;
    final terms = level == StudyLevel.undergraduate
        ? [
            for (final t in transcript!.terms)
              _Term(
                code: undergradTermCodeOf(t.name, book?.terms ?? const []),
                name: t.name,
                gpa: t.gpa.trim().isEmpty ? null : t.gpa.trim(),
                rows: [for (final c in t.courses) _Row(c.name, c.credits, c.score, c.gradePoint, c.nature)],
              ),
          ]
        : [
            for (final (t, grades) in await data.graduateGrades())
              _Term(
                code: graduateTermCode(t),
                name: t.name,
                gpa: null,
                rows: [for (final g in grades) _Row(g.course, g.credits, g.score, g.gradePoint, g.category)],
              ),
          ];
    final current = book?.current;
    final currentCode = current == null
        ? null
        : level == StudyLevel.undergraduate
            ? undergradTermCode(current)
            : graduateTermCode(current);
    bool isCurrent(_Term t) =>
        current != null && (sameTermName(t.name, current.name) || (t.code != null && t.code == currentCode));
    final overall = transcript?.gpa?.toStringAsFixed(2);
    // 没评教的课学校不给成绩，也不在这份清单里。
    final hidden = transcript?.withheld ?? 0;
    final withheld = hidden == 0 ? null : '另有 $hidden 门课还没评教，学校暂不给出成绩；用户可在 App 的「评教」里完成';

    if (course != null) {
      final hits = [
        for (final t in terms)
          for (final r in t.rows)
            if (r.course.contains(course)) {'term': t.code, 'term_name': t.name, ...r.json},
      ];
      return ToolOutput(
        data: {
          'course_query': course,
          'matches': hits,
          if (hits.isEmpty) 'note': '所有学期里都没有名字含「$course」的课',
          'withheld': ?withheld,
          if (missing.isNotEmpty) 'missing': missing,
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
                'term': t.code,
                'term_name': t.name,
                'courses': t.rows.length,
                'credits': t.rows.fold<num>(0, (sum, r) => sum + r.credits),
                'gpa': ?t.gpa,
              },
          ],
          'withheld': ?withheld,
          if (missing.isNotEmpty) 'missing': missing,
        },
        counts: {DataKind.grades: terms.fold(0, (sum, t) => sum + t.rows.length)},
      );
    }

    // 不给学期就是本学期；不在读（或认不出本学期）时是最近一个有成绩的学期。本学期一
    // 门都还没登分时成绩里没有这一学期，照样按本学期答：0 门，课都在 pending 里。
    final empty = current == null ? null : _Term(code: currentCode, name: current.name, gpa: null, rows: const []);
    bool named(String name) => current != null && (name == currentCode || sameTermName(name, current.name));
    final _Term? picked = switch (term) {
      null => terms.where(isCurrent).firstOrNull ?? empty ?? terms.firstOrNull,
      final String name => terms.where((t) => t.code == name || sameTermName(t.name, name)).firstOrNull ??
          (named(name)
              ? empty
              : throw ToolArgumentError(
                  '没有「$name」这个学期的成绩。有成绩的学期是：${[for (final t in terms) t.code ?? t.name].join('、')}')),
    };
    if (picked == null) {
      return ToolOutput(data: {
        'terms': const [],
        'note': '学校系统里还没有任何成绩',
        'withheld': ?withheld,
        if (missing.isNotEmpty) 'missing': missing,
      });
    }

    List<String>? pending;
    if (isCurrent(picked)) {
      try {
        final graded = {for (final r in picked.rows) r.course.trim()};
        pending = [for (final c in await data.termCourses(current!)) if (!graded.contains(c)) c];
      } on Object catch (error) {
        missing.add(failureEntry('本学期课表（判断不了哪些课还没出成绩）', error));
      }
    }
    final String? note = switch (pending) {
      null => null,
      [] => '本学期课表里的课都已登分',
      _ => '本学期课表里 pending 这几门还没登分${hidden == 0 ? '' : '；其中可能有已经登分、但要先评教才给看的课'}',
    };
    final items = <String, ViewItem>{};
    final ids = [
      for (final r in picked.rows)
        context.refs.name('g', '${picked.code ?? picked.name} ${r.course}'),
    ];
    for (final (i, r) in picked.rows.indexed) {
      items[ids[i]] = GradeItem(term: picked.name, row: GradeRow(course: r.course, credits: r.credits, score: r.score));
    }
    return ToolOutput(
      items: items,
      data: {
        if (ids.isNotEmpty) 'view': viewLine(ViewLayout.list, ids, title: picked.name),
        'term': picked.code,
        'term_name': picked.name,
        'gpa': ?picked.gpa,
        'overall_gpa': ?overall,
        'courses': [for (final (i, r) in picked.rows.indexed) {'id': ids[i], ...r.json}],
        'pending': ?pending,
        'note': ?note,
        'withheld': ?withheld,
        if (missing.isNotEmpty) 'missing': missing,
      },
      counts: {DataKind.grades: picked.rows.length},
      cards: [
        if (picked.rows.isNotEmpty || (pending?.isNotEmpty ?? false))
          GradesCard(
            term: picked.name,
            gpa: picked.gpa,
            rows: [for (final r in picked.rows) GradeRow(course: r.course, credits: r.credits, score: r.score)],
            pending: pending ?? const [],
            mayBeWithheld: hidden > 0,
          ),
      ],
    );
  }

}

class _Term {
  const _Term({required this.code, required this.name, required this.gpa, required this.rows});

  /// 统一写法的学期代码，见 `terms.dart`。换不成时为空，用 [name] 指它。
  final String? code;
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
