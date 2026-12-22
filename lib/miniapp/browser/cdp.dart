/// 连上 App 自己的 WebView 的 DevTools（Chrome DevTools Protocol）。
///
/// 打开 `WebView.setWebContentsDebuggingEnabled(true)` 后，系统 WebView 在本进程里开一个
/// 抽象命名空间的本地套接字 `webview_devtools_remote_<pid>`，只许同一个 uid 连：别的 App
/// 连不上，也不用开网络端口。上面跑的是和 Chrome 一样的 HTTP（`/json/list`）与 WebSocket。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 一个能调试的页面。
class CdpTarget {
  const CdpTarget({required this.id, required this.type, required this.title, required this.url});

  factory CdpTarget.fromJson(Map<String, dynamic> j) => CdpTarget(
        id: j['id'] as String,
        type: j['type'] as String? ?? '',
        title: j['title'] as String? ?? '',
        url: j['url'] as String? ?? '',
      );

  final String id;
  final String type;
  final String title;
  final String url;

  @override
  String toString() => '$type $id $url';
}

/// 页面那边回了错误（方法名不对、参数不对、页面上出错）。
class CdpError implements Exception {
  const CdpError(this.method, this.message);

  final String method;
  final String message;

  @override
  String toString() => '$method：$message';
}

/// 页面发来的一个事件（`Network.responseReceived` 之类）。
class CdpEvent {
  const CdpEvent(this.method, this.params);

  final String method;
  final Map<String, dynamic> params;
}

/// 本进程 WebView 的 DevTools 入口。
class Cdp {
  Cdp(this.address);

  /// 本进程的那一个。
  factory Cdp.self() => Cdp(InternetAddress('@webview_devtools_remote_$pid', type: InternetAddressType.unix));

  final InternetAddress address;

  HttpClient _client() =>
      HttpClient()..connectionFactory = (uri, proxyHost, proxyPort) => Socket.startConnect(address, 0);

  /// 现在有哪些页面。调试没打开、或还没有 WebView 时套接字不存在，抛 [SocketException]。
  Future<List<CdpTarget>> targets() async {
    final client = _client();
    try {
      final response = await (await client.getUrl(Uri.parse('http://localhost/json/list'))).close();
      final body = await response.transform(utf8.decoder).join();
      return [for (final t in (jsonDecode(body) as List).cast<Map<String, dynamic>>()) CdpTarget.fromJson(t)];
    } finally {
      client.close();
    }
  }

  /// 连上一个页面。
  Future<CdpSession> attach(CdpTarget target) async {
    final client = _client();
    // 交给 CdpSession，由它的 close 关。
    // ignore: close_sinks
    final socket = await WebSocket.connect('ws://localhost/devtools/page/${target.id}', customClient: client);
    return CdpSession._(socket, client);
  }
}

/// 连着一个页面：发命令、收事件。测试里换成假的。
abstract interface class CdpConnection {
  Stream<CdpEvent> get events;
  bool get closed;
  Future<Map<String, dynamic>> send(String method, [Map<String, Object?> params]);
  Future<void> close();
}

/// 经本地套接字连着的那一个。
class CdpSession implements CdpConnection {
  CdpSession._(this._socket, this._client) {
    _socket.listen(_onMessage, onDone: _onDone, onError: (Object _) => _onDone());
  }

  final WebSocket _socket;
  final HttpClient _client;
  final _pending = <int, (String, Completer<Map<String, dynamic>>)>{};
  final _events = StreamController<CdpEvent>.broadcast();
  var _next = 0;
  var _closed = false;

  @override
  Stream<CdpEvent> get events => _events.stream;

  @override
  bool get closed => _closed;

  /// 发一条命令，等它的结果。
  @override
  Future<Map<String, dynamic>> send(String method, [Map<String, Object?> params = const {}]) {
    if (_closed) return Future.error(CdpError(method, '连接已断开'));
    final id = ++_next;
    final done = Completer<Map<String, dynamic>>();
    _pending[id] = (method, done);
    _socket.add(jsonEncode({'id': id, 'method': method, 'params': params}));
    return done.future;
  }

  void _onMessage(Object? data) {
    if (data is! String) return;
    final message = jsonDecode(data) as Map<String, dynamic>;
    if (message['id'] case final int id) {
      final (method, done) = _pending.remove(id) ?? (null, null);
      if (done == null) return;
      if (message['error'] case final Map<String, dynamic> error) {
        done.completeError(CdpError(method!, error['message'] as String? ?? '$error'));
      } else {
        done.complete(message['result'] as Map<String, dynamic>? ?? const {});
      }
    } else if (message['method'] case final String method) {
      _events.add(CdpEvent(method, message['params'] as Map<String, dynamic>? ?? const {}));
    }
  }

  void _onDone() {
    if (_closed) return;
    _closed = true;
    for (final (method, done) in _pending.values) {
      done.completeError(CdpError(method, '连接已断开'));
    }
    _pending.clear();
    _events.close();
    _client.close();
  }

  @override
  Future<void> close() async {
    await _socket.close();
    _onDone();
  }
}
