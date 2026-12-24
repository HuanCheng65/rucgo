/// Code Mode：模型写一段 JavaScript，在 QuickJS 里跑，代码里用 `await tools.名字(参数)` 调工具。
///
/// 工具还是那一份定义（名字、说明、参数），在代码里调与直接调走同一个 [ToolBox.run]：授权、
/// 排队、过程行都一样，交回代码的是工具发给模型的那份 JSON。只把代码 `return` 的值交回
/// 模型，中间结果留在代码里：一次查好几样、先筛再交，不占对话。
///
/// 不常用的工具（[ToolBox.deferred]）不进工具列表，模型用 `find_tools` 查到说明后在代码里调：
/// 工具列表在每次请求的最前面，中途增减会让前缀缓存全部失效。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../miniapp/engine.dart';
import 'chat.dart';
import 'skills.dart';

/// run_code 用的 JS 运行时，与迷你应用同一份。
Future<String> loadCodeRuntime() => rootBundle.loadString('assets/miniapp/runtime.js');

/// 运行代码的工具名与查工具的工具名。
const runCodeName = 'run_code';
const findToolsName = 'find_tools';

/// 一次运行最多跑多久（含其中的工具调用）。
const codeTimeout = Duration(seconds: 90);

/// 交回模型的结果最长多少字，超了截断并说明。
const codeResultLimit = 20000;

const runCodeSpec = ToolSpec(
  name: runCodeName,
  description: '''
运行一段 JavaScript 来调用工具。需要连续查询、筛选、统计或批量处理时使用；工具列表中没有列出参数的工具也在这里调用。只需调用一次工具列表中的工具时，直接调用。
- code 是 async 函数的函数体。用 await tools.工具名(参数) 调用工具，得到它返回的 JSON；出错时抛出异常。用 return 返回回答需要的部分。
- 不清楚结果的字段时，先返回原始结果查看，不要猜测字段名。
- 工作区文件用 await tools.read({path}) 和 await tools.write({path, content}) 读写。没有网络。
- 办理类工具在代码中同样受用户的授权设置限制。''',
  parameters: {
    'type': 'object',
    'properties': {
      'title': {'type': 'string', 'description': '这段代码的用途，一句话，会显示给用户，如「统计本月电费」'},
      'code': {'type': 'string', 'description': 'async 函数体，用 return 返回结果'},
    },
    'required': ['title', 'code'],
  },
);

/// 说明写死，不列出有哪些工具：接入外部服务、装删应用都不改请求前缀。有哪些写在系统提示的
/// tools 一段。
const findToolsSpec = ToolSpec(
  name: findToolsName,
  description: '''
查询没有列出参数的工具，返回名称、说明、参数和返回结构；有对应 skill 时一并返回全文。
- query：工具名，或要做的事的关键词；不传时列出全部名称。''',
  parameters: {
    'type': 'object',
    'properties': {
      'query': {'type': 'string', 'description': '工具名或关键词，用空格分开'},
    },
  },
);

/// 代码跑完的结果。
class CodeOutcome {
  const CodeOutcome({this.value, this.error, this.logs = const []});

  /// return 的值（已是 JSON 能表示的样子）。
  final Object? value;

  /// 代码抛出的异常、语法错误或超时。
  final String? error;
  final List<String> logs;
}

