import '../../miniapp/user_apps.dart';
import '../results.dart';
import '../tasks/task.dart' show UserWords;
import '../tool.dart';

/// 开始做一个应用：在 App 里另开一段制作（写应用的模型、它自己的工具），交回一张应用卡。
/// 制作页里能看过程、回答它的提问、预览，做好了由用户点「添加」。
abstract interface class AppBuildStarter {
  /// 开始做，返回项目编号（应用卡凭它找到这次制作）。[words] 是用户在主对话里的原话：[request] 是模型
  /// 整理的，核对授权不认它。
  Future<String> start({required String request, required String name, List<UserWords> words = const []});

  /// 改用户装着的应用 [app]（/apps 下的文件夹名）：打开它的制作，把要求发进去。返回项目编号与
  /// 应用名。没有这个应用、或不是用户做的，抛 [ToolArgumentError]；正在制作中抛 [ToolUnavailable]。
  Future<({String project, String name})> edit({
    required String app,
    required String request,
    List<UserWords> words = const [],
  });
}

/// 让写应用的模型做一个迷你应用。制作是另一段对话，这里只交出要求、放一张卡，不等它做完。
class BuildAppTool extends AgentTool {
  const BuildAppTool();

  @override
  String get name => 'build_app';

  @override
  String get description => '''
制作一个安装在 RUCGo 中的小应用。适用于需要反复使用的工具，如记账、余额提醒、按自己的规则计算；也适用于修改 App 的页面，如在课表的课程上加标记、在详情里加记录。只问一次的问题直接回答。
应用可以读取课表、日程、待办和没有交的作业、考试、成绩、校园卡、通知、邮件等 App 中的数据，可以保存数据、在后台定时运行、发送通知，并在「今天」页显示磁贴。
- 用户要求制作时直接调用，不要先查找工具、搜索资料或提问。数据来源、样式和细节由制作过程决定，需要用户决定的会由制作过程询问。
- request：写全用户的要求和对话中说过的细节。用户没有说明的写「用户没有说明」，不要代为决定。
- app：修改已安装的应用时传入文件夹名，并先读取 /apps 下的源码。
- 不确定应用能否做到时也直接开始制作，不要告诉用户做不到。
制作在后台进行。调用后用一句话告诉用户已开始制作；不要自己写代码，也不要描述尚未确定的功能。''';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'request': {
            'type': 'string',
            'description': '交给写应用的模型的要求：用户要什么，以及说过的数据来源、提醒时间和算法。'
                '照用户的原话和这段对话里说过的细节写全。',
          },
          'name': {'type': 'string', 'description': '新应用的名字，直述功能，2 到 6 个字，如「电费提醒」「绩点计算」。填了 app 时不用填'},
          'app': {'type': 'string', 'description': '要改的已装应用：/apps 下它的文件夹名。做新应用时不填'},
        },
        'required': ['request'],
      };

  @override
  Set<String> get sites => const {};

  @override
  bool get writes => true;

  @override
  StepTopic topic(ToolArgs args, ToolContext context) {
    final app = args.string('app')?.trim() ?? '';
    if (app.isEmpty) return BuildAppTopic(args.string('name'));
    return BuildAppTopic(UserApps.byId(app)?.name ?? app, edit: true);
  }

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final request = args.string('request')?.trim() ?? '';
    if (request.isEmpty) throw const ToolArgumentError('request 必填：写清用户要什么');
    final builds = context.builds ?? (throw const ToolUnavailable('这里不能做应用'));
    final app = args.string('app')?.trim() ?? '';
    if (app.isNotEmpty) {
      final edit = await builds.edit(app: app, request: request, words: context.words);
      return ToolOutput(
        data: {'editing': edit.name, 'to': 'build:${edit.project}', 'note': '已在原应用上开始修改，用户可以点卡片打开制作页。改好后由用户自己点「更新」。'},
        cards: [ChildCard(kind: 'build', id: edit.project, name: edit.name)],
      );
    }
    final name = args.string('name')?.trim() ?? '';
    if (name.isEmpty || name.length > 12) throw const ToolArgumentError('name 写一个 2 到 6 个字的应用名');
    final project = await builds.start(request: request, name: name, words: context.words);
    return ToolOutput(
      data: {'started': name, 'to': 'build:$project', 'note': '制作已开始，用户可以点卡片打开制作页。做好后由用户自己添加。'},
      cards: [ChildCard(kind: 'build', id: project, name: name)],
    );
  }
}
