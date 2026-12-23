import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/systems/activities/activities_repository.dart';
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/json.dart';

/// 2026-11-29 从已登录的学务中心抓的响应。组织者姓名、联系方式、正文已换成合成
/// 值；本人参与过的活动名、地点、活动标识、积分数也都换掉了。
Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/$name.json').readAsStringSync());

List<Map<String, dynamic>> _rows(String name) =>
    ((_fixture(name)['data'] as Map)['data'] as List).cast<Map<String, dynamic>>();

/// 只回预先放好的响应，并记下发出的请求。
class _Sessions implements SessionManager {
  _Sessions(this.responses);

  /// 键是「方法 路径」，值依次取用。
  final Map<String, List<Object>> responses;
  final sent = <String>[];

  Response<dynamic> _answer(String method, Uri url, [Map<String, String>? fields]) {
    final key = '$method ${url.path}';
    sent.add(fields == null ? '$key?${url.query}' : '$key $fields');
    final queue = responses[key];
    if (queue == null || queue.isEmpty) throw StateError('没有为 $key 准备响应');
    return Response(requestOptions: RequestOptions(path: url.path), data: queue.removeAt(0));
  }

  @override
  Future<Response<dynamic>> get(RemoteSystem system, Uri url, {List<String>? hops, bool refresh = true}) async {
    expect(system, same(studentAffairsSystem));
    return _answer('GET', url);
  }

