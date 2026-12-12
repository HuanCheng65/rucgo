/// 办事大厅表单的规则引擎：在 QuickJS 里执行 `assets/hall/form_engine.js`。
///
/// 表单的规则（显隐、动态转化、引用、数据源回填、提交前的验证）以及作者手写的
/// 函数，都按网页的语义在那份替身里执行；这里只负责把表单交进去、把改动交进去、
/// 把结果读出来。为什么这样做而不是逐条用 Dart 重写，见 form_engine.js 开头。
///
/// 引擎持有每张表全部控件的值与状态，是填写时唯一的真相。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_qjs_next/flutter_qjs.dart';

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

/// 引擎的四个接口。与 [HallEngineRuntime] 一一对应，只是结果是异步给的：应用里引
/// 擎跑在后台 isolate（见 [HallEngine.spawn]），不占界面线程。
///
/// 调用按发出的次序一个接一个执行，结果也按这个次序回来。
abstract interface class HallEngine {
  /// 在一个常驻的后台 isolate 里起引擎。
  ///
  /// 起引擎要把四十几万字节的脚本（主要是 pinyin-pro）读进 QuickJS，在服务器上就要
  /// 150–250 ms；之后每改一栏又要算一遍规则，每次几到十几毫秒。都放在界面线程上，
  /// 打开表单会卡一下，打字也跟不上。
  ///
  /// 脚本加载失败抛 [HallEngineError]，QuickJS 的动态库载不进抛 [ArgumentError]，
  /// 与在当前 isolate 里起引擎时一样。
  static Future<HallEngine> spawn(HallEngineSources sources) => _IsolateEngine.spawn(sources);

  /// 加载各张表并算到稳定。[env] 是数据源条件里的 `$EVN.url_*`，如预约号。
  Future<HallEngineState> load(List<Map<String, Object?>> forms, {Map<String, Object?> env = const {}});

  /// 改一栏的值并算到稳定。
  Future<HallEngineState> set(int formId, String key, Object? value);

  /// 把取回来的数据源结果（接口返回的整个 `{e, m, d}`）填回去并算到稳定。[request]
  /// 是当初的请求：逐行取的要凭其中的行号找到那一行。
  Future<HallEngineState> dataSource(DataSourceRequest request, Map<String, Object?> response);

  /// 提交前的检查，结果在 [HallEngineState.problems]。
  Future<HallEngineState> check();

  /// 关掉引擎。之后还没回来的调用不再有结果：等它们的页面已经关了。
  void dispose();
}

/// 在当前 isolate 里同步执行的引擎本体。应用里只在 [HallEngine.spawn] 起的后台
/// isolate 里用它。
class HallEngineRuntime {
  HallEngineRuntime._(this._js);

  final JavascriptRuntime _js;

  /// 起一个引擎，依次加载 moment、pinyin-pro 与替身。
  ///
  /// 用 [QuickJsRuntime2] 而不是 `getJavascriptRuntime()`：后者会顺手打开 fetch 与
  /// XMLHttpRequest，而规则代码不该有网络；它在 iOS 上还会换成 JavaScriptCore，
  /// 两种引擎的细节差异会让同一条规则算出不同结果。
  factory HallEngineRuntime.start(HallEngineSources sources) {
    final js = QuickJsRuntime2();
    final engine = HallEngineRuntime._(js);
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

  /// 见 [HallEngine.load]。
  HallEngineState load(List<Map<String, Object?>> forms, {Map<String, Object?> env = const {}}) =>
      _call('engineLoad(${_literal(jsonEncode({'forms': forms, 'env': env}))})');

  /// 见 [HallEngine.set]。
  HallEngineState set(int formId, String key, Object? value) =>
      _call('engineSet(${_literal('$formId')}, ${_literal(key)}, ${_literal(jsonEncode(value))})');

  /// 见 [HallEngine.dataSource]。
  HallEngineState dataSource(DataSourceRequest request, Map<String, Object?> response) => _call(
      'engineDataSource(${_literal('${request.formId}')}, ${_literal(request.key)}, '
      '${_literal(jsonEncode(response))}, ${_literal(jsonEncode(request.request['params']))})');

  /// 见 [HallEngine.check]。
  HallEngineState check() => _call('engineCheck()');

  void dispose() => _js.dispose();
}

/// 发给后台引擎的一次调用。用普通的数据类而不是闭包：闭包会把它所在的上下文一起
/// 带过去，里面要是有端口，发送就会失败。
sealed class _Call {
  const _Call();

  HallEngineState run(HallEngineRuntime engine);
}

class _Load extends _Call {
  const _Load(this.forms, this.env);

  final List<Map<String, Object?>> forms;
  final Map<String, Object?> env;

  @override
  HallEngineState run(HallEngineRuntime engine) => engine.load(forms, env: env);
}

class _Set extends _Call {
  const _Set(this.formId, this.key, this.value);

  final int formId;
  final String key;
  final Object? value;

  @override
  HallEngineState run(HallEngineRuntime engine) => engine.set(formId, key, value);
}

class _DataSource extends _Call {
  const _DataSource(this.request, this.response);

  final DataSourceRequest request;
  final Map<String, Object?> response;

