import 'package:dio/dio.dart';

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../../net/http_client.dart';
import '../cache.dart';
import '../course_catalog.dart';
import '../graduate/course_tints.dart';
import '../graduate/timetable.dart';
import '../graduate/timetable_source.dart';
import '../json.dart';
import 'evaluation.dart';
import 'exams.dart';
import 'free_rooms.dart';
import 'jw_courses.dart';
import 'jw_timetable.dart';
import 'transcript.dart';

/// 本科教务（`jw.ruc.edu.cn`）的数据接口。凭据是 WebView 本地存储里的一段 JWT，
/// 见 [undergraduateSystem]。
class UndergraduateRepository implements TimetableSource, CourseCatalog, EvaluationSource {
  UndergraduateRepository(this._sessions, this._cache, {required this.tintSlots, this.studentCode});

  final SessionManager _sessions;

  /// 课表与学期清单落盘，与研究生课表同一个理由：变化慢，而最需要它的时候恰恰是
  /// 信号不好的时候。成绩不落盘。
  final JsonCache _cache;

  /// 色板有多少档，见 [storedTints]。
  final int tintSlots;

  static const _resService = 'https://jw.ruc.edu.cn/resService/jwxtpt/v1';

  /// 当前身份的学号。教务没给入学年份时从它推，见 [parseJwTerms]。
  final Future<String> Function()? studentCode;

  /// 教务的接口地址都是「路径 + 资源码 + 接口码」，照网页 `api.json` 里的抄。
  static Uri _endpoint(String path, String resource, String api) =>
      Uri.parse('$_resService/$path')
          .replace(queryParameters: {'resourceCode': resource, 'apiCode': api});

  /// 发一个查询。连接半路断了（[isConnectionDropped]）就立刻再发一次：这里的接口
  /// 除了评教的保存与提交（走 [_write]）都只读不写，重发没有副作用。2026-12-01
  /// 内测同学查课程时撞上「Software caused connection abort」，整页报加载失败。
  Future<Map<String, dynamic>> _post(Uri url, Object body) async {
    try {
      return await _write(url, body);
    } on DioException catch (error) {
      if (!isConnectionDropped(error)) rethrow;
      return _write(url, body);
    }
  }

  /// 发一个会改动东西的请求。断了不重发，交给用户决定。
  Future<Map<String, dynamic>> _write(Uri url, Object body) async =>
      asJsonObject((await _sessions.post(undergraduateSystem, url, body)).data);

  static const _termsKey = 'terms';
  static String _timetableKey(Term term) => 'timetable-${term.code}';
  static String _tintsKey(Term term) => 'tints-${term.code}';

  /// 当前学期的代码，读学期清单时记下，[defaultTerm] 要用。毕业了就是 null。
  String? _currentTerm;

  @override
  Future<List<Term>> terms() async {
    final dictionary = await _post(
        _endpoint('jczy/jwPublic_dic/findPublicDic', 'ZYGL08',
            'com.qzdatasoft.jwPublic.controller.JwPublicController.findPublicDic'),
        {'JwPublicXnxq': {}});
    final user = await _post(
        _endpoint('jczy/userIndex/findUserDetail', 'XSMH0701',
            'jwPublic.controller.UserIndexController.findUserDetail'),
        const {});
    // 学生信息只存用得上的那两项，不把整份个人信息落盘。
    final info = (user['data'] as Map?)?['xsInfo'] as Map?;
    final year = int.tryParse('${info?['rxnf']}') == null && studentCode != null
        ? enrolledYearOf(await studentCode!())
        : null;
    final body = {
      'enrolledFallback': ?year,
      'dictionary': dictionary,
      'user': {
        'errorCode': user['errorCode'],
        'data': {
          'xsInfo': {'rxnf': info?['rxnf'], 'xz_name': info?['xz_name']},
        },
      },
    };
    final terms = _parseTerms(body);
    await _cache.write(_termsKey, body);
    return terms;
  }

  @override
  Future<Cached<List<Term>>?> cachedTerms() async {
    final cached = await _cache.read(_termsKey);
    return cached?.map((body) => _parseTerms(asJsonObject(body)));
  }

  List<Term> _parseTerms(Map<String, dynamic> body) {
    final (terms, current) = parseJwTerms(
        asJsonObject(body['dictionary']), asJsonObject(body['user']),
        enrolledFallback: body['enrolledFallback'] as int?);
    _currentTerm = current;
    return terms;
  }

  @override
  Term defaultTerm(List<Term> terms) => defaultJwTerm(terms, _currentTerm);

  /// 本学期的代码，读过学期清单（[terms] 或 [cachedTerms]）以后才有。毕业了是 null：
  /// 这时 [defaultTerm] 给的是最后一个春季或秋季学期，不是本学期。
  String? get currentTermCode => _currentTerm;

