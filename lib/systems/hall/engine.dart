/// 办事大厅表单的规则引擎：在 QuickJS 里执行 `assets/hall/form_engine.js`。
///
/// 表单的规则（显隐、动态转化、引用、数据源回填、提交前的验证）以及作者手写的
/// 函数，都按网页的语义在那份替身里执行；这里只负责把表单交进去、把改动交进去、
/// 把结果读出来。为什么这样做而不是逐条用 Dart 重写，见 form_engine.js 开头。
///
/// 引擎持有每张表全部控件的值与状态，是填写时唯一的真相。
library;

import 'dart:convert';

import 'package:flutter_js/flutter_js.dart';

/// 引擎要加载的三段脚本。应用里从资源包读，测试里从文件读。
class HallEngineSources {
  const HallEngineSources({required this.moment, required this.pinyin, required this.engine});

  final String moment;
  final String pinyin;
  final String engine;
}

/// 引擎本身出了错（脚本加载失败、接口调用抛异常）。与「表单用了替身之外的东西」
/// 不同，后者在 [HallEngineState.violations] 里。
class HallEngineError implements Exception {
  const HallEngineError(this.message);

  final String message;

  @override
  String toString() => '规则引擎出错：$message';
}

class HallEngine {
  HallEngine._(this._js);

  final JavascriptRuntime _js;

  /// 起一个引擎，依次加载 moment、pinyin-pro 与替身。
  ///
  /// 用 [QuickJsRuntime2] 而不是 `getJavascriptRuntime()`：后者会顺手打开 fetch 与
  /// XMLHttpRequest，而规则代码不该有网络；它在 iOS 上还会换成 JavaScriptCore，
  /// 两种引擎的细节差异会让同一条规则算出不同结果。
  factory HallEngine.start(HallEngineSources sources) {
    final js = QuickJsRuntime2();
    final engine = HallEngine._(js);
    try {
      engine._load(sources.moment, 'moment');
      engine._load(sources.pinyin, 'pinyin-pro');
      engine._load(sources.engine, 'form_engine');
    } on Object {
      js.dispose();
      rethrow;
    }
    return engine;
  }

  void _load(String source, String name) {
    final result = _js.evaluate(source);
    if (result.isError) throw HallEngineError('$name 加载失败：${result.stringResult}');
  }

  HallEngineState _call(String expression) {
    final result = _js.evaluate(expression);
    if (result.isError) throw HallEngineError(result.stringResult);
    return HallEngineState.fromJson(jsonDecode(result.stringResult) as Map<String, dynamic>);
  }

  /// JS 字符串字面量。JSON 的字符串写法是 JavaScript 字符串写法的子集。
  static String _literal(String text) => jsonEncode(text);

  /// 加载各张表并算到稳定。[env] 是数据源条件里的 `$EVN.url_*`，如预约号。
  HallEngineState load(List<Map<String, Object?>> forms, {Map<String, Object?> env = const {}}) =>
      _call('engineLoad(${_literal(jsonEncode({'forms': forms, 'env': env}))})');

  /// 改一栏的值并算到稳定。
  HallEngineState set(int formId, String key, Object? value) =>
      _call('engineSet(${_literal('$formId')}, ${_literal(key)}, ${_literal(jsonEncode(value))})');

  /// 把取回来的数据源结果（接口返回的整个 `{e, m, d}`）填回去并算到稳定。[request]
  /// 是当初的请求：逐行取的要凭其中的行号找到那一行。
  HallEngineState dataSource(DataSourceRequest request, Map<String, Object?> response) => _call(
      'engineDataSource(${_literal('${request.formId}')}, ${_literal(request.key)}, '
      '${_literal(jsonEncode(response))}, ${_literal(jsonEncode(request.request['params']))})');

  /// 提交前的检查，结果在 [HallEngineState.problems]。
  HallEngineState check() => _call('engineCheck()');

  void dispose() => _js.dispose();
}

/// 一栏在引擎里的样子。
class EnginePlugin {
  const EnginePlugin({
    required this.data,
    required this.visible,
    required this.readonly,
    required this.required,
    required this.saves,
    required this.options,
    required this.rows,
  });

  final Object? data;
  final bool visible;
  final bool readonly;
  final bool required;

  /// 提交时带不带（权限的 `issave`）。
  final bool saves;

  /// 规则或数据源改过的选项；没改过就是定义里的。
  final List<Map<String, Object?>>? options;

  /// 重复表按行改过的状态与属性：行号 → 列 → `{status, attr}`。
  final List<Map<String, Object?>?>? rows;

  factory EnginePlugin.fromJson(Map<String, dynamic> json) {
    final status = (json['status'] as Map?) ?? const {};
    return EnginePlugin(
      data: json['data'],
      visible: status['isshow'] == true,
      readonly: status['readonly'] == true,
      required: status['required'] == true,
      saves: status['issave'] == true,
      options: (json['options'] as List?)?.map((o) => (o as Map).cast<String, Object?>()).toList(),
      rows: (json['rows'] as List?)?.map((r) => (r as Map?)?.cast<String, Object?>()).toList(),
    );
  }
}

/// 要用户改的地方：必填没填、验证不过、字数不对。
class EngineProblem {
  const EngineProblem({
    required this.formId,
    required this.key,
    required this.kind,
    required this.blocking,
    this.message,
    this.row,
    this.column,
    this.minWords,
    this.maxWords,
  });

  final int formId;
  final String key;

  /// `required`、`validate`、`words`。
  final String kind;

  /// 拦不拦提交：验证规则 `errorlevel` 为 1 的只提醒。
  final bool blocking;

  /// 验证规则自己的提示。
  final String? message;

