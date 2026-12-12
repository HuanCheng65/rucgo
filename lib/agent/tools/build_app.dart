import '../results.dart';
import '../tool.dart';

/// 开始做一个应用：在 App 里另开一段制作（写应用的模型、它自己的工具），交回一张应用卡。
/// 制作页里能看过程、回答它的提问、预览，做好了由用户点「添加」。
abstract interface class AppBuildStarter {
  /// 开始做，返回项目编号（应用卡凭它找到这次制作）。
  Future<String> start({required String request, required String name});
}

/// 让写应用的模型做一个迷你应用。制作是另一段对话，这里只交出要求、放一张卡，不等它做完。
class BuildAppTool extends AgentTool {
  const BuildAppTool();

  @override
  String get name => 'build_app';

  @override
  String get description => '做一个装在 RUCGo 里的小应用：用户要一个能反复用的工具（记账、提醒、盯某个数、算东西、'
      '把学校数据换个方式看），而不是只问一次答案时用。应用能读校园卡、课表、成绩、空间预约等学校数据，能存数据、'
      '定时在后台运行、发通知、放「今天」页磁贴。调用后另开一段制作，用户在卡片上打开制作页看过程、回答问题、预览，'
      '做好后自己点「添加」。这里不等它做完：调用后告诉用户已开始制作、可以点卡片查看，不要自己写代码，也不要编造'
      '应用的功能细节。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'request': {
            'type': 'string',
            'description': '交给写应用的模型的要求：用户要什么、数据从哪来、什么时候提醒、要算什么。'
                '照用户的原话与这段对话里说过的细节写全，用户没说的不要替他定。',
          },
          'name': {'type': 'string', 'description': '应用名，直述功能，2 到 6 个字，如「电费提醒」「绩点计算」'},
        },
        'required': ['request', 'name'],
      };

  @override
  Set<String> get sites => const {};

  @override
  bool get writes => true;

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => BuildAppTopic(args.string('name'));

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final request = args.string('request')?.trim() ?? '';
    final name = args.string('name')?.trim() ?? '';
    if (request.isEmpty) throw const ToolArgumentError('request 必填：写清用户要什么');
    if (name.isEmpty || name.length > 12) throw const ToolArgumentError('name 写一个 2 到 6 个字的应用名');
    final builds = context.builds ?? (throw const ToolUnavailable('这里不能做应用'));
    final project = await builds.start(request: request, name: name);
    return ToolOutput(
      data: {'started': name, 'note': '制作已开始，用户可以点卡片打开制作页。做好后由用户自己添加。'},
      cards: [AppBuildCard(project: project, name: name)],
    );
  }
}
