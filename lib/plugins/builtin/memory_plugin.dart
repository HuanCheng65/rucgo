/// 记忆做成内置插件（技术验证）：内核不知道「记忆」是什么，这个插件包住
/// [agentPromptSession]，往系统提示里插两段说明、加四个工具；包住 [agentPromptTurn]，每一问在用户消息里放
/// 「关于你」索引。关掉「使用记忆」就是停用这个插件，提示回到不带记忆的那一份。
library;

import '../../agent/chat_store.dart';
import '../../agent/memory.dart';
import '../../agent/tools/memory_tools.dart';
import '../agent_services.dart';
import '../kernel.dart';

const memoryInputSection = '''
- <memory>：你以前记下的关于这位用户的事，每条一行摘要（mem_ 开头的是编号）。仅作参考，办事以工具查到的实时数据为准。
''';

const memoryUseSection = '''
<memory_use>
- 你有记忆：<memory> 里是记下的关于这位用户的事，memory_search 查细节，conversation_search 查以前的对话。
- 办事之前先看 <memory>，用得上的直接用（如常去的地方、常一起的人、习惯的用途），用了不必提是从记忆来的。
- 记什么由你判断：以后用得上、学校系统里查不到的事。不要记课表、预约、余额、成绩这类随时查得到的东西。
- 记下的事与实时数据或用户刚说的话不一致时，以后者为准，并用 memory_save 改写那一条或用 memory_delete 删掉。
</memory_use>

''';

/// 每一问用户消息里的 `<memory>` 段。
String memoryBlock(String index) => '<memory>\n${index.isEmpty ? '（还没有记下关于这位用户的事）' : index}\n</memory>';

class MemoryPlugin extends Plugin {
  MemoryPlugin({required this.store, required this.log});

  final MemoryStore store;
  final ChatStore log;

  @override
  String get id => 'builtin.memory';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) {
    scope.after(
      agentPromptSession,
      (parts, _) => parts
          .insertAfter('input_head', const PromptSection('memory_input', memoryInputSection))
          .insertAfter('capabilities', const PromptSection('memory_use', memoryUseSection))
          .withTools([
            MemorySaveTool(store: store),
            MemorySearchTool(store: store),
            MemoryDeleteTool(store: store),
            ConversationSearchTool(log: log),
          ]),
    );
    scope.after(
      agentPromptTurn,
      (turn, _) async => [...turn, PromptSection('memory', memoryBlock(memoryIndex(await store.all()) ?? ''))],
    );
  }
}
