import '../../../agent/chat_store.dart' show ChatStore;
import '../../../agent/memory.dart' show matchesAll;
import '../../../agent/results.dart';
import '../../../agent/tasks/task_log.dart';
import '../../../agent/tool.dart';
import '../../../agent/tools/format.dart';
import '../../../agent/views.dart' show hideComponentTags;

/// 查以前的对话，关键词之外还能按日期。名字与返回的样子同 `ConversationSearchTool`，装着时换掉它。
class DatedConversationSearchTool extends AgentTool {
  const DatedConversationSearchTool({required this.log});

  final ChatStore log;

  static const maxResults = 12;

  @override
  String get name => 'conversation_search';

  @override
  String get description => '查以前和这位用户的对话（用户的原话与你的回答），可按关键词、按日期，或两者一起。'
      '用户提到以前说过、办过的事，而 <earlier> 与 <memory> 里没有时用。'
      '问「上周三聊了什么」这类只有日期的，只给 from 与 to。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '关键词，空格分开，每个词都出现在同一问一答里的才算'},
          'from': {'type': 'string', 'description': '从哪天起，YYYY-MM-DD'},
          'to': {'type': 'string', 'description': '到哪天为止，含当天，YYYY-MM-DD'},
        },
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => ConversationSearchTopic(
        args.string('query') ??
            switch ((args.string('from'), args.string('to'))) {
              (final from?, final to?) when from != to => '$from 至 $to',
              (final from, final to) => from ?? to,
            },
      );

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final query = args.string('query')?.trim() ?? '';
    final from = _day(args.string('from'), 'from');
    final to = _day(args.string('to'), 'to');
    if (query.isEmpty && from == null && to == null) throw const ToolArgumentError('query、from、to 至少给一个');
    if (from != null && to != null && to.isBefore(from)) throw const ToolArgumentError('to 不能早于 from');
    final end = to == null ? null : DateTime(to.year, to.month, to.day + 1);
    final hits = <({DateTime at, String? user, String answer})>[];
    for (final chat in await log.all()) {
      for (final e in await log.log(chat.id)) {
        final (at, user, answer) = switch (e) {
          ChatTurnEntry(:final at, :final question, :final answer) => (at, question, answer),
          PostedEntry(:final at, :final text) => (at, null, text),
          _ => (null, null, ''),
        };
        if (at == null || (from != null && at.isBefore(from)) || (end != null && !at.isBefore(end))) continue;
        final said = hideComponentTags(answer);
        if (query.isEmpty || matchesAll('${user ?? ''}\n$said', query)) hits.add((at: at, user: user, answer: said));
      }
    }
    // 指定了日期就按先后从头给，只有关键词时最近的在前。
    final dated = from != null || to != null;
    hits.sort((a, b) => dated ? a.at.compareTo(b.at) : b.at.compareTo(a.at));
    return ToolOutput(data: {
      'exchanges': [
        for (final h in hits.take(maxResults))
          {'at': '${ymd(h.at)} ${hm(h.at)}', if (h.user case final user?) 'user': clip(user, 200), 'answer': clip(h.answer, 400)},
      ],
      if (hits.length > maxResults) 'more': '另有 ${hits.length - maxResults} 处，换更具体的关键词或缩小日期范围再查',
      if (hits.isEmpty) 'note': '以前的对话里没有找到',
    });
  }

  static DateTime? _day(String? text, String name) {
    if (text == null || text.trim().isEmpty) return null;
    final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$').firstMatch(text.trim());
    if (m == null) throw ToolArgumentError('$name 写成 YYYY-MM-DD');
    final (year, month, day) = (int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
    final at = DateTime(year, month, day);
    if (at.month != month || at.day != day) throw ToolArgumentError('$name 不是有效的日期');
    return at;
  }
}
