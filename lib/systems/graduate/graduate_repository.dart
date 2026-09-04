import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../json.dart';
import 'timetable.dart';

/// 研究生教育信息系统的数据接口。
///
/// 接口都在 `https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/` 下，一律是**表单编码的
/// POST**，鉴权走 Cookie。这个模块首次调用会返回 403，要先访问模块页面一次——那
/// 件事在 [graduateSystem] 的引导地址上写着，这里不必操心。
class GraduateRepository {
  GraduateRepository(this._sessions);

  final SessionManager _sessions;

  static final _base = Uri.parse('https://yjs2.ruc.edu.cn/gsapp/sys/wdkbapp/');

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

    return [
      for (final row in gsappRows(asJsonObject(response.data), 'kfdxnxqcx'))
        Term.fromJson(row),
    ];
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

    return Timetable.fromJson(
      timetableBody(asJsonObject(response.data)),
      term,
    );
  }
}
