import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../json.dart';
import 'activity.dart';

/// 活动列表的几种排法，对应网页首页的标签（`getlist` 的 `type`）。
enum ActivityFeed {
  upcoming('coming'),
  latest('new'),
  popular('hot');

  const ActivityFeed(this.type);

  final String type;
}

/// 学务中心（xwzx）的数据接口。
///
/// 信封是 `{code, data}`，`code` 为 0 成功；写操作失败时 `msg` 是给人看的原话。
/// 网页的读接口有的用 GET、有的用 POST（表单编码），这里照抄网页各自的用法。
/// **不发 `X-Requested-With`**，理由见 [studentAffairsSystem]。
class ActivitiesRepository {
  ActivitiesRepository(this._sessions);

  final SessionManager _sessions;

  static final _base = Uri.parse('https://xwzx.ruc.edu.cn/');

  /// 列表每页取多少条。**不能少于 10**：少于 10 条时服务端只回精简的行，缺报名
  /// 起止与名额（2026-11-29 实测 3、4 条一页是 17 个字段，10 条以上是 29 个）。
  static const pageSize = 20;

  Object? _data(Map<String, dynamic> body, String what) {
    final code = body['code'];
    if (code != 0) throw CampusRefusal('${body['msg'] ?? '$what失败（code=$code）'}');
    return body['data'];
  }

  Future<Object?> _get(String path, String what, [Map<String, String>? query]) async {
    final response = await _sessions.get(studentAffairsSystem, _base.resolve(path).replace(queryParameters: query));
    return _data(asJsonObject(response.data), what);
  }

  Future<Map<String, dynamic>> _post(String path, [Map<String, String> fields = const {}]) async {
    final response = await _sessions.postForm(studentAffairsSystem, _base.resolve(path), fields);
    return asJsonObject(response.data);
  }

  /// `{count, data: [...]}` 形状的分页数据。`count` 有时是数、有时是字符串。
  ({int total, List<Map<String, dynamic>> rows}) _page(Object? data, String what) {
    if (data is! Map<String, dynamic>) throw FormatException('$what 的 data 是 ${data.runtimeType}，不是对象');
    final rows = data['data'];
    if (rows is! List) throw FormatException('$what 的 data.data 是 ${rows.runtimeType}，不是数组');
    final total = int.tryParse('${data['count']}') ?? (throw FormatException('$what 的 count 是「${data['count']}」'));
    return (total: total, rows: rows.cast<Map<String, dynamic>>());
  }

  /// 一页活动，第 [page] 页从 1 起。
  Future<({int total, List<ActivitySummary> activities})> activities(ActivityFeed feed, {int page = 1}) async {
    final data = await _get('campus/v2/getlist', '活动列表', {
      'type': feed.type,
      'perpage': '$pageSize',
      'page': '$page',
    });
    final p = _page(data, '活动列表');
    return (total: p.total, activities: [for (final row in p.rows) ActivitySummary.fromJson(row)]);
  }

