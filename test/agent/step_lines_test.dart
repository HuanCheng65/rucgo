/// 过程排成一行行字：同类的几步并成一行。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/todo.dart';
import 'package:rucgo/l10n/l10n_zh.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/ui/assistant/step_lines.dart';

void main() {
  StepView step(String id, String tool, StepTopic topic, {bool done = true}) => StepView(
        call: ToolCall(id: id, name: tool, arguments: '{}'),
        topic: topic,
        retryable: true,
        run: done ? const ToolRun(content: '', output: ToolOutput(data: null)) : null,
      );

  test('同一样东西连着查几次并成一行，最后交结果的消息不列', () {
    final lines = stepLines(L10nZh(), [
      step('a', 'campus_search', const CampusSearchTopic('新入职')),
      step('b', 'campus_search', const CampusSearchTopic('新入职')),
      step('c', 'web_fetch', const CampusReadTopic(null)),
      step('d', 'web_fetch', const CampusReadTopic(null)),
      step('e', 'message_agent', const TellMainTopic()),
      step('f', 'weather', const WeatherTopic(null), done: false),
      step('g', 'message_agent', const TellMainTopic()),
    ]);
    expect([for (final l in lines) l.count], [2, 2, 1, 1]);
    expect(lines.first.text, endsWith('，2 次'));
    expect(lines[1].text, '读了 2 个网页');
    expect([for (final l in lines) l.live], [false, false, false, true]);
  });

  StepView todo(String id, List<(String, String)> items) => StepView(
        call: ToolCall(
          id: id,
          name: todoName,
          arguments: jsonEncode({'items': [for (final (text, status) in items) {'text': text, 'status': status}]}),
        ),
        topic: const StepsTopic(),
        retryable: true,
        run: const ToolRun(content: '', output: ToolOutput(data: null)),
      );

  test('每一步归在当时正在做的那一项下面；那一项改了写法的，按排在第几归', () {
    final parts = workParts(L10nZh(), [
      step('a', 'campus_search', const CampusSearchTopic('教师')),
      todo('t1', [('找名单', 'in_progress'), ('核对时间', 'pending'), ('写成名单', 'pending')]),
      step('b', 'web_fetch', const CampusReadTopic(null)),
      todo('t2', [('找名单', 'done'), ('核对时间', 'in_progress'), ('写成名单', 'pending')]),
      step('c', 'web_fetch', const CampusReadTopic(null)),
      step('d', 'web_fetch', const CampusReadTopic(null)),
      todo('t3', [('找名单', 'done'), ('核对入职时间', 'done'), ('写成名单', 'in_progress')]),
      step('e', 'message_agent', const TellMainTopic()),
      todo('t4', [('找名单', 'done'), ('核对入职时间', 'done'), ('写成名单', 'done')]),
    ]);
    expect([for (final p in parts) p.step.text], ['找名单', '核对入职时间', '写成名单']);
    expect([for (final p in parts) p.lines.length], [2, 1, 0]);
    expect(parts[1].lines.single.text, '读了 2 个网页');
  });

  test('没列清单的没有这一份；接着办的先用上次的清单', () {
    final trace = [step('a', 'campus_search', const CampusSearchTopic('教师'))];
    expect(workParts(L10nZh(), trace), isEmpty);
    final parts = workParts(L10nZh(), trace, from: const [WorkStep('找名单', 'done'), WorkStep('核对时间', 'in_progress')]);
    expect([for (final p in parts) p.lines.length], [0, 1]);
  });

  test('写到第几项', () {
    expect(workProgress(const []), isNull);
    expect(workProgress(const [WorkStep('甲', 'done'), WorkStep('乙', 'in_progress')]), (text: '乙', at: 2, of: 2));
    expect(workProgress(const [WorkStep('甲', 'pending'), WorkStep('乙', 'pending')]), (text: null, at: 1, of: 2));
  });
}
