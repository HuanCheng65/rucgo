import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/net/webvpn.dart';

/// 2026-12-01 内测：「我的预约」磁贴说需要登录，点进去数智人大网页里登着，登录页却
/// 一直说尚未登录。原生换不来会话时，让 WebView 替它走一遍入口。

final _casLogin = Uri.parse('https://cas.ruc.edu.cn/cas/login?service=x');

Response<dynamic> _ok(Uri url, Object? data, [int status = 200]) => Response(
    requestOptions: RequestOptions(path: url.toString()), statusCode: status, data: data);

/// 原生的 CAS 链总停在登录页；只认 WebView 带回来的票据换出的令牌。
class _Http implements RucHttp {
  final exchanged = <String>[];

  @override
  Future<(Uri, Response<dynamic>)> trace(Uri url,
      {Map<String, String> headers = const {},
      List<String>? hops,
      ResponseType? responseType,
      String? Function(Uri target)? closed}) async {
    final ticket = url.queryParameters['token'];
    if (ticket != null) {
      exchanged.add(ticket);
      return (url, _ok(url, {'status': true, 'data': {'token': 'TOKEN-$ticket'}}));
    }
    return (_casLogin, _ok(_casLogin, '<html>登录</html>'));
  }

  @override
  Future<Response<dynamic>> fetch(Uri url, RemoteSystem system,
      {Map<String, String> headers = const {}, List<String>? hops}) async {
    if (headers['Authorization'] == null) throw SessionExpired(system, url, url);
    return _ok(url, {'ok': headers['Authorization']});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

class _Store implements SessionStore {
  final harvested = <List<Uri>>[];

  @override
  Future<int> harvest(List<Uri> origins) async {
    harvested.add(origins);
    return 1;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

void main() {
  final system = libraryBookingSystem;

  test('原生换不来票据时，用 WebView 拦下的票据换令牌', () async {
    final walked = <Uri>[];
    Future<Uri?> walk(Uri entry,
        {bool Function(Uri page)? intercept, required bool Function(Uri page) atLogin}) async {
      walked.add(entry);
      final landing = Uri.parse('https://zwlib.ruc.edu.cn/spa-v?token=T1');
      expect(intercept!(landing), isTrue);
      expect(intercept(entry), isFalse);
      return landing;
    }

    final http = _Http();
    final sessions = SessionManager(store: _Store(), http: http, walkWeb: walk);
    final response = await sessions.get(system, system.probe);

    expect(response.data, {'ok': 'TOKEN-T1'});
    expect(walked, [SessionManager.webEntry(system)]);
    expect(http.exchanged, ['T1']);
  });

  test('WebView 也停在登录页，才说需要登录', () async {
    Future<Uri?> walk(Uri entry,
            {bool Function(Uri page)? intercept, required bool Function(Uri page) atLogin}) async =>
        null;
    final sessions = SessionManager(store: _Store(), http: _Http(), walkWeb: walk);
    await expectLater(sessions.get(system, system.probe), throwsA(isA<SessionExpired>()));
  });

  test('登录页正停在登录表单上时不开无头 WebView', () async {
    var walks = 0;
    Future<Uri?> walk(Uri entry,
        {bool Function(Uri page)? intercept, required bool Function(Uri page) atLogin}) async {
      walks++;
      return null;
    }

    final sessions = SessionManager(store: _Store(), http: _Http(), walkWeb: walk)
      ..loginFormOpen = true;
    await expectLater(sessions.get(system, system.probe), throwsA(isA<SessionExpired>()));
    expect(walks, 0);
  });

  test('后台不开 WebView', () async {
    var walks = 0;
    Future<Uri?> walk(Uri entry,
        {bool Function(Uri page)? intercept, required bool Function(Uri page) atLogin}) async {
      walks++;
      return null;
    }

    final sessions =
        SessionManager(store: _Store(), http: _Http(), walkWeb: walk, webView: false);
    await expectLater(sessions.get(system, system.probe), throwsA(isA<SessionExpired>()));
    expect(walks, 0);
  });

  test('网关登不上时让 WebView 去登网关，再把网关的 Cookie 搬过来', () async {
    var gateOpen = false;
    final store = _Store();
    Future<Uri?> walk(Uri entry,
        {bool Function(Uri page)? intercept, required bool Function(Uri page) atLogin}) async {
      expect(entry, WebVpn.signIn);
      expect(intercept, isNull);
      gateOpen = true;
      return Uri.parse('https://${WebVpn.host}/admin/index');
    }

    final http = _GatedHttp(() => gateOpen);
    final sessions = SessionManager(store: store, http: http, walkWeb: walk);
    final response = await sessions.get(portalSystem, portalSystem.probe);

    expect(response.statusCode, 200);
    expect(store.harvested.last, [Uri.parse('https://${WebVpn.host}/')]);
  });

  test('同时失败的几个请求只让 WebView 走一趟', () async {
    var walks = 0;
    Future<Uri?> walk(Uri entry,
        {bool Function(Uri page)? intercept, required bool Function(Uri page) atLogin}) async {
      walks++;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return Uri.parse('https://zwlib.ruc.edu.cn/spa-v?token=T$walks');
    }

    final sessions = SessionManager(store: _Store(), http: _Http(), walkWeb: walk);
    await Future.wait([for (var i = 0; i < 3; i++) sessions.get(system, system.probe)]);
    expect(walks, 1);
  });
}

/// 网关没登上之前，任何请求都抛网关的 [SessionExpired]。
class _GatedHttp implements RucHttp {
  _GatedHttp(this.open);
  final bool Function() open;

  @override
  Future<Response<dynamic>> fetch(Uri url, RemoteSystem system,
      {Map<String, String> headers = const {}, List<String>? hops}) async {
    if (!open()) throw SessionExpired(webvpnSystem, WebVpn.signIn, _casLogin);
    return _ok(url, {'ok': true});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}
