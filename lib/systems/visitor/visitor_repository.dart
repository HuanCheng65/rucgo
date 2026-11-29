import 'package:intl/intl.dart';

import '../../auth/session_manager.dart';
import '../../auth/topology.dart';
import '../json.dart';
import 'visitor.dart';
import 'visitor_crypto.dart';

/// 人大通的接口。基址 `https://guest.ruc.edu.cn/visitor/ui/v1`，Cookie 会话，见
/// [visitorSystem]。
class VisitorRepository {
  VisitorRepository(this._sessions);

  final SessionManager _sessions;

  static const _host = 'https://guest.ruc.edu.cn';

  static Uri _url(String path, [Map<String, String> query = const {}]) =>
      Uri.parse('$_host/visitor/ui/v1$path').replace(queryParameters: query.isEmpty ? null : query);

  /// 网页的译文表：服务端出错时只给本地化键（`visitor.reserve.error13`），要靠它
  /// 换成句子。只在出错时取一次。
  Map<String, String>? _translations;

  Future<String Function(String)> _translator() async {
    final table = _translations ??= await () async {
      final response = await _sessions.get(visitorSystem, Uri.parse('$_host/visitor/static/i18n/zh_CN/translate.json'));
      final flat = <String, String>{};
      void walk(Object? node, String path) {
        switch (node) {
          case final Map<String, dynamic> map:
            map.forEach((k, v) => walk(v, path.isEmpty ? k : '$path.$k'));
          case final String text:
            flat[path] = text;
          default:
        }
      }

      walk(asJsonObject(response.data), '');
      return flat;
    }();
    // 查不到就原样给出键：比一句笼统的「失败」更能看出是哪一步。
    return (String key) => table[key] ?? key;
  }

  Future<Object?> _get(String path, [Map<String, String> query = const {}]) async {
    final response = await _sessions.get(visitorSystem, _url(path, query));
    return _unwrap(response.data);
  }

  Future<Object?> _post(String path, Object body) async {
    // POST 撞上未登录会被 302 带走、请求体丢掉。先用一个 GET 把会话换好。
    await _sessions.probe(visitorSystem);
    final response = await _sessions.post(visitorSystem, _url(path), body);
    return _unwrap(response.data);
  }

  Future<Object?> _unwrap(Object? body) async {
    final json = asJsonObject(body);
    if ('${json['code']}' == '0') return json['data'];
    return visitorData(json, await _translator());
  }

  List<Map<String, dynamic>> _list(Object? data) => switch (data) {
        final List list => [for (final row in list) asJsonObject(row)],
        _ => throw FormatException('人大通应当回一个列表，回的是 ${data.runtimeType}'),
      };

  List<Map<String, dynamic>> _rows(Object? data) => _list(asJsonObject(data)['rows']);

  Future<List<VisitorCampus>> campuses() async =>
      [for (final row in _list(await _get('/parkService/list'))) VisitorCampus.fromJson(row)];

  Future<CampusRules> rules(VisitorCampus campus) async {
    // 一前一后地取：并发的 `.wait` 出错时抛的是包了一层的 ParallelWaitError，会话
    // 失效就认不出来，页面给不出登录入口。
    final params = await _get('/configService/getThirdInfo', {'parkId': campus.id});
    final gates = await _get('/privilegeService/privilegeGroup/page',
        {'pageNo': '1', 'pageSize': '1000', 'name': '', 'parkId': campus.id});
    return CampusRules.fromJson(
      _list(params),
      [for (final row in _rows(gates)) VisitorGate.fromJson(row)],
    );
  }

  /// 事由清单（参访游玩、会议培训……），不含网页另补的 [otherPurpose]。
  Future<List<String>> purposes() async => [
        for (final row in _rows(await _get('/purposeService/purposes', {'pageNo': '1', 'pageSize': '100'})))
          '${row['purposeDesc']}'.trim(),
      ];

  Future<List<VisitorApprover>> approvers() async =>
      [for (final row in _list(await _get('/orderService/getLeaders'))) VisitorApprover.fromJson(row)];