  @override
  HallEngineState run(HallEngineRuntime engine) => engine.dataSource(request, response);
}

class _Check extends _Call {
  const _Check();

  @override
  HallEngineState run(HallEngineRuntime engine) => engine.check();
}

/// 后台引擎抛出的错误，带回主 isolate 后照原来的类型重新抛出：页面靠
/// [HallEngineError] 与 [ArgumentError] 判断「引擎起不来，转网页」。异常对象本身
/// 未必能跨 isolate 发送，所以只带类型、消息与调用栈。
class _Failure {
  _Failure(Object error, StackTrace stack)
      : kind = switch (error) {
          HallEngineError() => _FailureKind.engine,
          ArgumentError() => _FailureKind.argument,
          _ => _FailureKind.other,
        },
        message = switch (error) {
          HallEngineError(:final message) => message,
          ArgumentError(:final message) => '$message',
          _ => '$error',
        },
        stack = '$stack';

  final _FailureKind kind;
  final String message;
  final String stack;

  Object get error => switch (kind) {
        _FailureKind.engine => HallEngineError(message),
        _FailureKind.argument => ArgumentError(message),
        _FailureKind.other => StateError('规则引擎线程出错：$message'),
      };
}

enum _FailureKind { engine, argument, other }

/// 后台 isolate 的入口：起引擎，报回自己的收件端口（起不来就报错误），然后一条条
/// 执行调用。收到 null 关掉引擎；引擎的端口与收件端口都关了，isolate 自行退出。
void _work((SendPort, HallEngineSources) args) {
  final (reply, sources) = args;
  final HallEngineRuntime engine;
  try {
    engine = HallEngineRuntime.start(sources);
  } on Object catch (error, stack) {
    reply.send(_Failure(error, stack));
    return;
  }
  final inbox = ReceivePort();
  reply.send(inbox.sendPort);
  inbox.listen((message) {
    switch (message) {
      case (final int id, final _Call call):
        try {
          reply.send((id, call.run(engine)));
        } on Object catch (error, stack) {
          reply.send((id, _Failure(error, stack)));
        }
      case null:
        engine.dispose();
        inbox.close();
      default:
        throw StateError('规则引擎收到无法识别的消息：$message');
    }
  });
}

class _IsolateEngine implements HallEngine {
  _IsolateEngine._(this._inbox, this._errors);

  final ReceivePort _inbox;

  /// 后台 isolate 里没接住的错误（引擎之外的 bug）。
  final ReceivePort _errors;

  late final SendPort _worker;
  final _waiting = <int, Completer<HallEngineState>>{};
  var _next = 0;
  var _disposed = false;

  static Future<HallEngine> spawn(HallEngineSources sources) async {
    final engine = _IsolateEngine._(ReceivePort(), ReceivePort());
    final ready = Completer<void>();
    engine._inbox.listen((message) {
      switch (message) {
        case final SendPort worker:
          engine._worker = worker;
          ready.complete();
        case final _Failure failure when !ready.isCompleted:
          engine._close();
          ready.completeError(failure.error, StackTrace.fromString(failure.stack));
        case (final int id, final HallEngineState state):
          engine._waiting.remove(id)!.complete(state);
        case (final int id, final _Failure failure):
          engine._waiting.remove(id)!.completeError(failure.error, StackTrace.fromString(failure.stack));
        default:
          throw StateError('规则引擎回了无法识别的消息：$message');
      }
    });
    // 引擎之外的错误让 isolate 退出（errorsAreFatal），还在等的调用一并报错，不让页面
    // 一直等下去。
    engine._errors.listen((message) {
      final [error, stack] = message as List;
      final failure = RemoteError('$error', '$stack');
      for (final waiting in engine._waiting.values) {
        waiting.completeError(failure);
      }
      engine._waiting.clear();
      if (!ready.isCompleted) ready.completeError(failure);
      engine._close();
    });
    try {
      await Isolate.spawn(_work, (engine._inbox.sendPort, sources),
          debugName: 'hall-engine', onError: engine._errors.sendPort);
    } on Object {
      engine._close();
      rethrow;
    }
    await ready.future;
    return engine;
  }

  Future<HallEngineState> _send(_Call call) {
    if (_disposed) throw StateError('规则引擎已经关了');
    final id = _next++;
    final completer = Completer<HallEngineState>();
    _waiting[id] = completer;
    _worker.send((id, call));
    return completer.future;
  }

  @override
  Future<HallEngineState> load(List<Map<String, Object?>> forms, {Map<String, Object?> env = const {}}) =>
      _send(_Load(forms, env));

  @override
  Future<HallEngineState> set(int formId, String key, Object? value) => _send(_Set(formId, key, value));

  @override
  Future<HallEngineState> dataSource(DataSourceRequest request, Map<String, Object?> response) =>
      _send(_DataSource(request, response));

  @override
  Future<HallEngineState> check() => _send(const _Check());

  @override
  void dispose() {
    if (_disposed) return;
    _worker.send(null);
    _close();
  }

  void _close() {
    _disposed = true;
    _waiting.clear();
    _inbox.close();
    _errors.close();
  }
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
