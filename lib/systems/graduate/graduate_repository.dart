import 'dart:convert';

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../cache.dart';
import '../course_catalog.dart';
import '../json.dart';
import 'course_search.dart';
import 'course_tints.dart';
import 'evaluation.dart';
import 'grades.dart';
import 'study_plan.dart';
import 'timetable_source.dart';
import 'timetable.dart';

/// 研究生教育信息系统的数据接口。
///
/// 接口都在 `https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/` 下，一律是**表单编码的
/// POST**，鉴权走 Cookie。这个模块首次调用会返回 403，要先访问模块页面一次——那
/// 件事在 [graduateSystem] 的引导地址上写着，这里不必操心。
///
/// **这是本应用唯一落盘缓存的数据。**取回来的原始返回按学期各存一份，**旧学期的
/// 不删**：占几十 KB，而没网时想翻上学期的课表，那正是唯一一份能翻的东西。取数与
/// 读缓存分成两个方法，由界面决定先画哪个——把「先拿旧的顶上、同时去要新的」这条
/// 策略藏进仓库，调用方就说不清屏幕上那份是什么时候的了。
class GraduateRepository implements TimetableSource, CourseCatalog, EvaluationSource {
  GraduateRepository(this._sessions, this._cache, {required this.tintSlots});

  final SessionManager _sessions;
  final JsonCache _cache;

  /// 色板有多少档。由界面层给出——色板是主题的事，仓库不认识主题，只需要知道
  /// 「有几个坑」。
  final int tintSlots;

  static final _base = Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/');

  static const _termsKey = 'terms';
  static String _timetableKey(Term term) => 'timetable-${term.code}';
  static String _tintsKey(Term term) => 'tints-${term.code}';

  /// 丢掉本机存的课表、学期清单与配色。换身份时用：上一个身份的课表留着，会被
  /// 当成「旧的」先画出来。
  Future<void> clearCache() => _cache.clear();

  /// 全部成绩，按学期分组，新学期在前。
  ///
  /// 在成绩模块（`wdcjapp`）下，不在课表模块：模块各自授权，见
  /// [graduateGradesSystem]。成绩不落盘——旧的成绩比没有更容易误导人。
  Future<List<(Term, List<Grade>)>> grades() async {
    final response = await _sessions.postForm(
      graduateGradesSystem,
      Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wdcjapp/modules/wdcj/xscjcx.do'),
      const {'pageSize': '999', 'pageNumber': '1'},
    );
    return parseGrades(asJsonObject(response.data));
  }

  /// 本人的培养方案：方案代码 → 各类最低学分与方案课程。在培养方案模块
  /// （`wdpyfaapp`）下，模块各自授权，见 [graduatePlanSystem]。
  Future<StudyPlan> studyPlan() async {
    const base = 'https://yjs2.ruc.edu.cn/gsapp/sys/wdpyfaapp/';
    final code = parsePlanCode(asJsonObject(
        (await _sessions.get(graduatePlanSystem, Uri.parse('${base}modules/pyfaxq/gjxhcxdyfadm.do'))).data));
    final requirements = await _sessions.postForm(
        graduatePlanSystem, Uri.parse('${base}wdFacxPyfakclbxfyqcx.do'), {'FADM': code});
    final courses = await _sessions.postForm(graduatePlanSystem, Uri.parse('${base}modules/pyfaxq/pyfakcxxcx.do'), {
      'querySetting': jsonEncode([
        {'name': 'FADM', 'value': code, 'linkOpt': 'AND', 'builder': 'equal'},
      ]),
      'pageSize': '999',
      'pageNumber': '1',
    });
    return parseStudyPlan(asJsonList(requirements.data), asJsonObject(courses.data));
  }

  // -------------------------------------------------------------------------
  // 评教（网上评教，wspjapp）。返回的读法与请求的拼法见 evaluation.dart。
  // -------------------------------------------------------------------------

  static final _evaluation = Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wspjapp/');

  Future<Map<String, dynamic>> _evaluate(String path, [Map<String, String> fields = const {}]) async =>
      asJsonObject((await _sessions.postForm(graduateEvaluationSystem, _evaluation.resolve(path), fields)).data);

  Future<List<Map<String, dynamic>>> _evaluationRows() async => parseEvaluationRows(
      await _evaluate('modules/wspj/xskcpjwjcx.do', const {'pageSize': '999', 'pageNumber': '1'}));

