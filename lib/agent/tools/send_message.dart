/// 对话之间互发消息：主对话的 Remi 与单独办事的对话（自动任务、做应用）用的是同一个工具，参数一样，
/// 说明按各自的处境写。
library;

import '../children.dart';
import '../results.dart';
import '../tasks/task.dart' show UserWords;
import '../tool.dart';

const sendMessageName = 'send_message';
const noReplyName = 'no_reply';

Map<String, Object?> _parameters({required String message, required String to, required String options, bool main = false}) => {
      'type': 'object',
      'properties': {
        'message': {'type': 'string', 'description': message},
        'to': {'type': 'string', 'description': to},
        'options': {
          'type': 'array',
          'items': {'type': 'string'},
          'description': options,
        },
      },
      'required': ['message', if (main) 'to'],
    };

/// 主对话给单独办事的对话发消息。
class SendMessageTool extends AgentTool {
  const SendMessageTool(this.line, {required this.kinds});

  final ChildLine line;

  /// 能发给哪几种。
  final List<AgentKind> kinds;

  @override
  String get name => sendMessageName;

  @override
  String get description => '''
给单独办理的事（${kinds.map((k) => k.label).join('、')}）发消息，由它接着办理。用于转达用户的回答和修改要求，如「换到 16:00」「改成 30」「继续」。
- App 会附上用户刚说的原话，不需要复述。
- 它正在办理时会马上看到；已经停下的会接着原来的记录办理。有结果或需要用户决定时，它会发消息给你。
- 发送后只用一句话回应用户，不要说已经办好。
- 修改自动任务以后什么时候运行、按什么要求运行，用管理自动任务的工具，不用这个。''';

  @override
  Map<String, Object?> get parameters => _parameters(
        message: '你的补充：用户的话单独看不明白时，写明指的是什么，如「那个」是哪一段预约。没有要补充的传空字符串。不写用户没有说过的要求',
        to: '发给哪一件，写它的编号，如 ${kinds.map((k) => '${k.id}:…').join('、')}',
        options: '不使用',
        main: true,
      );

  @override
  Set<String> get sites => const {};

  @override
  bool get writes => true;

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const PassOnTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final words = context.words.lastOrNull ?? (throw const ToolUnavailable('没有可以转达的话'));
    return sendToChild(line, args, words);
  }
}

/// [words] 为空的是 Remi 自己要说的，不是在转达用户的话。
Future<ToolOutput> sendToChild(ChildLine line, ToolArgs args, UserWords? words) async {
  final message = args.string('message') ?? '';
  if (words == null && message.trim().isEmpty) throw const ToolArgumentError('message 不能为空');
  final sent = await line.send(args.string('to')?.trim() ?? '', words: words, message: message);
  return ToolOutput(data: {
    'sent_to': sent.name,
    'note': sent.running ? '「${sent.name}」正在办理，马上会看到。' : '「${sent.name}」已接着办理。',
  });
}

/// 单独办事的 Agent 给主对话发消息。工具与参数都一样，说明按它的处境写。
class TellMainTool extends AgentTool {
  /// 自动任务：写的别的文字没有人看，结论也用它发。
  const TellMainTool.task()
      : description = '''
给主 Remi 发消息。主 Remi 在和用户对话，由它决定要不要告诉用户、怎么说。在后台运行时，你写的其他文字它和用户都看不到。
- 有结果时发一次，然后停下。没有需要用户知道的内容就不发，直接停下。
- 办理途中，只在情况与原要求不一样、要换做法、或用户需要早点知道时发，发完接着办理。不发普通进度。
- 需要用户决定时，把问题和做决定要用的信息写完整，并带上 options。发出后这一次就停下，用户回答后再继续。
- 主 Remi 发给你的消息写在 <message from="main"> 里，其中「用户原话」是用户说的，其余是它的补充。''',
        _message = '一两句纯文字，写清结论、时间、地点和数字，不用组件标签',
        _options = '需要用户决定时才带：给出的选项，没有现成选项时传空数组';

  /// 做应用：提问、交付、最后写的话本来就会送到，只用来在途中说一声。
  const TellMainTool.build()
      : description = '''
制作途中给主 Remi 发一条消息，由它决定要不要告诉用户，发完接着做。
- 只在情况与要求不一样、要换做法、或用户需要早点知道时发，如「电费数据每天只更新一次，做不到实时」。不发普通进度。
- ask 的问题、finish 的 summary 和停下时写的话会自动送达，不用再发一遍。
- 主 Remi 发给你的消息写在 <message from="main"> 里，其中「用户原话」是用户说的，其余是它的补充。''',
        _message = '一两句纯文字，写清情况和你打算怎么做',
        _options = '不使用。需要用户决定时用 ask';

  final String _message;
  final String _options;

  @override
  String get name => sendMessageName;

  @override
  final String description;

  @override
  Map<String, Object?> get parameters =>
      _parameters(message: _message, to: '不填就是发给主 Remi，目前只能发给它', options: _options);

  @override
  Set<String> get sites => const {};

  @override
  bool get writes => true;

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const TellMainTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async => tellMain(args, context.toMain);
}

/// 把 [args] 里的那条发出去。[main] 为空是用户正看着这段对话。
ToolOutput tellMain(ToolArgs args, ToMain? main) {
  if (main == null) throw const ToolUnavailable('用户正在看这段对话，直接写出来就能看到，不用发消息');
  final to = args.string('to')?.trim() ?? '';
  if (to.isNotEmpty && to != 'main') throw const ToolArgumentError('目前只能发给主 Remi，to 不填');
  final message = args.string('message')?.trim() ?? '';
  if (message.isEmpty) throw const ToolArgumentError('message 不能为空');
  final options = args.strings('options');
  main.send(message, options: options);
  return ToolOutput(
    data: {'note': options == null ? '已发给主 Remi。' : '已发给主 Remi，等用户回答。'},
    ends: options != null,
  );
}

/// 主对话收到单独办事的对话发来的消息、不用告诉用户时调。
class NoReplyTool extends AgentTool {
  const NoReplyTool();

  @override
  String get name => noReplyName;

  @override
  String get description => '收到自动任务或制作中的应用发来的消息、不需要告诉用户时调用。只在处理这类消息时使用，回答用户时不用。';

  @override
  Map<String, Object?> get parameters => const {'type': 'object', 'properties': <String, Object?>{}};

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const UnknownTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async =>
      throw const ToolUnavailable('用户在等你回答，写出回答');
}
