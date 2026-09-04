import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../cache.dart';
import '../json.dart';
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
class GraduateRepository {
  GraduateRepository(this._sessions, this._cache);

  final SessionManager _sessions;
  final JsonCache _cache;

  static final _base = Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/');

  static const _termsKey = 'terms';
  static String _timetableKey(Term term) => 'timetable-${term.code}';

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
  Future<Timetable> timetable(Term term) async {
    final response = await _sessions.postForm(
      graduateSystem,
      _base.resolve('bykb/loadXskbData.do'),
      {'XNXQDM': term.code},
    );

    final body = timetableBody(asJsonObject(response.data));
    await _cache.write(_timetableKey(term), body);
    return Timetable.fromJson(body, term);
  }

  /// 上次取回来的那个学期的课表。没存过返回 null。
  Future<Cached<Timetable>?> cachedTimetable(Term term) async {
    final cached = await _cache.read(_timetableKey(term));
    return cached?.map(
        (body) => Timetable.fromJson(timetableBody(asJsonObject(body)), term));
  }

  static List<Term> _parseTerms(Map<String, dynamic> body) => [
        for (final row in gsappRows(body, 'kfdxnxqcx')) Term.fromJson(row),
      ];
}
