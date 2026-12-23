/// 应用能整个代替的自带插件（SDK 的 replace），生成 SDK 类型、检查应用、管理页都照这一份。
library;

class ReplaceablePlugin {
  const ReplaceablePlugin(this.id, {required this.name, required this.describe});

  /// [Plugin.id]。
  final String id;

  /// 给用户看的叫法，接在「代替」后面。
  final String name;

  /// 给写应用的人看的：它做什么，代替以后要自己补上什么。
  final String describe;
}

const openPlugins = [
  ReplaceablePlugin(
    'remi.memory',
    name: 'Remi 的记忆',
    describe: 'Remi 的记忆：记住、查、删记忆的工具，对话开头的 <memory>，Remi 设置里「记忆」一组。'
        '代替它的应用用 action（always: true）给 Remi 工具，用 after('"'agent.prompt.opening@1'"') 放对话开头的内容，'
        '用 after('"'agent.prompt.session@1'"') 写怎么用。原来记下的内容留着，停用应用就回来。',
  ),
];

final replaceablePlugins = {for (final p in openPlugins) p.id: p};