  /// 自己发起的预约：往前 [past] 天到往后 [ahead] 天开始的，近的在前。
  Future<List<VisitorBooking>> bookings({int past = 60, int ahead = 30}) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final data = await _get('/orderService/order/page', {
      // 1 是「我发起的」，网页「预约记录」页的默认。
      'orderDefaultType': '1',
      'pageNo': '1',
      'pageSize': '100',
      'earlyStartTimeISO': _iso(today.subtract(Duration(days: past))),
      'lateStartTimeISO': _iso(today.add(Duration(days: ahead, hours: 23, minutes: 59))),
    });
    return [for (final row in _list(data)) VisitorBooking.fromJson(row)]
      ..sort((a, b) => b.start.compareTo(a.start));
  }

  /// 取消一次提交（同一批的几天、几位一起取消，与网页相同）。
  Future<void> cancel(VisitorBooking booking) => _post('/orderService/order/cancel', [booking.visitBatch]);

  Future<VisitorCipher> _cipher() async {
    final data = asJsonObject(await _post('/commonService/getPublicKey', const <String, Object?>{}));
    final key = data['publicKey'];
    if (key is! String || key.isEmpty) throw const FormatException('人大通没有给加密公钥');
    return VisitorCipher(key);
  }

  /// 以前约过的访客，最近的在前，至多 [limit] 位。
  Future<List<PastVisitor>> pastVisitors({int limit = 20}) async {
    final cipher = await _cipher();
    final data = await _get('/orderService/getHistoryVisitorInfo', {
      'pageNo': '1',
      'pageSize': '$limit',
      'identityPid': '',
      'aesKey': cipher.encryptedKey,
      'aesIv': cipher.encryptedIv,
    });
    String plain(Object? v) => v is String && v.isNotEmpty ? cipher.decrypt(v) : '';
    return [
      for (final row in _rows(data))
        PastVisitor(
          name: '${row['visitorName'] ?? ''}'.trim(),
          phone: plain(row['phoneNo']),
          identityNumber: plain(row['certificateNo']),
          identityType: IdentityType.ofCode(switch (row['certificateType']) {
            final int v => v,
            final String v => int.tryParse(v),
            _ => null,
          }),
        ),
    ];
  }

  /// 提交。与网页「日常访客预约」相同：`order/addBatch`，每位访客每天一条。
  ///
  /// 成功时 data 为空；有几条没约上时 code 仍是 "0"，data 是一个列表，每项是填进
  /// `msg` 那句模板的参数（网页把它们逐条列在一个提示框里）。那种情况照样抛
  /// [VisitorFailure]：只约上一部分而界面说成功，访客到了门口才发现进不去。
  Future<void> submit(VisitorRequest request) async {
    final response = await _submit(request);
    final json = asJsonObject(response);
    final data = json['data'];
    if (data is List && data.isNotEmpty) {
      final translate = await _translator();
      final template = translate('${json['msg']}');
      throw VisitorFailure('partial', [
        for (final item in data)
          switch (item) {
            final Map<String, dynamic> params => template.replaceAllMapped(
                RegExp(r'\{(\w+)\}'), (m) => '${params[m[1]] ?? m[0]}'),
            _ => '$template：$item',
          },
      ].join('\n'));
    }
  }

  Future<Object?> _submit(VisitorRequest request) async {
    final cipher = await _cipher();
    final purpose = request.purpose == otherPurpose
        ? '$otherPurpose;${request.purposeDetail}'
        : request.purpose;
    await _sessions.probe(visitorSystem);
    final response = await _sessions.post(visitorSystem, _url('/orderService/order/addBatch'), {
      'userType': 1,
      'parkId': request.campus.id,
      'purpose': purpose,
      'personNum': 1,
      'visitorSimpleInfosBatch': [
        for (final v in request.visitors)
          {
            'name': v.name,
            'phoneNum': cipher.encrypt(v.phone),
            'identityId': v.identityType.code,
            'identityNum': cipher.encrypt(v.identityNumber),
            'carNumber': v.plate,
            if (v.plate.isNotEmpty) 'plateColor': v.plateColor.code,
            'visitorWorkUnit': v.workUnit,
            'purpose': purpose,
          },
      ],
      'aesKey': cipher.encryptedKey,
      'aesIv': cipher.encryptedIv,
      'privilegeGroupIds': [for (final g in request.gates) g.id].join(','),
      'leader': [for (final a in request.approvers) a.id].join(','),
      'timeBatch': [
        for (final day in request.days)
          '${_iso(day)},${_iso(day.add(const Duration(hours: 23, minutes: 55)))}',
      ],
    });
    final json = asJsonObject(response.data);
    if ('${json['code']}' != '0') visitorData(json, await _translator());
    return json;
  }

  /// 网页的写法：本地时刻、毫秒三位、东八区。人大在北京，时区写死与网页一致。
  static String _iso(DateTime local) =>
      '${DateFormat("yyyy-MM-dd'T'HH:mm:ss").format(local)}.000+08:00';
}
