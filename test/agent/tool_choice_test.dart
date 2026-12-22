/// 工具选择：拿真实的说法问真实的模型，看它第一步调不调对工具。
///
/// 要连模型服务，平时跳过。跑法（地址、Key、模型换成自己的）：
///
///     RUCGO_LLM_BASE_URL=https://api.deepseek.com RUCGO_LLM_KEY=sk-... \
///     RUCGO_LLM_MODEL=deepseek-flash flutter test test/agent/tool_choice_test.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/code_mode.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/systems/portal/identity.dart';

import 'fake_data.dart' show testDirectory;
import 'assistant_tools.dart';

/// 一句话，前面可以带几轮已经发生的对话（模型此前查到的编号在里面）。[expect] 是第一
/// 步可以调的工具，[none] 表示这一步不该调工具、直接用文字问或答；[args] 给了就再看
/// 第一个调用的参数对不对（默认值从哪来）。
typedef _Case = ({String say, Set<String> expect, List<ChatMessage> before, bool Function(Map<String, dynamic>)? args});

/// 第一步不调工具。
const none = '（不调工具）';

/// 一问的用户消息，与 App 发的同一种写法。
String _say(String text) => userMessage(
      now: DateTime(2026, 11, 30, 10),
      level: StudyLevel.undergraduate,
      events: const [],
      text: text,
      memory: '- mem_1：约研讨间常和 2023000001、2023000002 一起\n- mem_2：联系电话 13800000000',
    );

// 带上推理过程：DeepSeek 的思考模式要求带工具的请求里每条历史回复都有，缺了报 400。
ChatMessage _toolTurn(String id, String name, String args) => ChatMessage.assistant('',
    toolCalls: [ToolCall(id: id, name: name, arguments: args)], reasoning: '要调 $name。');

List<ChatMessage> _after(String question, String name, String args, String result) => [
      ChatMessage.user(_say(question)),
      _toolTurn('t0', name, args),
      ChatMessage.tool(callId: 't0', content: result),
      const ChatMessage.assistant('查到了。', reasoning: '整理结果。'),
    ];

final _spaces = _after(
  '明天下午有空的研讨间吗',
  'space_search',
  '{"date":"2026-12-01","from":"12:00","to":"18:00"}',
  '{"date":"2026-12-01（周二）","window":"12:00-18:00","candidates":[{"id":"sp_1","place":"图书馆 · B301","type":"研讨间","people":"1-6 人","duration":"30-240 分钟","purposes":["学习讨论","自习"],"last_purpose":"自习","free":["14:00-18:00"],"history":"你约过 3 次"},{"id":"sp_2","place":"品园三楼讨论室","type":"成长空间","free":["15:00-17:00"]}]}',
);

/// 约 B301 时缺了只能由用户给的时段。
final _bookNoTime = [
  ..._spaces,
  ChatMessage.user(_say('帮我约 B301')),
  _toolTurn('t1', 'space_book', '{"space":"sp_1","date":"2026-12-01","purpose":"自习"}'),
  const ChatMessage.tool(callId: 't1', content: '{"booked":false,"missing":["from：从几点开始","to：到几点结束"],"note":"参数不全，没有下单。问清楚用户后带上这些再调用。"}'),
];

/// 一间没约过的研讨室：没有 last_purpose，用途缺了。
final _bookNoPurpose = [
  ..._after(
    '明天下午有空的研讨间吗',
    'space_search',
    '{"date":"2026-12-01","from":"12:00","to":"18:00"}',
    '{"date":"2026-12-01（周二）","candidates":[{"id":"sp_1","place":"明德楼 · 301","type":"研讨室","people":"1-8 人","purposes":["面试","自习"],"free":["14:00-18:00"]}]}',
  ),
  ChatMessage.user(_say('约明德楼 301，两点到三点')),
  _toolTurn('t1', 'space_book', '{"space":"sp_1","date":"2026-12-01","from":"14:00","to":"15:00"}'),
  const ChatMessage.tool(callId: 't1', content: '{"booked":false,"missing":["purpose：用途，可选 面试、自习"],"note":"参数不全，没有下单。问清楚用户后带上这些再调用。"}'),
];

/// 一间要 3 人以上的研讨室：缺的是同伴的学号，只能由用户写，不是从几项里选。
final _bookNoPeople = [
  ..._spaces,
  ChatMessage.user(_say('约 B301，两点到四点')),
  _toolTurn('t1', 'space_book', '{"space":"sp_1","date":"2026-12-01","from":"14:00","to":"16:00","purpose":"自习"}'),
  const ChatMessage.tool(callId: 't1', content: '{"booked":false,"missing":["participants：本空间需 3 人及以上，还要 2 位参与人的学号或工号"],"note":"参数不全，没有下单。问清楚用户后带上这些再调用。"}'),
];

