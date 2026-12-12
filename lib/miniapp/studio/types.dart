/// 类型检查：在单独 isolate 的 QuickJS 里跑 tsc（assets/miniapp/tsc）。
///
/// 现在只给调试页测速：电脑上加载约 0.7 秒、检查一次约 1.4–2 秒、要约 130 MB 内存，
/// 手机上的数字定了再决定要不要放进 rucgo check。
library;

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
