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
/// - 阿里云百炼 qwen3.8-flash（2026-12-25 核实）：上下文 1,000,000，最大输入 991,808，
///   思考模式 983,616，取小的。https://help.aliyun.com/zh/model-studio/qwen3-8-flash
final presetWindows = <(RegExp, int)>[
  (RegExp(r'^gpt-5\.4-mini(-\d{4}-\d{2}-\d{2})?$'), 272000),
  (RegExp(r'^deepseek-(v4-)?flash$'), 1000000),
  (RegExp(r'^deepseek-v4-pro$'), 1000000),
  (RegExp(r'^qwen-plus$'), 995904),
  (RegExp(r'^qwen3\.8-flash$'), 983616),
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

/// 压缩完，历史（摘要、补回的现状与这一问）至多占「可用空间」的这个比例。可用空间是触发
/// 压缩前历史能用的部分：窗口的 [budgetShare] 减去系统提示与工具定义。一次至少腾出一半，
/// 下一次压缩离得远。压缩会让前缀缓存失效一次，压完的新前缀又能一直命中，所以压缩要少而
/// 大（同 Anthropic context editing 的 clear_at_least）。
const afterShare = 0.5;

/// 估压缩后的长度时给摘要留的 token 数。
const summaryAllowance = 2000;

/// 压完能不能腾出足够空间。[fixed] 是系统提示加工具定义，[kept] 是压完原样留下的（这一问、
/// 补回的现状）。腾不出来就不主动压，免得刚压完又要压。
bool roomAfter({required int window, required int fixed, required int kept}) =>
    kept + summaryAllowance <= (window * budgetShare - fixed) * afterShare;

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
    total +=
        estimateTokens(jsonEncode(m.withoutImages().toJson(withReasoning: withReasoning))) + m.images * imageTokens;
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

/// Remi 的摘要说法，接在对话末尾作一条用户消息发出（见 [compactHistory]），逐字固定。
const summaryPrompt = '''
（应用提示，不是用户说的）对话太长了，要压缩。这一次不要调用工具，也不要回答用户，只把到目前为止的对话写成一份摘要：后面的对话会用它代替上面的全部原文。

摘要保留四类内容：
1. 用户的目标与偏好：要办什么事，说过的要求和习惯（常去的地方、常一起的人、习惯的用途）。
2. 已经办成或撤销的事：什么事、对象的名称、日期与时间、结果；工具结果里的编号（sp_、bk_、n_、m_ 等开头的）原样照抄，后面还要用。
3. 还没办完的事：办到哪一步，还缺什么。
4. 用户纠正过的地方：助手原来怎么理解或怎么做，用户怎么纠正。

对话开头如果已有 <conversation_summary>，那是更早的摘要，其中的内容照样并入这四类，不要丢。

不保留查询结果的原始数据（课表、成绩、余额、通知列表、空闲时段这些随时能重查），也不保留寒暄和过程性的话。

用中文，按上面四类各写一个小标题，下面分条，每条一句；哪一类没有就写「无」。只输出摘要本身。
''';

/// 对话本身已经长到发不出去时（服务端以超长拒绝了摘要请求），改把原文压成文字单独发，用
/// 这个系统提示，摘要说法照旧接在后面。
const transcriptSystem =
    '你在为 RUCGo（中国人民大学学生用的校园 App）里的一段 Agent 对话写摘要。'
    '<transcript> 里是这段对话的原文：用户的消息、模型的回复、工具调用与工具结果（太长的只留开头）。';

/// 交给备用摘要请求的原文：一条一段，标明是谁说的。工具结果太长的只留开头：编号与名称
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
        final content = m.content.length <= _toolResultLimit
            ? m.content
            : '${m.content.substring(0, _toolResultLimit)}…（后略）';
        out.writeln('[工具结果]\n$content\n');
    }
  }
  return '<transcript>\n${out.toString().trim()}\n</transcript>';
}

const _toolResultLimit = 2000;

/// 这一问还没答完时原样留下的那条：最后一条用户说的话（不算 App 附上的图）。
ChatMessage? currentQuestion(List<ChatMessage> history) =>
    history.reversed.where((m) => m.role == ChatRole.user && !m.attached).firstOrNull;

/// 压缩（照 Claude Code 的做法）：整段历史换成一份摘要，不留较早的原文。
///
/// 摘要请求与对话本身共用前缀：同一个系统提示 [system]、同一套工具 [tools]、同一段历史，
/// 只在末尾加一条摘要说法 [prompt]（不许调工具），读历史这一次也能命中前缀缓存。对话本身已
/// 经长到发不出去时，退回把原文压成文字单独发。
///
/// 返回新的历史：一条用户消息，`<conversation_summary>` 包着摘要，后面接 [appendix]（写应用
/// 附上步骤清单与最近改过的文件：现状从源头现取，不靠摘要转述）。[pending] 为真（这一问还没
/// 答完，在一问中途压）时，用户这一问的原话原样跟在后面。历史为空时返回空。
///
/// 用户按了停止时以 [ChatCancelled] 结束，历史不动。
Future<List<ChatMessage>?> compactHistory(
  ChatModel model, {
  required ChatMessage system,
  required List<ToolSpec> tools,
  required List<ChatMessage> history,
  required Future<void> cancelled,
  bool pending = false,
  bool sendImages = true,
  String prompt = summaryPrompt,
  String? appendix,
}) async {
  if (history.isEmpty) return null;
  // 停在一次还没有结果的工具调用上（被停下的）：那次调用不发，否则请求不成立。
  final older = [...history];
  if (older.last case ChatMessage(role: ChatRole.assistant, toolCalls: [_, ...]) && final last) {
    older.last = ChatMessage.assistant(last.content, reasoning: last.reasoning);
  }
  Future<String> ask(List<ChatMessage> request, List<ToolSpec> tools) async {
    final summary = StringBuffer();
    await for (final delta in model.stream(request, tools, cancelled: cancelled, toolChoice: 'none')) {
      if (delta case TextDelta(:final text)) summary.write(text);
    }
    return summary.toString().trim();
  }

  String text;
  try {
    final shared = joinUserRuns([system, ...older, ChatMessage.user(prompt.trim())]);
    text = await ask(sendImages ? shared : [for (final m in shared) m.withoutImages()], tools);
  } on LlmError catch (error) {
    if (!error.contextOverflow) rethrow;
    text = await ask([
      ChatMessage.system(transcriptSystem),
      ChatMessage.user('${renderTranscript(older)}\n\n${prompt.trim()}'),
    ], const []);
  }
  if (text.isEmpty) throw const LlmError('模型服务压缩对话时没有给出摘要');
  final head = '<conversation_summary>\n$text\n</conversation_summary>${appendix == null ? '' : '\n$appendix'}';
  final question = pending ? currentQuestion(history) : null;
  if (question == null) return [ChatMessage.user(head)];
  return [ChatMessage.user('$head\n（以上是较早过程的摘要。下面是用户这一问的原话，接着做，做过的不要重做。）'), question];
}
