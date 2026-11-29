import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../json.dart';
import 'activity.dart';

/// 学务中心（xwzx）的数据接口。
///
/// 信封是 `{code, data}`，`code` 为 0 成功；写操作失败时 `msg` 是给人看的原话。
/// 网页的读接口有的用 GET、有的用 POST（表单编码），这里照抄网页各自的用法。
/// **不发 `X-Requested-With`**，理由见 [studentAffairsSystem]。
class ActivitiesRepository {
  ActivitiesRepository(this._sessions);

  final SessionManager _sessions;

  static final _base = Uri.parse('https://xwzx.ruc.edu.cn/');

  /// 列表每页取多少条。
  static const pageSize = 20;

  Object? _data(Map<String, dynamic> body) {
    final code = body['code'];
    if (code != 0) throw CampusRefusal(message: '${body['msg'] ?? ''}'.trim(), code: '$code');
    return body['data'];
  }

  Future<Object?> _get(String path, [Map<String, String>? query]) async {
    final response = await _sessions.get(studentAffairsSystem, _base.resolve(path).replace(queryParameters: query));
    return _data(asJsonObject(response.data));
  }

  Future<Map<String, dynamic>> _post(String path, [Map<String, String> fields = const {}]) async {
    final response = await _sessions.postForm(studentAffairsSystem, _base.resolve(path), fields);
    return asJsonObject(response.data);
  }

  /// 分页数据：`{count, data: [...]}`，`count` 有时是数、有时是字符串；网页
  /// 「活动列表」那个接口叫 `total`。
  ({int total, List<Map<String, dynamic>> rows}) _page(Object? data, String what, {String totalKey = 'count'}) {
    if (data is! Map<String, dynamic>) throw FormatException('$what 的 data 是 ${data.runtimeType}，不是对象');
    final rows = data['data'];
    if (rows is! List) throw FormatException('$what 的 data.data 是 ${rows.runtimeType}，不是数组');
    final total =
        int.tryParse('${data[totalKey]}') ?? (throw FormatException('$what 的 $totalKey 是「${data[totalKey]}」'));
    return (total: total, rows: rows.cast<Map<String, dynamic>>());
  }

  /// 网页「活动列表」页的查询，按开始时间从晚到早。
  ///
  /// 参数照网页原样全发，不用的给空或 0。**不发 `canregist`**（网页的「报名名额」
  /// 条件）：2026-11-29 实测带上 1 就是网关超时（554），不带一切正常。校区也不交给
  /// 它筛：没填校区的活动会被一并筛掉，在本地筛才留得住。
  Future<({int total, List<ActivitySummary> activities})> _search({
    required int page,
    required int perPage,
    String query = '',
    ActivityKind? kind,
  }) async {
    final (level1, level2, level3) = switch (kind) {
      null => (0, 0, 0),
      ActivityKind(level: 1, :final id) => (id, 0, 0),
      ActivityKind(level: 2, :final id) => (ActivityType.qualityCredits, id, 0),
      ActivityKind(level: 3, :final id) => (ActivityType.qualityCredits, ActivityType.currentAffairs, id),
      ActivityKind(:final level) => throw ArgumentError.value(level, 'kind.level'),
    };
    final p = _page(
      _data(await _post('campus/v2/search', {
        'perpage': '$perPage',
        'page': '$page',
        'xq': '',
        'typelevel1': '$level1',
        'typelevel2': '$level2',
        'typelevel3': '$level3',
        'applyscore': '0',
        'begintime': '',
        'location': '',
        'progress': '0',
        'owneruid': '',
        'sponsordeptid': '',
        'query': query,
      })),
      '活动列表',
      totalKey: 'total',
    );
    return (total: p.total, activities: [for (final row in p.rows) ActivitySummary.fromJson(row)]);
  }

