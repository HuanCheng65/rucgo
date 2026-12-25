/// 停止一个正在办事的 Agent。
library;

import '../results.dart';
import '../tool.dart';

const stopAgentName = 'stop_agent';

class StopAgentTool extends AgentTool {
  const StopAgentTool();

  @override
  String get name => stopAgentName;

  @override
  String get description => '''
停止一个正在办理的 Agent，它不再发来结果。
- 用户说不用办了时使用。要更改要求的，用 message_agent 转达，不用停止。
- 已经查到的内容会保留。用户又要继续时，用 message_agent 发给它。
- 只停止正在办理的这一次。以后还会定时办理的，取消用 task_cancel。''';

  @override
  Map<String, Object?> get parameters => const {
        'type': 'object',
        'properties': {
          'agent_id': {'type': 'string', 'description': 'Agent 的编号'},
        },
        'required': ['agent_id'],
      };

  @override
  Set<String> get sites => const {};

  @override
  bool get writes => true;

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const StopTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final spawner = context.spawner ?? (throw const ToolUnavailable('这里不能停止 Agent'));
    final id = args.string('agent_id')?.trim() ?? '';
    if (id.isEmpty) throw const ToolArgumentError('agent_id 必填');
    return ToolOutput(data: {'note': await spawner.stop(id)}, after: AfterStep.settled);
  }
}