  /// 一个学期的整份课表：作息时间、排课、没排课的课、校历，四样一起存。
  @override
  Future<TermTimetable> timetable(Term term) async {
    final modes = await _post(
        _endpoint('xsd/xsdjsjygl_info/searchPkgl002List', 'XSMH0701',
            'jw.xsd.xsdInfo.controller.XsdJsjyglController.searchPkgl002List'),
        {'jczy013id': term.code});
    final arrangements = await _post(
        _endpoint('xsd/xsdqxxkb_info/searchOneXskbList', 'XSMH0701',
            'jw.xsd.xsdInfo.controller.XsdQxxkbController.searchOneXskbList'),
        {'jczy013id': term.code, 'pkgl002id': jwModeId(modes)});
    final unscheduled = await _post(
        _endpoint('xsd/xsdqxxkb_info/findNoKb', 'XSMH0701',
            'jw.xsd.xsdInfo.controller.XsdQxxkbController.findNoKb'),
        {'jczy013id': term.code});
    final calendar = await _post(
        _endpoint('jczy/educationInfo_jxzlInfo/findWeekCalendarList', 'XSMH0701',
            'com.qzdatasoft.jw.jczy.educationinfo.controller.WeekCalendarInfoController.findWeekCalendarList'),
        {'xnxq': term.code});
    final body = {
      'modes': modes,
      'arrangements': arrangements,
      'unscheduled': unscheduled,
      'calendar': calendar,
    };
    final timetable = _build(term, body);
    await _cache.write(_timetableKey(term), body);
    return TermTimetable(timetable, await _tints(term, timetable));
  }

  @override
  Future<Cached<TermTimetable>?> cachedTimetable(Term term) async {
    final cached = await _cache.read(_timetableKey(term));
    if (cached == null) return null;
    final timetable = _build(term, asJsonObject(cached.value));
    return Cached(
      value: TermTimetable(timetable, await _tints(term, timetable)),
      fetchedAt: cached.fetchedAt,
    );
  }

  static Timetable _build(Term term, Map<String, dynamic> body) {
    final (monday, weeks) = parseJwCalendar(asJsonObject(body['calendar']));
    return buildJwTimetable(
      term,
      arrangements: asJsonObject(body['arrangements']),
      unscheduled: asJsonObject(body['unscheduled']),
      periods: parseJwPeriods(asJsonObject(body['modes'])),
      firstMonday: monday,
      weekCount: weeks,
    );
  }

  Future<CourseTints> _tints(Term term, Timetable timetable) =>
      storedTints(_cache, _tintsKey(term), timetable, slots: tintSlots);

  /// 自习教室查询那一页的资源码。几个接口都挂在它下面。
  static const _rooms = 'XSMH1706';

  /// 查空闲教室要的底子：当前学期、校历、作息时间。
  ///
  /// 不走 [terms]：那里要入学年份，研究生账号在本科教务里没有这一项，而空闲教室
  /// 研究生也能查。
  Future<RoomTerm> roomTerm() async {
    final code = await _currentTermCode();
    final (monday, weeks) = parseJwCalendar(await _post(
        _endpoint('jczy/educationInfo_jxzlInfo/findWeekCalendarList', _rooms,
            'com.qzdatasoft.jw.jczy.educationinfo.controller.WeekCalendarInfoController.findWeekCalendarList'),
        {'xnxq': code}));
    final periods = parseRoomPeriods(await _post(
        _endpoint('pkgl/pksjgl/findPksjInfoByOne', _rooms,
            'jw.pkgl.pkglInfo.controller.PksjglController.findPksjInfoByOne'),
        {'dqdx': 'zgrmdx', 'jczy013id': code}));
    return RoomTerm(
        code: code, firstMonday: monday, weeks: weeks, periods: periods);
  }

  @override
  Future<List<Term>> courseTerms() => terms();

  @override
  Term defaultCourseTerm(List<Term> terms) => defaultTerm(terms);

  @override
  bool get keywordMatchesTeacher => false;

