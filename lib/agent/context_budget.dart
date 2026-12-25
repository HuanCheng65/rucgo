/// 上下文预算：模型的窗口有多大，一段历史估出来多长，长到什么程度该交接（做法见 `compaction.dart`）。
library;

import 'dart:convert';
import 'dart:math' as math;

import 'chat.dart';
import 'llm_client.dart';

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

/// 历史（连系统提示与工具定义）超过多长就交接：窗口的 78%，留出回答、工具结果与估算误差的余地；窗口再大也
/// 至多 40 万，太长的上下文模型容易漏看，每次请求也更贵。1M 的模型是 40 万，256K 的约 20 万。
int handoffAt(int window) => math.min(400000, window * 78 ~/ 100);

/// 交接完，历史至多占可用空间的这个比例。一次至少腾出一半，下一次离得远：每换一次前缀缓存失效一次，所以要
/// 少而大。
const afterShare = 0.5;

/// 估交接后的长度时给摘要留的 token 数。
const summaryAllowance = 2000;

/// 换完能不能腾出足够空间。[room] 是历史能用的长度（[handoffAt] 减去系统提示与工具定义），[kept] 是换完原样
/// 留下的。腾不出来就不主动换，免得刚换完又要换。
bool roomAfter({required int room, required int kept}) => kept + summaryAllowance <= room * afterShare;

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

/// 交给备用摘要请求的原文：一条一段，标明是谁说的。工具结果太长的只留开头：编号与名称
/// 都在开头，后面多是查询的原始数据，摘要里本来就不要。[resultLimit] 为空时全文都留。
String renderTranscript(List<ChatMessage> messages, {int? resultLimit = 2000}) {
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
        final content = resultLimit == null || m.content.length <= resultLimit
            ? m.content
            : '${m.content.substring(0, resultLimit)}…（后略）';
        out.writeln('[工具结果]\n$content\n');
    }
  }
  return '<transcript>\n${out.toString().trim()}\n</transcript>';
}