  @override
  Future<Response<dynamic>> postForm(RemoteSystem system, Uri url, Map<String, String> fields) async {
    expect(system, same(studentAffairsSystem));
    return _answer('POST', url, fields);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('测试没用到 ${invocation.memberName}');
}

void main() {
  group('时间', () {
    test('带秒与不带秒的都认', () {
      expect(parseCampusTime('2026-12-02 19:00:00'), DateTime(2026, 12, 2, 19));
      expect(parseCampusTime('2025-09-16 12:00'), DateTime(2025, 9, 16, 12));
    });

    test('认不出就抛出，不给默认值', () {
      expect(() => parseCampusTime('0000-00-00'), throwsFormatException);
      expect(() => parseCampusTime(''), throwsFormatException);
    });
  });

  group('活动列表', () {
    test('一行：时间、地点、类别、校区、积分、报名情况', () {
      final a = ActivitySummary.fromJson(_rows('xwzx_search').first);
      expect(a.name, '科普启航 | 2026年12月9日科普宣讲');
      expect(a.begin, DateTime(2026, 12, 9, 13, 30));
      expect(a.end, DateTime(2026, 12, 9, 16, 30));
      expect(a.location, '中国科学院附属玉泉小学');
      expect((a.type.level1, a.type.level2, a.type.level3), (95, 22, 24));
      expect((a.campus, a.awardsPoints), ('zgc', true));
      expect(a.points, 5);
      expect((a.progress, a.registration), ('报名中', '进行中'));
      expect((a.capacity, a.registered), (60, 0));
      expect(a.poster?.host, 'xwzx.ruc.edu.cn');
    });

    test('名额：看 register_status，不看 registname；不用报名的不说名额', () {
      final seats = {for (final r in _rows('xwzx_search')) r['aid']: ActivitySummary.fromJson(r).seats};
      expect(seats[49607], Seats.left);
      // registname 同样写「进行中」，名额已经满了。
      expect(seats[49215], Seats.full);
      // 写「已满员」，其实不用报名。
      expect(seats[49553], isNull);
      expect(seats[49413], isNull);
    });

    test('没填校区是 null；没有小类子类是 null，不是 0', () {
      final rows = _rows('xwzx_search');
      expect(ActivitySummary.fromJson(rows[1]).campus, isNull);
      final noSub = ActivitySummary.fromJson(rows.last);
      expect(noSub.points, isNull);
      expect((noSub.type.level2, noSub.type.level3), (33, null));
    });

    test('多年前的活动报名起止写成全 0：列表照常解析，详情里是没设', () {
      final old = {..._rows('xwzx_search').first, 'registbegintime': '0000-00-00 00:00:00', 'registendtime': '0000-00-00 00:00:00'};
      expect(ActivitySummary.fromJson(old).name, isNotEmpty);
      final detail = ActivityDetail.fromJson({..._fixture('xwzx_detail')['data'] as Map<String, dynamic>, ...old});
      expect((detail.registrationOpens, detail.registrationCloses), (null, null));
      expect(
        () => ActivityDetail.fromJson({..._fixture('xwzx_detail')['data'] as Map<String, dynamic>, 'registendtime': '2026-13'}),
        throwsFormatException,
      );
    });

    test('缺字段就抛出，不当作空', () {
      final slim = {..._rows('xwzx_search').first}..remove('registname');
      expect(() => ActivitySummary.fromJson(slim), throwsFormatException);
    });

    test('即将开始：从第一页往后取到出现已结束的为止，再从近到远排', () async {
      final rows = _rows('xwzx_search');
      Map<String, dynamic> row(int id, String begin, String end) =>
          {...rows.first, 'aid': id, 'begintime': begin, 'endtime': end};
      Map<String, dynamic> page(List<Map<String, dynamic>> data) => {
            'code': 0,
            'data': {'total': 28006, 'data': data},
          };
      final sessions = _Sessions({
        'POST /campus/v2/search': [
          // 服务端按开始时间从晚到早：没结束的在前。
          page([row(3, '2026-12-09 13:30:00', '2026-12-09 16:30:00'), row(2, '2026-12-06 14:30:00', '2026-12-06 18:30:00')]),
          page([row(1, '2026-11-29 14:00:00', '2026-12-09 17:00:00'), row(9, '2026-11-28 10:00:00', '2026-11-28 12:00:00')]),
        ],
      });
      final list = await ActivitiesRepository(sessions).upcoming(now: DateTime(2026, 11, 29, 4));
      expect([for (final a in list) a.id], [1, 2, 3]);
      expect(sessions.sent, hasLength(2));
      // 不带类别、不带校区；网页的「报名名额」条件一带就超时，不发。
      expect(sessions.sent.first, contains('typelevel1: 0'));
      expect(sessions.sent.first, contains('xq: ,'));
      expect(sessions.sent.first, isNot(contains('canregist')));
    });

    test('往期按类别交给学校筛：形势与政策讲座带上三级', () async {
      final sessions = _Sessions({
        'POST /campus/v2/search': [_fixture('xwzx_search'), _fixture('xwzx_search')],
      });
      final repo = ActivitiesRepository(sessions);
      final page = await repo.browse(page: 2, kind: const ActivityKind(3, 108));
      expect((page.total, page.activities.length), (28006, 6));
      expect(sessions.sent.single, allOf(contains('page: 2'), contains('typelevel1: 95'), contains('typelevel2: 22'),
          contains('typelevel3: 108')));
      await repo.browse(query: '读书会');
      expect(sessions.sent.last, allOf(contains('query: 读书会'), contains('typelevel1: 0')));
    });

    test('类别名：大类、素质拓展认证的小类、形势与政策的子类', () async {
      final sessions = _Sessions({
        'POST /campus/Activity/getActivityTypes': [
          _fixture('xwzx_types_root'),
          _fixture('xwzx_types_95'),
          _fixture('xwzx_types_22'),
        ],
      });
      final names = await ActivitiesRepository(sessions).typeNames();
      expect(names[const ActivityKind(1, 132)], '“通识讲座”活动');
      expect(names[const ActivityKind(2, 27)], '学业辅导类');
      expect(names[const ActivityKind(3, 108)], '形势与政策讲座');
      // 停用了的也要：老活动、老积分还挂在上面。
      expect(names[const ActivityKind(1, 96)], '我和我的祖国');
      expect(sessions.sent, ['POST /campus/Activity/getActivityTypes {}',
          'POST /campus/Activity/getActivityTypes {parentid: 95}', 'POST /campus/Activity/getActivityTypes {parentid: 22}']);
    });

    test('校区', () async {
      final sessions = _Sessions({'GET /campus/v2/code/xq': [_fixture('xwzx_campuses')]});
      final campuses = await ActivitiesRepository(sessions).campuses();
      expect([for (final c in campuses) (c.code, c.name)], [('zgc', '中关村校区'), ('tz', '通州校区'), ('suz', '苏州校区')]);
    });
  });

  group('类别归到哪一类', () {
    test('形势与政策分讲座、研讨；素质拓展认证取小类；其余取大类', () {
      expect(const ActivityType(95, 22, 108).kind, const ActivityKind(3, 108));
      expect(const ActivityType(95, 22, 24).kind, const ActivityKind(3, 24));
      expect(const ActivityType(95, 22).kind, const ActivityKind(2, 22));
      expect(const ActivityType(95, 33).kind, const ActivityKind(2, 33));
      expect(const ActivityType(144, 145, 147).kind, const ActivityKind(1, 144));
      expect(const ActivityType(95).kind, const ActivityKind(1, 95));
    });
  });

  group('详情与报名状态', () {
    test('详情：报名要求、单人报名、没有自定义字段', () {
      final d = ActivityDetail.fromJson(_fixture('xwzx_detail')['data'] as Map<String, dynamic>);
      expect(d.needsRegistration, isTrue);
      expect(d.teamOnly, isFalse);
      expect(d.extras, isEmpty);
      expect(d.capacity, 45);
      expect(d.description, startsWith('<p>'));
    });

    test('只许团队报名的认得出；附加信息逐条取出，没填值的不列', () {
      final raw = _fixture('xwzx_detail')['data'] as Map<String, dynamic>;
      final d = ActivityDetail.fromJson({
        ...raw,
        'yxbmxs': '2',
        'field': '[{"id":4,"field":"主讲人姓名","value":"某老师","is_necessary":1},'
            '{"id":5,"field":"主讲人简介","value":"","is_necessary":0}]',
      });
      expect(d.teamOnly, isTrue);
      expect(d.extras, [(label: '主讲人姓名', value: '某老师')]);
    });

    test('按钮文字与说明照服务端原样，已报名时带报名记录标识', () {
      final info = _fixture('xwzx_regist_info');
      final full = RegistrationState.fromJson(info['full'] as Map<String, dynamic>);
      expect((full.action, full.label, full.note), (RegistrationAction.none, '名额已满', '本次活动报名名额已满'));
      expect(full.registrationId, isNull);
      final joined = RegistrationState.fromJson(info['joined'] as Map<String, dynamic>);
      expect((joined.action, joined.label), (RegistrationAction.none, '活动已结束'));
      expect(joined.registrationId, 1000);
    });

    test('code 2、3 分别是报名与取消；不认识的 code 抛出', () {
      expect(RegistrationState.fromJson({'code': 2, 'data': '报名', 'msg': ''}).action, RegistrationAction.register);
      expect(
        RegistrationState.fromJson({'code': 3, 'data': '取消报名', 'msg': '', 'regist': {'id': '7'}}).registrationId,
        7,
      );
      expect(() => RegistrationState.fromJson({'code': 9, 'data': '?', 'msg': ''}), throwsFormatException);
    });
  });

  group('报名', () {
    test('被拒时抛出服务端原话', () async {
      final sessions = _Sessions({
        'POST /campus/Regist/regist': [
          {'code': 1, 'msg': '报名时间已过'},
        ],
      });
      await expectLater(
        ActivitiesRepository(sessions).register(42),
        throwsA(isA<CampusRefusal>().having((e) => e.message, 'message', '报名时间已过')),
      );
      expect(sessions.sent.single, 'POST /campus/Regist/regist {aid: 42}');
    });

    test('取消用的是报名记录标识，不是活动标识', () async {
      final sessions = _Sessions({
        'POST /campus/Regist/cancel': [
          {'code': 0, 'msg': '取消成功'},
        ],
      });
      expect(await ActivitiesRepository(sessions).cancel(1000), '取消成功');
      expect(sessions.sent.single, 'POST /campus/Regist/cancel {id: 1000}');
    });

    test('联系方式取主身份的手机号；isprimary 是字符串', () async {
      Map<String, dynamic> role(String primary, String mobile) => {
            'role': {'isprimary': primary},
            'data': {
              'txxx': [
                {'key': 'email', 'value': ''},
                {'key': 'mobile', 'value': mobile},
              ],
            },
          };
      final sessions = _Sessions({
        'POST /account/UserBasicInformation/getUserData': [
          {'status': 0, 'data': [role('0', '13900000000'), role('1', '13800000000')]},
          {'status': 0, 'data': [role('1', '')]},
        ],
      });
      final repo = ActivitiesRepository(sessions);
      expect(await repo.contactPhone(), '13800000000');
      expect(await repo.contactPhone(), isNull);
    });
  });

  group('我参与的与积分', () {
    test('我参与的：按页取到总数为止', () async {
      final page = _fixture('xwzx_joined');
      final rows = (page['data'] as Map)['data'] as List;
      Map<String, dynamic> part(List slice) => {
            'code': 0,
            'data': {'count': '${rows.length}', 'data': slice},
          };
      final sessions = _Sessions({
        'POST /campus/Join/getMyJoinList': [part(rows.sublist(0, 2)), part(rows.sublist(2))],
      });
      final joined = await ActivitiesRepository(sessions).joined();
      expect(joined, hasLength(rows.length));
      expect(sessions.sent.last, contains('curpage: 2'));
      expect(joined.first.location, '某教学楼 101');
    });

    test('我参与的：总数没到却来了空页，抛出', () async {
      final sessions = _Sessions({
        'POST /campus/Join/getMyJoinList': [
          {
            'code': 0,
            'data': {'count': '5', 'data': []},
          },
        ],
      });
      expect(ActivitiesRepository(sessions).joined(), throwsFormatException);
    });

    test('积分记录：按页取完', () async {
      final page = _fixture('xwzx_score_records');
      final rows = (page['data'] as Map)['data'] as List;
      Map<String, dynamic> part(List slice) => {
            'code': 0,
            'data': {'count': '${rows.length}', 'data': slice},
          };
      final sessions = _Sessions({
        'POST /campus/Score/getUserScore': [part(rows.sublist(0, 2)), part(rows.sublist(2))],
      });
      final records = await ActivitiesRepository(sessions).scoreRecords();
      expect(records, hasLength(rows.length));
      expect(sessions.sent.last, contains('curpage: 2'));
    });

    test('积分记录：时间不带秒', () {
      final r = ScoreRecord.fromJson(_rows('xwzx_score_records').first);
      expect((r.activityId, r.smallType), (90001, 22));
      expect((r.category, r.kind, r.score), ('素质拓展认证', '参与分', 5));
      expect(r.time, DateTime(2025, 10, 1, 16));
    });
  });
}
