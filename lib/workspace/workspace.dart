/// 共用外壳：一个 bash（just-bash，跑在单独 isolate 的 QuickJS 里）加一张挂载表。
///
/// Remi 和建应用都用它，打在同一个 assets/miniapp/shell.js 里，开环境时用 profile 分：
/// studio 带 rucgo 和编译（见 [MiniStudio]），remi 只有外壳。挂载有两种：[MemoryMount] 是一组
/// 内存里的文件（/sdk、/skills 这类），[DirMount] 是一个真实文件夹（/app 草稿、/work 工作区、
/// `/apps/<id>` 装上的应用），读写经同步桥 `rucgo.fs` 落到 [DirFs]，只读和上限由它守。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_qjs_next/flutter_qjs.dart';

import 'dir_fs.dart';

/// 挂在 [at]（如 /app）的一块。
sealed class Mount {
  const Mount(this.at, {this.readOnly = false});

  final String at;
  final bool readOnly;
}

/// 内存里的一组文件，路径相对 [at]。
class MemoryMount extends Mount {
  const MemoryMount(super.at, this.files, {super.readOnly});

  final Map<String, String> files;
}

/// 一个真实文件夹。[limits] 里的 readOnly 以 [readOnly] 为准。
class DirMount extends Mount {
  const DirMount(super.at, this.path, {super.readOnly, this.limits = const DirLimits()});

  final String path;
  final DirLimits limits;
}

/// 一条命令的结果。[wrote] 是这条命令写过的挂载点（如 /app）。
class ShellResult {
  const ShellResult({required this.stdout, required this.stderr, required this.exitCode, this.wrote = const []});

  factory ShellResult.fromJson(Map<String, Object?> j) => ShellResult(
        stdout: j['stdout'] as String? ?? '',
        stderr: j['stderr'] as String? ?? '',
        exitCode: j['exitCode'] as int? ?? 1,
        wrote: (j['wrote'] as List<Object?>? ?? const []).cast<String>(),
      );

  final String stdout;
  final String stderr;
  final int exitCode;
  final List<String> wrote;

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

/// 文件工具读写失败：[code] 是 ENOENT、EROFS 这类，[message] 是外壳给的整句。
class WorkspaceFsError implements Exception {
  const WorkspaceFsError(this.code, this.message);

  final String? code;
  final String message;

  @override
  String toString() => message;
}

/// 外壳的一份环境。用完 [dispose]。
class Workspace {
  Workspace._(this._onHost, this._mounts);

  final Future<Map<String, Object?>> Function(Map<String, Object?> call)? _onHost;
  final List<Mount> _mounts;
  final _inbox = ReceivePort();
  final _errors = ReceivePort();
  SendPort? _worker;
  Isolate? _isolate;
  int _next = 1;
  final _waiting = <int, Completer<Map<String, Object?>>>{};
  String? _broken;

  /// 正在跑的 python 有几个。
  int _pythons = 0;

  /// 一条命令最多跑多久（含试画、跑测试）。超了整个环境作废，要重开。python 有自己的时限，它在跑时
  /// 不算在这里面。
  static const execTimeout = Duration(seconds: 90);

