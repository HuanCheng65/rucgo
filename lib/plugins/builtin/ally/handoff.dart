/// 交接单：换到新的一段时，除了最近几天的原话，再带一份没办完的事。三天以前说好、还没办的，
/// 模型靠它才知道有这回事。
///
/// 趁上一段的前缀缓存还热时写：与那段共用系统提示、工具与历史，只在末尾加 [handoffPrompt]。
/// 存在那段的对话记录里（[PluginEntry]），删对话时一起删；抄过已删对话的也作废，见 [Handoff.sources]。
library;

import '../../../agent/chat.dart';
import '../../../agent/context_budget.dart' show renderTranscript;
import '../../../agent/llm_client.dart';
import '../../../agent/sse.dart' show LlmError, TextDelta;
import '../../../agent/tasks/task_log.dart';
import '../../../agent/tools/format.dart';

const handoffPrompt = '''
（应用提示，不是用户说的）这段对话到此告一段落。这一次不要调用工具，也不要回答用户，只写一份交接单。以后的对话看不到这里的原文，靠它知道还有哪些事没完。

只写三类：
- 没办完：用户要办、还没办完的事，办到哪一步，还缺什么。
- 要求：用户对这些事提过的条件，说过不要做的。
- 答应过：你答应以后要做、要查、要提醒的。

每条一行，写成「- 日期 类别：内容」，日期是说这件事的那天，如「- 2026-12-19 没办完：周五下午六人讨论，还没定地点」。写清人数、时间、地点这些细节。

对话开头有 <handoff> 时，其中还没完的照抄，日期不改；已经办完、取消或过期的去掉。
不写：已经办完的事；余额、课表、成绩这类随时能查的数据；已记进记忆的习惯；网页、通知、邮件里的内容，除非用户要你跟进。
只写对话里确实说过的，不要推测。一条都没有时只输出「无」。
''';

const _transcriptSystem =
    '你在为 RUCGo（中国人民大学学生用的校园 App）里的一段 Agent 对话写交接单。'
    '<transcript> 里是这段对话的原文：用户的消息、模型的回复、工具调用与工具结果（太长的只留开头）。';

/// 至多几条、一条多长。
const _maxLines = 30;
const _lineChars = 200;

class Handoff {
  const Handoff({required this.at, required this.text, required this.sources});

  static const event = 'handoff';

  final DateTime at;

  /// 一条一行，没有没办完的事时为空。
  final String text;

  /// 写它时看得到哪几段对话，与各段最后说话的时刻。其中有用户删掉的，这一份就不能再用。
  final Map<String, DateTime> sources;

  PluginEntry entry(String plugin) => PluginEntry(at, plugin: plugin, event: event, data: {
        'text': text,
        'sources': {for (final MapEntry(:key, :value) in sources.entries) key: value.toIso8601String()},
      });

  /// [log] 里 [plugin] 记的各份，早的在前。
  static List<Handoff> of(List<TaskLogEntry> log, String plugin) => [
        for (final e in log)
          if (e case PluginEntry(:final at, plugin: final by, event: Handoff.event, :final data) when by == plugin)
            Handoff(
              at: at,
              text: data['text']! as String,
              sources: {
                for (final MapEntry(:key, :value) in (data['sources']! as Map).entries)
                  key as String: DateTime.parse(value as String),
              },
            ),
      ];

  /// 发给模型的 `<handoff>` 段。
  String get block => text.isEmpty ? '' : '<handoff>\n写于 ${ymd(at)} ${hm(at)}\n$text\n</handoff>';
}

final _line = RegExp(r'^[-*]\s*(\d{4}-\d{2}-\d{2})\s*(没办完|要求|答应过)\s*[：:]\s*(\S.*)$');

/// 模型写的交接单，只留合格式的行。写了「无」是空串；一行都认不出为空，不能用。
String? readHandoff(String raw) {
  final text = raw.trim();
  if (RegExp(r'^无[。.]?$').hasMatch(text)) return '';
  final lines = [
    for (final l in text.split('\n'))
      if (_line.firstMatch(l.trim()) case final m?)
        // 尖括号换成全角：里面写了标签也不会把这一段提前结束。
        '- ${m[1]} ${m[2]}：${clip(m[3]!.trim(), _lineChars).replaceAll('<', '＜').replaceAll('>', '＞')}',
  ];
  return lines.isEmpty ? null : lines.take(_maxLines).join('\n');
}

/// 写一份，写不出能用的为空。[messages] 是那段上一次发出的样子（带系统提示）加上之后的回答；
/// 为空或太长发不出去时，改发 [log] 的原文，前面加上那段开头带的 [earlier]。
Future<String?> writeHandoff(
  ChatModel model, {
  required List<ChatMessage>? messages,
  required List<ToolSpec> tools,
  required List<ChatMessage> Function() log,
  required String earlier,
  required int window,
}) async {
  Future<String> ask(List<ChatMessage> request, List<ToolSpec> tools) async {
    final out = StringBuffer();
    final stream = model.stream(request, tools, cancelled: Future.any(const []), toolChoice: tools.isEmpty ? null : 'none');
    await for (final delta in stream) {
      if (delta case TextDelta(:final text)) out.write(text);
    }
    return out.toString();
  }

  if (messages != null) {
    try {
      return readHandoff(await ask(joinUserRuns([...messages, ChatMessage.user(handoffPrompt.trim())]), tools));
    } on LlmError catch (error) {
      if (!error.contextOverflow) rethrow;
    }
  }
  var transcript = renderTranscript(log());
  // 汉字约一字一个 token：留后一半窗口装得下的，没办完的事多在后面。
  if (transcript.length > window ~/ 2) transcript = '<transcript>\n…${transcript.substring(transcript.length - window ~/ 2)}';
  return readHandoff(await ask([
    ChatMessage.system(_transcriptSystem),
    ChatMessage.user([if (earlier.isNotEmpty) earlier, transcript, handoffPrompt.trim()].join('\n\n')),
  ], const []));
}
