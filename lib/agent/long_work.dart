/// 主对话交办、单独办的一件事比聊天长得多：先弄清条件、列步骤，查的时候由宽到窄，交出前对照原话检查，
/// 结果写成用户直接能读的。这几段提示与步骤清单只给它。
library;

import '../plugins/agent_services.dart';
import '../plugins/kernel.dart';
import 'agent_run.dart';
import 'agent_session.dart';
import 'chat.dart';
import 'loop_plugins.dart' show CompactionPlugin;
import 'tool.dart';
import 'tools/todo.dart';

const workSection = PromptSection('work', '''
<work>
开始前：
- 从用户原话中找出条件，如时间、范围、数量。它们用来筛选，不符合的不算结果。
- 想清楚交出什么才算办完。猜错就要重做的，用 ask_user 一次问清；其余按常理处理，在结果中写明。
- 需要三步以上的，先用 todo 列出步骤。

办理时：
- 查资料先用范围大的关键词，看有哪些内容，再逐步缩小。
- 一种查法没有结果时换一种，不重复相同的调用。换过几种仍然没有新内容时停下，记为没有查到。
- 关键的结论要读过原文。只看到搜索摘要的，在结果中写明。
- 查到的名单、数字随时记到 /work 下的文件，写结果时从文件中取。

发出前，对照用户原话检查一遍：
- 问的是否都回答了。
- 有没有放进不符合条件的内容。
- 名称、数字、日期与来源是否一致。
</work>

''');

const reportSection = PromptSection('report', '''
<report>
你发给 main 的结果，用户会直接阅读。用户没有看过办理过程，只关心自己问的事。
- 第一段直接回答用户的问题：结论是什么，有多确定，缺了什么。
- 只写回答这个问题用得上的内容。符合要求的放在最前面；不符合的不写资料，需要时用一句话说明排除了谁、为什么。
- 按用户关心的分类，如「今年入职的」「还不能确定的」，不按来源或查找的先后分。
- 多项内容用表格，不超过 4 列，每格写短语。
- 同一个限制只说一次，写明它影响了什么，如「学院官网打不开，名单可能不全」。没有查到的合成一句，不逐项写。
- 不写网址、报错、查找范围和判断过程，用户可以在页面上查看过程。
- 不确定的写明缺什么依据，不把推测写成事实。
</report>

''');

/// 装在 [AgentReportsPlugin] 后面：先装的后改提示，它的 `<agent>` 才排在这两段前面。
class LongWorkPlugin extends Plugin {
  LongWorkPlugin(this._steps);

  final WorkSteps _steps;

  /// 一轮里常常同时读好几个网页，比制作应用宽一些。
  static const nudgeAfter = 12;

  /// 办这样一件事要装的。[history] 是接着办的那段。
  static List<Plugin> all([List<ChatMessage> history = const []]) {
    final steps = WorkSteps(nudgeAfter: nudgeAfter, history: history);
    return [
      LongWorkPlugin(steps),
      CompactionPlugin(
        id: 'remi.compaction.work',
        compaction: Compaction(
          appendix: () async =>
              steps.all.isEmpty ? null : ['<current_state>', ...stepsState(steps.all), '</current_state>'].join('\n'),
        ),
      ),
    ];
  }

  @override
  String get id => 'remi.agent.work';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..contribute(agentTools, (_) => [TodoTool(_steps)], order: ToolOrder.conversation)
    ..after(
      agentPromptSession,
      (parts, _) => parts.insertAfter('role', reportSection).insertAfter('role', workSection),
    )
    ..after(agentToolRun, (ToolRun run, ToolInvocation i) async {
      if (i.nested || i.call.name == todoName) return run;
      final note = _steps.worked();
      return note == null ? run : run.replacing('${run.content}$note');
    });
}