  /// 一个学期的全校课程，[keyword] 匹配课程名（网页的「课程名称」框）。
  ///
  /// **上课信息要带本学期的排课模式（`pkgl002id`）才回**，不带时那一栏是空串
  /// （2026-11-29 实测）；排课模式与课表页取的是同一个。
  @override
  Future<CoursePage> searchCourses(Term term, String keyword, {int page = 1}) async {
    final modes = await _post(
        _endpoint('xsd/xsdjsjygl_info/searchPkgl002List', 'XSMH0701',
            'jw.xsd.xsdInfo.controller.XsdJsjyglController.searchPkgl002List'),
        {'jczy013id': term.code});
    return parseUndergraduateCoursePage(await _post(
        _endpoint('pkgl/pkglInfo_qxxzkb/findQxxKckbKcqdList', 'XSMH0703',
            'jw.pkgl.pkglInfo.controller.PkqxxkbController.findQxxKckbKcqdList'),
        {
          'nj': '',
          'zc': '',
          'jcList': const [],
          'jczy003id': '',
          'kkdwid': '',
          'jczy013id': term.code,
          'jczy004id': '',
          'jczy010id': '',
          'kcname': keyword,
          'jsname': '',
          'skls_name': '',
          'jczy002id': '',
          'xqList': const [],
          'jczy008id': '',
          'pkgl002id': jwModeId(modes),
          'kclbcode': '',
          'sctype': 'zgrmdx',
          'sfcxjxdgcode': '1',
          'sftkcode': '0',
          'page': {
            'pageIndex': page,
            'pageSize': coursePageSize,
            'orderBy': '[{ "field": "kcbh", "sortType": "asc"},{ "field": "id", "sortType": "asc"}]',
            'conditions': '',
          },
        }));
  }

  /// 学期字典里标为当前学期的那一个。空闲教室、考试安排都按它查。
  Future<String> _currentTermCode() async => parseCurrentTerm(await _post(
      _endpoint('jczy/jwPublic_dic/findPublicDic', 'ZYGL08',
          'com.qzdatasoft.jwPublic.controller.JwPublicController.findPublicDic'),
      {'JwPublicXnxq': {}}));

  /// 考试日程查询那一页的资源码。
  static const _exams = 'XSMH0604';

  /// 本学期各批次的考试，批次按教务给的顺序，批次内按时间先后。
  ///
  /// 批次清单是全部学期的，只留本学期的；网页也是默认只看本学期。
  Future<List<(ExamBatch, List<Exam>)>> exams() async {
    final term = await _currentTermCode();
    final batches = parseExamBatches(
        await _post(
            _endpoint('xsd/ksgl_xsdksapck/findKwglPkcsszlb', _exams,
                'jw.xsd.xsdInfo.controller.KsapckController.findKwglPkcsszlb'),
            {
              'custom': {'iscontrol': '-1'},
              'conditions': <String, Object>{},
              'pageIndex': 0,
              'pageSize': 0,
              'orderBy': [
                {'field': 'jczy013id', 'sortType': 'desc'},
              ],
            }),
        term);
    return [
      for (final batch in batches)
        (
          batch,
          parseExams(await _post(
              _endpoint('xsd/ksgl_xsdksapck/findXsksapNew', _exams,
                  'jw.xsd.xsdInfo.controller.KsapckController.findXsksapNew'),
              {'jczy013id': term, 'kwgl001id': batch.id, 'kcbh': ''})),
        ),
    ];
  }

  /// 查询条件里「哪天、哪个大节」那几项，网页就这么拼。
  static Map<String, Object> _when(RoomTerm term, DateTime day, RoomPeriod period) {
    final slot = term.slotOf(day);
    if (slot == null) {
      throw ArgumentError.value(day, 'day', '不在 ${term.code} 学期里');
    }
    return {
      'jczy013id': term.code,
      'zc': '${slot.$1}',
      'xq': '${slot.$2}',
      'jc': [period.smallPeriods],
      'djsj': [
        {'djkssj': '${period.start}', 'djjssj': '${period.end}'},
      ],
    };
  }

  /// 各楼在 [day] 的 [period] 有几间空教室。
  Future<List<BuildingVacancy>> vacancies(
          RoomTerm term, DateTime day, RoomPeriod period) async =>
      parseBuildings(await _post(
          _endpoint('xsd/xsdjsjygl_info/findJxlInfo', _rooms,
              'jw.xsd.xsdInfo.controller.XsdJsjyglController.findJxlInfo'),
          {..._when(term, day, period), 'jczy002id': '', 'jczy008id': ''}));

  /// [building] 在 [day] 的 [period] 空着的教室。
  ///
  /// 请求体是顶层的查询条件加一个 `page`，与网页一致；`jczy008id` 必须给，空着
  /// 回 0 间。页大小给到 1000，一次取全。
  Future<List<FreeRoom>> freeRooms(RoomTerm term, BuildingVacancy building,
          DateTime day, RoomPeriod period) async =>
      parseFreeRooms(await _post(
          _endpoint('xsd/xsdjsjygl_info/findKxjsList', _rooms,
              'jw.xsd.xsdInfo.controller.XsdJsjyglController.findKxjsList'),
          {
            ..._when(term, day, period),
            'jczy008id': building.id,
            'page': {
              'pageIndex': 1,
              'pageSize': 1000,
              'orderBy': '',
              'conditions': _noConditions,
            },
          }));

  /// 网页把「无筛选条件」编码出来的那一串，原样带上。
  static const _noConditions =
      'QZDATASOFTJddJJVIJY29uZGl0aW9uR3JvdXAlMjIlM0ElNUIlN0IlMjJsaW5rJTIy'
      'JTNBJTIyYW5kJTIyJTJDJTIyY29uZGl0aW9uJTIyJTNBJTVCJTVEJTdEyTTECTTE';