  /// 重复表里的第几行、哪一列。
  final int? row;
  final String? column;

  final int? minWords;
  final int? maxWords;

  factory EngineProblem.fromJson(Map<String, dynamic> json) => EngineProblem(
        formId: int.parse('${json['formId']}'),
        key: json['key'] as String,
        kind: json['kind'] as String,
        blocking: json['blocking'] == true,
        message: (json['message'] as String?)?.trim(),
        row: json['row'] as int?,
        column: json['column'] as String?,
        minWords: (json['min'] as num?)?.toInt(),
        maxWords: (json['max'] as num?)?.toInt(),
      );
}

/// 条件成立时弹出的提示框（`dAlert` 类型 4），按钮照网页：[kind] 为 `warning`
/// 有继续与退出两个，`error` 只有退出，`alert` 只有继续。继续只关掉提示，退出
/// 离开办理。
class EngineAlert {
  const EngineAlert({
    required this.title,
    required this.content,
    required this.kind,
    required this.proceed,
    required this.exit,
  });

  final String title;
  final String content;
  final String kind;

  /// 继续、退出两个按钮上的字，如「已关注」「退出申请」。
  final String proceed;
  final String exit;

  bool get canProceed => kind == 'warning' || kind == 'alert';
  bool get canExit => kind == 'warning' || kind == 'error';

  factory EngineAlert.fromJson(Map<String, dynamic> json) {
    final kind = json['kind'] as String;
    if (!const {'warning', 'error', 'alert'}.contains(kind)) throw FormatException('提示框的类型 $kind');
    return EngineAlert(
      title: (json['title'] as String).trim(),
      content: (json['content'] as String).trim(),
      kind: kind,
      proceed: (json['proceed'] as String).trim(),
      exit: (json['exit'] as String).trim(),
    );
  }
}

/// 引擎算一次之后的全部结果。
class HallEngineState {
  const HallEngineState({
    required this.forms,
    required this.placeholders,
    required this.messages,
    required this.alerts,
    required this.violations,
    required this.notes,
    required this.dataSources,
    required this.problems,
  });

  /// 表单号 → 控件键 → 状态。
  final Map<int, Map<String, EnginePlugin>> forms;

  /// 手写函数改过的输入框提示：表单号 → 控件键 → 文字。
  final Map<int, Map<String, String>> placeholders;

  /// 规则弹出的提示（`$message.error` 等），按先后。
  final List<({String level, String text})> messages;

  /// 这一轮条件变得成立、要弹出的提示框。
  final List<EngineAlert> alerts;

  /// 规则碰到了替身之外的东西。有就不能原生办，整个事项转网页。
  final List<String> violations;

  /// 忽略了的纯外观操作与被吞掉的求值异常，供排查。
  final List<String> notes;

  /// 要去取的数据源。
  final List<DataSourceRequest> dataSources;

  /// 提交前检查的结果；不是检查时为空。
  final List<EngineProblem> problems;

  factory HallEngineState.fromJson(Map<String, dynamic> json) => HallEngineState(
        forms: {
          for (final MapEntry(:key, :value) in (json['forms'] as Map<String, dynamic>).entries)
            int.parse(key): {
              for (final MapEntry(key: k, value: v) in ((value as Map)['plugins'] as Map).entries)
                k as String: EnginePlugin.fromJson((v as Map).cast<String, dynamic>()),
            },
        },
        placeholders: {
          for (final MapEntry(:key, :value) in (json['forms'] as Map<String, dynamic>).entries)
            int.parse(key): ((value as Map)['placeholders'] as Map).cast<String, String>(),
        },
        messages: [
          for (final m in (json['messages'] as List))
            (level: (m as Map)['level'] as String, text: m['text'] as String),
        ],
        alerts: [for (final a in (json['alerts'] as List)) EngineAlert.fromJson((a as Map).cast<String, dynamic>())],
        violations: (json['violations'] as List).cast<String>(),
        notes: (json['notes'] as List).cast<String>(),
        dataSources: [
          for (final r in (json['dataSources'] as List))
            DataSourceRequest.fromJson((r as Map).cast<String, dynamic>()),
        ],
        problems: [
          for (final p in (json['problems'] as List? ?? const []))
            EngineProblem.fromJson((p as Map).cast<String, dynamic>()),
        ],
      );
}

/// 一次数据源请求：发给 `/site/data-source/detail` 的参数，由 Dart 编成表单。
class DataSourceRequest {
  const DataSourceRequest({required this.formId, required this.key, required this.request});

  final int formId;
  final String key;
  final Map<String, Object?> request;

  factory DataSourceRequest.fromJson(Map<String, dynamic> json) => DataSourceRequest(
        formId: int.parse('${json['formId']}'),
        key: json['key'] as String,
        request: (json['request'] as Map).cast<String, Object?>(),
      );

  /// 编成网页那样的表单字段：嵌套对象写成 `params[number]` 这种形式（jQuery 的
  /// `$.param` 写法）。
  Map<String, String> formFields() {
    final out = <String, String>{};
    void put(String prefix, Object? value) {
      switch (value) {
        case final Map m:
          for (final MapEntry(:key, value: v) in m.entries) {
            put('$prefix[$key]', v);
          }
        case final List l:
          for (final (i, v) in l.indexed) {
            put('$prefix[$i]', v);
          }
        case null:
          out[prefix] = '';
        default:
          out[prefix] = '$value';
      }
    }

    for (final MapEntry(:key, :value) in request.entries) {
      if (value is Map || value is List) {
        put(key, value);
      } else {
        out[key] = value == null ? '' : '$value';
      }
    }
    return out;
  }
}
