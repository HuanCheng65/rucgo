/// Remi 开放给插件的服务（技术验证：先开「组一问的提示」这一个）。
///
/// 前缀缓存是这个服务的约定，谁包它都得守：[PromptParts.system] 与 [PromptParts.tools]
/// 在一段对话里要逐字节不变（只能依赖装了哪些插件、插件自己的设置），每一问会变的
/// 东西放进 [PromptParts.turn]，接在这一问用户消息的 `<context>` 后面。
library;

import '../agent/campus/directory.dart';
import '../agent/prompt.dart';
import '../agent/tool.dart';
import 'kernel.dart';

/// 一段有名字的提示，插件按名字定位、插在前后。
class PromptSection {
  const PromptSection(this.id, this.text);

  final String id;
  final String text;
}

/// 组提示要用的输入。
class PromptInput {
  const PromptInput({required this.directory, required this.now, this.features = const {}});

  final SiteDirectory directory;
  final DateTime now;
  final Map<String, String> features;
}

/// 组好的提示。不可变：插件改要用 [insertAfter] / [withTools] / [withTurn] 生成新的。
class PromptParts {
  const PromptParts({required this.system, required this.tools, this.turn = const []});

  final List<PromptSection> system;
  final List<AgentTool> tools;
  final List<PromptSection> turn;

  String get systemText => system.map((s) => s.text).join();

  /// 把 [section] 插在名为 [after] 的段后面；没有这一段就接在最后。
  PromptParts insertAfter(String after, PromptSection section) {
    final i = system.indexWhere((s) => s.id == after);
    final next = [...system]..insert(i < 0 ? system.length : i + 1, section);
    return PromptParts(system: next, tools: tools, turn: turn);
  }

  PromptParts withTools(List<AgentTool> more) => PromptParts(system: system, tools: [...tools, ...more], turn: turn);

  PromptParts withTurn(PromptSection section) => PromptParts(system: system, tools: tools, turn: [...turn, section]);
}

/// 组一问的提示。App 自带的提供（[BasePromptPlugin]），插件可以包。用户插件只能看，
/// 不能改——改 Remi 的提示是高权限，要先过用户确认（还没做）。
const agentPromptBuild = Method<PromptInput, PromptParts>(
  'agent.prompt.build@1',
  policy: ServicePolicy(
    intercept: InterceptMode.full,
    userIntercept: InterceptMode.full,
    timeout: Duration(milliseconds: 500),
  ),
);

/// 内置的提示：现在的系统提示与工具，去掉记忆那几样（记忆改由 [MemoryPlugin] 加）。
class BasePromptPlugin extends Plugin {
  @override
  String get id => 'builtin.prompt';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) {
    scope.provide(agentPromptBuild, (input) => PromptParts(
          system: [for (final s in systemSections(features: input.features)) PromptSection(s.id, s.text)],
          tools: assistantTools(memory: false, directory: input.directory),
        ));
  }
}
