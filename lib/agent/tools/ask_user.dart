import '../results.dart';
import '../tool.dart';

/// 问用户一个问题，给两到四个选项。主对话、自动任务、做应用用的是同一个。
///
/// 它不在执行器里跑：对话循环见到它就停下这一问，把问题与选项交给界面（见
/// `AgentLoop.run`）；用户点了选项或者自己写了一句，那句话作为这次调用的结果发回去，
/// 接着答。只有它和别的工具同一轮调用时才走到 [run]，那时报错，让模型先处理别的。
class AskUserTool extends AgentTool {
  const AskUserTool();

  static const toolName = 'ask_user';

  static const maxOptions = 4;

  @override
  String get name => toolName;

  @override
  String get description => '''
向用户提一个问题，显示 2 到 4 个选项，用户也可以自己填写。用户的回答作为结果返回。
- 只在缺少必须由用户决定的内容时使用，一次问一件事。
- 问题里写全做决定要用的信息。
- 选项涉及时间、地点等数据时，取自查到的结果，不要编造。
- 单独调用，不要与其他工具放在同一轮。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'question': {'type': 'string', 'description': '要问的问题'},
          'options': {
            'type': 'array',
            'items': {'type': 'string'},
            'minItems': 2,
            'maxItems': maxOptions,
            'description': '2 到 4 个选项，每个是用户可能的回答',
          },
        },
        'required': ['question', 'options'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const AskTopic();

  /// 读出问题与选项；不合要求抛 [ToolArgumentError]。
  static ({String question, List<String> options}) read(ToolArgs args) {
    final question = args.string('question') ?? (throw const ToolArgumentError('question 必填'));
    final options = [
      for (final o in args.strings('options') ?? const <String>[])
        if (o.trim().isNotEmpty) o.trim(),
    ];
    if (options.length < 2 || options.length > maxOptions) {
      throw const ToolArgumentError('options 要给 2 到 $maxOptions 个');
    }
    return (question: question, options: options);
  }

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    throw ToolArgumentError(refusal(args));
  }

  /// 没有问成的原因。参数不对的先报参数：单独调用时循环认不出它，也走到这里。
  static String refusal(ToolArgs args) {
    try {
      read(args);
    } on ToolArgumentError catch (e) {
      return e.message;
    }
    return 'ask_user 要单独调用：先处理同一轮里其他工具的结果，需要时再问。';
  }
}
