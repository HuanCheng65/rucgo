import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/credentials.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/net/http_client.dart';

/// 2026-11-29 模拟器：本科教务的凭据十二小时后过期，过期的那个仍留在 WebView 的
/// 本地存储里。数智人大还登着，空闲教室磁贴却说「需要登录」。

/// 只认 `FRESH`：拿 `STALE` 来的请求按教务的样子回未认证。
class _Http implements RucHttp {
  @override
  Future<Response<dynamic>> postJson(Uri url, Object body, RemoteSystem system,
      {Map<String, String> headers = const {}}) async {
    if (headers['token'] != 'FRESH') throw SessionExpired(system, url, url);
    return Response(
        requestOptions: RequestOptions(path: url.toString()),
        statusCode: 200,
        data: {'errorCode': 'success'});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

class _Store implements SessionStore {
  @override
  Future<int> harvest(List<Uri> origins) async => 0;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

void main() {
  test('服务端拒掉的本地存储凭据，重读时要等页面换来新的，不能原样再用', () async {
    final asked = <String?>[];
    // 本地存储里一直躺着过期的那个；只有调用方说明它已被拒，才等得到页面写进
    // 新的。
    Future<StorageRead> read(Uri origin, String key,
        {required bool Function(Uri page) atLogin, String? rejected}) async {
      asked.add(rejected);
      return StorageRead.found(rejected == 'STALE' ? 'FRESH' : 'STALE');
    }

    final sessions =
        SessionManager(store: _Store(), http: _Http(), readStorage: read);

    final response = await sessions.post(
        undergraduateSystem, undergraduateSystem.probe, const {});

    expect(response.statusCode, 200);
    expect(asked, [null, 'STALE']);
  });
}
