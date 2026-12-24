import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/plugins/builtin/ally/settings.dart' show allyPluginId;

/// 测试直接写进来的对话都算 Remi Ally 开的。
class AllyChatStore extends MemoryChatStore {
  @override
  Future<void> append(String conversation, TaskLogEntry entry) async {
    if (entry is! ChatOpenedEntry && (await log(conversation)).isEmpty) {
      await super.append(conversation, ChatOpenedEntry(entry.at, allyPluginId));
    }
    await super.append(conversation, entry);
  }
}
