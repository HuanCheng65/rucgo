/// 上下文预算：一段对话的历史只增不减，聊久了会撞上模型的上下文长度。每一问开始前
/// 估一下这次请求有多长，超过窗口的 [budgetShare] 就把较早的对话压成一段摘要，只留
/// 最近几问的原文。
///
/// 压缩只动发给模型的历史。界面上的对话、卡片、短编号表（sp_、bk_ 这些编号照样有
/// 效）、对话原文（conversation_search 查的那份）都不动。
library;

import 'dart:convert';

import 'chat.dart';
import 'llm_client.dart';
import 'sse.dart';

/// 模型清单里查不到上下文窗口时按这么长算。
const defaultContextWindow = 64000;

/// 预设服务商的模型能收多长的输入，按官方文档（2026-11-30 核实）。整个名字要对上，
/// 快照写法（日期后缀）只在文档说快照与本名同一型号时才收：百炼 qwen-plus 的旧快照
/// 窗口小得多，不能按前缀算。表里没有的模型查 /models，再没有按 [defaultContextWindow]。
///
/// 有「最大输入」的取它，不取整个窗口：压缩看的是发过去的有多长。
///
/// - OpenAI gpt-5.4-mini：窗口 400,000，最大输入 272,000；默认快照 gpt-5.4-mini-2026-03-17。
///   https://developers.openai.com/api/docs/models/gpt-5.4-mini
/// - DeepSeek deepseek-flash（旧名 deepseek-v4-flash 仍收，转给同一个模型）、
///   deepseek-v4-pro：上下文 1M，文档只写「1M」，按 1,000,000 算。
///   https://api-docs.deepseek.com/quick_start/pricing
/// - 阿里云百炼 qwen-plus：上下文 1,000,000，最大输入 997,952，思考模式 995,904，取小的。
///   https://help.aliyun.com/zh/model-studio/qwen-plus
final presetWindows = <(RegExp, int)>[
  (RegExp(r'^gpt-5\.4-mini(-\d{4}-\d{2}-\d{2})?$'), 272000),
  (RegExp(r'^deepseek-(v4-)?flash$'), 1000000),
  (RegExp(r'^deepseek-v4-pro$'), 1000000),
  (RegExp(r'^qwen-plus$'), 995904),
];

/// [presetWindows] 里这个模型的输入上限；表里没有为空。
int? presetWindow(String model) {
  final name = model.trim().toLowerCase();
  for (final (pattern, window) in presetWindows) {
    if (pattern.hasMatch(name)) return window;
  }
  return null;
}

/// 用到窗口的这个比例就压缩：留出回答、工具结果与估算误差的余地。
const budgetShare = 0.7;

/// 压缩后原样留下最近几问。
const keptQuestions = 2;

/// 估算有没有超出预算。
bool overBudget(int tokens, int window) => tokens > window * budgetShare;

/// 按字数粗估一段文字的 token 数：汉字（含中文标点）约 1 字 1 个，其余约 4 个字符
/// 1 个。
int estimateTokens(String text) {
  var wide = 0;
  var narrow = 0;
  for (final rune in text.runes) {
    if (rune < 0x2E80) {
      narrow++;
    } else {
      wide++;
    }
  }
  return wide + (narrow + 3) ~/ 4;
}

/// 一张图按这么多 token 算。图片的长边缩到 1568 以内再发，按各家的算法这样一张在
/// 一千到三千多之间（Qwen-VL 每 28×28 像素一个，1568×1568 约 3136），取偏大的。
const imageTokens = 3200;

/// 估几条消息发出去有多长。[withReasoning] 与 [LlmConfig.echoesReasoning] 一致：推理
/// 过程只在发回去时才算。图片按张数算，不按 base64 的长度：那样一张就要算成十几万。
int estimateMessages(List<ChatMessage> messages, {required bool withReasoning}) {
  var total = 0;
  for (final m in messages) {
    total += estimateTokens(jsonEncode(m.withoutImages().toJson(withReasoning: withReasoning))) + m.images * imageTokens;
  }
  return total;
}

/// 估一整次请求：系统提示、工具定义与全部消息。
int estimateRequest(List<ChatMessage> messages, List<ToolSpec> tools, {required bool withReasoning}) =>
    estimateMessages(messages, withReasoning: withReasoning) +
    estimateTokens(jsonEncode([for (final t in tools) t.toJson()]));

/// 服务端量过的一段前缀：请求的系统提示、工具定义，加上历史的前 [messages] 条，共
/// [tokens] 个。
class MeasuredPrefix {
  const MeasuredPrefix({required this.tokens, required this.messages});

  final int tokens;
  final int messages;
}

/// 历史（不含系统提示）加上 [next] 这几条，发出去有多长：量过的那段前缀用服务端的
/// 数，其后的按字数估；没量过就整个估，[system] 与 [tools] 也要估进去。
int estimateHistory({
  required List<ChatMessage> history,
  required List<ChatMessage> next,
  required MeasuredPrefix? measured,
  required ChatMessage system,
  required List<ToolSpec> tools,
  required bool withReasoning,
}) {
  if (measured != null && measured.messages <= history.length) {
    return measured.tokens +
        estimateMessages([...history.skip(measured.messages), ...next], withReasoning: withReasoning);
  }
  return estimateRequest([system, ...history, ...next], tools, withReasoning: withReasoning);
}

