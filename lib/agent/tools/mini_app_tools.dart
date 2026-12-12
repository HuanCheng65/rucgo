/// 用户装的迷你应用公开的数据（view）和动作（action），包成 Remi 能在 run_code 里调的工具。
///
/// - 不进工具列表，也不写进 find_tools 的说明（装、删应用不改请求前缀）：find_tools
///   每次现查已装的应用，查到的在 run_code 里用 `tools.app_<应用>_<名字>()` 调。
/// - 读数据不用把应用跑起来，读的是应用上次交的（见 `ExportStore`）。
/// - 动作按应用声明的后果过授权关：local（只改应用自己的数据）算能撤销，write（改了别处
///   的东西）算撤不回。怎么放行跟用户的授权设置走。
library;

import 'dart:convert';

import '../actions.dart';
import '../authorization.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';

/// 一个已装应用公开了什么：编号、名字、清单里的 exports（名字对 {kind, describe, type / input, consequence}）。
typedef AppExports = ({String id, String name, Map<String, Map<String, Object?>> exports});

/// Remi 这边用到的迷你应用：有哪些、读公开的数据、叫应用跑动作。测试里换成假的。
class MiniAppSource {
  const MiniAppSource({required this.apps, required this.views, required this.run});

  final Future<List<AppExports>> Function() apps;

  /// 应用 [id] 上次交的公开数据：名字对值。
  final Future<Map<String, Object?>> Function(String id) views;

  /// 不出界面跑应用 [id] 的动作 [name]。
  final Future<void> Function(String id, String name, Object? input) run;

  /// 现在已装的应用公开的全部接口，各包成一个工具。
  Future<List<AgentTool>> tools() async => [
        for (final app in await apps())
          for (final MapEntry(key: name, value: spec) in app.exports.entries)
            if (spec['kind'] == 'view')
              AppViewTool(this, app, name, spec)
            else if (spec['kind'] == 'action')
              AppActionTool(this, app, name, spec),
      ];
}

/// 工具名：`app_<应用>_<名字>`，只留接口认的字符，最长 64。
String appToolName(String app, String name) {
  final raw = 'app_${app}_$name'.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
  return raw.length > 64 ? raw.substring(0, 64) : raw;
}

mixin _AppExport on AgentTool {
  MiniAppSource get source;
  AppExports get app;
  String get export;
  Map<String, Object?> get declared;

  String get what => switch (declared['describe']) {
        final String d when d.trim().isNotEmpty => d.trim(),
        _ => export,
      };

  @override
  String get name => appToolName(app.id, export);

  @override
  Set<String> get sites => {'app:${app.id}'};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => AppTopic(app.name, what, action: writes);
}

/// 读应用公开的一份数据。
class AppViewTool extends AgentTool with _AppExport {
  const AppViewTool(this.source, this.app, this.export, this.declared);

  @override
  final MiniAppSource source;
  @override
  final AppExports app;
  @override
  final String export;
  @override
  final Map<String, Object?> declared;

  @override
  String get description => '迷你应用「${app.name}」公开的数据：$what。读的是应用上次算好的，时间是 ISO 写法。';

  @override
  Map<String, Object?> get parameters => const {'type': 'object', 'properties': {}};

  @override
  String? get returns => switch (declared['type']) {
        null => null,
        final type => '{value: ${schemaToTs(type)} | null /* 应用还没交过时为 null */}',
      };

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final views = await source.views(app.id);
    return ToolOutput(data: {
      'value': views[export],
      if (!views.containsKey(export)) 'note': '应用「${app.name}」还没有交过这份数据（可能还没打开过）。',
    });
  }
}

/// 调应用公开的一个动作。
class AppActionTool extends WriteTool with _AppExport {
  const AppActionTool(this.source, this.app, this.export, this.declared);

  @override
  final MiniAppSource source;
  @override
  final AppExports app;
  @override
  final String export;
  @override
  final Map<String, Object?> declared;

  bool get _write => declared['consequence'] == 'write';

  /// 参数是对象的直接当工具参数；别的形状包在 input 里。
  bool get _flat => switch (declared['input']) {
        final Map<String, Object?> m => !_isLeaf(m) && !m.containsKey('list') && !m.containsKey('optional'),
        _ => false,
      };

  @override
  String get description => '迷你应用「${app.name}」公开的动作：$what。'
      '${_write ? '会改应用以外的东西，撤不回。' : '只改这个应用自己的数据。'}'
      '是否要用户先确认由 App 按授权设置决定：done 为 true 是已交给应用执行；有 waiting_for_user 是放到了待确认卡片上，照结果如实说。';

  @override
  Map<String, Object?> get parameters {
    final input = declared['input'];
    if (input == null) return const {'type': 'object', 'properties': {}};
    if (_flat) return schemaToJson(input);
    return {
      'type': 'object',
      'properties': {'input': schemaToJson(input)},
      'required': ['input'],
    };
  }