  /// 还没结束的活动，从近到远。
  ///
  /// 列表是全部活动（2026-11-29 实测两万八千多条）按开始时间从晚到早排，没结束的
  /// 都在最前面，也不接受排序参数。所以从第一页往后取，取到出现已经结束的为止，
  /// 再倒过来排。通常只有一二十个。网页的「活动状态」条件靠不住：「进行中」里
  /// 混着 2006、2023 年的活动，所以按结束时间自己判。
  Future<List<ActivitySummary>> upcoming({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final result = <ActivitySummary>[];
    for (var page = 1; page <= _upcomingPageLimit; page++) {
      final rows = (await _search(page: page, perPage: _upcomingPageSize)).activities;
      result.addAll([for (final a in rows) if (a.end.isAfter(at)) a]);
      if (rows.isEmpty || rows.any((a) => !a.end.isAfter(at))) {
        return result..sort((a, b) => a.begin.compareTo(b.begin));
      }
    }
    throw StateError('取了 $_upcomingPageLimit 页（每页 $_upcomingPageSize 条）还没见到结束了的活动，'
        '活动列表的排序可能变了');
  }

  static const _upcomingPageSize = 50;
  static const _upcomingPageLimit = 10;

  /// 一页活动，从晚到早，含已结束的；第 [page] 页从 1 起。按名称搜（[query]）与
  /// 看往期（[kind] 是当前选中的类别）用。
  Future<({int total, List<ActivitySummary> activities})> browse({int page = 1, String query = '', ActivityKind? kind}) =>
      _search(page: page, perPage: pageSize, query: query, kind: kind);

  /// 类别的名字：大类全部，素质拓展认证下的小类，形势与政策下的子类，正好是
  /// [ActivityKind] 会取到的三处。
  Future<Map<ActivityKind, String>> typeNames() async {
    Future<List<ActivityTypeName>> level(Map<String, String> fields) async {
      final p = _page(_data(await _post('campus/Activity/getActivityTypes', fields)), '活动类别');
      return [for (final row in p.rows) ActivityTypeName.fromJson(row)];
    }

    return {
      for (final t in await level(const {})) ActivityKind(1, t.id): t.name,
      for (final t in await level({'parentid': '${ActivityType.qualityCredits}'})) ActivityKind(2, t.id): t.name,
      for (final t in await level({'parentid': '${ActivityType.currentAffairs}'})) ActivityKind(3, t.id): t.name,
    };
  }

  Future<List<Campus>> campuses() async {
    final data = await _get('campus/v2/code/xq');
    if (data is! List) throw FormatException('校区的 data 是 ${data.runtimeType}，不是数组');
    return [for (final row in data.cast<Map<String, dynamic>>()) Campus.fromJson(row)];
  }

  Future<ActivityDetail> detail(int id) async {
    final data = await _get('campus/v2/getActivity/$id');
    if (data is! Map<String, dynamic>) throw FormatException('活动 $id 的详情是 ${data.runtimeType}');
    return ActivityDetail.fromJson(data);
  }

  /// 一个活动的类别，取自详情。只读这三个字段：积分记录里的活动可能是多年前的，
  /// 详情别的字段的老写法与这里无关，不该让归类跟着失败。
  Future<ActivityType> activityType(int id) async {
    final data = await _get('campus/v2/getActivity/$id');
    if (data is! Map<String, dynamic>) throw FormatException('活动 $id 的详情是 ${data.runtimeType}');
    return ActivityType.fromJson(data, id);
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
    _data(body);
    return '${body['msg'] ?? ''}';
  }

  /// 取消报名（网页 `Regist/cancel`），[registrationId] 来自 [RegistrationState]。
  Future<String> cancel(int registrationId) async {
    final body = await _post('campus/Regist/cancel', {'id': '$registrationId'});
    _data(body);
    return '${body['msg'] ?? ''}';
  }

  /// 自己参与过的全部活动（网页「我参与的」，`status` 0 是全部）。一个人几年下来
  /// 也就几十条，按页取完。
  Future<List<JoinedActivity>> joined() async {
    final all = <JoinedActivity>[];
    for (var page = 1;; page++) {
      final p = _page(
        _data(await _post('campus/Join/getMyJoinList', {'status': '0', 'perpage': '50', 'curpage': '$page'})),
        '我参与的',
      );
      all.addAll([for (final row in p.rows) JoinedActivity.fromJson(row)]);
      if (all.length >= p.total) return all;
      if (p.rows.isEmpty) throw FormatException('我参与的共 ${p.total} 条，第 $page 页却是空的（已取 ${all.length} 条）');
    }
  }

  /// 全部积分记录。一个人几年下来也就几十条，按页取完。
  Future<List<ScoreRecord>> scoreRecords() async {
    final all = <ScoreRecord>[];
    for (var page = 1;; page++) {
      final p = _page(_data(await _post('campus/Score/getUserScore', {'perpage': '50', 'curpage': '$page'})), '积分记录');
      all.addAll([for (final row in p.rows) ScoreRecord.fromJson(row)]);
      if (all.length >= p.total) return all;
      if (p.rows.isEmpty) throw FormatException('积分记录共 ${p.total} 条，第 $page 页却是空的（已取 ${all.length} 条）');
    }
  }
}