  /// 还没结束的活动，从近到远。
  ///
  /// 网页的「即将开始」（`type=coming`）其实是**全部**活动按开始时间从晚到早排
  /// （2026-11-29 实测共两万八千多条），没结束的都在最前面，也不接受排序参数。
  /// 所以从第一页往后取，取到出现已经结束的为止，再倒过来排。通常只有一二十个。
  Future<List<ActivitySummary>> upcoming({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final result = <ActivitySummary>[];
    for (var page = 1; page <= _upcomingPageLimit; page++) {
      final data = await _get('campus/v2/getlist', '即将开始的活动', {
        'type': ActivityFeed.upcoming.type,
        'perpage': '$_upcomingPageSize',
        'page': '$page',
      });
      final p = _page(data, '即将开始的活动');
      final rows = [for (final row in p.rows) ActivitySummary.fromJson(row)];
      result.addAll([for (final a in rows) if (a.end.isAfter(at)) a]);
      if (rows.isEmpty || rows.any((a) => !a.end.isAfter(at))) {
        return result..sort((a, b) => a.begin.compareTo(b.begin));
      }
    }
    throw StateError('取了 $_upcomingPageLimit 页（每页 $_upcomingPageSize 条）还没见到结束了的活动，'
        '「即将开始」的排序可能变了');
  }

  static const _upcomingPageSize = 50;
  static const _upcomingPageLimit = 10;

  Future<ActivityDetail> detail(int id) async {
    final data = await _get('campus/v2/getActivity/$id', '活动详情');
    if (data is! Map<String, dynamic>) throw FormatException('活动 $id 的详情是 ${data.runtimeType}');
    return ActivityDetail.fromJson(data);
  }

  /// 详情页按钮的状态。整个返回体就是状态（`code` 是按钮行为，不是成败）。
  Future<RegistrationState> registration(int id) async =>
      RegistrationState.fromJson(await _post('campus/Regist/Info', {'aid': '$id'}));

  /// 报名用的联系方式：学务中心里主身份登记的手机号，没登记为 null。
  ///
  /// 网页报名前会先弹「信息确认」，读的就是这个（`getUserData` 里主身份
  /// `txxx` 的 `mobile`）；为空时要先填写并短信验证，本应用不做那一步。
  Future<String?> contactPhone() async {
    final body = await _post('account/UserBasicInformation/getUserData');
    final roles = body['data'];
    if (body['status'] != 0 || roles is! List) {
      throw FormatException('用户信息返回 status=${body['status']}，data 是 ${roles.runtimeType}');
    }
    // `isprimary` 是字符串 "1"／"0"（网页用 `==` 宽松比较）。
    final primary = [for (final r in roles.cast<Map<String, dynamic>>()) if ('${(r['role'] as Map)['isprimary']}' == '1') r];
    if (primary.length != 1) throw FormatException('用户信息里有 ${primary.length} 个主身份');
    final fields = ((primary.single['data'] as Map)['txxx'] as List).cast<Map<String, dynamic>>();
    final mobile = [for (final f in fields) if (f['key'] == 'mobile') '${f['value'] ?? ''}'.trim()];
    if (mobile.length != 1) throw FormatException('主身份信息里有 ${mobile.length} 个 mobile');
    return mobile.single.isEmpty ? null : mobile.single;
  }

  /// 个人报名（网页 `Regist/regist`）。被拒时抛 [CampusRefusal]，带服务端原话。
  Future<String> register(int id) async {
    final body = await _post('campus/Regist/regist', {'aid': '$id'});
    _data(body, '报名');
    return '${body['msg'] ?? ''}';
  }

  /// 取消报名（网页 `Regist/cancel`），[registrationId] 来自 [RegistrationState]。
  Future<String> cancel(int registrationId) async {
    final body = await _post('campus/Regist/cancel', {'id': '$registrationId'});
    _data(body, '取消报名');
    return '${body['msg'] ?? ''}';
  }

  /// 自己参与过的全部活动（网页「我参与的」，`status` 0 是全部）。一个人几年下来
  /// 也就几十条，按页取完。
  Future<List<JoinedActivity>> joined() async {
    final all = <JoinedActivity>[];
    for (var page = 1;; page++) {
      final p = _page(
        _data(await _post('campus/Join/getMyJoinList', {'status': '0', 'perpage': '50', 'curpage': '$page'}), '我参与的'),
        '我参与的',
      );
      all.addAll([for (final row in p.rows) JoinedActivity.fromJson(row)]);
      if (all.length >= p.total) return all;
      if (p.rows.isEmpty) throw FormatException('我参与的共 ${p.total} 条，第 $page 页却是空的（已取 ${all.length} 条）');
    }
  }

  /// 各类活动的积分。
  Future<List<ScoreCategory>> scores() async {
    final data = _data(await _post('campus/Score/stats'), '积分');
    if (data is! List) throw FormatException('积分的 data 是 ${data.runtimeType}，不是数组');
    return [for (final row in data.cast<Map<String, dynamic>>()) ScoreCategory.fromJson(row)];
  }

  /// 一页积分记录，第 [page] 页从 1 起。
  Future<({int total, List<ScoreRecord> records})> scoreRecords({int page = 1}) async {
    final p = _page(
      _data(await _post('campus/Score/getUserScore', {'perpage': '$pageSize', 'curpage': '$page'}), '积分记录'),
      '积分记录',
    );
    return (total: p.total, records: [for (final row in p.rows) ScoreRecord.fromJson(row)]);
  }
}
