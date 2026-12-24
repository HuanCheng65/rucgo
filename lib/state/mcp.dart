/// 用户接进来的 MCP 服务：设置里的清单、连接与工具清单的缓存。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/mcp/mcp.dart';
import '../agent/tool.dart';
import '../agent/tools/external_tool.dart';
import 'assistant.dart' show secretStoreProvider;

/// 安全存储里的键：整张清单一个键存 JSON。地址里可能带 Key、令牌是凭据，都不放普通设置。
abstract final class McpKeys {
  static const servers = 'mcp.servers';
}

final mcpConnectorProvider = Provider<McpConnector>((ref) => connectMcp, name: 'mcpConnector');

final mcpServersProvider =
    AsyncNotifierProvider<McpServersNotifier, List<McpServer>>(McpServersNotifier.new, name: 'mcpServers');

class McpServersNotifier extends AsyncNotifier<List<McpServer>> {
  @override
  Future<List<McpServer>> build() async {
    final text = await ref.watch(secretStoreProvider).read(McpKeys.servers);
    if (text == null || text.isEmpty) return const [];
    return [for (final s in jsonDecode(text) as List<dynamic>) McpServer.fromJson(s as Map<String, dynamic>)];
  }

  /// 此刻的清单，还没读出来时为空。
  List<McpServer> get current => state.value ?? const [];

  /// 新加或改一个（按 id 认）。
  Future<void> put(McpServer server) async {
    final list = [...await future];
    final i = list.indexWhere((s) => s.id == server.id);
    if (i < 0) {
      list.add(server);
    } else {
      list[i] = server;
    }
    await _save(list);
  }

  Future<void> remove(String id) async {
    await _save([for (final s in await future) if (s.id != id) s]);
    ref.read(mcpHubProvider).forget(id);
  }

  Future<void> _save(List<McpServer> list) async {
    await ref.read(secretStoreProvider).write(McpKeys.servers, jsonEncode([for (final s in list) s.toJson()]));
    state = AsyncData(list);
  }
}

/// 任务对话里的外部服务：只有声明了只读的工具，其余的每次都要用户在卡片上确认，后台没有人按。
/// [names] 是有这种工具的服务。读不出清单、连不上的都当作没有，不耽误任务。
Future<({List<AgentTool> tools, List<String> names})> taskServices(Future<List<McpServer>> Function() servers, McpHub Function() hub) async {
  try {
    final on = [for (final s in await servers()) if (s.enabled) s];
    if (on.isEmpty) return (tools: const <AgentTool>[], names: const <String>[]);
    final tools = await hub().agentTools(on, readOnly: true);
    final names = {for (final t in tools) if (t is ExternalReadTool) t.server.name};
    return (tools: tools, names: [...names]);
  } on Object {
    return (tools: const <AgentTool>[], names: const <String>[]);
  }
}

final mcpHubProvider = Provider<McpHub>((ref) {
  final hub = McpHub(ref.watch(mcpConnectorProvider));
  ref.onDispose(hub.dispose);
  return hub;
}, name: 'mcpHub');

/// 连着的服务与它们的工具清单。
///
/// 工具清单取一次就留着，直到用户在设置里改了这个服务或按了刷新：工具定义排在每次
/// 请求的最前面，清单一变，模型服务的前缀缓存就失效。
class McpHub {
  McpHub(this._connect);

  final McpConnector _connect;
  final _sessions = <String, (String, Future<McpSession>)>{};
  final _tools = <String, (String, List<McpToolInfo>)>{};

  /// 连接用的那几项变了就重连：地址、令牌。
  static String _sign(McpServer s) => '${s.url}\n${s.token ?? ''}';

  Future<McpSession> _session(McpServer server) {
    final sign = _sign(server);
    final existing = _sessions[server.id];
    if (existing != null && existing.$1 == sign) return existing.$2;
    if (existing != null) unawaited(existing.$2.then((s) => s.close()).catchError((_) {}));
    final next = _connect(server);
    _sessions[server.id] = (sign, next);
    // 连不上的不留着，下次再连。
    next.then<void>((_) {}, onError: (Object _) {
      if (_sessions[server.id]?.$2 == next) _sessions.remove(server.id);
    });
    return next;
  }

  /// 已经取到的工具清单，没取过为空。
  List<McpToolInfo>? cached(McpServer server) => switch (_tools[server.id]) {
        (final sign, final tools) when sign == _sign(server) => tools,
        _ => null,
      };

  /// 这个服务的工具。[refresh] 为真时重新连接、重新取（设置里的测试连接）。
  Future<List<McpToolInfo>> tools(McpServer server, {bool refresh = false}) async {
    if (!refresh) {
      if (cached(server) case final tools?) return tools;
    }
    if (refresh) _drop(server.id);
    final tools = await (await _session(server)).tools();
    _tools[server.id] = (_sign(server), tools);
    return tools;
  }

  /// 调一个工具。连接断了（服务重启、会话过期）重连一次再调。
  Future<McpResult> call(McpServer server, String tool, Map<String, Object?> arguments) async {
    try {
      return await (await _session(server)).call(tool, arguments);
    } on McpFailure {
      rethrow;
    } on Object catch (error) {
      _drop(server.id);
      try {
        return await (await _session(server)).call(tool, arguments);
      } on McpFailure {
        rethrow;
      } on Object {
        throw McpFailure('调用出错：$error');
      }
    }
  }

  /// 一问开始时给模型的外部工具：开着的服务各自开着的工具，按服务在清单里的先后。
  /// 没取过清单的现取，最多等 [wait]；取不到的这一问就没有它的工具。[readOnly] 为真时只给
  /// 声明了只读的。
  Future<List<AgentTool>> agentTools(List<McpServer> servers, {bool readOnly = false, Duration wait = const Duration(seconds: 8)}) async {
    final on = [for (final s in servers) if (s.enabled) s];
    final lists = await Future.wait([
      for (final s in on)
        tools(s).timeout(wait).then<List<McpToolInfo>?>((t) => t).catchError((Object _) => null),
    ]);
    return [
      for (final (i, s) in on.indexed)
        if (lists[i] case final list?) ...externalTools(s, readOnly ? [for (final t in list) if (t.readOnly) t] : list, call),
    ];
  }

  void _drop(String id) {
    final s = _sessions.remove(id);
    if (s != null) unawaited(s.$2.then((x) => x.close()).catchError((_) {}));
  }

  void forget(String id) {
    _drop(id);
    _tools.remove(id);
  }

  /// 断开所有已建立的连接，但保留缓存的工具清单（下次调工具时按需重连），供应用退
  /// 到后台时释放长连接与底层 socket。
  void disconnectAll() {
    for (final id in [..._sessions.keys]) {
      _drop(id);
    }
  }

  void dispose() => disconnectAll();
}
