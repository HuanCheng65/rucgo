/// 写应用的制作环境：给写应用的模型一个 bash（just-bash，跑在单独 isolate 的 QuickJS 里），
/// 外加 rucgo check / run / test。
///
/// studio.js（miniapps/studio）管文件系统、命令和手机上的编译；要另起运行时的事（试画、
/// 跑代码）交回这边做：每次起一个迷你应用引擎（[MiniAppHost]），能力走 [StudioSandbox]。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_qjs_next/flutter_qjs.dart';

import '../engine.dart';
import '../../plugins/agent_services.dart' show miniAppHookServices;
import '../../plugins/points.dart';
import '../../plugins/ui.dart' show miniNodeFromJson;
import 'outline.dart';
import 'sandbox.dart';
import 'types.dart';

/// 一条命令的结果。[changed] 是 /app 下变了的文件（值为 null 表示删了），由调用方存进草稿。
class StudioExecResult {
  const StudioExecResult({required this.stdout, required this.stderr, required this.exitCode, this.changed = const {}});

  factory StudioExecResult.fromJson(Map<String, Object?> j) => StudioExecResult(
        stdout: j['stdout'] as String? ?? '',
        stderr: j['stderr'] as String? ?? '',
        exitCode: j['exitCode'] as int? ?? 1,
        changed: (j['changed'] as Map<String, Object?>? ?? const {}).cast<String, String?>(),
      );

  final String stdout;
  final String stderr;
  final int exitCode;
  final Map<String, String?> changed;

  /// 交给模型的样子：输出、错误输出，非 0 时写上退出码。
  String get text {
    final b = StringBuffer(stdout);
    if (stderr.isNotEmpty) {
      if (b.isNotEmpty && !stdout.endsWith('\n')) b.writeln();
      b.write(stderr);
    }
    if (exitCode != 0) b.write('${b.isEmpty || b.toString().endsWith('\n') ? '' : '\n'}[退出码 $exitCode]');
    return b.toString();
  }
}

class MiniStudio {
  MiniStudio._(this._runtime, this._sandbox, this._types, this._sdk, this._uiProps);

  final String _runtime;
  final StudioSandbox _sandbox;
  final TypeChecker? _types;
  final Map<String, String> _sdk;
  final String? _uiProps;
  final _inbox = ReceivePort();
  final _errors = ReceivePort();
  SendPort? _worker;
  Isolate? _isolate;
  int _next = 1;
  final _waiting = <int, Completer<Map<String, Object?>>>{};
  String? _broken;

  /// 一条命令最多跑多久（含试画、跑测试）。超了整个环境作废，要重开。
  static const execTimeout = Duration(seconds: 90);

  /// [studio] 是 assets/miniapp/studio.js，[runtime] 是 assets/miniapp/runtime.js。
  /// [project] 相对 /app，[sdk] 相对 /sdk，[docs] 相对 /docs。[apps] 是已安装应用的对外接口
  /// （清单里的 exports），给 `import … from 'app:<id>'` 用。给了 [types] 时 rucgo check 带上
  /// 类型检查，关环境时一起关。[uiProps] 是 assets/miniapp/ui-props.json，给了时试画查组件参数。
  static Future<MiniStudio> start({
    required String studio,
    required String runtime,
    required StudioSandbox sandbox,
    required Map<String, String> project,
    required Map<String, String> sdk,
    Map<String, String> docs = const {},
    Map<String, Object?> apps = const {},
    TypeChecker? types,
    String? uiProps,
  }) async {
    final s = MiniStudio._(runtime, sandbox, types, sdk, uiProps);
    final ready = Completer<void>();
    s._inbox.listen((m) {
      switch (m) {
        case final SendPort worker:
          s._worker = worker;
          ready.complete();
        case ('host', final int id, final String call):
          s._host(id, jsonDecode(call) as Map<String, Object?>);
        case ('done', final int id, final String json):
          s._waiting.remove(id)?.complete(jsonDecode(json) as Map<String, Object?>);
        case ('fatal', final String text):
          s._fail(text);
          if (!ready.isCompleted) ready.complete();
      }
    });
    s._errors.listen((m) {
      s._fail('${(m as List).first}');
      if (!ready.isCompleted) ready.complete();
    });
    final setup = jsonEncode({'project': project, 'sdk': sdk, 'docs': docs, 'apps': apps});
    s._isolate = await Isolate.spawn(_work, (s._inbox.sendPort, studio, setup),
        debugName: 'miniapp-studio', onError: s._errors.sendPort);
    await ready.future;
    if (s._broken case final String why) throw StateError('制作环境起不来：$why');
    return s;
  }

