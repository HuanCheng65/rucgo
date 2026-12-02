import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/net/http_client.dart';

/// 2026-11-28 真机：切到校友身份后，图书馆预约换令牌回 HTTP 200、`status: false`、
/// 「用户(…)已被禁用」。
class _Http implements RucHttp {
  @override
  Future<(Uri, Response<dynamic>)> trace(Uri url,
      {Map<String, String> headers = const {}, List<String>? hops, ResponseType? responseType, String? Function(Uri target)? closed}) async {
    Response<dynamic> ok(Object? data) => Response(
        requestOptions: RequestOptions(path: url.toString()),
        statusCode: 200,
        data: data);
    if (url.path.endsWith('/sso/login')) {
      // 登录入口一路跳回来，地址上带着一次性票据。
      return (Uri.parse('https://${url.host}/spa/?token=ONCE'), ok(''));
    }
    return (
      url,
      ok({'status': false, 'code': 500, 'message': '用户(2022000000)已被禁用'})
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

class _Store implements SessionStore {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

void main() {
  test('换令牌时服务端说了不给的原因：账号被拒，不是程序出错', () async {
    final sessions = SessionManager(store: _Store(), http: _Http());

    await expectLater(
      sessions.get(libraryBookingSystem, libraryBookingSystem.probe),
      throwsA(isA<AccessDenied>()
          .having((e) => e.reason, 'reason', '用户(2022000000)已被禁用')),
    );
  });
}
