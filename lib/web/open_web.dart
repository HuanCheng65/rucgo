import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../agent/campus/session.dart' show CampusResponse, CampusSession;
import '../net/traffic.dart';
import 'engine.dart' show webAddress;

/// 不能读的地址：不是公开网页，或要用读学校网站的那一路。
class WebPageRefused implements Exception {
  const WebPageRefused(this.url, this.reason);

  final Uri url;
  final String reason;

  @override
  String toString() => '不读取 ${url.host}：$reason';
}

/// 读校外的公开网页和文件。
///
/// 网址来自搜索结果和网页，不可信，所以：
/// - 不带也不留任何 Cookie；学校网站不走这里。
/// - 只连公开的地址，手机和所在网络内部的不连。连的就是查过的那个地址，中间域名改指别处
///   也没用。
/// - 每次跳转都重新核对。
class OpenWeb {
  OpenWeb({required this.userAgent, this._lookup = InternetAddress.lookup, this._public = isPublicAddress, this._trust});

  final Future<String?> Function() userAgent;
  final Future<List<InternetAddress>> Function(String host) _lookup;
  final bool Function(InternetAddress address) _public;
  final SecurityContext? _trust;

  static const maxBytes = 50 * 1024 * 1024;
  static const maxHops = 5;
  static const _connectTimeout = Duration(seconds: 10);
  static const _timeout = Duration(seconds: 30);

  /// 文件（论文 PDF 常有十几 MB）下载的时限。
  static const _downloadTimeout = Duration(minutes: 2);

  Future<CampusResponse> fetch(Uri url) async {
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = _connectTimeout
      ..userAgent = await userAgent()
      ..connectionFactory = _connect;
    try {
      final (landed, response) = await _follow(client, url).timeout(_timeout);
      final type = response.headers.value(HttpHeaders.contentTypeHeader) ?? '';
      final text = type.isEmpty || type.contains('html') || type.startsWith('text/');
      return CampusResponse(
        url: landed,
        status: response.statusCode,
        contentType: type,
        bytes: await _read(landed, response).timeout(text ? _timeout : _downloadTimeout),
      );
    } finally {
      client.close(force: true);
    }
  }

  /// 跟完跳转，返回最后的地址与还没读内容的回应。
  Future<(Uri, HttpClientResponse)> _follow(HttpClient client, Uri start) async {
    var url = start;
    for (var hop = 0; hop <= maxHops; hop++) {
      if (refusal(url) case final String reason) throw WebPageRefused(url, reason);
      final request = await client.getUrl(url.removeFragment());
      request
        ..followRedirects = false
        ..headers.set(HttpHeaders.acceptHeader, 'text/html,application/xhtml+xml,application/pdf;q=0.9,*/*;q=0.8')
        ..headers.set(HttpHeaders.acceptLanguageHeader, 'zh-CN,zh;q=0.9,en;q=0.8');
      final response = await request.close();
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (response.isRedirect && location != null) {
        await response.listen(null).cancel();
        url = url.resolve(location);
        continue;
      }
      return (url, response);
    }
    throw WebPageRefused(start, '跳转超过 $maxHops 次');
  }

  static Future<Uint8List> _read(Uri url, HttpClientResponse response) async {
    final out = BytesBuilder(copy: false);
    try {
      await for (final chunk in response) {
        out.add(chunk);
        if (out.length > maxBytes) throw WebPageRefused(url, '超过 ${maxBytes ~/ (1024 * 1024)} MB');
      }
    } finally {
      unawaited(trafficLog.add(TrafficUse.web, sent: 0, received: out.length));
    }
    return out.takeBytes();
  }

  Future<ConnectionTask<Socket>> _connect(Uri url, String? proxyHost, int? proxyPort) async {
    final found = await _lookup(url.host);
    final open = found.where(_public).toList();
    if (open.isEmpty) throw WebPageRefused(url, '这是手机或所在网络内部的地址');
    final task = await Socket.startConnect(open.first, url.port);
    if (url.scheme != 'https') return task;
    // 连的是地址，证书仍按域名核对。
    return ConnectionTask.fromSocket<Socket>(
      task.socket.then((socket) => SecureSocket.secure(socket, host: url.host, context: _trust)),
      task.cancel,
    );
  }

  /// 单看网址就知道不能读的原因，能读为空。域名指向哪里要到连接时才知道。
  static String? refusal(Uri url) {
    if (webAddress('$url') == null) return '只能读取 http 和 https 网页';
    if (url.userInfo.isNotEmpty) return '网址里带着用户名或密码';
    if (CampusSession.isCampus(url)) return '学校网站不从这里读';
    final address = InternetAddress.tryParse(url.host);
    if (address != null && !isPublicAddress(address)) return '这是手机或所在网络内部的地址';
    return null;
  }
}

/// [address] 是不是互联网上的公开地址。
///
/// `198.18.0.0/15` 按公开的算：手机上的代理软件常把所有域名都解析到这一段，再由它转发，
/// 拦掉的话开着代理就什么都读不了。
bool isPublicAddress(InternetAddress address) {
  final b = address.rawAddress;
  if (b.length == 4) return _publicV4(b);
  // IPv4 写成 IPv6 的两种形式：::ffff:a.b.c.d 与 64:ff9b::a.b.c.d。
  final mapped = b.take(10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
  final translated = b[0] == 0 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b && b.sublist(4, 12).every((x) => x == 0);
  if (mapped || translated) return _publicV4(b.sublist(12));
  // 现在分配出去的公开地址都在 2000::/3 里。
  return b[0] & 0xe0 == 0x20;
}

bool _publicV4(List<int> b) => switch ((b[0], b[1])) {
  (0 || 10 || 127, _) => false,
  (100, >= 64 && < 128) => false,
  (169, 254) || (192, 168) => false,
  (172, >= 16 && < 32) => false,
  (192, 0) => b[2] != 0,
  (>= 224, _) => false,
  _ => true,
};
