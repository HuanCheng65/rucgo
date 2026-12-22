import '../chat_store.dart' show ChatStore;
import '../memory.dart';
import '../results.dart';
import '../tasks/task_log.dart' show ChatTurnEntry;
import '../views.dart' show hideComponentTags;
import '../tool.dart';
import 'format.dart';

/// 工具自带的存储（由记忆插件给）优先，没有就用 [ToolContext.memory]。
MemoryStore _storeOf(MemoryStore? own, ToolContext context) =>
    own ?? context.memory ?? (throw StateError('记忆已关闭，不该给模型记忆工具'));

/// 记下一条关于用户的事，或改写一条旧的。
class MemorySaveTool extends AgentTool {
  const MemorySaveTool({this.store});

  /// 记忆插件给的存储；为空时用 [ToolContext.memory]。
  final MemoryStore? store;

  /// 一条至多多少字：记忆是一句话，不是一段对话。
  static const maxChars = 200;

  @override
  bool get writes => true;

  @override
  String get name => 'memory_save';

  @override
  String get description => '记下一条以后用得上的、关于这位用户的事，或改写一条已有的（给 id）。'
      'text 是一句完整的话，写清是什么（如「约研讨间常和 2023000001、2023000002 一起」「自习喜欢图书馆三层」）。'
      '用户说「记住」时一定要记；改了主意、发现记错了，用 id 改写那一条，不要另记一条互相矛盾的。'
      '不要记课表、预约、余额、成绩这类随时能从学校系统查到的东西，也不要记一次性的事。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'text': {'type': 'string', 'description': '要记的那句话'},
          'id': {'type': 'string', 'description': '要改写的那一条的编号（mem_ 开头）；新记一条就不给'},
        },
        'required': ['text'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => MemorySaveTopic(args.string('text'));

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final text = args.string('text') ?? (throw const ToolArgumentError('text 必填'));
    if (text.length > maxChars) throw const ToolArgumentError('text 太长，写成一句话（$maxChars 字以内）');
    final id = args.string('id');
    final MemoryEntry entry;
    try {
      entry = await _storeOf(store, context).save(id: id, text: text, now: context.now);
    } on ArgumentError catch (error) {
      throw ToolArgumentError('${error.message}，先用 memory_search 找到要改的那一条');
    }
    return ToolOutput(data: {'saved': entry.id, 'text': entry.text});
  }
}

/// 按关键词查记下的事。
class MemorySearchTool extends AgentTool {
  const MemorySearchTool({this.store});

  /// 记忆插件给的存储；为空时用 [ToolContext.memory]。
  final MemoryStore? store;

  static const maxResults = 10;

  @override
  String get name => 'memory_search';

  @override
  String get description => '按关键词查以前记下的关于这位用户的事（<memory> 里只有一行摘要，细节和没列出的在这里查）。'
      'query 是空格分开的几个词，每个词都出现的才算；不给 query 就列出最近的几条。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '关键词，空格分开'},
        },
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => MemorySearchTopic(args.string('query'));

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final query = args.string('query');
    final all = await _storeOf(store, context).all();
    final hits = [for (final e in all) if (query == null || matchesAll(e.text, query)) e];
    return ToolOutput(data: {
      'memories': [
        for (final e in hits.take(maxResults)) {'id': e.id, 'text': e.text, 'updated': ymd(e.updated)},
      ],
      if (hits.length > maxResults) 'more': '另有 ${hits.length - maxResults} 条，换更具体的关键词再查',
      if (hits.isEmpty) 'note': '没有记下相关的事',
    });
  }
}

/// 删掉一条记错了或过时的。
class MemoryDeleteTool extends AgentTool {
  const MemoryDeleteTool({this.store});

  /// 记忆插件给的存储；为空时用 [ToolContext.memory]。
  final MemoryStore? store;

  @override
  bool get writes => true;

  @override
  String get name => 'memory_delete';

  @override
  String get description => '删掉一条记错了、过时了或用户要求忘掉的记忆。id 是 mem_ 开头的编号。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'id': {'type': 'string', 'description': '要删的那一条的编号'},
        },
        'required': ['id'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const MemoryDeleteTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final id = args.string('id') ?? (throw const ToolArgumentError('id 必填'));
    try {
      await _storeOf(store, context).delete(id);
    } on ArgumentError catch (error) {
      throw ToolArgumentError('${error.message}，先用 memory_search 找到要删的那一条');
    }
    return ToolOutput(data: {'deleted': id});
  }
}

/// 按关键词翻以前的对话。
class ConversationSearchTool extends AgentTool {
  const ConversationSearchTool({this.log});

  /// 记忆插件给的对话记录；为空时用 [ToolContext.conversations]。
  final ChatStore? log;

  static const maxResults = 8;

  @override
  String get name => 'conversation_search';

  @override
  String get description => '按关键词查以前和这位用户的对话（用户的原话与你的回答）。'
      '用户提到「上次」「之前说过」的事、而 <memory> 里没有时用。query 是空格分开的几个词，每个词都出现在同一问一答里的才算。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '关键词，空格分开'},
        },
        'required': ['query'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => ConversationSearchTopic(args.string('query'));

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final query = args.string('query') ?? (throw const ToolArgumentError('query 必填'));
    final store = log ?? context.conversations ?? (throw StateError('记忆已关闭，不该给模型对话检索'));
    final hits = <ChatTurnEntry>[];
    for (final chat in await store.all()) {
      for (final e in await store.log(chat.id)) {
        if (e is ChatTurnEntry && matchesAll('${e.question}\n${hideComponentTags(e.answer)}', query)) hits.add(e);
      }
    }
    hits.sort((a, b) => b.at.compareTo(a.at));
    return ToolOutput(data: {
      'exchanges': [
        for (final e in hits.take(maxResults))
          {'at': '${ymd(e.at)} ${hm(e.at)}', 'user': clip(e.question, 200), 'answer': clip(hideComponentTags(e.answer), 400)},
      ],
      if (hits.length > maxResults) 'more': '另有 ${hits.length - maxResults} 处，换更具体的关键词再查',
      if (hits.isEmpty) 'note': '以前的对话里没有找到',
    });
  }
}