/// 跑一段代码。[callTool] 执行其中的一次 `tools.名字(参数)`：返回交给代码的值，失败时抛出
/// [CapabilityError]（代码里收到的异常 message 就是它的说明）。
Future<CodeOutcome> runCode({
  required String runtime,
  required String code,
  required Future<Object?> Function(String name, Object? input) callTool,
  Future<void>? cancelled,
  Duration timeout = codeTimeout,
}) async {
  final done = Completer<CodeOutcome>();
  final logs = <String>[];
  void finish(CodeOutcome o) {
    if (!done.isCompleted) done.complete(o);
  }

  Future<Object?> handle(String name, Object? args) async {
    final a = args is Map ? args : const {};
    switch (name) {
      case 'tool':
        final tool = a['name'];
        if (tool is! String) throw const CapabilityError(CapabilityError.invalid, '工具名不对');
        return callTool(tool, a['input']);
      case 'code.done':
        finish(CodeOutcome(value: a['value'], error: a['error'] as String?, logs: logs));
        return null;
      default:
        throw const CapabilityError(CapabilityError.notAvailable, '代码里只能用 tools.工具名(参数) 调用工具');
    }
  }

  MiniAppHost? host;
  try {
    host = await MiniAppHost.start(
      runtime: runtime,
      bundle: wrapCode(code),
      capabilities: handle,
      onLog: (level, text) {
        if (level == 'error') {
          finish(CodeOutcome(error: _clean(text), logs: logs));
        } else if (logs.length < 50) {
          logs.add(level == 'log' ? text : '[$level] $text');
        }
      },
      mount: false,
    );
    if (host.error case final String e) finish(CodeOutcome(error: _clean(e), logs: logs));
    unawaited(cancelled?.then((_) => finish(CodeOutcome(error: '用户停下了这一问', logs: logs))));
    return await done.future.timeout(
      timeout,
      onTimeout: () => CodeOutcome(error: '代码跑了 ${timeout.inSeconds} 秒还没有结束，已停下', logs: logs),
    );
  } finally {
    host?.dispose();
  }
}

/// 把模型写的函数体包成一段能跑的代码：tools 是按名字转给宿主的代理，结束时把 return 的值
/// 或异常交回去。
String wrapCode(String body) => '''
(async function () {
  const tools = new Proxy({}, {
    get(_, name) {
      if (typeof name !== 'string' || name === 'then') return undefined;
      return (input) => rucgo.call('tool', { name, input: input === undefined ? {} : input });
    },
  });
$body
})().then(
  (value) => rucgo.call('code.done', { value: value === undefined ? null : value }),
  (e) => rucgo.call('code.done', { error: String((e && e.message) || e) }),
);
''';

/// 引擎的报错带着包装用的文件名与行号，对模型没用。
String _clean(String text) => text.replaceAll(RegExp(r'\s+at .*app\.js.*', multiLine: true), '').trim();

/// 交回模型的那份：return 的值、日志、出错原因、被拦下的几步。超过 [limit] 字截断；为空
/// 时不截断（对话有工作区，太长的整份存进去，见 `ToolBox.run`）。
String codeResult(CodeOutcome o, {List<String> blocked = const [], int? limit = codeResultLimit}) {
  final map = <String, Object?>{
    if (o.error == null) 'result': o.value,
    'error': ?o.error,
    if (o.logs.isNotEmpty) 'logs': o.logs,
    if (blocked.isNotEmpty) 'not_done': blocked,
  };
  var text = encodeToolResult(map);
  if (limit != null && text.length > limit) {
    text = encodeToolResult({
      'note': '结果共 ${text.length} 字，只返回前 $limit 字。用 return 返回回答需要的部分。',
      'head': text.substring(0, limit),
    });
  }
  return text;
}

/// 一个工具给模型看的样子：find_tools 的结果与上一步结果里附的（见 `AgentTool.leadsTo`）都是它。
Map<String, Object?> toolCard(ToolSpec t) =>
    {'name': t.name, 'description': t.description, 'parameters': t.parameters, 'returns': ?t.returns};

/// 怎么调用不在工具列表里的工具。
const callInCode = '在 run_code 中用 await tools.名字(参数) 调用。';