  /// 环境坏了（超时、崩溃）的原因；坏了之后的命令都直接报错。
  String? get broken => _broken;

  /// 跑一条 bash 命令。
  Future<StudioExecResult> exec(String command) async {
    final j = await _ask((id) => ('exec', id, command), execTimeout);
    return StudioExecResult.fromJson(j);
  }

  /// 外面直接改了项目文件（模型的 write / edit 工具）：同步进环境。
  Future<void> put(String path, String? content) => _ask((id) => ('put', id, path, content), const Duration(seconds: 10));

  /// 编译项目，返回 `{ok, code}` 或 `{ok: false, problems}`。安装应用时用 code。
  Future<Map<String, Object?>> compile([String entry = 'App.tsx']) =>
      _ask((id) => ('compile', id, entry), const Duration(seconds: 30));

  Future<Map<String, Object?>> _ask(Object Function(int id) message, Duration timeout) async {
    if (_broken case final String why) throw StateError(why);
    final id = _next++;
    final c = _waiting[id] = Completer<Map<String, Object?>>();
    _worker!.send(message(id));
    return c.future.timeout(timeout, onTimeout: () {
      _waiting.remove(id);
      _fail('命令超过 ${timeout.inSeconds} 秒没有结束');
      throw TimeoutException('命令超过 ${timeout.inSeconds} 秒没有结束');
    });
  }

  void _fail(String why) {
    _broken ??= why;
    for (final c in _waiting.values) {
      if (!c.isCompleted) c.completeError(StateError(why));
    }
    _waiting.clear();
    _isolate?.kill(priority: Isolate.immediate);
  }

  Future<void> _host(int id, Map<String, Object?> call) async {
    Map<String, Object?> reply;
    try {
      reply = switch (call['op']) {
        'check' => await _check(
            call['code']! as String, (call['files'] as Map<String, Object?>? ?? const {}).cast<String, String>()),
        'run' => await _run(call['code']! as String),
        final op => {'ok': false, 'text': '宿主不认识 $op'},
      };
    } catch (e) {
      reply = {'ok': false, 'text': '$e'};
    }
    _worker?.send(('reply', id, jsonEncode(reply)));
  }

  /// 类型检查与试画首页同时跑：起一份引擎挂载、等能力调用都回来，交回类型错误、声明、
  /// 问题、日志与界面大纲。
  Future<Map<String, Object?>> _check(String code, Map<String, String> files) async {
    _sandbox.blocked.clear();
    final typing = _types?.check(files, _sdk).then<Object>((x) => x, onError: (Object e) => '$e');
    final logs = <(String, String)>[];
    final host = await MiniAppHost.start(
      runtime: _runtime,
      // 参数表先挂好，runtime 的 h() 见到它才查组件参数。不换行，报错的行号不变。
      bundle: _uiProps == null ? code : 'globalThis.__uiProps = $_uiProps;$code',
      capabilities: _sandbox.call,
      onLog: (level, text) => logs.add((level, text)),
    );
    try {
      await host.whenIdle(timeout: const Duration(seconds: 15));
      final problems = <String>[
        for (final (level, text) in logs)
          if (level == 'error') '运行出错：${_clean(text)}' else if (level == 'props') '参数 $text',
      ];
      if (host.error case final String e when !logs.any((l) => l.$1 == 'error' && l.$2.startsWith(e))) {
        problems.add('运行出错：${_clean(e)}');
      }
      final root = host.root;
      if (root != null) problems.addAll(miniTreeProblems(root));
      final info = await host.inspect().timeout(const Duration(seconds: 3), onTimeout: () => const {});
      final wrapped = await _tryWraps(host, info, problems);
      switch (await typing) {
        case final List<TypeProblem> types:
          problems.insertAll(0, [for (final t in types.take(30)) '类型错误 $t']);
          if (types.length > 30) problems.insert(30, '……还有 ${types.length - 30} 个类型错误');
        case final String error:
          problems.insert(0, error);
      }
      final b = StringBuffer(problems.isEmpty ? '检查通过。\n' : '有 ${problems.length} 个问题：\n');
      for (final p in problems) {
        b.writeln('- $p');
      }
      _declared(b, info);
      final printed = logs.where((l) => l.$1 != 'error' && l.$1 != 'props').toList();
      if (printed.isNotEmpty) {
        b.writeln('\nconsole：');
        for (final (level, text) in printed) {
          b.writeln(level == 'log' ? text : '[$level] $text');
        }
      }
      _blocked(b);
      b.writeln(root == null ? '\n没有画出界面。' : '\n首页界面大纲：\n${miniOutline(root)}');
      if (wrapped.isNotEmpty) b.writeln('\n$wrapped'.trimRight());
      return {'ok': problems.isEmpty, 'text': b.toString().trimRight()};
    } finally {
      host.dispose();
    }
  }

