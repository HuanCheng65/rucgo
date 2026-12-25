/// 一件事可能分几次办：到了时间、有了新记录，App 用 `<task_run>` 叫它接着同一段对话办。这里是只有任务自己的
/// 对话才要的提示：醒来时怎么办（`<wake>`），与压缩时的摘要怎么写。
library;

import '../../plugins/agent_services.dart';
import '../../plugins/kernel.dart';
import '../handoff.dart';
import '../system_reminder.dart';

/// 它的对话超过这么长，自己醒来办完一次就压缩：下次可能隔很久，不用带着全部过程。
const taskRestAt = 30000;

/// 自己醒来时用到邮件工具，回给它的。
const mailClosedOnWake = '这次是到时间自动办理，用户不在，不能读取邮件。需要用到邮件时告诉用户，用户回复后就可以读取。';

/// 前台后台装的一样，系统提示才一字不差。
class TaskWakesPlugin extends Plugin {
  TaskWakesPlugin({required this.reports});

  /// 有上级：结果发给主对话。没有的，写的话作为通知发给用户。
  final bool reports;

  @override
  String get id => 'remi.agent.wakes';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..provideSync(agentHandoffPrompt, (_) => taskHandoffPrompt)
    ..after(
      agentPromptSession,
      (parts, _) => parts.insertAfter(reports ? 'report' : 'role', reports ? wakeSection : unlinkedWakeSection),
    );
}

const wakeSection = PromptSection('wake', '''$_opening
- 没有需要办理、也没有需要告诉用户的内容时，直接结束，不发消息。
- 以前交过结果文件的，在原来那份上更新，发消息说明这次改了什么。
$_rest''');

/// 没有主对话收消息时用的。
const unlinkedWakeSection = PromptSection('wake', '''$_opening
- 没有需要办理、也没有需要告诉用户的内容时，直接结束，不写回答。
- 办理了，或查到需要告诉用户的内容时，写一两句纯文字结论，不用组件标签。它会作为通知发送。
- 缺少信息时，在回答中一次问清，用户之后会回答。
$_rest''');

const _opening = '''
<wake>
这件事可能分几次办。收到 <task_run> 时，是到了时间或有了新记录，App 叫你接着办，用户现在不在。
- 以用户原话为准，后来说的优先。以前办理的过程都在这段对话中。
- 情况会变，需要的数据重新查询，不直接用上次的结果。
- 只告诉用户这次新增和变化的内容。已经说过、没有变化的不再说。''';

const _rest = '''
- 用户撤销过的预约、选择了「暂不办理」的步骤，不要再次办理。
- 收到「办理：某一步」，表示用户在待确认卡片上按下了「办理」。重新查询一次，按同样的参数办理；情况有变化时照实际可行的办理，并说明哪里变了。
- 还要再等一段时间才有结果的，用 task_next 定下次的时间。
- 定期办理的事已经完成，或继续办理没有意义时，用 task_done 结束。
</wake>

''';

/// 多记已办理的与已告诉用户的，免得重复预约、重复通知。
final taskHandoffPrompt = systemReminder('''
把以上过程写成一份交接摘要，留给下一次继续办理这件事的你。那时能看到用户的原话和最近几步，看不到其余内容。

使用以下格式，没有内容的写「无」：

## 目标
[用一两句话写明用户要什么，怎样算办完]

## 要求
- [用户提出的条件、偏好和纠正]

## 已办理
- [日期：办了什么，编号；用户撤销或选择暂不办理的也写明]

## 已告诉用户
- [日期：说过的结论，用来判断下次有没有变化]

## 已确认
- [以后还用得上的结论，以及来源和查询日期]

## 查法
- [有效的查法；无效的查法和原因]

## 文件
- [路径：内容，有没有交给用户]

## 下次
1. [醒来后要做的，按先后顺序列出]

$handoffRules''');