/// find_tools 的结果。[query] 里写了工具名的只给那几个；否则按关键词在 [tools]（名字、说明）里
/// 找，最多 [limit] 个。写了名字的、排在最前的那个有对应 skill 时附上全文。
Object findTools(List<ToolSpec> tools, String? query, {int limit = 8, List<Skill> skills = builtinSkills}) {
  final words = (query ?? '').toLowerCase().split(RegExp(r'[\s,，、]+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) {
    return {
      'tools': [for (final t in tools) t.name],
      'next': '用工具名再查一次，取得参数后在 run_code 中调用。',
    };
  }
  int score(ToolSpec t) {
    final hay = '${t.name} ${t.description}'.toLowerCase();
    var s = 0;
    for (final w in words) {
      if (t.name.toLowerCase().contains(w)) s += 3;
      if (hay.contains(w)) s += 1;
      // 中文关键词按字找：「空教室」能找到写着「空闲教室」的。
      if (w.runes.length > 1 && w.runes.every((r) => r > 0x2e80)) {
        s += w.runes.where((r) => hay.contains(String.fromCharCode(r))).length ~/ 2;
      }
    }
    return s;
  }

  final named = [for (final t in tools) if (words.contains(t.name.toLowerCase())) t];
  final ranked = [
    for (final t in tools)
      if (score(t) > 0) (t, score(t)),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  final found = named.isNotEmpty ? named : [for (final (t, _) in ranked.take(limit)) t];
  if (found.isEmpty) {
    return {
      'tools': const [],
      'all': [for (final t in tools) t.name],
      'next': '没有找到。换一个说法再查，或从 all 中选择名称查询。',
    };
  }
  final main = {for (final t in named.isEmpty ? found.take(1) : named) t.name};
  final guides = [for (final s in skills) if (s.tools.any(main.contains)) s.body.trim()];
  return {
    'tools': [for (final t in found) toolCard(t)],
    if (guides.isNotEmpty) 'guide': guides.join('\n\n'),
    'next': '$callInCode返回结构见 returns；没有 returns 时，先返回原始结果查看。',
  };
}

/// 参数里的 JSON 文本，读不出来时为空。
Map<String, Object?>? decodeArgs(String text) {
  try {
    final v = jsonDecode(text);
    return v is Map<String, Object?> ? v : null;
  } on FormatException {
    return null;
  }
}

/// JSON Schema 换成 TypeScript 写法（find_tools 的 returns 用），说明写成注释。太深、太长的
/// 部分写成 unknown。
String jsonSchemaToTs(Map<String, Object?> schema, {int depth = 0}) {
  if (depth > 5) return 'unknown';
  String of(Object? s) => s is Map ? jsonSchemaToTs(s.cast<String, Object?>(), depth: depth + 1) : 'unknown';
  final note = switch (schema['description']) {
    final String d when d.trim().isNotEmpty => ' /* ${d.trim().replaceAll('*/', '')} */',
    _ => '',
  };
  final String type;
  if (schema['enum'] case final List values) {
    type = values.map(jsonEncode).join(' | ');
  } else if (schema['anyOf'] ?? schema['oneOf'] case final List options) {
    type = options.map(of).join(' | ');
  } else {
    final kinds = switch (schema['type']) {
      final String t => [t],
      final List t => t.whereType<String>().toList(),
      _ => schema.containsKey('properties') ? ['object'] : <String>[],
    };
    String one(String kind) => switch (kind) {
          'string' => 'string',
          'number' || 'integer' => 'number',
          'boolean' => 'boolean',
          'null' => 'null',
          'array' => switch (of(schema['items'])) {
              final t when t.contains(' ') => 'Array<$t>',
              final t => '$t[]',
            },
          'object' => switch (schema['properties']) {
              final Map props when props.isNotEmpty => '{${[
                  for (final MapEntry(:key, :value) in props.entries)
                    '$key${(schema['required'] as List?)?.contains(key) ?? false ? '' : '?'}: ${of(value)}',
                ].join(', ')}}',
              _ => 'object',
            },
          _ => 'unknown',
        };
    type = kinds.isEmpty ? 'unknown' : kinds.map(one).join(' | ');
  }
  final out = '$type$note';
  return out.length > 3000 ? 'unknown /* 结构太大，先 return 原样看 */' : out;
}