  /// 改 App 的部分：包装点、服务名对不对；每个 wrap 拿样例数据画一遍，出错、画的时候改了数据都
  /// 算问题。交回画出来的样子（每个包装点第一份样例）。
  static Future<String> _tryWraps(MiniAppHost host, Map<String, Object?> info, List<String> problems) async {
    final d = info['declared'] as Map<String, Object?>? ?? const {};
    for (final h in (d['hooks'] as List<Object?>? ?? const []).whereType<Map<String, Object?>>()) {
      if (!miniAppHookServices.contains(h['name'])) {
        problems.add('没有服务 ${h['name']}，after / before 能用的有：${miniAppHookServices.join('、')}');
      }
    }
    final points = [...?(d['wraps'] as List<Object?>?)?.whereType<String>()];
    if (points.isEmpty) return '';
    for (final p in points) {
      if (!miniAppWrapPoints.contains(p)) problems.add('没有包装点 $p，能包的有：${miniAppWrapPoints.join('、')}');
    }
    final tried = await host.tryWraps(wrapSamples).timeout(const Duration(seconds: 3), onTimeout: () => const {});
    final b = StringBuffer();
    for (final MapEntry(key: point, :value) in tried.entries) {
      for (final (i, r) in (value as List<Object?>).whereType<Map<String, Object?>>().indexed) {
        final props = jsonEncode(r['props']);
        if (r['error'] case final String e) {
          problems.add('wrap $point 用样例数据 $props 画时出错：${_clean(e)}');
          continue;
        }
        if (r['wrote'] == true) {
          problems.add('wrap $point 画的时候改了数据：wrap 只读数据、算界面，改数据写在按钮的处理函数里');
        }
        final tree = r['tree'];
        if (tree is! Map) continue;
        final node = miniNodeFromJson(tree);
        for (final p in miniTreeProblems(node)) {
          // Original 是被包住的原组件，只在 wrap 里有。
          if (p.contains('组件 Original，')) continue;
          final line = 'wrap $point：$p';
          if (!problems.contains(line)) problems.add(line);
        }
        if (i == 0) b.writeln('wrap $point（样例 $props）：\n${miniOutline(node)}');
      }
    }
    return b.toString();
  }

  /// 跑一个文件（脚本或测试）：不画界面，收 console。
  Future<Map<String, Object?>> _run(String code) async {
    _sandbox.blocked.clear();
    final logs = <(String, String)>[];
    final host = await MiniAppHost.start(
      runtime: _runtime,
      bundle: code,
      capabilities: _sandbox.call,
      onLog: (level, text) => logs.add((level, text)),
      mount: false,
    );
    try {
      await host.whenIdle(timeout: const Duration(seconds: 30));
      final b = StringBuffer();
      for (final (level, text) in logs) {
        b.writeln(level == 'log' ? text : '[$level] ${_clean(text)}');
      }
      final error = host.error;
      if (error != null && !logs.any((l) => l.$2.startsWith(error))) b.writeln('运行出错：${_clean(error)}');
      _blocked(b);
      final ok = error == null && !logs.any((l) => l.$1 == 'error');
      return {'ok': ok, 'text': b.isEmpty ? '（没有输出）' : b.toString().trimRight()};
    } finally {
      host.dispose();
    }
  }

  /// 错误栈里只留应用自己的帧（app.js），运行时与宿主的帧对写应用没用。
  static String _clean(String text) => text
      .split('\n')
      .where((l) => !RegExp(r'^\s*at .*\((runtime\.js|<eval>)').hasMatch(l))
      .join('\n')
      .trimRight();

  void _blocked(StringBuffer b) {
    if (_sandbox.blocked.isEmpty) return;
    b.writeln('\n试跑时拦下的操作（装好后才会真的执行）：');
    for (final x in _sandbox.blocked) {
      b.writeln('- $x');
    }
  }

