import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';

/// 按次序给出每次 POST 的结果：Map 原样回，异常照抛。
class _Sessions implements SessionManager {
  _Sessions(this.replies);

  final List<Object> replies;
  final calls = <Uri>[];

  @override
  Future<Response<dynamic>> post(RemoteSystem system, Uri url, Object body) async {
    calls.add(url);
    final reply = replies.removeAt(0);
    if (reply is Exception) throw reply;
    return Response(requestOptions: RequestOptions(path: '$url'), data: reply);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

DioException _dropped() => DioException(
      requestOptions: RequestOptions(path: '/'),
      error: const HttpException('Software caused connection abort'),
    );

const _modes = {
  'errorCode': 'success',
  'data': [
    {'id': 'mode'},
  ],
};
const _empty = {
  'errorCode': 'success',
  'data': {'items': [], 'rowCount': 0},
};
const _term = Term(code: '2026-2027-1', name: '2026-2027学年秋季学期');

void main() {
  UndergraduateRepository repo(_Sessions sessions) =>
      UndergraduateRepository(sessions, JsonCache(Directory.systemTemp), tintSlots: 12);

  test('查课程时连接半路断了，自己再发一次', () async {
    // 2026-12-01 内测同学查「数据库」时撞上的就是这一种。
    final sessions = _Sessions([_modes, _dropped(), _empty]);
    final page = await repo(sessions).searchCourses(_term, '数据库');
    expect(page.total, 0);
    expect(sessions.calls, hasLength(3));
  });

  test('只重发一次，再断就交给界面', () async {
    final sessions = _Sessions([_modes, _dropped(), _dropped()]);
    await expectLater(repo(sessions).searchCourses(_term, '数据库'),
        throwsA(isA<DioException>()));
    expect(sessions.calls, hasLength(3));
  });

  test('别的错不重发', () async {
    final sessions = _Sessions([
      _modes,
      DioException.connectionError(
          requestOptions: RequestOptions(path: '/'), reason: 'Failed host lookup'),
    ]);
    await expectLater(repo(sessions).searchCourses(_term, '数据库'),
        throwsA(isA<DioException>()));
    expect(sessions.calls, hasLength(2));
  });
}