  /// [shell] 是 assets/miniapp/shell.js 的内容。[profile] 是 studio 或 remi；[apps] 只有 studio 用
  /// （已安装应用的对外接口）。外壳要宿主做的事（studio 的试画、跑代码）交给 [onHost]。
  static Future<Workspace> start({
    required String shell,
    required String profile,
    required List<Mount> mounts,
    String? cwd,
    Map<String, Object?> apps = const {},
    Future<Map<String, Object?>> Function(Map<String, Object?> call)? onHost,
    String debugName = 'workspace',
  }) async {
    final w = Workspace._(onHost, mounts);
    final ready = Completer<void>();
    w._inbox.listen((m) {
      switch (m) {
        case final SendPort worker:
          w._worker = worker;
          ready.complete();
        case ('host', final int id, final String call):
          w._host(id, jsonDecode(call) as Map<String, Object?>);
        case ('done', final int id, final String json):
          w._waiting.remove(id)?.complete(jsonDecode(json) as Map<String, Object?>);
        case ('fatal', final String text):
          w._fail(text);
          if (!ready.isCompleted) ready.complete();
      }
    });
    w._errors.listen((m) {
      w._fail('${(m as List).first}');
      if (!ready.isCompleted) ready.complete();
    });
    // 文件夹挂载在 JS 那边只记编号，路径和规矩留在 Dart 这边。
    final dirs = <(String, Map<String, Object?>)>[];
    final specs = [
      for (final m in mounts)
        switch (m) {
          MemoryMount(:final files) => {'at': m.at, 'files': files, 'readOnly': m.readOnly},
          DirMount(:final path, :final limits) => () {
              dirs.add((path, {...limits.toJson(), 'readOnly': m.readOnly}));
              return {'at': m.at, 'dir': dirs.length - 1, 'readOnly': m.readOnly};
            }(),
        },
    ];
    final setup = jsonEncode({'profile': profile, 'mounts': specs, 'cwd': ?cwd, 'apps': apps});
    w._isolate = await Isolate.spawn(_work, (w._inbox.sendPort, shell, setup, dirs),
        debugName: debugName, onError: w._errors.sendPort);
    await ready.future;
    if (w._broken case final String why) throw StateError('环境起不来：$why');
    return w;
  }

  /// 环境坏了（超时、崩溃、关了）的原因；坏了之后都直接报错。
  String? get broken => _broken;

  /// 跑一条 bash 命令。
  Future<ShellResult> exec(String command) async =>
      ShellResult.fromJson(await _ask((id) => ('exec', id, command), execTimeout));

  /// 读一个文件，不存在为 null。是文件夹、出不去等失败抛 [WorkspaceFsError]。
  Future<String?> read(String path) async => (await _fs('read', path))['content'] as String?;

  /// [path] 在哪个真实文件夹里：挂载与其中的相对路径（以 / 开头）。在内存里的为空。
  (DirMount, String)? _onDisk(String path) {
    Mount? best;
    for (final m in _mounts) {
      if ((path == m.at || path.startsWith('${m.at}/')) && m.at.length > (best?.at.length ?? 0)) best = m;
    }
    return best is DirMount ? (best, path.substring(best.at.length)) : null;
  }

  /// 按字节读一个文件，不经过外壳，图片、PDF 这类大文件用它。不存在、或只在内存里（只有文字）为空。
  /// [path] 是去掉了 . 与 .. 的绝对路径。
  Future<Uint8List?> readBytes(String path) async {
    final (mount, rest) = _onDisk(path) ?? (null, '');
    if (mount == null) return null;
    try {
      return DirFs(mount.path, mount.limits).bytes(rest);
    } on DirFsError catch (e) {
      if (e.code == 'ENOENT') return null;
      throw WorkspaceFsError(e.code, e.detail ?? e.code);
    }
  }

  /// 写一个文件（缺的上级文件夹一起建）。只读、超上限等失败抛 [WorkspaceFsError]。
  Future<void> write(String path, String content) => _fs('write', path, content);

  Future<Map<String, Object?>> _fs(String op, String path, [String? content]) async {
    final r = await _ask((id) => ('fs', id, op, path, content), const Duration(seconds: 15));
    if (r['error'] case final String message) throw WorkspaceFsError(r['code'] as String?, message);
    return r;
  }

  /// 编译 /app（只 studio 有）：`{ok, code}` 或 `{ok: false, problems}`。给了 [files] 时编它们
  /// （相对 /app），不读文件夹。
  Future<Map<String, Object?>> compile({String entry = 'App.tsx', Map<String, String>? files}) =>
      _ask((id) => ('compile', id, entry, files == null ? null : jsonEncode(files)), const Duration(seconds: 30));