  @override
  String get returns => '{done: boolean, note?: string, waiting_for_user?: string, not_authorized?: string, how_to_pass?: string}';

  @override
  Consequence get consequence => _write ? Consequence.irreversible : Consequence.reversible;

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final input = declared['input'] == null ? null : (_flat ? args.raw : args.raw['input']);
    final shown = input == null ? '' : jsonEncode(input);
    final short = shown.length > 200 ? '${shown.substring(0, 200)}…' : shown;
    final intent = '让迷你应用「${app.name}」$what${short.isEmpty ? '' : '，参数 $short'}';
    final id = context.refs.name('app', '${app.id}:$export:$shown');
    Future<ToolOutput> execute() async {
      await source.run(app.id, export, input);
      return ToolOutput(data: {'done': true, 'note': '已交给应用「${app.name}」执行。结果以应用里显示的为准。'});
    }

    return WriteStep(
      intent: intent,
      execute: execute,
      card: (confirm) {
        final pending = PendingAction(
          kind: ActionKind.appAction,
          title: '${app.name} · $what',
          lines: [
            if (input case final Map<String, Object?> m)
              for (final MapEntry(:key, :value) in m.entries.take(8)) '$key：${_short(value)}'
            else if (input != null)
              _short(input),
          ],
          confirm: confirm,
          describe: intent,
          run: execute,
        );
        final card = PendingActionCard(pending);
        return ToolOutput(
          items: {id: PendingActionItem(card)},
          cards: [card],
          data: {
            'done': false,
            'waiting_for_user': '已在回复下方放好待确认卡片，用户按「执行」后才会交给应用。不要说已经办好。',
            'view': viewLine(ViewLayout.group, [id]),
          },
        );
      },
    );
  }

  static String _short(Object? value) {
    final text = value is String ? value : jsonEncode(value);
    return text.length > 80 ? '${text.substring(0, 80)}…' : text;
  }
}

// ---------------------------------------------------------------------------
// 清单里的数据形状（SDK 的 s.*().json）换成 JSON Schema 与 TypeScript 写法
// ---------------------------------------------------------------------------

const _leaves = {'string', 'number', 'boolean', 'date'};

/// `{string: '说明'}` 这种带说明的基本类型。
bool _isLeaf(Map<String, Object?> m) => m.length == 1 && _leaves.contains(m.keys.single);

/// 拆出可选：`'string?'`、`{optional: …}`。
(Object?, bool) _unwrap(Object? json) => switch (json) {
      final String s when s.endsWith('?') => (s.substring(0, s.length - 1), true),
      {'optional': final inner} => (inner, true),
      _ => (json, false),
    };

/// 清单里的形状换成 JSON Schema（工具参数用）。
Map<String, Object?> schemaToJson(Object? json) {
  final (shape, _) = _unwrap(json);
  Map<String, Object?> leaf(String kind, Object? describe) => {
        'type': kind == 'date' ? 'string' : kind,
        if (describe is String || kind == 'date')
          'description': [if (describe is String) describe, if (kind == 'date') 'ISO 时间，如 2026-12-12T08:00:00+08:00'].join('，'),
      };
  return switch (shape) {
    final String kind when _leaves.contains(kind) => leaf(kind, null),
    final Map<String, Object?> m when _isLeaf(m) => leaf(m.keys.single, m.values.single),
    {'list': final item} => {'type': 'array', 'items': schemaToJson(item)},
    final Map<String, Object?> fields => {
        'type': 'object',
        'properties': {for (final MapEntry(:key, :value) in fields.entries) key: schemaToJson(value)},
        'required': [
          for (final MapEntry(:key, :value) in fields.entries)
            if (!_unwrap(value).$2) key,
        ],
      },
    _ => const {},
  };
}

/// 清单里的形状换成 TypeScript 写法（find_tools 的 returns 用）。时间交出去是字符串。
String schemaToTs(Object? json) {
  final (shape, _) = _unwrap(json);
  String leaf(String kind, Object? describe) =>
      '${kind == 'date' ? 'string' : kind}${describe is String ? ' /* $describe */' : (kind == 'date' ? ' /* ISO 时间 */' : '')}';
  return switch (shape) {
    final String kind when _leaves.contains(kind) => leaf(kind, null),
    final Map<String, Object?> m when _isLeaf(m) => leaf(m.keys.single, m.values.single),
    {'list': final item} => switch (schemaToTs(item)) {
        final t when t.endsWith('*/') => 'Array<$t>',
        final t => '$t[]',
      },
    final Map<String, Object?> fields => '{${[
        for (final MapEntry(:key, :value) in fields.entries) '$key${_unwrap(value).$2 ? '?' : ''}: ${schemaToTs(value)}',
      ].join(', ')}}',
    _ => 'unknown',
  };
}
