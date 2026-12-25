/// 对用户说话的两个工具：发一条消息，加一个表情。说了什么由界面从调用的参数里读（见 `speech.dart`）。
library;

import '../results.dart';
import '../speech.dart';
import '../tool.dart';

/// 发出去以后告诉模型的。
const toldResult = '已发出';

class TellUserTool extends AgentTool {
  const TellUserTool();

  @override
  String get name => tellUserName;

  @override
  String get description => '''
给用户发一条消息，在对话里显示为一个气泡。用户只能看到用它发出的内容，你直接写的文字用户看不到。
- 一条只说一件事，可以有几段。有几件事时，在同一轮里发出几条，按先后排好。
- 给其他 Agent 发消息用 message_agent。''';

  @override
  Map<String, Object?> get parameters => const {
        'type': 'object',
        'properties': {
          'message': {'type': 'string', 'description': '消息内容。卡片、图片和文件用组件写在里面'},
          'options': {
            'type': 'array',
            'items': {'type': 'string'},
            'maxItems': maxTellOptions,
            'description': '用户可能的回答，最多 $maxTellOptions 个，显示成按钮，用户可以不选。必须等用户决定才能继续时，用 ask_user',
          },
          'last': _last,
        },
        'required': ['message'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const SpeechTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    return ToolOutput(data: toldResult, after: tellAfter(args));
  }
}

/// 查一次 `tell_user` 的参数，返回发出以后还要不要往下走。
AfterStep tellAfter(ToolArgs args) {
  if (args.string('message') == null) throw const ToolArgumentError('message 不能为空');
  args.strings('options');
  return _after(args);
}

class ReactTool extends AgentTool {
  const ReactTool();

  static const emojis = ['👍', '❤️', '😄', '🎉', '🙏'];

  @override
  String get name => reactName;

  @override
  String get description => '给用户最近的一条消息加一个表情，表示收到。用户只是告诉你一声、道谢或说好，不需要回话时使用。'
      '用户提问或要求办事时，用 tell_user 回答。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'emoji': {'type': 'string', 'enum': emojis, 'description': '${emojis.join(' ')} 中的一个，直接写 emoji'},
          'last': _last,
        },
        'required': ['emoji'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const SpeechTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    if (!emojis.contains(args.string('emoji')?.trim())) {
      throw ToolArgumentError('emoji 只能是 ${emojis.join(' ')} 中的一个');
    }
    return ToolOutput(data: toldResult, after: _after(args));
  }
}

const _last = {
  'type': 'boolean',
  'description': '要说的都说完时填 true，发出后就停下。同一轮还调用了要看结果的工具时不填',
};

AfterStep _after(ToolArgs args) => args.flag('last') ? AfterStep.stop : AfterStep.settled;