  Future<Map<String, Object?>> _ask(Object Function(int id) message, Duration timeout) async {
    if (_broken case final String why) throw StateError(why);
    final id = _next++;
    final c = _waiting[id] = Completer<Map<String, Object?>>();
    _worker!.send(message(id));
    var used = Duration.zero;
    const step = Duration(seconds: 1);
    final clock = Timer.periodic(step, (_) {
      if (_pythons > 0 || (used += step) < timeout || c.isCompleted) return;
      final why = '超过 ${timeout.inSeconds} 秒没有结束';
      _waiting.remove(id);
      _fail(why);
      c.completeError(TimeoutException(why));
    });
    return c.future.whenComplete(clock.cancel);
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
    final python = call['op'] == 'python';
    if (python) _pythons++;
    try {
      reply = await (_onHost?.call(call) ?? Future.value({'ok': false, 'text': '这里没有宿主'}));
    } catch (e) {
      reply = {'ok': false, 'text': '$e', 'stdout': '', 'stderr': '$e\n', 'exitCode': 1};
    } finally {
      if (python) _pythons--;
    }
    _worker?.send(('reply', id, jsonEncode(reply)));
  }

  /// 关掉环境。
  void dispose() {
    _fail('环境已关闭');
    _inbox.close();
    _errors.close();
  }
}

/// 环境的 isolate：QuickJS 里跑 shell.js，文件夹挂载在这里读写。
void _work((SendPort, String, String, List<(String, Map<String, Object?>)>) args) {
  final (reply, shell, setup, dirs) = args;
  // just-bash 用 TextEncoder/Decoder。单个任务（一条命令里的一段）超过 10 秒中断。
  final js = QuickJsRuntime2(
    autoExecutePendingJobs: false,
    timeout: 10000,
    webApis: JsWebApis(modules: {JsWebModule.core, JsWebModule.encoding}),
  );
  final fs = [for (final (path, limits) in dirs) DirFs(path, DirLimits.fromJson(limits))];
  js.onMessage('rucgo.fs', (message) {
    final [op, dir as int, ...rest] = message as List;
    return fs[dir].handle([op, ...rest]);
  });
  for (final (code, name) in [(shell, 'shell.js'), ('__shellStart(${jsonEncode(setup)})', 'start')]) {
    final r = js.evaluate(code, name: name);
    if (r.isError) {
      reply.send(('fatal', '$name：${r.stringResult}'));
      js.dispose();
      return;
    }
  }

  var running = 0; // 在跑的事
  var hostCalls = 0; // 交给宿主还没回的
  Timer? poll;

  void pump() {
    js.executePendingJobs();
    final taken = js.evaluate('__shellTake()');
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
    // 还在跑、也不在等宿主：可能在等计时器，过一会儿再看。
    poll?.cancel();
    if (running > 0 && hostCalls == 0) poll = Timer(const Duration(milliseconds: 2), pump);
  }

  void start(String code) {
    running++;
    final r = js.evaluate(code);
    if (r.isError) {
      reply.send(('fatal', r.stringResult));
      return;
    }
    pump();
  }

  final inbox = ReceivePort();
  reply.send(inbox.sendPort);
  inbox.listen((m) {
    switch (m) {
      case ('exec', final int id, final String command):
        start('__shellExec($id, ${jsonEncode(command)})');
      case ('fs', final int id, final String op, final String path, final String? content):
        start('__shellFs($id, ${jsonEncode(op)}, ${jsonEncode(path)}, ${jsonEncode(content)})');
      case ('compile', final int id, final String entry, final String? files):
        start('__shellCompile($id, ${jsonEncode(entry)}, ${jsonEncode(files)})');
      case ('reply', final int id, final String json):
        hostCalls--;
        js.evaluate('__hostReply($id, ${jsonEncode(json)})');
        pump();
      case null:
        poll?.cancel();
        inbox.close();
        js.dispose();
    }
  });
}
