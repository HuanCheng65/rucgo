/// 记忆做成内置插件（技术验证）：内核不知道「记忆」是什么，这个插件包住
/// [agentPromptSession]，往系统提示里插两段说明、加四个工具；包住 [agentPromptTurn]，每一问在用户消息里放
/// 「关于你」索引。关掉「使用记忆」（[MemoryPlugin.enabled]）提示回到不带记忆的那一份。
///
/// 界面也是插件给的：Remi 设置里「记忆」那一组包在 [remiSettings] 这个空插槽上（见
/// memory_ui.dart），停用插件这一组就跟着没了。
library;

import '../../agent/chat_store.dart';
import '../../agent/memory.dart';
import '../../agent/tools/memory_tools.dart';
import '../agent_services.dart';
import '../kernel.dart';
import '../points.dart';
import '../ui.dart';
import 'memory_ui.dart';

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

  /// 只进主对话：任务对话不读写「关于你」，写应用用不上。
  @override
  Set<String> get conversations => const {ProfilesPlugin.chat};

  /// 「使用记忆」开着。插件自己的设置：关着时提示里不加记忆，设置里那一组还在。
  bool get enabled => _enabled;
  var _enabled = true;

  PluginScope? _scope;

  /// 改开关；变了就让内核重算按会话缓存的提示。
  void setEnabled(bool on) {
    if (on == _enabled) return;
    _enabled = on;
    _scope?.changed(agentTools);
  }

  @override
  void setup(PluginScope scope) {
    _scope = scope;
    scope.wrapWidget(remiSettings, memorySettings);
    scope.after(
      agentPromptSession,
      (parts, _) => !enabled
          ? parts
          : parts
                .insertAfter('input_head', const PromptSection('memory_input', memoryInputSection))
                .insertAfter('workspace', const PromptSection('memory_use', memoryUseSection)),
    );
    scope.contribute(
      agentTools,
      (_) => !enabled
          ? const []
          : [
              MemorySaveTool(store: store),
              MemorySearchTool(store: store),
              MemoryDeleteTool(store: store),
              ConversationSearchTool(log: log),
            ],
      order: ToolOrder.memory,
    );
    scope.after(
      agentPromptTurn,
      (turn, _) async =>
          !enabled ? turn : [...turn, PromptSection('memory', memoryBlock(memoryIndex(await store.all()) ?? ''))],
    );
  }
}
