/// 用户自己接进来的 MCP 服务：只接远程的（Streamable HTTP），手机上起不了本地进程。
///
/// 这一层只管连接与收发，与 mcp_dart 打交道的只有 [connectMcp]。工具怎么交给模型、
/// 结果怎么交回去见 `tools/external_tool.dart`。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:mcp_dart/mcp_dart.dart' as mcp;

/// 设置里记下的一个服务。
class McpServer {
  const McpServer({
    required this.id,
    required this.name,
    required this.url,
    required this.prefix,
    this.token,
    this.enabled = true,
    this.off = const {},
  });

  factory McpServer.fromJson(Map<String, dynamic> json) => McpServer(
        id: json['id'] as String,
        name: json['name'] as String,
        url: json['url'] as String,
        prefix: json['prefix'] as String,
        token: json['token'] as String?,
        enabled: json['enabled'] as bool? ?? true,
        off: {for (final t in json['off'] as List<dynamic>? ?? const []) t as String},
      );

  final String id;

  /// 用户起的名字，界面与工具说明里用。
  final String name;
  final String url;

  /// 工具名的前缀（`amap_`）：建服务时按地址定下，之后不变，免得模型看到的工具名变来变去。
  final String prefix;

  /// 要放进 Authorization 头的令牌（不带 Bearer）。地址里自带 Key 的服务不用填。
  final String? token;
  final bool enabled;

  /// 用户关掉的工具（服务给的原名）。
  final Set<String> off;

  McpServer copyWith({String? name, String? url, String? token, bool? enabled, Set<String>? off}) => McpServer(
        id: id,
        name: name ?? this.name,
        url: url ?? this.url,
        prefix: prefix,
        token: token ?? this.token,
        enabled: enabled ?? this.enabled,
        off: off ?? this.off,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'prefix': prefix,
        'token': ?token,
        'enabled': enabled,
        'off': off.toList()..sort(),
      };

  /// 由地址定一个前缀：取主机名里像名字的那一段（mcp.amap.com → amap），只留字母数字，
  /// 与 [taken] 重了就加数字。
  static String prefixFor(String url, Set<String> taken) {
    final host = Uri.tryParse(url)?.host ?? '';
    final parts = [
      for (final p in host.split('.'))
        if (!const {'www', 'mcp', 'api', 'com', 'cn', 'net', 'org', 'io', 'dev', 'app', 'ai', 'edu'}.contains(p)) p,
    ];
    var base = (parts.isEmpty ? 'mcp' : parts.last).toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
    if (base.isEmpty || !RegExp('^[a-z]').hasMatch(base)) base = 'mcp$base';
    if (base.length > 16) base = base.substring(0, 16);
    var name = base;
    for (var n = 2; taken.contains(name); n++) {
      name = '$base$n';
    }
    return name;
  }
}

/// 服务给的一个工具。
class McpToolInfo {
  const McpToolInfo({
    required this.name,
    required this.description,
    required this.schema,
    this.title,
    this.readOnly = false,
    this.output,
  });

  final String name;
  final String? title;
  final String description;

  /// 参数的 JSON Schema，原样交给模型。
  final Map<String, Object?> schema;

  /// 服务声明了只读（readOnlyHint）。没声明的一律当作会改东西、撤不回。
  final bool readOnly;

  /// 结构化结果的 JSON Schema（outputSchema）。给了的，find_tools 交出它的 TypeScript 写法。
  final Map<String, Object?>? output;
}

/// 一次调用的结果，拆成几种 App 认得的块。
class McpResult {
  const McpResult(this.pieces, {this.isError = false, this.structured});

  final List<McpPiece> pieces;

  /// 结构化结果（structuredContent），声明了 outputSchema 的工具才有。
  final Object? structured;

  /// 服务说这次调用出错了（内容里是错误原话）。
  final bool isError;
}

sealed class McpPiece {
  const McpPiece();
}

class McpText extends McpPiece {
  const McpText(this.text);
  final String text;
}

class McpImage extends McpPiece {
  const McpImage(this.bytes, this.mimeType);
  final Uint8List bytes;
  final String mimeType;
}

/// 指向一个网页或资源的链接。
class McpLink extends McpPiece {
  const McpLink(this.uri, this.name);
  final Uri uri;
  final String name;
}

