/// 记忆，App 自带的一个插件。它只用别的插件也能用的东西：自己的文件夹与设置（[PluginScope.data]）、
/// 以前的对话（[conversationSearch]）、工具名单（[agentTools]）、系统提示（[agentPromptSession]）与
/// 对话开头的资料（[agentPromptOpening]）、Remi 设置里的一处（[remiSettings]）。所以能整个换成另一套
/// （[Plugin.replaces]）：它登记的一样都看不见，记下的留着，换回来还在。
library;

import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../../agent/memory.dart';
import '../../agent/tool.dart' show AgentTool;
import '../../agent/tools/memory_tools.dart';
import '../agent_services.dart';
import '../conversation_services.dart';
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

class MemoryPlugin extends Plugin with ChangeNotifier {
  @override
  String get id => 'remi.memory';

  @override
  Trust get trust => Trust.builtin;

  @override
  Trust get replaceableBy => Trust.user;

  /// 只进主对话：任务对话不读写「关于你」，写应用用不上。
  @override
  Set<String> get conversations => const {ProfilesPlugin.chat};

  @override
  Set<Service> get needs => const {conversationSearch};

  /// 「使用记忆」开着。关着时提示里不加记忆，设置里那一组还在，记下的留着。还没读出来时为空。
  bool? get enabled => _enabled;
  bool? _enabled;
  bool get _on => _enabled ?? false;

  late PluginScope _scope;

  /// 记下的内容。
  MemoryStore get store => _store ??= MemoryStore(_scope.data.files);
  MemoryStore? _store;

  /// 改开关，正开着的对话当场见效。
  Future<void> setEnabled(bool on) async {
    if (on == _enabled) return;
    _enabled = on;
    notifyListeners();
    _scope.changed(agentTools);
    await _scope.data.settings.set(useKey, on);
  }

  static const useKey = 'use';

  @override
  Future<void> setup(PluginScope scope) async {
    _scope = scope;
    scope.wrapWidget(remiSettings, (context, _, original) => memorySettings(this, original));
    scope.after(
      agentPromptSession,
      (parts, _) => !_on
          ? parts
          : parts
                .insertAfter('input_head', const PromptSection('memory_input', memoryInputSection))
                .insertAfter('workspace', const PromptSection('memory_use', memoryUseSection)),
    );
    late final tools = memoryTools(store, (query) => scope.kernel.call(conversationSearch, query));
    scope.contribute(agentTools, (_) => _on ? tools : const [], order: ToolOrder.memory);
    scope.after(
      agentPromptOpening,
      (opening, _) async => _on ? [...opening, memoryBlock(await store.all())] : opening,
    );
    final saved = (await scope.data.settings.all())[useKey];
    _enabled ??= saved is bool ? saved : true;
    notifyListeners();
    scope.changed(agentTools);
  }
}

/// 记忆的四个工具。
List<AgentTool> memoryTools(MemoryStore store, Future<List<PastExchange>> Function(String query) search) => [
  MemorySaveTool(store),
  MemorySearchTool(store),
  MemoryDeleteTool(store),
  ConversationSearchTool(search),
];