  static void _declared(StringBuffer b, Map<String, Object?> info) {
    final d = info['declared'] as Map<String, Object?>? ?? const {};
    final lines = <String>[];
    if (d['channels'] case final Map<String, Object?> ch when ch.isNotEmpty) {
      lines.add('通知渠道：${ch.entries.map((e) => '${e.key}（${(e.value as Map?)?['name'] ?? ''}）').join('、')}');
    }
    if (d['sms'] case final List<Object?> sms when sms.isNotEmpty) {
      lines.add('短信：含 ${sms.expand((x) => x is List ? x : [x]).toSet().map((x) => '「$x」').join('、')}');
    }
    if (d['tile'] == true) lines.add('有磁贴');
    if (d['every'] case final num every) lines.add('每 $every 分钟跑一次');
    if (d['wraps'] case final List<Object?> w when w.isNotEmpty) lines.add('包住 App 的组件：${w.toSet().join('、')}');
    if (d['hooks'] case final List<Object?> h when h.isNotEmpty) {
      lines.add('改 App 的服务：${h.whereType<Map<String, Object?>>().map((x) => '${x['kind']} ${x['name']}').join('、')}');
    }
    final ex = info['exports'] as Map<String, Object?>? ?? const {};
    if (ex.isNotEmpty) lines.add('对外接口：${ex.entries.map((e) => '${e.key}（${(e.value as Map?)?['kind']}）').join('、')}');
    if (lines.isEmpty) return;
    b.writeln('\n声明：');
    for (final l in lines) {
      b.writeln('- $l');
    }
  }

  /// 关掉制作环境（连同传进来的类型检查）。
  void dispose() {
    _fail('制作环境已关闭');
    _types?.dispose();
    _inbox.close();
    _errors.close();
  }
}

/// 制作环境的 isolate：QuickJS 里跑 studio.js。
void _work((SendPort, String, String) args) {
  final (reply, studio, setup) = args;
  // just-bash 用 TextEncoder/Decoder。单个任务（一条命令里的一段）超过 10 秒中断。
  final js = QuickJsRuntime2(
    autoExecutePendingJobs: false,
    timeout: 10000,
    webApis: JsWebApis(modules: {JsWebModule.core, JsWebModule.encoding}),
  );
  for (final (code, name) in [(studio, 'studio.js'), ('__studioStart(${jsonEncode(setup)})', 'start')]) {
    final r = js.evaluate(code, name: name);
    if (r.isError) {
      reply.send(('fatal', '$name：${r.stringResult}'));
      js.dispose();
      return;
    }
  }

  var running = 0; // 在跑的命令数
  var hostCalls = 0; // 交给宿主还没回的
  Timer? poll;

  void pump() {
    js.executePendingJobs();
    final taken = js.evaluate('__studioTake()');
    if (taken.isError) {
      reply.send(('fatal', taken.stringResult));
      return;
    }
    for (final m in (jsonDecode(taken.stringResult) as List<Object?>).cast<Map<String, Object?>>()) {
      switch (m['type']) {
        case 'host':
          hostCalls++;
          reply.send(('host', m['id']! as int, jsonEncode(m['call'])));
        case 'done':
          running--;
          reply.send(('done', m['id']! as int, jsonEncode(m['result'])));
      }
    }
    // 命令还在跑、也不在等宿主：可能在等计时器，过一会儿再看。
    poll?.cancel();
    if (running > 0 && hostCalls == 0) poll = Timer(const Duration(milliseconds: 2), pump);
  }

  final inbox = ReceivePort();
  reply.send(inbox.sendPort);
  inbox.listen((m) {
    switch (m) {
      case ('exec', final int id, final String command):
        running++;
        js.evaluate('__studioExec($id, ${jsonEncode(command)})');
        pump();
      case ('reply', final int id, final String json):
        hostCalls--;
        js.evaluate('__hostReply($id, ${jsonEncode(json)})');
        pump();
      case ('put', final int id, final String path, final String? content):
        js.evaluate('__studioPut(${jsonEncode(path)}, ${jsonEncode(content)})');
        js.executePendingJobs();
        reply.send(('done', id, '{}'));
      case ('compile', final int id, final String entry):
        final r = js.evaluate('__studioCompile(${jsonEncode(entry)})');
        reply.send(('done', id, r.isError ? jsonEncode({'ok': false, 'problems': [{'file': entry, 'message': r.stringResult}]}) : r.stringResult));
      case null:
        poll?.cancel();
        inbox.close();
        js.dispose();
    }
  });
}
