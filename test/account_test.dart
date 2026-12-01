import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/systems/cache.dart';
import 'package:rucgo/systems/downloads.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';

Response<dynamic> _ok(Uri url, Object data) => Response(
    requestOptions: RequestOptions(path: url.toString()),
    statusCode: 200,
    data: data);

/// 门户：两个身份，[current] 那个在线；「我的数据」按在线的那个回层次。
class _Sessions implements SessionManager {
  String current = '2026000000';
  int asked = 0;

  @override
  Future<Response<dynamic>> post(RemoteSystem system, Uri url, Object body) async {
    asked++;
    Map<String, Object?> one(String code, String category) => {
          'code': code, 'name': '某某', 'onLine': code == current,
          'category': category, 'isAlumni': category == '校友',
          'org': [{'code': '101700', 'name': '信息学院', 'isMain': true}],
        };
    return _ok(url, {
      'multiAccounts': [one('2026000000', '学生'), one('2022000000', '校友')],
    });
  }

  @override
  Future<Response<dynamic>> get(RemoteSystem system, Uri url,
          {List<String>? hops, bool refresh = true}) async =>
      _ok(url, {
        'resultCode': 0,
        'result': {
          'data': {
            'xlcc': current == '2026000000' ? '硕士' : '本科',
            'csrq': '2000-01-01', 'mzmc': '汉族',
          },
        },
      });

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

class _Unused implements Downloads {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

void main() {
  late Directory dir;
  late Directory accounts;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('portal');
    accounts = Directory.systemTemp.createTempSync('account');
  });
  tearDown(() {
    dir.deleteSync(recursive: true);
    accounts.deleteSync(recursive: true);
  });

  test('取一次就存在本机，之后只读本机', () async {
    final sessions = _Sessions();
    final portal =
        PortalRepository(sessions, _Unused(), JsonCache(dir), JsonCache(accounts),
            avatars: dir);

    await portal.account();
    final again = await portal.account();

    expect(sessions.asked, 1);
    expect(again.current.levelText, '硕士');
  });

  test('切过一次之后两个身份都标着层次；清校历不动账号记录', () async {
    final sessions = _Sessions();
    final portal =
        PortalRepository(sessions, _Unused(), JsonCache(dir), JsonCache(accounts),
            avatars: dir);
    await portal.account();

    sessions.current = '2022000000';
    await portal.clearCache();
    final after = await portal.refreshAccount();

    expect(after.currentCode, '2022000000');
    expect({for (final i in after.identities) i.category: i.levelText},
        {'学生': '硕士', '校友': '本科'});
  });

  test('只存身份与层次，出生日期、民族不落盘；退出就清掉', () async {
    final portal = PortalRepository(
        _Sessions(), _Unused(), JsonCache(dir), JsonCache(accounts),
        avatars: dir);
    await portal.account();

    final saved = File('${accounts.path}/account.json').readAsStringSync();
    expect(saved, isNot(contains('csrq')));
    expect(saved, isNot(contains('汉族')));

    await portal.forgetAccount();
    expect(File('${accounts.path}/account.json').existsSync(), isFalse);
  });
}
