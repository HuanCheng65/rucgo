/// 以前的对话开放给插件：列出、读一段、按关键词找。只能读：别人改不了记录里的话，核对授权要看它。
library;

import '../agent/chat_store.dart';
import '../agent/memory.dart' show matchesAll;
import '../agent/tasks/task_log.dart' show ChatTurnEntry;
import '../agent/views.dart' show hideComponentTags;
import 'kernel.dart';

/// 以前某段对话里的一问一答。回答去掉了组件标签。
class PastExchange {
  const PastExchange({
    required this.conversation,
    required this.index,
    required this.at,
    required this.question,
    required this.answer,
  });

  final String conversation;

  /// 那段里的第几问，从 0 数。
  final int index;
  final DateTime at;
  final String question;
  final String answer;
}

const _readOnly = ServicePolicy(userIntercept: InterceptMode.none);

/// 存着的各段对话，最近的在前。
const conversationList = Method<void, List<ChatSummary>>('conversation.list@1', policy: _readOnly);

/// 一段对话里的各问，按先后。没有这一段是空的。
const conversationRead = Method<String, List<PastExchange>>('conversation.read@1', policy: _readOnly);

/// 哪几问里有这些词（空格分开，要出现在同一问里），最近的在前。
const conversationSearch = Method<String, List<PastExchange>>('conversation.search@1', policy: _readOnly);

class ConversationsPlugin extends Plugin {
  ConversationsPlugin(this._store);

  /// 换身份时存储会换，用到才取。
  final ChatStore Function() _store;

  @override
  String get id => 'remi.conversations';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..provide(conversationList, (_) => _store().all())
    ..provide(conversationRead, _read)
    ..provide(conversationSearch, _search);

  Future<List<PastExchange>> _read(String id) async => [
    for (final (i, e) in (await _store().log(id)).whereType<ChatTurnEntry>().indexed)
      PastExchange(conversation: id, index: i, at: e.at, question: e.question, answer: hideComponentTags(e.answer)),
  ];

  Future<List<PastExchange>> _search(String query) async => [
    for (final chat in await _store().all())
      for (final e in await _read(chat.id))
        if (matchesAll('${e.question}\n${e.answer}', query)) e,
  ]..sort((a, b) => b.at.compareTo(a.at));
}