/// 把历史切成要压的较早部分与原样留下的最近 [keep] 问。从用户消息处切：一问从一条
/// 用户消息开始，工具调用与它的结果、ask_user 与用户的回答、App 附的图都在同一问
/// 里，切不开。没有比最近 [keep] 问更早的东西时为空。
({List<ChatMessage> older, List<ChatMessage> recent})? splitHistory(List<ChatMessage> history, {int keep = keptQuestions}) {
  final starts = [
    for (final (i, m) in history.indexed)
      if (m.role == ChatRole.user && !m.attached) i,
  ];
  if (starts.length <= keep) return null;
  final cut = starts[starts.length - keep];
  return (older: history.sublist(0, cut), recent: history.sublist(cut));
}

/// 按轮切：留下最近 [keep] 轮原文（一轮是模型的一条回复连同它调的工具的结果，或用
/// 户的一句话），更早的都压。一问里连着调很多轮工具的会话（写应用）按问切压不动。
({List<ChatMessage> older, List<ChatMessage> recent})? splitRounds(List<ChatMessage> history, {required int keep}) {
  final starts = [
    for (final (i, m) in history.indexed)
      if (m.role == ChatRole.assistant || (m.role == ChatRole.user && !m.attached)) i,
  ];
  if (starts.length <= keep) return null;
  final cut = starts[starts.length - keep];
  if (cut == 0) return null;
  return (older: history.sublist(0, cut), recent: history.sublist(cut));
}

/// 压缩时单独发的那次请求的系统提示，逐字固定。
const summaryPrompt = '''
你在为 RUCGo（中国人民大学学生用的校园 App）里的助手压缩一段较早的对话。<transcript> 里是这段对话的原文：用户的消息、助手的回答、助手调用的工具与工具结果。写一份摘要，助手在后面的对话里会用它代替这段原文。

摘要保留四类内容：
1. 用户的目标与偏好：要办什么事，说过的要求和习惯（常去的地方、常一起的人、习惯的用途）。
2. 已经办成或撤销的事：什么事、对象的名称、日期与时间、结果；工具结果里的编号（sp_、bk_、n_、m_ 等开头的）原样照抄，后面还要用。
3. 还没办完的事：办到哪一步，还缺什么。
4. 用户纠正过的地方：助手原来怎么理解或怎么做，用户怎么纠正。

原文开头如果已有 <conversation_summary>，那是更早的摘要，其中的内容照样并入这四类，不要丢。

不保留查询结果的原始数据（课表、成绩、余额、通知列表、空闲时段这些随时能重查），也不保留寒暄和过程性的话。

用中文，按上面四类各写一个小标题，下面分条，每条一句；哪一类没有就写「无」。只输出摘要本身。
''';

/// 交给摘要请求的原文：一条一段，标明是谁说的。工具结果太长的只留开头：编号与名称
/// 都在开头，后面多是查询的原始数据，摘要里本来就不要。
String renderTranscript(List<ChatMessage> messages) {
  final out = StringBuffer();
  for (final m in messages) {
    switch (m.role) {
      case ChatRole.system:
        continue;
      case ChatRole.user when m.attached:
        out.writeln('[App 附上的图片，图片略]\n${m.content}\n');
      case ChatRole.user:
        out.writeln('[用户]\n${m.content}\n');
      case ChatRole.assistant:
        if (m.content.trim().isNotEmpty) out.writeln('[助手]\n${m.content.trim()}\n');
        for (final c in m.toolCalls) {
          out.writeln('[助手调用 ${c.name}] ${c.arguments}\n');
        }
      case ChatRole.tool:
        final content = m.content.length <= _toolResultLimit ? m.content : '${m.content.substring(0, _toolResultLimit)}…（后略）';
        out.writeln('[工具结果]\n$content\n');
    }
  }
  return '<transcript>\n${out.toString().trim()}\n</transcript>';
}

const _toolResultLimit = 2000;

/// 压缩：较早的部分请模型压成摘要，摘要放在留下的第一条用户消息的开头（用
/// `<conversation_summary>` 包着），其余原样。返回新的历史；没有可压的为空。
///
/// 摘要不单独占一条消息：那样会有两条用户消息相连，DeepSeek 的推理模型对此报 400。
///
/// 用户按了停止时以 [ChatCancelled] 结束，历史不动。
///
/// [prompt] 与 [split] 默认是 Remi 的（按问切）；写应用的会话换成自己的说法、按轮切。
/// 留下的部分从模型的回复开始时，摘要单独作一条用户消息放在最前面。
Future<List<ChatMessage>?> compactHistory(
  ChatModel model,
  List<ChatMessage> history, {
  required Future<void> cancelled,
  int keep = keptQuestions,
  String prompt = summaryPrompt,
  ({List<ChatMessage> older, List<ChatMessage> recent})? Function(List<ChatMessage> history)? split,
}) async {
  final parts = split != null ? split(history) : splitHistory(history, keep: keep);
  if (parts == null) return null;
  final summary = StringBuffer();
  await for (final delta in model.stream(
    [ChatMessage.system(prompt), ChatMessage.user(renderTranscript(parts.older))],
    const [],
    cancelled: cancelled,
  )) {
    if (delta case TextDelta(:final text)) summary.write(text);
  }
  final text = summary.toString().trim();
  if (text.isEmpty) throw const LlmError('模型服务压缩对话时没有给出摘要');
  final first = parts.recent.first;
  if (first.role != ChatRole.user) {
    return [
      ChatMessage.user('<conversation_summary>\n$text\n</conversation_summary>\n（以上是较早过程的摘要。）'),
      ...parts.recent,
    ];
  }
  return [
    ChatMessage.user('<conversation_summary>\n$text\n</conversation_summary>\n${first.content}'),
    ...parts.recent.skip(1),
  ];
}
