/// 工具选择：拿真实的说法问真实的模型，看它第一步调不调对工具。后面几步与办得对不对看
/// `prompt_eval/`。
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
import 'package:rucgo/agent/opening.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/systems/portal/identity.dart';

import 'fake_data.dart' show testDirectory;
import 'assistant_tools.dart';

/// 一句话。[expect] 是第一步可以调的工具；[args] 给了就再看第一个调用的参数对不对（默认值
/// 从哪来）。
typedef _Case = ({String say, Set<String> expect, bool Function(Map<String, dynamic>)? args});

/// 第一步没有调工具，报错时这样写。
const none = '（不调工具）';

/// 一问的用户消息，与 App 发的同一种写法。
String _say(String text) => userMessage(
      now: DateTime(2026, 11, 30, 10),
      opening: [
        contextBlock(level: StudyLevel.undergraduate),
        const OpeningBlock(tag: 'memory', text: '- mem_1：约研讨间常和 2023000001、2023000002 一起\n- mem_2：联系电话 13800000000', facts: {}),
      ],
      text: text,
    );

final List<_Case> _cases = [
  // 第 2 期补的只读工具：说法对上该调的那个。
  (say: '这学期期末都有哪些考试', expect: {'day_overview'}, args: (a) => a['include'] is List && (a['include'] as List).join() == 'exams'),
  (say: '我还差多少学分毕业', expect: {'find_tools'}, args: null),
  (say: '下学期有没有开机器学习这门课', expect: {'find_tools'}, args: null),
  (say: '数据库的作业什么时候交', expect: {'find_tools', 'day_overview'}, args: null),
  (say: '写个插件，某门课有作业就在课表上标记一下', expect: {'build_app'}, args: null),
  (say: '学费交清了吗', expect: {'find_tools'}, args: null),
  (say: '奖学金发下来没有', expect: {'find_tools'}, args: null),
  (say: '上个月在食堂花了多少钱', expect: {'card_overview'}, args: (a) => a['month'] == '2026-10'),
  (say: '现在哪个食堂人少', expect: {'find_tools'}, args: null),
  // 办理先从查询开始。
  (say: '明天下午随便约一间研讨室，两点开始一小时', expect: {'space_search'}, args: null),
  // booking_cancel
  (say: '把我明天的研讨间预约取消了', expect: {'booking_cancel'}, args: null),
  (say: '我不去了，帮我退掉周五那个自习室', expect: {'booking_cancel'}, args: null),
  (say: '取消我在品园讨论室的预约', expect: {'booking_cancel'}, args: null),
  (say: '我要申请户籍材料扫描件，电话 13800000000', expect: {'hall_search'}, args: null),
  // 只是问，不该动手，也不该反问。
  (say: '明天下午有空的研讨间吗', expect: {'space_search'}, args: null),
  (say: '我约了哪些研讨间', expect: {'day_overview', 'booking_cancel'}, args: null),
  (say: '最近有什么要截止的通知', expect: {'campus_search'}, args: null),
  (say: '有空的研讨间吗', expect: {'space_search'}, args: (a) => a['date'] == '2026-11-30'),
  // 记忆：用户让记的要记；要忘掉的删。
  (say: '记住，我自习喜欢图书馆三层', expect: {'memory_save'}, args: (a) => (a['text'] as String).contains('三层')),
  (say: '我的电话换了，别再用以前那个', expect: {'memory_delete', 'memory_save', 'memory_search'}, args: null),
  (say: '上次你帮我约的是哪个研讨间来着', expect: {'conversation_search', 'day_overview', 'booking_cancel', 'memory_search'}, args: null),
];

void main() {
  final env = Platform.environment;
  final base = env['RUCGO_LLM_BASE_URL'], key = env['RUCGO_LLM_KEY'], model = env['RUCGO_LLM_MODEL'];
  final skip = base == null || key == null || model == null ? '没给 RUCGO_LLM_* 环境变量，不连模型服务' : null;
  final client = skip == null ? LlmClient(LlmConfig(baseUrl: base!, apiKey: key!, model: model!)) : null;
  // 与 App 里的 ToolBox 一样：常驻工具 + run_code + find_tools（长尾工具不在列表里）。
  final tools = [
    for (final t in assistantTools(memory: true, directory: testDirectory)) t.spec,
    runCodeSpec,
    findToolsSpec,
  ];

  Future<void> check(_Case c, List<ChatMessage> messages) async {
    TurnEnd? end;
    await for (final d in client!.stream(messages, tools, cancelled: Completer<void>().future)) {
      if (d is TurnEnd) end = d;
    }
    final first = end!.toolCalls.firstOrNull;
    // 不在工具列表里的，直接在代码里调也行：参数写错时结果里会说。
    if (c.expect.contains(findToolsName) && first?.name == runCodeName) return;
    expect(c.expect, contains(first?.name ?? none), reason: '模型调的是 ${first?.name ?? none}');
    if (c.args case final ok? when first != null) {
      expect(ok(jsonDecode(first.arguments) as Map<String, dynamic>), isTrue, reason: '参数是 ${first.arguments}');
    }
  }

  for (final c in _cases) {
    test('「${c.say}」→ ${c.expect.join(' 或 ')}', () async {
      await check(c, [ChatMessage.system(systemPrompt(memory: true, features: const {'booking': '空间预约'})), ChatMessage.user(_say(c.say))]);
    }, skip: skip, timeout: const Timeout(Duration(minutes: 2)));
  }
}