/// 连上的一个服务。
abstract interface class McpSession {
  Future<List<McpToolInfo>> tools();
  Future<McpResult> call(String tool, Map<String, Object?> arguments);
  Future<void> close();
}

/// 人填的服务地址没写协议的，补上 https://。
String tidyMcpUrl(String text) {
  final url = text.trim();
  return url.isEmpty || url.contains('://') ? url : 'https://$url';
}

/// 连接一个服务。测试里换成假的。
typedef McpConnector = Future<McpSession> Function(McpServer server);

/// 连不上、服务拒绝：[message] 写给用户与模型看。
class McpFailure implements Exception {
  const McpFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 用 mcp_dart 连一个远程服务。
Future<McpSession> connectMcp(McpServer server) async {
  final url = Uri.tryParse(server.url);
  if (url == null || !(url.scheme == 'https' || url.scheme == 'http') || url.host.isEmpty) {
    throw const McpFailure('地址要以 https:// 开头');
  }
  final transport = mcp.StreamableHttpClientTransport(
    url,
    opts: mcp.StreamableHttpClientTransportOptions(
      requestInit: {
        if (server.token case final String t when t.isNotEmpty) 'headers': {'Authorization': 'Bearer $t'},
      },
    ),
  );
  final client = mcp.McpClient(const mcp.Implementation(name: 'RUCGo', version: '1'));
  try {
    await client.connect(transport).timeout(const Duration(seconds: 15));
  } on TimeoutException {
    unawaited(client.close().catchError((_) {}));
    throw const McpFailure('连接超时');
  } on mcp.UnauthorizedError {
    unawaited(client.close().catchError((_) {}));
    throw const McpFailure('服务要求登录授权：请填写令牌，或换用地址里带 Key 的接入方式');
  } on Object catch (error) {
    unawaited(client.close().catchError((_) {}));
    // 没连上的原话是几行套接字信息，对人没有用；服务自己的回话照样写出来。
    final text = '$error';
    throw McpFailure(
        text.contains('SocketException') || text.contains('ClientException') ? '无法连接，请检查地址与网络' : '连不上：$text');
  }
  return _Session(client);
}

class _Session implements McpSession {
  _Session(this._client);

  final mcp.McpClient _client;

  @override
  Future<List<McpToolInfo>> tools() async {
    final found = <McpToolInfo>[];
    String? cursor;
    // 最多翻 5 页：工具多到这个份上，模型也挑不过来。
    for (var page = 0; page < 5; page++) {
      final result = await _client
          .listTools(params: cursor == null ? null : mcp.ListToolsRequest(cursor: cursor))
          .timeout(const Duration(seconds: 15));
      for (final tool in result.tools) {
        final json = tool.toJson();
        found.add(McpToolInfo(
          name: tool.name,
          title: tool.title ?? tool.annotations?.title,
          description: tool.description ?? '',
          schema: (json['inputSchema'] as Map?)?.cast<String, Object?>() ?? const {'type': 'object'},
          readOnly: tool.annotations?.readOnlyHint ?? false,
          output: (json['outputSchema'] as Map?)?.cast<String, Object?>(),
        ));
      }
      cursor = result.nextCursor;
      if (cursor == null) break;
    }
    return found;
  }

  @override
  Future<McpResult> call(String tool, Map<String, Object?> arguments) async {
    final result = await _client
        .callTool(mcp.CallToolRequest(name: tool, arguments: arguments.cast<String, dynamic>()))
        .timeout(const Duration(seconds: 60));
    final pieces = <McpPiece>[];
    for (final c in result.content) {
      switch (c) {
        case mcp.TextContent(:final text):
          pieces.add(McpText(text));
        case mcp.ImageContent(:final data, :final mimeType):
          try {
            pieces.add(McpImage(base64Decode(data), mimeType));
          } on FormatException {
            pieces.add(const McpText('（一张图片，数据读不出来）'));
          }
        case mcp.ResourceLink(:final uri, :final name, :final title):
          if (Uri.tryParse(uri) case final u?) pieces.add(McpLink(u, title ?? name));
        case mcp.EmbeddedResource(:final resource):
          if (resource case mcp.TextResourceContents(:final text)) pieces.add(McpText(text));
        default:
          break;
      }
    }
    return McpResult(pieces, isError: result.isError, structured: result.structuredContent);
  }

  @override
  Future<void> close() => _client.close();
}
