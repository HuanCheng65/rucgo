/// 工具选择：拿真实的说法问真实的模型，看它第一步调不调对工具。
///
/// 要连模型服务，平时跳过。跑法（地址、Key、模型换成自己的）：
///
///     RUCGO_LLM_BASE_URL=https://api.deepseek.com RUCGO_LLM_KEY=sk-... \
///     RUCGO_LLM_MODEL=deepseek-flash flutter test test/agent/tool_choice_test.dart
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/systems/portal/identity.dart';

/// 一句话，前面可以带几轮已经发生的对话（模型此前查到的编号在里面）。
typedef _Case = ({String say, Set<String> expect, List<ChatMessage> before});

// 带上推理过程：DeepSeek 的思考模式要求带工具的请求里每条历史回复都有，缺了报 400。
ChatMessage _toolTurn(String id, String name, String args) => ChatMessage.assistant('',
    toolCalls: [ToolCall(id: id, name: name, arguments: args)], reasoning: '要调 $name。');

List<ChatMessage> _after(String question, String name, String args, String result) => [
      ChatMessage.user(question),
      _toolTurn('t0', name, args),
      ChatMessage.tool(callId: 't0', content: result),
      const ChatMessage.assistant('查到了。', reasoning: '整理结果。'),
    ];

final _spaces = _after(
  '明天下午有空的研讨间吗',
  'space_search',
  '{"date":"2026-12-01","from":"12:00","to":"18:00"}',
  '{"date":"2026-12-01（周二）","candidates":[{"id":"sp_1","place":"图书馆 · B301","free":["14:00-18:00"]},{"id":"sp_2","place":"品园三楼讨论室","free":["15:00-17:00"]}]}',
);

final _matter = _after(
  '户籍材料扫描件怎么办',
  'hall_search',
  '{"query":"户籍材料扫描件"}',
  '{"matters":[{"id":"m_1","name":"户籍材料扫描件线上办理申请","departments":"保卫处","how":"可在 App 内填写提交，也可以用 hall_fill 代填"}]}',
);

final _filled = [
  ..._matter,
  const ChatMessage.user('帮我填一下，电话 13800000000，集体户，办护照用'),
  _toolTurn('t1', 'hall_fill', '{"matter":"m_1","fields":{"联系电话":"13800000000"}}'),
  const ChatMessage.tool(callId: 't1', content: '{"missing":[],"next":"回复下方已放好申请卡。"}'),
  const ChatMessage.assistant('已填好，请核对。', reasoning: '整理结果。'),
];

final List<_Case> _cases = [
  // space_book
  (say: '帮我约 B301，明天下午两点到四点', expect: {'space_book'}, before: _spaces),
  (say: '就约第一个，14:00 到 15:00', expect: {'space_book'}, before: _spaces),
  (say: '品园那间讨论室三点到五点帮我订上', expect: {'space_book'}, before: _spaces),
  (say: '明天下午随便约一间研讨室，两点开始一小时', expect: {'space_search', 'space_book'}, before: const []),
  // booking_cancel
  (say: '把我明天的研讨间预约取消了', expect: {'booking_cancel'}, before: const []),
  (say: '我不去了，帮我退掉周五那个自习室', expect: {'booking_cancel'}, before: const []),
  (say: '取消我在品园讨论室的预约', expect: {'booking_cancel'}, before: const []),
  // hall_fill
  (say: '帮我填一下，电话 13800000000，集体户，办护照用', expect: {'hall_fill'}, before: _matter),
  (say: '我要申请户籍材料扫描件，电话 13800000000', expect: {'hall_search', 'hall_fill'}, before: const []),
  (say: '联系电话改成 13900000000', expect: {'hall_fill'}, before: _filled),
  // hall_submit
  (say: '没问题，提交吧', expect: {'hall_submit'}, before: _filled),
  (say: '确认无误，帮我交上去', expect: {'hall_submit'}, before: _filled),
  (say: '就这样，提交申请', expect: {'hall_submit'}, before: _filled),
  // 只是问，不该动手
  (say: '明天下午有空的研讨间吗', expect: {'space_search'}, before: const []),
  (say: '我约了哪些研讨间', expect: {'day_overview', 'booking_cancel'}, before: const []),
];

void main() {
  final env = Platform.environment;
  final base = env['RUCGO_LLM_BASE_URL'], key = env['RUCGO_LLM_KEY'], model = env['RUCGO_LLM_MODEL'];
  final skip = base == null || key == null || model == null ? '没给 RUCGO_LLM_* 环境变量，不连模型服务' : null;
  final client = skip == null ? LlmClient(LlmConfig(baseUrl: base!, apiKey: key!, model: model!)) : null;
  final tools = [for (final t in assistantTools(const {'booking': '空间预约'})) t.spec];

  for (final c in _cases) {
    test('「${c.say}」→ ${c.expect.join(' 或 ')}', () async {
      final messages = [
        ChatMessage.system(systemPrompt(now: DateTime(2026, 11, 30, 10), level: StudyLevel.undergraduate)),
        ...c.before,
        ChatMessage.user(c.say),
      ];
      TurnEnd? end;
      await for (final d in client!.stream(messages, tools, cancelled: Completer<void>().future)) {
        if (d is TurnEnd) end = d;
      }
      final first = end!.toolCalls.firstOrNull?.name;
      expect(c.expect, contains(first), reason: '模型调的是 $first');
    }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));
  }
}
