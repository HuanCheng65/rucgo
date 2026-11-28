import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../cache.dart';
import '../json.dart';
import 'course_tints.dart';
import 'grades.dart';
import 'timetable.dart';

/// 一个学期的课表，连同每门课分到的颜色。
///
/// 两者一起交出去，是因为分色要读写磁盘，而 [Timetable] 是一个纯粹由 JSON 装配出来
/// 的模型，不该碰存储。
class TermTimetable {
  const TermTimetable(this.timetable, this.tints);

  final Timetable timetable;
  final CourseTints tints;
}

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
class GraduateRepository {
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

  /// 已开放课表的学年学期，新的在前。
  ///
  /// **当前学期就取第一条**，不自己按日期推。学校的网页也是这么做的，而「现在是
  /// 哪个学期」在放假与学期交界那几周并没有一个能算出来的答案。
  Future<List<Term>> terms() async {
    final response = await _sessions.postForm(
      graduateSystem,
      _base.resolve('modules/xskcb/kfdxnxqcx.do'),
      const {},
    );

    final body = asJsonObject(response.data);
    await _cache.write(_termsKey, body);
    return _parseTerms(body);
  }

  /// 上次取回来的学期清单。没存过返回 null。
  ///
  /// 没有它，离线时连「该显示哪个学期」都答不出来，缓存下来的课表也就取不出来。
  Future<Cached<List<Term>>?> cachedTerms() async {
    final cached = await _cache.read(_termsKey);
    return cached?.map((body) => _parseTerms(asJsonObject(body)));
  }

  /// 某个学期的整份课表。
  ///
  /// **一次取整学期，按周筛在本地做。**接口收一个 `ZC`（周次）参数，但服务端根本
  /// 不看：实测传 `3` 与传空返回的是同一份 15 KB 数据。既然如此就取一次，翻周不再
  /// 打服务端。
  ///
  /// 没选课的学期返回的是空的 `rwList`／`jgList`，那不是错误，是一份空课表。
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

  /// 这学期每门课分到色板的哪一档，按需补齐并存下来。
  ///
  /// **存下来是为了增退课时其余的课不换色**，理由见 [CourseTints]。写回只在真的变了
  /// 的时候发生，翻周、切页反复读同一份课表不会一直写盘。
  Future<CourseTints> _tints(Term term, Timetable timetable) async {
    final stored = CourseTints.fromJson((await _cache.read(_tintsKey(term)))?.value);
    final tints = stored.reconcile(
      [for (final course in timetable.courses) course.classCode],
      slotCount: tintSlots,
    );
    if (!tints.sameAs(stored)) {
      await _cache.write(_tintsKey(term), tints.toJson());
    }
    return tints;
  }

  static List<Term> _parseTerms(Map<String, dynamic> body) => [
        for (final row in gsappRows(body, 'kfdxnxqcx')) Term.fromJson(row),
      ];
}