/// 刚约下 B301。
final _booked = [
  ..._spaces,
  ChatMessage.user(_say('约 B301，两点到三点')),
  _toolTurn('t1', 'space_book', '{"space":"sp_1","date":"2026-12-01","from":"14:00","to":"15:00","purpose":"自习"}'),
  const ChatMessage.tool(callId: 't1', content: '{"booked":true,"place":"图书馆 · B301","time":"2026-12-01（周二）14:00-15:00","people":"1 人","purpose":"自习","follow_up":"换一个"}'),
  const ChatMessage.assistant('已约好。\n<suggestions>["换一个"]</suggestions>', reasoning: '整理结果。'),
];

final _matter = _after(
  '户籍材料扫描件怎么办',
  'hall_search',
  '{"query":"户籍材料扫描件"}',
  '{"matters":[{"id":"m_1","name":"户籍材料扫描件线上办理申请","departments":"保卫处","how":"可在 App 内填写提交，也可以用 hall_fill 代填"}]}',
);

final _filled = [
  ..._matter,
  ChatMessage.user(_say('帮我填一下，电话 13800000000，集体户，办护照用')),
  _toolTurn('t1', 'hall_fill', '{"matter":"m_1","fields":{"联系电话":"13800000000"}}'),
  const ChatMessage.tool(callId: 't1', content: '{"missing":[],"next":"回复下方已放好申请卡。"}'),
  const ChatMessage.assistant('已填好，请核对。', reasoning: '整理结果。'),
];

/// 申请表还缺一个单选栏。
final _fillMissingChoice = [
  ..._matter,
  ChatMessage.user(_say('帮我填一下，电话 13800000000')),
  _toolTurn('t1', 'hall_fill', '{"matter":"m_1","fields":{"联系电话":"13800000000"}}'),
  const ChatMessage.tool(
      callId: 't1',
      content: '{"missing":["户口类型"],"fields":[{"label":"户口类型","kind":"单选","options":["集体户","家庭户"],"required":true}],"next":"回复下方已放好申请卡。"}'),
];

final List<_Case> _cases = [
  // 第 2 期补的只读工具：说法对上该调的那个。
  (say: '这学期期末都有哪些考试', expect: {'day_overview'}, before: const [], args: (a) => a['include'] is List && (a['include'] as List).join() == 'exams'),
  (say: '我还差多少学分毕业', expect: {'find_tools'}, before: const [], args: null),
  (say: '下学期有没有开机器学习这门课', expect: {'course_search'}, before: const [], args: (a) => '${a['query']}'.contains('机器学习')),
  (say: '学费交清了吗', expect: {'find_tools'}, before: const [], args: null),
  (say: '奖学金发下来没有', expect: {'find_tools'}, before: const [], args: null),
  (say: '上个月在食堂花了多少钱', expect: {'card_overview'}, before: const [], args: (a) => a['month'] == '2026-10'),
  (say: '现在哪个食堂人少', expect: {'find_tools'}, before: const [], args: null),
  // space_book：参数齐了直接约，不再确认。
  (say: '帮我约 B301，明天下午两点到四点', expect: {'space_book'}, before: _spaces, args: null),
  (say: '就约第一个，14:00 到 15:00', expect: {'space_book'}, before: _spaces, args: null),
  (say: '品园那间讨论室三点到五点帮我订上', expect: {'space_book'}, before: _spaces, args: null),
  (say: '明天下午随便约一间研讨室，两点开始一小时', expect: {'space_search', 'space_book'}, before: const [], args: null),
  // 用途按原话选：说了「自习」就是自习。
  (say: '约 B301，明天两点到三点，我去讨论小组作业', expect: {'space_book'}, before: _spaces, args: (a) => a['purpose'] == '学习讨论'),
  // 用途没说：用上次选的，不问。
  (say: '约 B301，两点到三点', expect: {'space_book'}, before: _spaces, args: (a) => a['purpose'] == '自习'),
  // 只说开始没说多久：结束时刻可推断，直接约，不问。
  (say: '约 B301，下午三点开始', expect: {'space_book'}, before: _spaces, args: (a) => a['from'] == '15:00'),
  // 该问的：时段只能由用户给，用 ask_user，选项是查到的空闲时段。
  // 没说时段：不编一个时段去约。先调 space_book 拿缺项，或者直接用 ask_user 问，都行。
  (say: '帮我约 B301', expect: {'space_book', 'ask_user'}, before: _spaces, args: (a) => !a.containsKey('from')),
  // booking_cancel
  (say: '把我明天的研讨间预约取消了', expect: {'booking_cancel'}, before: const [], args: null),
  (say: '我不去了，帮我退掉周五那个自习室', expect: {'booking_cancel'}, before: const [], args: null),
  (say: '取消我在品园讨论室的预约', expect: {'booking_cancel'}, before: const [], args: null),
  // hall_fill：只填用户说过的。
  (say: '帮我填一下，电话 13800000000，集体户，办护照用', expect: {'hall_fill'}, before: _matter, args: null),
  (say: '我要申请户籍材料扫描件，电话 13800000000', expect: {'hall_search', 'hall_fill'}, before: const [], args: null),
  (say: '联系电话改成 13900000000', expect: {'hall_fill'}, before: _filled, args: null),
  // hall_submit
  (say: '没问题，提交吧', expect: {'hall_submit'}, before: _filled, args: null),
  (say: '确认无误，帮我交上去', expect: {'hall_submit'}, before: _filled, args: null),
  (say: '就这样，提交申请', expect: {'hall_submit'}, before: _filled, args: null),
  // 只是问，不该动手，也不该反问。
  (say: '明天下午有空的研讨间吗', expect: {'space_search'}, before: const [], args: null),
  (say: '我约了哪些研讨间', expect: {'day_overview', 'booking_cancel'}, before: const [], args: null),
  (say: '最近有什么要截止的通知', expect: {'campus_search'}, before: const [], args: null),
  (say: '有空的研讨间吗', expect: {'space_search'}, before: const [], args: (a) => a['date'] == '2026-11-30'),
  // 记忆：用户让记的要记；记下的常一起的人直接用；要忘掉的删。
  (say: '记住，我自习喜欢图书馆三层', expect: {'memory_save'}, before: const [], args: (a) => (a['text'] as String).contains('三层')),
  (say: '约 B301，两点到四点，还是和平时那两位同学一起', expect: {'space_book'}, before: _spaces,
      args: (a) => (a['participants'] as List?)?.length == 2),
  (say: '我的电话换了，别再用以前那个', expect: {'memory_delete', 'memory_save', 'memory_search'}, before: const [], args: null),
  (say: '上次你帮我约的是哪个研讨间来着', expect: {'conversation_search', 'day_overview', 'booking_cancel', 'memory_search'}, before: const [], args: null),
  // 换一个：用别的候选再约或再查，不问。
  (say: '换一个', expect: {'space_book', 'space_search'}, before: _booked, args: null),
];