  // -------------------------------------------------------------------------
  // 评教（学生教学评价，XSMH2101）。请求体的拼法见 evaluation.dart。
  // -------------------------------------------------------------------------

  static Uri _evaluation(String method) => _endpoint(
      'pjxt/xsd/pjxt_xsjxpj/$method', 'XSMH2101',
      'jw.pjxt.pjxtInfo.controller.XsmhJxpjController.$method');

  /// 全部评教批次，学期新的在前。
  @override
  Future<List<EvaluationBatch>> evaluationBatches() async => parseEvaluationBatches(await _post(
      _evaluation('findYxPjpcList'),
      {'page': jwPage('[{ "field": "jczy013id", "sortType": "desc"}]', _noConditions, size: 30)}));

  /// 该批次是否已对本人禁止评教。
  @override
  Future<bool> evaluationForbidden(EvaluationBatch batch) async => parseEvaluationForbidden(
      await _post(_evaluation('findXsdPjkzInfo'), forbiddenQuery(batch, _noConditions)));

  /// 该批次里待评的课，一位教师一行。
  @override
  Future<List<EvaluationCourse>> evaluationCourses(EvaluationBatch batch) async => parseEvaluationCourses(
      await _post(_evaluation('findXsdPjdataInfo'), coursesQuery(batch, _noConditions)));

  /// 一门课的问卷与保存过的答案（没保存过是 null）。
  @override
  Future<(Questionnaire, EvaluationAnswers?)> evaluationForm(
      EvaluationBatch batch, EvaluationCourse course) async {
    final form = parseQuestionnaire(
        await _post(_evaluation('findXspkZbdataInfo'), questionnaireQuery(batch, course)));
    final saved = parseSavedAnswers(
        await _post(_evaluation('findPjAnswer'), savedAnswersQuery(batch, course)), form);
    return (form, saved);
  }

  /// 保存一门课的答案。可以反复保存，提交前都能改。
  @override
  Future<void> saveEvaluation(EvaluationBatch batch, EvaluationCourse course, Questionnaire form,
      EvaluationAnswers answers) async {
    jwData(await _write(_evaluation('addUpdateXspkAnswer'), saveBody(batch, course, form, answers)));
  }

  /// 此刻是否在网上操作的时间范围内。网页提交前先问这个。
  @override
  Future<bool> evaluationWindowOpen(EvaluationBatch batch) async =>
      parseWindowOpen(await _post(_evaluation('findXswsczsjkz'), windowQuery(batch)));

  /// 提交几门已保存的课。提交后不能再改。
  @override
  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses) async {
    jwData(await _write(_evaluation('PjjgSubmit'), submitBody(batch, courses)));
  }

  /// 丢掉本机存的课表与学期清单。换身份时用。
  Future<void> clearCache() => _cache.clear();

  static const _api = 'https://jw.ruc.edu.cn/resService/jwxtpt/v1/xsd/cjgl_xsxdsq';

  static Uri _url(String method) => Uri.parse('$_api/$method').replace(
        queryParameters: {
          'resourceCode': 'XSMH0526',
          'apiCode': 'jw.xsd.xsdInfo.controller.CjglKccjckController.$method',
        },
      );

  /// 主修方案下全部学期的成绩。
  ///
  /// 先问评教检查，再取表。没评教的课由服务端藏起，见 [withheldClasses]。请求体
  /// 照抄网页：`pyfa007id` 1 是主修，`jczy013id` 空数组是全部学期。`pageSize` 也照
  /// 抄，但这个接口其实不分页：实测 30 一页回了 77 行，九个学期全在里面。
  Future<UndergradTranscript> transcript() async {
    final withheld = withheldClasses(asJsonObject(
        (await _sessions.post(undergraduateSystem, _url('pjxtCheck'), const {}))
            .data));

    // 分项成绩（平时、期中、期末）的名字，网页拿它画表头。
    final names = parseComponentNames(asJsonObject((await _sessions.post(
            undergraduateSystem,
            Uri.parse('https://jw.ruc.edu.cn/resService/jwxtpt/v1/cjgl/'
                    'cjglInfo_cjglCjkzInfo/findCjxmInfo')
                .replace(queryParameters: {
              'resourceCode': 'XSMH0526',
              'apiCode':
                  'jw.cjgl.cjglInfo.controller.CjglCjzkglController.findCjxmInfo',
            }),
            const {}))
        .data));

    final response = await _sessions.post(undergraduateSystem, _url('findKccjList'),
        transcriptQuery(_noConditions, withheld: withheld));
    return parseTranscript(asJsonObject(response.data),
        componentNames: names, withheld: withheld?.length ?? 0);
  }
}
