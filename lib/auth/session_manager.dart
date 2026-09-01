import 'dart:io' as io;

import 'package:dio/dio.dart';

import '../net/http_client.dart';
import 'credentials.dart';
import 'session_store.dart';
import 'topology.dart';

/// 取数的唯一入口。
///
/// 凭据从哪里来、以什么方式随请求发出、模块要不要先初始化，对调用方一律不可见。
/// 上层只管说「我要这个系统的这个接口」，剩下的在这里解决。唯一无法隐藏的是
/// 用户重新登录——凭据真的失效时抛出 [SessionExpired]，由界面层唤起登录。
class SessionManager {
  SessionManager({required this.store, required this.http});

  final SessionStore store;
  final RucHttp http;

  /// 已解析出的凭据请求头，按系统缓存。凭据失效时清掉，下次重新读取。
  final _headers = <SystemId, Map<String, String>>{};

  /// 已预置过 Cookie 的系统。
  final _seeded = <SystemId>{};

  Future<Response<dynamic>> get(
    RemoteSystem system,
    Uri url, {
    List<String>? hops,
  }) async {
    await _seed(system);
    try {
      return await http.fetch(url, system,
          headers: await _headersFor(system), hops: hops);
    } on SessionExpired {
      // 缓存的凭据头可能已经过期，丢掉它，让下次重新从 WebView 取。
      _headers.remove(system.id);
      rethrow;
    }
  }

  /// 探测该系统的会话是否可用。
  Future<Response<dynamic>> probe(RemoteSystem system, {List<String>? hops}) =>
      get(system, system.probe, hops: hops);

  /// 单独走一遍模块初始化地址。
  ///
  /// 正常取数不需要它——[get] 会在需要时自行重放。这里单独暴露只为调试：把初始化
  /// 与取数拆成两次显式操作，才能区分「初始化没走通」和「初始化走通了但接口另有
  /// 原因失败」。
  Future<(Uri, Response<dynamic>)> traceBootstrap(RemoteSystem system,
          {List<String>? hops}) =>
      http.trace(system.bootstrap!, hops: hops);

  /// 报告某个系统凭据的形状，用于排查取回来的值本身是否正确。
  ///
  /// 只给长度与首字符编码，不给内容。首字符编码是关键：若为 34（双引号），说明
  /// 从 WebView 取值时连 JSON 的引号一起带回来了，发出去的凭据就是错的。
  Future<String> describeCredential(RemoteSystem system) async {
    final transport = system.credential;
    if (transport is! StorageTokenTransport) return 'Cookie';

    final raw = await readWebStorage(transport.origin, transport.storageKey);
    if (raw == null) return '未取到 ${transport.storageKey}';
    return '${transport.storageKey} 长度 ${raw.length}，'
        '首字符编码 ${raw.codeUnitAt(0)}，'
        '形如 JWT ${raw.startsWith('eyJ')}';
  }

  /// 丢弃全部登录态与缓存的凭据。
  Future<void> clear() async {
    _headers.clear();
    _seeded.clear();
    await store.clear();
  }

  Future<void> _seed(RemoteSystem system) async {
    if (system.seedCookies.isEmpty || !_seeded.add(system.id)) return;
    await store.jar.saveFromResponse(
      Uri.parse('${system.probe.origin}/'),
      [
        for (final entry in system.seedCookies.entries)
          io.Cookie(entry.key, entry.value),
      ],
    );
  }

  Future<Map<String, String>> _headersFor(RemoteSystem system) async {
    final cached = _headers[system.id];
    if (cached != null) return cached;

    final transport = system.credential;
    switch (transport) {
      case CookieTransport():
        return const {};
      case StorageTokenTransport():
        final token =
            await readWebStorage(transport.origin, transport.storageKey);
        if (token == null || token.isEmpty) {
          // 取不到凭据与凭据过期是同一回事：都要用户重新登录。这里不返回空头
          // 硬发一个注定失败的请求，那只会把原因藏起来。
          throw SessionExpired(system, system.probe, transport.origin);
        }

        // 凭据与会话是绑定的，必须成对搬运。
        //
        // 实测：JWT 载荷里的 `sid` 与同一个浏览器上下文里的 `SESSION` Cookie
        // 完全相同。只搬 JWT 不搬 Cookie，等于把一套凭据的一半配上另一套的另
        // 一半，服务端仍判定为没有凭据（`security.httpstatu.401.1006`）。
        await store.harvest([transport.origin]);

        final headers = {
          transport.headerName: token,
          ...transport.extraHeaders,
        };
        _headers[system.id] = headers;
        return headers;
    }
  }
}