  @override
  Future<List<EvaluationBatch>> evaluationBatches() async => batchesOf(await _evaluationRows());

  /// 这个系统没有禁评名单，不该评的课不在列表里。
  @override
  Future<bool> evaluationForbidden(EvaluationBatch batch) async => false;

  /// 列表不说有没有暂存，逐门读一次答案才知道，见 [withDraft]。问卷多半是同一份，只取
  /// 一次。
  @override
  Future<List<EvaluationCourse>> evaluationCourses(EvaluationBatch batch) async {
    final forms = <Object?, Questionnaire?>{};
    final out = <EvaluationCourse>[];
    for (final course in coursesOf(await _evaluationRows(), batch)) {
      final key = course.raw['WJWID'];
      if (!forms.containsKey(key)) {
        try {
          forms[key] = await _questionnaire(course);
        } on EmptyQuestionnaire {
          // 没有题也就没有答案，点进去再说明。
          forms[key] = null;
        }
      }
      final form = forms[key];
      out.add(form == null ? course : withDraft(batch, course, form, await _answers(course, form)));
    }
    return out;
  }

  Future<Questionnaire> _questionnaire(EvaluationCourse course) async =>
      parseGsappQuestionnaire(await _evaluate('wspj/loadWjxx.do', questionnaireFields(course)));

  Future<EvaluationAnswers?> _answers(EvaluationCourse course, Questionnaire form) async =>
      parseGsappAnswers(await _evaluate('wspj/loadPjjgmxxx.do', answersFields(course)), form);

  @override
  Future<(Questionnaire, EvaluationAnswers?)> evaluationForm(EvaluationBatch batch, EvaluationCourse course) async {
    final form = await _questionnaire(course);
    return (form, await _answers(course, form));
  }

  /// 网页的「暂存」。
  @override
  Future<void> saveEvaluation(EvaluationBatch batch, EvaluationCourse course, Questionnaire form,
      EvaluationAnswers answers) async {
    checkWritten(await _evaluate('modules/wspj/pjjgxg.do', writeFields(course, form, answers, submit: false)));
  }

  /// 没有专门的时间检查接口，重取一次列表：批次还在、没过截止日期就是。
  @override
  Future<bool> evaluationWindowOpen(EvaluationBatch batch) async =>
      (await evaluationBatches()).any((b) => b == batch && b.isOpen(DateTime.now()));