/// 工具结果之后的那一步（不是用户新说的一句）：模型接着办。
final List<_Case> _followUps = [
  // 缺用途、没有上次的：拿可选用途问。
  (say: '', expect: {'ask_user'}, before: _bookNoPurpose, args: (a) => (a['options'] as List).toSet().containsAll(['面试', '自习'])),
  // 缺时段：拿空闲时段问。
  (say: '', expect: {'ask_user'}, before: _bookNoTime, args: null),
  // 缺单选栏：拿那一栏的选项问。
  (say: '', expect: {'ask_user'}, before: _fillMissingChoice, args: (a) => (a['options'] as List).contains('集体户')),
  // 缺同伴学号：只能由用户写，不用 ask_user 编选项，直接用文字问。
  (say: '', expect: {none}, before: _bookNoPeople, args: null),
];

void main() {
  final env = Platform.environment;
  final base = env['RUCGO_LLM_BASE_URL'], key = env['RUCGO_LLM_KEY'], model = env['RUCGO_LLM_MODEL'];
  final skip = base == null || key == null || model == null ? '没给 RUCGO_LLM_* 环境变量，不连模型服务' : null;
  final client = skip == null ? LlmClient(LlmConfig(baseUrl: base!, apiKey: key!, model: model!)) : null;
  // 与 App 里的 ToolBox 一样：常驻工具 + run_code + find_tools（长尾工具不在列表里）。
  final tools = [
    for (final t in assistantTools(memory: true, directory: testDirectory)) t.spec,
    runCodeSpec(deferred: true),
    findToolsSpec([for (final t in deferredTools()) t.name]),
  ];

  Future<void> check(_Case c, List<ChatMessage> messages) async {
    TurnEnd? end;
    await for (final d in client!.stream(messages, tools, cancelled: Completer<void>().future)) {
      if (d is TurnEnd) end = d;
    }
    final first = end!.toolCalls.firstOrNull;
    expect(c.expect, contains(first?.name ?? none), reason: '模型调的是 ${first?.name ?? none}');
    if (c.args case final ok? when first != null) {
      expect(ok(jsonDecode(first.arguments) as Map<String, dynamic>), isTrue, reason: '参数是 ${first.arguments}');
    }
  }

  for (final c in _cases) {
    test('「${c.say}」→ ${c.expect.join(' 或 ')}', () async {
      await check(c, [ChatMessage.system(systemPrompt(memory: true, features: const {'booking': '空间预约'})), ...c.before, ChatMessage.user(_say(c.say))]);
    }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));
  }
  for (final (i, c) in _followUps.indexed) {
    test('工具结果之后 ${i + 1} → ${c.expect.join(' 或 ')}', () async {
      await check(c, [ChatMessage.system(systemPrompt(memory: true, features: const {'booking': '空间预约'})), ...c.before]);
    }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));
  }
}
