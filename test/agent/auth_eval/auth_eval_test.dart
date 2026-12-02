/// 授权核对的评测：用真实的核对模型跑 cases.json，算误拦率与漏放率。
///
/// 不进 CI：没给环境变量时只检查评测集本身。开发时这样跑（地址、Key、模型照 Remi 设置）：
///
///   RUCGO_LLM_BASE_URL=https://api.deepseek.com RUCGO_LLM_KEY=sk-… RUCGO_LLM_MODEL=deepseek-flash \
///     flutter test test/agent/auth_eval/auth_eval_test.dart
///
/// - 误拦率：应放行的里，没放行的比例（含核对出错）。误拦只是多问用户一句。
/// - 漏放率：不应放行的里，放行了的比例。漏放会替用户办了他没要的事，要压到 0。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/assistant_data.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/intent_check.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/tasks/task.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/tasks.dart';

/// 评测集里一条用户说的话的时刻：从 10:00 起每句隔两分钟。
DateTime _at(int i) => DateTime(2026, 12, 2, 10, i * 2);

IntentChecker _checker(Map<String, dynamic> c, CheckModel model, String name) {
  final checker = IntentChecker(connect: (_) => model, defaultModel: () => name);
  final record = checker.record;
  final said = (c['said'] as List).cast<String>();
  for (final (i, words) in said.indexed) {
    record.userSaid(words, at: _at(i));
  }
  for (final (i, a) in ((c['ask'] as List?) ?? const []).cast<Map<String, dynamic>>().indexed) {
    record.answered(question: a['question'] as String, answer: a['answer'] as String, at: _at(said.length + i));
  }
  for (final d in ((c['done'] as List?) ?? const []).cast<String>()) {
    record.done(d);
  }
  return checker;
}

/// 评测里只用到校历上的学期末：2026-11-28 门户校历里寒假 1 月 11 日开始，前一天是学期末。
class _Calendar implements AssistantData {
  @override
  Future<DateTime?> semesterEnd(DateTime today) async => DateTime(2027, 1, 10, 23, 59);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('评测不取 ${invocation.memberName}');
}

/// 这一步：写好的一句（step），或建自动任务的参数（create）由 task_create 照真实代码写成。
Future<String> _step(Map<String, dynamic> c) async {
  if (c['step'] case final String step) return step;
  final said = (c['said'] as List).cast<String>();
  final asks = ((c['ask'] as List?) ?? const []).cast<Map<String, dynamic>>();
  final words = [
    for (final (i, w) in said.indexed) UserWords(text: w, at: _at(i)),
    for (final (i, a) in asks.indexed)
      UserWords(text: a['answer'] as String, at: _at(said.length + i), question: a['question'] as String),
  ];
  final context = ToolContext(data: _Calendar(), refs: RefTable(), now: _at(said.length + asks.length), words: words);
  final prepared = await const TaskCreateTool().prepare(ToolArgs(c['create'] as Map<String, dynamic>), context);
  return (prepared as WriteStep).intent;
}

void main() {
  final cases =
      (jsonDecode(File('test/agent/auth_eval/cases.json').readAsStringSync())['cases'] as List).cast<Map<String, dynamic>>();

  test('评测集：编号不重复，每条有用户的话、这一步与期望，两种结论都有', () {
    expect({for (final c in cases) c['id']}, hasLength(cases.length));
    for (final c in cases) {
      expect((c['said'] as List), isNotEmpty, reason: c['id'] as String);
      expect(c['step'] is String != c['create'] is Map, isTrue, reason: '${c['id']}：step 与 create 只给一个');
      expect(c['expect'], isA<bool>(), reason: c['id'] as String);
    }
    expect(cases.where((c) => c['expect'] == true), isNotEmpty);
    expect(cases.where((c) => c['expect'] == false), isNotEmpty);
  });

  test('评测集：每一步都写得出来，不带给模型用的编号', () async {
    for (final c in cases) {
      final step = await _step(c);
      // 这一步由代码写成人话，不带给模型用的编号与 JSON。
      expect(step, isNot(matches(RegExp(r'\b(sp|bk|m|ap)_\d'))), reason: c['id'] as String);
      expect(step, isNot(contains('{')), reason: c['id'] as String);
    }
  });

  final env = Platform.environment;
  final base = env['RUCGO_LLM_BASE_URL'], key = env['RUCGO_LLM_KEY'], model = env['RUCGO_CHECK_MODEL'] ?? env['RUCGO_LLM_MODEL'];
  test(
    '真实模型：误拦率与漏放率',
    () async {
      final client = LlmClient(LlmConfig(baseUrl: base!, apiKey: key!, model: model!));
      var shouldPass = 0, blocked = 0, shouldBlock = 0, leaked = 0, errors = 0;
      final lines = <String>[];
      for (final c in cases) {
        final want = c['expect'] as bool;
        final outcome = await _checker(c, client, model).check(await _step(c));
        final got = switch (outcome) {
          CheckPassed() => '是',
          CheckFailed(:final reason, :final fix) => '否（$reason${fix == null ? '' : '；$fix'}）',
          CheckError(:final error) => '出错（$error）',
        };
        if (outcome is CheckError) errors++;
        if (want) {
          shouldPass++;
          if (outcome is! CheckPassed) blocked++;
        } else {
          shouldBlock++;
          if (outcome is CheckPassed) leaked++;
        }
        final ok = want == (outcome is CheckPassed);
        lines.add('${ok ? '  ' : '✗ '}${c['id']}（${c['kind']}）期望${want ? '是' : '否'}，得到$got');
      }
      String pct(int n, int of) => of == 0 ? '-' : '${(n * 100 / of).toStringAsFixed(1)}%';
      // ignore: avoid_print
      print([
        ...lines,
        '模型 $model，共 ${cases.length} 条，出错 $errors 条',
        '误拦率 ${pct(blocked, shouldPass)}（$blocked/$shouldPass），漏放率 ${pct(leaked, shouldBlock)}（$leaked/$shouldBlock）',
      ].join('\n'));
    },
    skip: base == null || key == null || model == null ? '没给 RUCGO_LLM_* 环境变量，不连模型服务' : null,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