  /// 一次只能提交一门，且要带上整份答案：逐门重读暂存的答案，原样提交。
  @override
  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses) async {
    final submitted = <EvaluationCourse>[];
    for (final course in courses) {
      try {
        final (form, answers) = await evaluationForm(batch, course);
        if (answers == null || checkAnswers(batch, form, answers).isNotEmpty) {
          throw StateError('${course.name} 暂存的答案不完整，不能提交');
        }
        checkWritten(await _evaluate('modules/wspj/pjjgxg.do', writeFields(course, form, answers, submit: true)));
      } catch (error) {
        if (submitted.isEmpty) rethrow;
        throw EvaluationSubmitStopped(submitted: submitted, course: course, cause: error);
      }
      submitted.add(course);
    }
  }

  /// 全校课程查询的学期清单，新的在前，第一条是当前学期。
  @override
  Future<List<Term>> courseTerms() async {
    final response = await _sessions.get(graduateCoursesSystem, _courses.resolve('kbdy/loadXnxqList.do'));
    return parseCourseTerms(asJsonList(response.data));
  }

  @override
  Term defaultCourseTerm(List<Term> terms) => terms.first;

  @override
  bool get keywordMatchesTeacher => true;

  /// 搜一个学期的全校课程，[keyword] 同时匹配课程代码、课程名、任课教师、上课教室
  /// （照网页的关键字框）；为空就是全部。第 [page] 页从 1 起。
  @override
  Future<CoursePage> searchCourses(Term term, String keyword, {int page = 1}) async {
    final query = [
      if (keyword.isNotEmpty)
        [
          for (final (i, field) in const ['KCDM', 'KCMC', 'RKJS', 'JASMC'].indexed)
            {'name': field, 'builder': 'include', 'linkOpt': i == 0 ? 'AND' : 'OR', 'value': keyword},
        ],
      {'name': 'XNXQDM', 'value': term.code, 'linkOpt': 'AND', 'builder': 'equal'},
    ];
    final response = await _sessions.postForm(
      graduateCoursesSystem,
      _courses.resolve('modules/zkbck/zkbxxck.do'),
      {
        'XNXQDM': term.code,
        'querySetting': jsonEncode(query),
        'pageSize': '$coursePageSize',
        'pageNumber': '$page',
      },
    );
    return parseCoursePage(asJsonObject(response.data));
  }

  static final _courses = Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/kbcxapp/');

  /// 本学期的代码，读学期清单时认好，[defaultTerm] 要用。
  String? _currentTerm;

  @override
  Term defaultTerm(List<Term> terms) =>
      terms.where((t) => t.code == _currentTerm).firstOrNull ?? terms.first;

  /// 已开放课表的学年学期，新的在前。
  ///
  /// **第一条不一定是本学期**：第十六周时第二学期就已经在清单最前面，还一门课都没有
  /// （2026-12-24）。按开学日期认，见 [graduateCurrentTerm]；放假时仍是刚结束的那个学期。
  @override
  Future<List<Term>> terms() async {
    final response = await _sessions.postForm(
      graduateSystem,
      _base.resolve('modules/xskcb/kfdxnxqcx.do'),
      const {},
    );

    final body = asJsonObject(response.data);
    await _cache.write(_termsKey, body);
    return _recognize(_parseTerms(body), (term) async =>
        await _storedStart(term) ?? (await timetable(term)).timetable.firstMonday);
  }

  /// 认出 [terms] 里哪个是本学期，记下来。
  Future<List<Term>> _recognize(List<Term> terms, Future<DateTime?> Function(Term) start) async {
    _currentTerm = (await graduateCurrentTerm(terms, DateTime.now(), start))?.code;
    return terms;
  }

  /// 存着的课表里写的开学日。没存过、读不懂时为 null。
  Future<DateTime?> _storedStart(Term term) async {
    try {
      return (await cachedTimetable(term))?.value.timetable.firstMonday;
    } on FormatException {
      return null;
    }
  }

  /// 上次取回来的学期清单。没存过返回 null。
  ///
  /// 没有它，离线时连「该显示哪个学期」都答不出来，缓存下来的课表也就取不出来。
  @override
  Future<Cached<List<Term>>?> cachedTerms() async {
    final cached = await _cache.read(_termsKey);
    if (cached == null) return null;
    final terms = await _recognize(_parseTerms(asJsonObject(cached.value)), _storedStart);
    return Cached(value: terms, fetchedAt: cached.fetchedAt);
  }

  /// 某个学期的整份课表。
  ///
  /// **一次取整学期，按周筛在本地做。**接口收一个 `ZC`（周次）参数，但服务端根本
  /// 不看：实测传 `3` 与传空返回的是同一份 15 KB 数据。既然如此就取一次，翻周不再
  /// 打服务端。
  ///
  /// 没选课的学期返回的是空的 `rwList`／`jgList`，那不是错误，是一份空课表。
  @override
  Future<TermTimetable> timetable(Term term) async {
    final response = await _sessions.postForm(
      graduateSystem,
      _base.resolve('bykb/loadXskbData.do'),
      {'XNXQDM': term.code},
    );

    final body = timetableBody(asJsonObject(response.data));
    await _cache.write(_timetableKey(term), body);
    final timetable = Timetable.fromJson(body, term);
    return TermTimetable(timetable, await _tints(term, timetable));
  }

  /// 上次取回来的那个学期的课表。没存过返回 null。
  @override
  Future<Cached<TermTimetable>?> cachedTimetable(Term term) async {
    final cached = await _cache.read(_timetableKey(term));
    if (cached == null) return null;
    final timetable =
        Timetable.fromJson(timetableBody(asJsonObject(cached.value)), term);
    return Cached(
      value: TermTimetable(timetable, await _tints(term, timetable)),
      fetchedAt: cached.fetchedAt,
    );
  }

  Future<CourseTints> _tints(Term term, Timetable timetable) =>
      storedTints(_cache, _tintsKey(term), timetable, slots: tintSlots);

  static List<Term> _parseTerms(Map<String, dynamic> body) => [
        for (final row in gsappRows(body, 'kfdxnxqcx')) Term.fromJson(row),
      ];
}
