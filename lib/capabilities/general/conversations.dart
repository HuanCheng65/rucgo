/// remi.conversations.*：读用户与 Remi 以前的对话。要用户允许；自带的记忆插件读的是同一份
/// （plugins/conversation_services.dart）。
library;

import '../../plugins/conversation_services.dart';
import '../../plugins/kernel.dart';
import '../capability.dart';

List<Capability> conversationCapabilities(Future<Kernel> Function() kernel) {
  Map<String, Object?> exchange(PastExchange e) => {
    'conversation': e.conversation,
    'at': e.at.toIso8601String(),
    'question': e.question,
    'answer': e.answer,
  };
  int limit(Map<String, Object?> args) => (args.maybe<num>('limit') ?? 20).toInt().clamp(1, 100);
  return [
    Capability(
      name: 'remi.conversations.list',
      version: 1,
      consequence: Consequence.read,
      scope: 'conversations:read',
      description: '用户与 Remi 的各段对话，最近的在前：编号、标题、开始与最后一次的时间。limit 最多 100，默认 20。',
      run: (_, args) async => [
        for (final c in (await (await kernel()).call(conversationList, null)).take(limit(args)))
          {'id': c.id, 'title': c.title, 'started': c.started.toIso8601String(), 'updated': c.updated.toIso8601String()},
      ],
    ),
    Capability(
      name: 'remi.conversations.read',
      version: 1,
      consequence: Consequence.read,
      scope: 'conversations:read',
      description: '一段对话里的各问各答，按先后。',
      run: (_, args) async => [
        for (final e in await (await kernel()).call(conversationRead, args.need<String>('id'))) exchange(e),
      ],
    ),
    Capability(
      name: 'remi.conversations.search',
      version: 1,
      consequence: Consequence.read,
      scope: 'conversations:read',
      description: '在以前的对话里找：几个词用空格分开，要出现在同一问里。最近的在前。limit 最多 100，默认 20。',
      run: (_, args) async => [
        for (final e in (await (await kernel()).call(conversationSearch, args.need<String>('query'))).take(limit(args)))
          exchange(e),
      ],
    ),
  ];
}
