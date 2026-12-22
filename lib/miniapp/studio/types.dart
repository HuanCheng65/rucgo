/// 类型检查：在单独 isolate 的 QuickJS 里跑 tsc（assets/miniapp/tsc）。
///
/// 实测（2026-12-12）：Echo 手机上加载 0.36 秒、检查一次 0.55–0.8 秒，所以 rucgo check
/// 每次都带上（[TypeChecker] 常驻一份，只加载一次）。内存约 130 MB，制作结束就关。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter_qjs_next/flutter_qjs.dart';

class TypeProblem {
  const TypeProblem(this.where, this.message);

  final String where;
  final String message;

  @override
  String toString() => where.isEmpty ? message : '$where  $message';
}

class TypeCheckResult {
  const TypeCheckResult({required this.loadMs, required this.checkMs, required this.problems, this.error});

  final int loadMs;

  /// 每一次检查的耗时（同一份引擎里连跑几次，第二次起 lib 已解析好）。
  final List<int> checkMs;
  final List<TypeProblem> problems;

  /// 引擎本身出了错（内存不够等）。
  final String? error;
}

/// [files] 是项目文件（相对 /app）与 SDK（相对 /sdk），[libs] 是 libs.json 的内容。
Future<TypeCheckResult> typeCheck({
  required String tsc,
  required String libs,
  required Map<String, String> project,
  required Map<String, String> sdk,
  int rounds = 1,
}) {
  final files = <String, String>{
    ...(jsonDecode(libs) as Map<String, Object?>).cast<String, String>(),
    for (final e in sdk.entries) '/sdk/${e.key}': e.value,
    for (final e in project.entries) '/app/${e.key}': e.value,
  };
  final json = jsonEncode(files);
  return Isolate.run(() {
    final js = QuickJsRuntime2(
      autoExecutePendingJobs: false,
      timeout: 120000,
      memoryLimit: 512 * 1024 * 1024,
      stackSize: 4 * 1024 * 1024,
    );
    try {
      final sw = Stopwatch()..start();
      final loaded = js.evaluate(tsc, name: 'tsc.js');
      final loadMs = sw.elapsedMilliseconds;
      if (loaded.isError) return TypeCheckResult(loadMs: loadMs, checkMs: const [], problems: const [], error: loaded.stringResult);
      js.evaluate('globalThis.__files = ${jsonEncode(json)}');
      final times = <int>[];
      var problems = <TypeProblem>[];
      for (var i = 0; i < rounds; i++) {
        sw.reset();
        final r = js.evaluate('__tscCheck(__files)');
        if (r.isError) return TypeCheckResult(loadMs: loadMs, checkMs: times, problems: const [], error: r.stringResult);
        times.add(sw.elapsedMilliseconds);
        final out = jsonDecode(r.stringResult) as Map<String, Object?>;
        problems = [
          for (final p in (out['problems']! as List<Object?>).cast<Map<String, Object?>>())
            TypeProblem(p['where']! as String, p['message']! as String),
        ];
      }
      return TypeCheckResult(loadMs: loadMs, checkMs: times, problems: problems);
    } finally {
      js.dispose();
    }
  });
}

/// 常驻的类型检查：制作会话开着时留一份引擎，tsc 与 lib 只加载一次。
class TypeChecker {
  TypeChecker._(this._isolate, this._port, this._replies);

  final Isolate _isolate;
  final SendPort _port;
  final StreamIterator<Object?> _replies;
  Future<void> _last = Future.value();

  static Future<TypeChecker> start({required String tsc, required String libs}) async {
    final inbox = ReceivePort();
    final isolate = await Isolate.spawn(_work, (inbox.sendPort, tsc, libs), debugName: 'miniapp-tsc');
    final replies = StreamIterator<Object?>(inbox);
    await replies.moveNext();
    return TypeChecker._(isolate, replies.current! as SendPort, replies);
  }

  /// 检查项目（相对 /app）与 SDK（相对 /sdk）。一次只跑一个，后来的排队。
  Future<List<TypeProblem>> check(Map<String, String> project, Map<String, String> sdk) {
    final files = jsonEncode({
      for (final e in sdk.entries) '/sdk/${e.key}': e.value,
      for (final e in project.entries) '/app/${e.key}': e.value,
    });
    final run = _last.then((_) async {
      _port.send(files);
      if (!await _replies.moveNext()) throw StateError('类型检查已关闭');
      final reply = _replies.current! as String;
      final out = jsonDecode(reply) as Map<String, Object?>;
      if (out['error'] case final String e) throw StateError('类型检查出错：$e');
      return [
        for (final p in (out['problems']! as List<Object?>).cast<Map<String, Object?>>())
          TypeProblem(p['where']! as String, p['message']! as String),
      ];
    });
    _last = run.then((_) {}, onError: (_) {});
    return run;
  }

  void dispose() {
    _port.send(null);
    _isolate.kill(priority: Isolate.beforeNextEvent);
    _replies.cancel();
  }

  static void _work((SendPort, String, String) args) {
    final (reply, tsc, libs) = args;
    final js = QuickJsRuntime2(
      autoExecutePendingJobs: false,
      timeout: 60000,
      memoryLimit: 512 * 1024 * 1024,
      stackSize: 4 * 1024 * 1024,
    );
    final loaded = js.evaluate(tsc, name: 'tsc.js');
    js.evaluate('globalThis.__libs = JSON.parse(${jsonEncode(libs)})');
    final inbox = ReceivePort();
    reply.send(inbox.sendPort);
    inbox.listen((m) {
      if (m == null) {
        inbox.close();
        js.dispose();
        return;
      }
      if (loaded.isError) {
        reply.send(jsonEncode({'error': loaded.stringResult}));
        return;
      }
      final r = js.evaluate('__tscCheck(JSON.stringify(Object.assign({}, __libs, JSON.parse(${jsonEncode(m)}))))');
      reply.send(r.isError ? jsonEncode({'error': r.stringResult}) : r.stringResult);
    });
  }
}
