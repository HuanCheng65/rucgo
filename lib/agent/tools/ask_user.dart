import '../results.dart';
import '../tool.dart';

/// 问用户一个问题，给两到四个选项。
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
  String get description => '问用户一个问题，界面上显示问题与几个可点的选项，最后还有一个「其他」让用户自己写。'
      '只在缺的是只能由用户给的内容、又有现成的几个可选值时用（写工具返回的 missing、核对没通过要用户补的）；查询类的缺参数按上下文推断，不要问。'
      'question 是一句问话；options 是 2 到 4 个选项，必须取自工具查到的真实数据（如 space_search 给的空闲时段、可选用途），不要编。'
      '一次让用户在选项里挑一件事；缺几项而没有现成选项的，不用它，在回答里一次问清。单独调用，不要和别的工具放在同一轮。用户的回答会作为这次调用的结果给你，拿到后接着办。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'question': {'type': 'string', 'description': '问用户的那句话'},
          'options': {
            'type': 'array',
            'items': {'type': 'string'},
            'minItems': 2,
            'maxItems': maxOptions,
            'description': '2 到 4 个选项，每个是用户可能的回答，取自查到的真实数据',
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
    // 参数不对的先报参数：单独调用时循环认不出它，就走到这里。
    read(args);
    throw const ToolArgumentError('ask_user 要单独调用：先处理同一轮里其他工具的结果，需要时再问。');
  }
}
