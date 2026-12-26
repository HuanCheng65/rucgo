/// App 自带的工具与 skill，一件一个插件：能单独停、单独换成另一种做法（[Plugin.replaces]）。
///
/// 换掉一件工具：代替它的插件写 `replaces: {'remi.tools.weather'}`，再往 [agentTools] 里给自己的。
/// 系统提示里只讲它的那一行跟着去掉（见 `agent/prompt.dart` 的 systemSections）。
library;

import '../../agent/prompt.dart';
import '../../agent/skills.dart';
import '../../agent/tool.dart';
import '../../agent/tools/mail.dart' show mailTools;
import '../../agent/tools/tasks.dart' show taskDoneName, taskNextName;
import '../../agent/tools/workspace_tools.dart' show workspaceTools;
import '../agent_services.dart';
import '../kernel.dart';

/// 编号是这个前缀加工具名。
const toolPluginPrefix = 'remi.tools.';

/// 编号是这个前缀加 skill 名。
const skillPluginPrefix = 'remi.skills.';

/// 一件工具。
class ToolPlugin extends Plugin {
  ToolPlugin(
    this.name,
    this.make, {
    required this.order,
    this.into = agentTools,
    this.conversations,
    this.replaceableBy = Trust.user,
    this.when,
  });

  final String name;
  final ToolMaker make;
  final int order;

  /// 放进哪张名单：[agentTools] 或 [agentDeferredTools]。
  final ListMethod<ToolsInput, AgentTool> into;

  /// 什么时候有它，为空是一直有。
  final bool Function(ToolsInput input)? when;

  @override
  String get id => '$toolPluginPrefix$name';

  @override
  Trust get trust => Trust.builtin;

  @override
  final Set<String>? conversations;

  @override
  final Trust replaceableBy;

  @override
  void setup(PluginScope scope) =>
      scope.contribute(into, (input) => when?.call(input) ?? true ? [make(input.directory)] : const [], order: order);
}

/// 文件工具与 run_code 用的工作区：长结果、skill、没列出参数的工具都靠它，只许可信的插件换。
class WorkspaceToolsPlugin extends Plugin {
  @override
  String get id => '${toolPluginPrefix}workspace';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope.contribute(agentTools, (_) => workspaceTools, order: ToolOrder.workspace);
}

/// 一份 skill。
class SkillPlugin extends Plugin {
  SkillPlugin(this.skill, {required this.order});

  final Skill skill;
  final int order;

  @override
  String get id => '$skillPluginPrefix${skill.name}';

  @override
  Trust get trust => Trust.builtin;

  @override
  Trust get replaceableBy => Trust.user;

  @override
  void setup(PluginScope scope) => scope.contribute(agentSkills, (_) => [skill], order: order);
}

/// 停下来问用户、给任务定下次和收尾的几件，换坏了对话会停在半路。
const _fixed = {'ask_user', taskNextName, taskDoneName};

/// 自带的全部工具与 skill。在名单里的先后就是列在这里的先后。
List<Plugin> toolPlugins() {
  Iterable<ToolPlugin> made(List<AgentTool> tools, int from, Set<String> conversations, {bool mail = false}) => [
    for (final (i, t) in tools.indexed)
      ToolPlugin(
        t.name,
        (_) => t,
        order: from + i,
        conversations: conversations,
        replaceableBy: _fixed.contains(t.name) ? Trust.builtin : Trust.user,
        when: mail ? (input) => input.mail : null,
      ),
  ];
  return [
    for (final (i, MapEntry(:key, :value)) in commonToolMakers.entries.indexed)
      ToolPlugin(
        key,
        value,
        order: ToolOrder.common + i,
        replaceableBy: _fixed.contains(key) ? Trust.builtin : Trust.user,
      ),
    ...made(chatOnlyTools, ToolOrder.conversation, const {ProfilesPlugin.chat}),
    ...made(taskOnlyTools, ToolOrder.conversation, const {ProfilesPlugin.task}),
    WorkspaceToolsPlugin(),
    // 接了邮箱才有。
    ...made(mailTools, ToolOrder.mail, const {ProfilesPlugin.chat, ProfilesPlugin.task}, mail: true),
    for (final (i, t) in deferredTools.indexed) ToolPlugin(t.name, (_) => t, order: i, into: agentDeferredTools),
    for (final (i, s) in builtinSkills.indexed) SkillPlugin(s, order: i),
  ];
}
