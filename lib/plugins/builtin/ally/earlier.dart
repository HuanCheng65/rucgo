/// 新的一段开头带上前几天说过的话：挑哪几问、写成什么样。
///
/// 只带原话，查询结果与思考不带；更早的不写摘要，模型用 conversation_search 去查。
library;

import '../../../agent/context_budget.dart' show estimateTokens;
import '../../../agent/tasks/task_log.dart';
import '../../../agent/tools/format.dart';
import '../../../agent/views.dart' show hideComponentTags;
import '../../../state/conversations.dart' show EarlierQuestion;

/// 带几天：这段开始的那天与它前面两天。
const earlierDays = 3;

/// 至多带多长，太长时留最近的。
const earlierTokens = 10000;

/// 用户的话不截短，只挡整篇贴进来的。
const _questionChars = 4000;
const _answerChars = 800;

class EarlierWords {
  const EarlierWords({required this.text, required this.questions, this.chats = const {}});

  static const none = EarlierWords(text: '', questions: []);

  /// 发给模型的 `<earlier>` 段，没有可带的为空串。
  final String text;

  /// [text] 里带了用户的哪几问，核对授权时看的是同一份。
  final List<EarlierQuestion> questions;

  /// [text] 里的话出自哪几段，与各段里最后一句的时刻。
  final Map<String, DateTime> chats;
}

/// 从 [logs]（编号与记录）里挑 [before] 以前说过的话。
EarlierWords pickEarlier(Map<String, List<TaskLogEntry>> logs, {required DateTime before}) {
  final from = DateTime(before.year, before.month, before.day - (earlierDays - 1));
  final said = <({DateTime at, String chat, String text, EarlierQuestion? question})>[];
  for (final MapEntry(key: id, value: log) in logs.entries) {
    var question = 0;
    // 用户给各条点的表情，后来的算数。
    final reacted = {for (final e in log) if (e is ReactedEntry) (e.of, e.index): e};
    List<String> reactions(DateTime at) => [
          for (final e in reacted.values)
            if (e.of == at && e.emoji != null) '用户给「${_line(e.about, _answerChars)}」点了 ${e.emoji}',
        ];
    for (final e in log) {
      switch (e) {
        case TaskDoneEntry(:final at, :final intent) when _within(at, from, before):
          said.add((at: at, chat: id, text: '已办理 ${hm(at)}：${_line(intent, _questionChars)}', question: null));
        case ChatTurnEntry():
          final at = question++;
          if (!_within(e.at, from, before)) continue;
          said.add((
            at: e.at,
            chat: id,
            text: [
              '用户 ${hm(e.at)}：${_line([
                if (e.question.isNotEmpty) e.question,
                if (e.files.isNotEmpty) '（发来${e.files.map((f) => f.name).join('、')}）',
              ].join(), _questionChars)}',
              if (_line(hideComponentTags(e.answer), _answerChars) case final answer when answer.isNotEmpty) '你：$answer',
              ...reactions(e.at),
            ].join('\n'),
            question: (conversation: id, question: at),
          ));
        case PostedEntry(:final at, :final text, :final children) when text.isNotEmpty && _within(at, from, before):
          said.add((
            at: at,
            chat: id,
            text: [
              '你 ${hm(at)}（主动发出）：${_line(hideComponentTags(text), _answerChars)}',
              if (children.isNotEmpty) '说的是 ${children.map((c) => '${_line(c.name, _answerChars)}${c.agent == null ? '' : '（${c.agent}）'}').join('、')}',
              ...reactions(at),
            ].join('\n'),
            question: null,
          ));
        case _:
          break;
      }
    }
  }
  if (said.isEmpty) return EarlierWords.none;
  said.sort((a, b) => b.at.compareTo(a.at));
  final kept = <({DateTime at, String chat, String text, EarlierQuestion? question})>[];
  var tokens = 0;
  for (final s in said) {
    tokens += estimateTokens(s.text);
    if (tokens > earlierTokens && kept.isNotEmpty) break;
    kept.add(s);
  }
  final out = StringBuffer('<earlier>\n');
  String? day;
  for (final s in kept.reversed) {
    final d = '${ymd(s.at)}（${weekdayName(s.at)}）';
    if (d != day) out.writeln(day = d);
    out.writeln(s.text);
  }
  out.write('</earlier>');
  return EarlierWords(
    text: '$out',
    questions: [for (final s in kept.reversed) ?s.question],
    chats: {for (final s in kept.reversed) s.chat: s.at},
  );
}

bool _within(DateTime at, DateTime from, DateTime before) => !at.isBefore(from) && at.isBefore(before);

/// 写成一行，太长的截断。尖括号换成全角：原话里写了标签也不会把这一段提前结束。
String _line(String text, int max) =>
    clip(text.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim(), max).replaceAll('<', '＜').replaceAll('>', '＞');
