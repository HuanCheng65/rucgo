/// 当面聊天的交接：一段对话里常常说到好几件事，要留的与单独办一件事的不同。
library;

import '../plugins/kernel.dart';
import 'handoff.dart';
import 'system_reminder.dart';

final chatHandoffPrompt = systemReminder('''
对话太长了，要压缩。这一次不要调用工具，也不要回答用户，只把到目前为止的对话写成一份摘要：后面的对话会用它代替上面的原文。

摘要保留四类内容：
1. 用户的目标与偏好：要办什么事，说过的要求和习惯（常去的地方、常一起的人、习惯的用途）。
2. 已经办成或撤销的事：什么事、对象的名称、日期与时间、结果；工具结果里的编号（sp_、bk_、n_、m_ 等开头的）原样照抄，后面还要用。
3. 还没办完的事：办到哪一步，还缺什么。
4. 用户纠正过的地方：助手原来怎么理解或怎么做，用户怎么纠正。

已有 <handoff> 时，那是更早的摘要，其中的内容照样并入这四类，不要丢。

不保留查询结果的原始数据（课表、成绩、余额、通知列表、空闲时段这些随时能重查），也不保留寒暄和过程性的话。

用中文，按上面四类各写一个小标题，下面分条，每条一句；哪一类没有就写「无」。只输出摘要本身。''');

class ChatHandoffPlugin extends Plugin {
  ChatHandoffPlugin({required this.opening, required this.ownPrompt});

  /// 对话开头的资料，现取一份最新的：开头那条里写的可能已经变了。
  final Future<String?> Function() opening;

  /// 任务对话也在这一页接着问，前台后台用同一份提示词，不换。
  final bool ownPrompt;

  @override
  String get id => 'remi.handoff.chat';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) {
    if (ownPrompt) scope.provideSync(agentHandoffPrompt, (_) => chatHandoffPrompt);
    scope.contribute(agentHandoffState, (_) => [HandoffState('opening', opening)]);
  }
}
