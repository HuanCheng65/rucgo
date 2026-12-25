import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/todo.dart';

const _items = [
  {'text': '找出今年入职的老师', 'status': 'done'},
  {'text': '核对每位老师的入职时间', 'status': 'in_progress'},
  {'text': '写成名单', 'status': 'pending'},
];

void main() {
  test('清单：写错的说清哪里不对', () {
    expect(WorkStep.read(_items).map((s) => s.done), [true, false, false]);
    expect(WorkStep.result(WorkStep.read(_items)), '清单已更新，还有 2 项');
    for (final bad in [
      null,
      ['写成名单'],
      [
        {'text': '写成名单', 'status': 'doing'},
      ],
    ]) {
      expect(() => WorkStep.read(bad), throwsA(isA<ToolArgumentError>()));
    }
  });

  test('多次操作没有更新才提醒，提醒过重新计数；全部做完不提醒', () {
    final steps = WorkSteps(nudgeAfter: 2)..update(WorkStep.read(_items));
    expect(steps.worked(), isNull);
    expect(steps.worked(), contains('「核对每位老师的入职时间」'));
    expect(steps.worked(), isNull);
    steps.update(const [WorkStep('写成名单', 'done')]);
    expect([steps.worked(), steps.worked()], [null, null]);
  });

  test('停下以后接着办：清单从历史里最后一次写对的接上', () async {
    ChatMessage call(String arguments) =>
        ChatMessage.assistant('', toolCalls: [ToolCall(id: 't', name: todoName, arguments: arguments)]);
    final steps = WorkSteps(nudgeAfter: 2, history: [
      call('{"items":[{"text":"旧的一步","status":"pending"}]}'),
      call('{"items":[{"text":"写成名单","status":"in_progress"}]}'),
      call('{"items":"写错了"}'),
    ]);
    expect(steps.all.single.text, '写成名单');
    expect(await stepsHandoff(() => steps.all).read(), '<steps>\n- [>] 写成名单\n</steps>');
  });
}
