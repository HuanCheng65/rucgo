import '../../systems/hall/hall.dart';
import '../../systems/portal/notice.dart';
import '../campus/session.dart';
import '../results.dart';
import '../tool.dart';

/// 在助手回复下方放一个入口，点了打开 App 里的页面或一个网页。不自动跳转。
class AppOpenTool extends AgentTool {
  /// [features] 是服务页登记的原生功能，标识 → 名称，由界面层给出。
  const AppOpenTool({required this.features});

  final Map<String, String> features;

  static const _targets = {'timetable', 'card', 'pay_code', 'notice', 'page', 'matter', 'space', 'feature', 'web'};

  @override
  String get name => 'app_open';

  @override
  String get description => '在你的回复下方放一个入口，用户点了才打开，不会自动跳转。'
      '用户要付款、看原文，或要办的事 space_book、hall_fill 办不了时，用它把对应页面交给用户。target 可选：'
      'timetable 课表（week 指定第几周）；card 校园卡；pay_code 付款码；'
      'notice 某条门户通知（ref 给 campus_search 返回的 n_ 编号）；'
      'page 学校网站上的一页或一个附件（ref 给 campus_search、campus_read 返回的 n_、l_、a_ 编号），在内置浏览器里打开；'
      'matter 办事事项（ref 给 hall_search 返回的 m_ 编号）；'
      'space 某处空间的预约页（ref 给 space_search 返回的 sp_ 编号）；'
      'feature App 里的某项功能（feature 给下列标识之一：${[for (final e in features.entries) '${e.key} ${e.value}'].join('，')}）；'
      'web 网页（url 给 https 地址，title 给页面名称）。'
      '一次回答里需要几个入口就调用几次。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'target': {'type': 'string', 'enum': _targets.toList()},
          'ref': {'type': 'string', 'description': '查询工具给的编号，如 n_1、l_2、m_2、sp_3'},
          'week': {'type': 'integer', 'description': '课表第几周；「这周」「下周」按 <context> 里的教学周推'},
          'feature': {'type': 'string', 'enum': features.keys.toList()},
          'url': {'type': 'string', 'description': '网页地址，https 开头'},
          'title': {'type': 'string', 'description': '网页的名称'},
        },
        'required': ['target'],
      };

  /// 只是生成入口，不访问任何站点。
  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const OpenTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final target = args.string('target');
    String ref() => args.string('ref') ?? (throw ToolArgumentError('target 为 $target 时要给 ref'));
    final AppLink link = switch (target) {
      'timetable' => TimetableLink(_week(args.integer('week'))),
      'card' => const CardLink(),
      'pay_code' => const PayCodeLink(),
      'notice' || 'page' => switch (context.refs.get<Object>(ref(), '通知或网页')) {
          final Notice n => NoticeLink(n),
          final CampusPage p => WebLink(p.url, p.title),
          _ => throw ToolArgumentError('${ref()} 不是通知或网页的编号'),
        },
      'matter' => MatterLink(context.refs.get<HallMatter>(ref(), '事项')),
      'space' => context.refs.get<AppLink>(ref(), '空间'),
      'feature' => FeatureLink(_feature(args.string('feature'))),
      'web' => WebLink(_url(args.string('url')), args.string('title') ?? (throw const ToolArgumentError('web 要给 title'))),
      _ => throw ToolArgumentError('target 只能是 ${_targets.join('、')}'),
    };
    return ToolOutput(
      data: {'done': '入口已放在回复下方，用户点击后打开。回复里不必再贴链接或复述怎么进入。'},
      links: [link],
    );
  }

  static int? _week(int? week) {
    if (week != null && (week < 1 || week > 30)) throw const ToolArgumentError('week 应在 1 到 30 之间');
    return week;
  }

  String _feature(String? id) {
    if (id == null) throw const ToolArgumentError('target 为 feature 时要给 feature');
    if (!features.containsKey(id)) throw ToolArgumentError('没有 $id 这项功能，可选：${features.keys.join('、')}');
    return id;
  }

  static Uri _url(String? text) {
    final url = text == null ? null : Uri.tryParse(text);
    if (url == null || url.scheme != 'https' || url.host.isEmpty) {
      throw ToolArgumentError('url 应是 https 开头的完整地址，收到的是「$text」');
    }
    return url;
  }
}
