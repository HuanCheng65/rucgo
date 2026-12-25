/// 过程排成一行行字：同类的几步并成一行。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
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
      step('c', 'campus_read', const CampusReadTopic(null)),
      step('d', 'campus_read', const CampusReadTopic(null)),
      step('e', 'message_agent', const TellMainTopic()),
      step('f', 'weather', const WeatherTopic(null), done: false),
      step('g', 'message_agent', const TellMainTopic()),
    ]);
    expect([for (final l in lines) l.count], [2, 2, 1, 1]);
    expect(lines.first.text, endsWith('，2 次'));
    expect(lines[1].text, '读了 2 个网页');
    expect([for (final l in lines) l.live], [false, false, false, true]);
  });
}
