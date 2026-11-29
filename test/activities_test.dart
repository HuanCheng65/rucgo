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
  Future<Response<dynamic>> get(RemoteSystem system, Uri url, {List<String>? hops}) async {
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
    test('完整的一行：时间、地点、主办方、报名起止与名额', () {
      final a = ActivitySummary.fromJson(_rows('xwzx_list').first);
      expect(a.name, '“薪火相传·经典共品”读书会第十期——十字路口的选择');
      expect(a.begin, DateTime(2026, 12, 2, 19));
      expect(a.end, DateTime(2026, 12, 2, 20, 30));
      expect(a.location, '教三3305');
      expect(a.sponsors, ['中共党史党建学院2024级本科生班']);
      expect((a.progress, a.registration), ('报名中', '进行中'));
      expect(a.registrationCloses, DateTime(2026, 12, 2, 18, 59));
      expect((a.capacity, a.registered), (45, 0));
      expect(a.poster?.host, 'xwzx.ruc.edu.cn');
    });

    test('每页少于 10 条时服务端回的精简行缺字段，要抛出而不是当作空', () {
      final slim = {..._rows('xwzx_list').first}
        ..remove('registbegintime')
        ..remove('registendtime')
        ..remove('allowednum')
        ..remove('registernum');
      expect(() => ActivitySummary.fromJson(slim), throwsFormatException);
    });

    test('即将开始：从第一页往后取到出现已结束的为止，再从近到远排', () async {
      final rows = _rows('xwzx_list');
      Map<String, dynamic> row(int id, String begin, String end) =>
          {...rows.first, 'aid': id, 'begintime': begin, 'endtime': end};
      Map<String, dynamic> page(List<Map<String, dynamic>> data) => {
            'code': 0,
            'data': {'count': 28006, 'data': data},
          };
      final sessions = _Sessions({
        'GET /campus/v2/getlist': [
          // 服务端按开始时间从晚到早：没结束的在前。
          page([row(3, '2026-12-09 13:30:00', '2026-12-09 16:30:00'), row(2, '2026-12-06 14:30:00', '2026-12-06 18:30:00')]),
          page([row(1, '2026-11-29 14:00:00', '2026-12-09 17:00:00'), row(9, '2026-11-28 10:00:00', '2026-11-28 12:00:00')]),
        ],
      });
      final list = await ActivitiesRepository(sessions).upcoming(now: DateTime(2026, 11, 29, 4));
      expect([for (final a in list) a.id], [1, 2, 3]);
      expect(sessions.sent, hasLength(2));
      expect(sessions.sent.first, contains('type=coming'));
    });

    test('按整页取，带排法与页码', () async {
      final sessions = _Sessions({
        'GET /campus/v2/getlist': [_fixture('xwzx_list')],
      });
      final page = await ActivitiesRepository(sessions).activities(ActivityFeed.upcoming, page: 2);
      expect(page.activities, hasLength(3));
      expect(page.total, greaterThan(1000));
      expect(sessions.sent.single, 'GET /campus/v2/getlist?type=coming&perpage=20&page=2');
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

    test('积分：各类的参与数与分数', () {
      final rows = (_fixture('xwzx_scores')['data'] as List).cast<Map<String, dynamic>>();
      final scores = [for (final r in rows) ScoreCategory.fromJson(r)];
      expect(scores, hasLength(8));
      expect((scores.first.name, scores.first.activities, scores.first.score), ('素质拓展认证', 12, 60));
    });

    test('积分记录：时间不带秒', () {
      final r = ScoreRecord.fromJson(_rows('xwzx_score_records').first);
      expect((r.category, r.kind, r.score), ('素质拓展认证', '参与分', 5));
      expect(r.time, DateTime(2025, 10, 1, 16));
    });
  });
}
