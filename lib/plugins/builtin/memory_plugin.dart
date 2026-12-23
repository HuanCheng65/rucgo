/// 记忆做成内置插件（技术验证）：内核不知道「记忆」是什么，这个插件包住
/// [agentPromptSession]，往系统提示里插两段说明、加四个工具；包住 [agentPromptOpening]，在对话开头放「关于你」
/// 索引，之后有变化时由 App 告诉模型。关掉「使用记忆」（[MemoryPlugin.enabled]）提示回到不带记忆的那一份。
///
/// 界面也是插件给的：Remi 设置里「记忆」那一组包在 [remiSettings] 这个空插槽上（见
/// memory_ui.dart），停用插件这一组就跟着没了。
library;

import '../../agent/chat_store.dart';
import '../../agent/memory.dart';
import '../../agent/opening.dart';
import '../../agent/tools/memory_tools.dart';
import '../agent_services.dart';
import '../kernel.dart';
import '../points.dart';
import '../ui.dart';
import 'memory_ui.dart';

const memoryInputSection = '''
- <memory>：你记下的关于用户的事，每条一行摘要，mem_ 开头的是编号。只在对话开头出现一次。
''';

const memoryUseSection = '''
<memory_use>
- 办理前先看 <memory>，相关的直接采用，如常去的地方、常一起预约的人，不用说明来自记忆。<memory> 只有摘要，细节用 memory_search 查，以前的对话用 conversation_search 查。
- 以后用得上、学校系统查不到的事才记。课表、预约、余额、成绩随时能查，不要记。
- 记忆与实时数据或用户刚说的话不一致时，以后者为准，并改写或删除那条记忆。
</memory_use>

''';

/// `<memory>` 段的标签名。
const memoryTag = 'memory';

/// 对话开头的 `<memory>`：每条一行摘要。比对变化时按全部记忆算，不只是列出来的这几十条。
OpeningBlock memoryBlock(List<MemoryEntry> entries) => OpeningBlock(
      tag: memoryTag,
      text: memoryIndex(entries) ?? '（还没有记忆）',
      facts: {for (final e in entries) e.id: memoryFact(e.id, e.text)},
    );

/// 一条记忆在 `<updates>` 里的写法。
OpeningFact memoryFact(String id, String text) => OpeningFact('记忆 $id', text.replaceAll(RegExp(r'\s+'), ' ').trim());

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
      agentPromptOpening,
      (opening, _) async => !enabled ? opening : [...opening, memoryBlock(await store.all())],
    );
  }
}
