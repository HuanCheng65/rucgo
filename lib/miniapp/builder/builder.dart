/// 开一次制作：备好项目、命令环境、类型检查、说明文件与提示词，交回一个 [BuildSession]。
library;

import 'dart:convert';

import 'package:flutter/services.dart' show AssetBundle;

import '../../agent/llm_client.dart';
import '../../agent/tool.dart' show ImageSupport;
import '../../capabilities/permissions.dart';
import '../../capabilities/capability.dart';
import '../../capabilities/registry.dart';
import '../../plugins/agent_services.dart' show builtinAgentKernel;
import '../../plugins/kernel.dart' show Kernel;
import '../../state/agent_thread.dart';
import '../../workspace/workspace.dart';
import '../studio/project.dart';
import '../studio/sandbox.dart';
import '../studio/studio.dart';
import '../studio/app_types.dart';
import '../studio/types.dart';
import 'session.dart';
import 'tools.dart';

class AppBuilder {
  AppBuilder._(this.session, this.workspace);

  final BuildSession session;
  final BuildWorkspace workspace;

  /// [project] 是这个应用的项目（新应用传一个空的）。[assets] 读 assets/miniapp 下的文件。
  /// [sources] 是装上的应用的源码，挂在 `/apps/<id>` 下给模型参考（见 [UserApps.sourceMounts]）。
  static Future<AppBuilder> open({
    Kernel? kernel,
    AgentThread? thread,
    required AssetBundle assets,
    required AppProject project,
    required CapabilityRegistry registry,
    required ChatModel model,
    required String appId,
    Map<String, Map<String, Object?>> apps = const {},
    List<Mount> sources = const [],
    Future<int> Function()? window,
    bool withReasoning = true,
    ImageSupport? images,
  }) async {
    // 别的应用的对外接口：/sdk/apps.d.ts 给类型检查和模型看，编译时按清单生成引入的那段。
    final others = {
      for (final MapEntry(:key, :value) in apps.entries)
        if (key != appId && value.isNotEmpty) key: value,
    };
    final sdk = {
      ...(jsonDecode(await assets.loadString('assets/miniapp/sdk.json')) as Map).cast<String, String>(),
      'apps.d.ts': appTypings(others),
    };
    final docs = {
      'sdk.md': await assets.loadString('assets/miniapp/sdk-index.md'),
      'capabilities.md': capabilityDocs(registry, apps: others.keys),
      'design.md': await assets.loadString('assets/miniapp/design-guide.md'),
    };
    final types = await TypeChecker.start(
      tsc: await assets.loadString('assets/miniapp/tsc/tsc.js'),
      libs: await assets.loadString('assets/miniapp/tsc/libs.json'),
    );
    final studio = await MiniStudio.start(
      shell: await assets.loadString('assets/miniapp/shell.js'),
      runtime: await assets.loadString('assets/miniapp/runtime.js'),
      sandbox: StudioSandbox(registry, appId: appId),
      app: DirMount('/app', await project.draftPath(), limits: AppProject.limits),
      sdk: sdk,
      docs: docs,
      mounts: sources,
      apps: others,
      types: types,
      uiProps: await assets.loadString('assets/miniapp/ui-props.json'),
    );
    final ws = BuildWorkspace(project: project, studio: studio);
    final tools = BuildTools(
      ws,
      scopes: {for (final c in registry.all) c.scope, for (final id in others.keys) 'app:$id'},
      sdk: sdk['rucgo.ts'],
    );
    await tools.reload();
    final system = await assets.loadString('assets/miniapp/builder-prompt.md');
    return AppBuilder._(
      BuildSession(
        kernel: kernel ?? builtinAgentKernel(),
        thread: thread ?? AgentThread(now: DateTime.now),
        model: model,
        tools: tools,
        system: system,
        window: window,
        withReasoning: withReasoning,
        images: images,
      ),
      ws,
    );
  }

  /// 第一句话：用户的要求，附上项目现在有哪些文件（改已有应用时模型先知道从哪读起）。
  static String opening(String request, Map<String, String> draft) {
    final files = draft.keys.toList()..sort();
    final listing = files.isEmpty ? '/app 现在是空的，这是一个新应用。' : '/app 里现在有：${files.join('、')}。这是一个已有的应用，先读懂再改。';
    return '$request\n\n（$listing）';
  }

  void dispose() {
    session.thread.close();
    workspace.studio.dispose();
  }
}

/// /docs/capabilities.md：每个能力一行，名字、要声明的权限、后果。由能力表生成，与 App 里实际的一致。
String capabilityDocs(CapabilityRegistry registry, {Iterable<String> apps = const []}) {
  String level(Consequence c) => switch (c) {
    Consequence.read => '只读',
    Consequence.local => '只改本机',
    Consequence.draft => '只起草，不提交',
    Consequence.reversible => '改学校系统，可撤销，每次由用户确认',
    Consequence.irreversible => '撤不回或会送到别人那里，每次由用户确认',
    Consequence.forbidden => '不开放',
  };
  final list = registry.all.where((c) => c.consequence != Consequence.forbidden).toList()
    ..sort((a, b) => a.name.compareTo(b.name));
  final scopes = {
    for (final c in list)
      if (c.scope.isNotEmpty && permissionOf(c.name) == null) c.scope,
  }.toList()..sort();
  String declare(Capability c) => switch (permissionOf(c.name)) {
    final p? => 'permissions.${p.id}',
    null => c.scope.isEmpty ? '不用声明' : c.scope,
  };
  return [
    '# 能力目录',
    '',
    'SDK 里的函数背后就是这些能力，用到的要在 app.json 里声明，没声明的调用会被拒（denied）。',
    '下面标着 permissions.xxx 的写进 permissions，其余的写进 scopes。',
    '',
    'scopes 可以写：${scopes.join('、')}',
    '',
    '## 权限（permissions）',
    '',
    '第一次用到时 App 会弹窗问用户，写在这里的用途原样显示。api 2 起这样写：',
    '',
    '```json',
    '"api": $miniAppApi,',
    '"permissions": {',
    '  "sms": { "use": "整理取件码，按驿站分组", "background": "有新快递时提醒" },',
    '  "notify": "新到快递、截止提醒"',
    '}',
    '```',
    '',
    for (final p in AppPermission.values) '- ${p.id}：${_permissionDocs[p]}',
    '',
    ('不在界面上时也要读的（sms.on、on、every 里读的）写 background，没写的在后台读不到。'
        '用户没有允许时报 not_permitted；permission(\'sms\') 能看状态、再次请求（见 /sdk/rucgo.ts）。'),
    '',
    '## 能力',
    '',
    for (final c in list) '- ${c.id}  声明 ${declare(c)}  ${level(c.consequence)}  ${c.description}',
    '',
    '## 联网（fetch）',
    '',
    '用全局的 fetch（与浏览器相同，类型见 /sdk/web.d.ts）。用到的每个主机都要在 scopes 里声明，跳转途中经过的也算：',
    '',
    '- `net:<主机>`：匿名访问，如 net:api.example.com；net:*.example.com 是它的各个子域名（不含 example.com 本身）。',
    ('- `school:<主机>`：以用户的身份访问学校系统，只能是 ruc.edu.cn 下的具体主机，如 school:jw.ruc.edu.cn。'
        'permissions 里还要写 school 和用途。统一身份认证、微人大、WebVPN 的登录由 App 代走，过期自动重新登录；这几个登录地址本身不能声明。'),
    '',
    ('用户在添加应用时会看到这些主机。失败时 e.code 是 denied（没声明）、not_signed_in（用户没登录）、'
        'needs_verification（要用户去 App 里做二次验证）；连不上是 TypeError。'),
    '',
    '## 解析网页（DOMParser）',
    '',
    ('`new DOMParser().parseFromString(html, \'text/html\')` 得到只读的文档，querySelector、textContent、'
        'getAttribute、closest、表格的 rows/cells、select 的 value 与浏览器相同。选择器支持 :not、:is、:has、'
        ':nth-child(An+B of S)，不支持的写法报 SyntaxError。不能修改文档；innerText 按标签猜换行，不看样式；'
        'a.href 是属性原文，完整地址用 `new URL(a.getAttribute(\'href\'), res.url)`。'
        '提交表单时 `new FormData(form)` 会带上隐藏字段（如 __VIEWSTATE），规则与浏览器相同。'),
    '',
    if (apps.isNotEmpty) ...[
      '## 别的应用',
      '',
      ('这些已安装的应用有对外接口，可以 `import { 名字 } from \'app:<应用编号>\'`，scopes 写 `app:<应用编号>`，permissions 写 apps 和用途。'
          '各自导出了什么见 /sdk/apps.d.ts。'),
      '',
      for (final id in [...apps]..sort()) '- app:$id',
      '',
    ],
  ].join('\n');
}

const _permissionDocs = {
  AppPermission.sms: '短信',
  AppPermission.mail: '收件箱里的邮件',
  AppPermission.mailManage: '标记、归档、移动邮件，移到「已删除」（还要写 mail）',
  AppPermission.schedule: '课表、考试、日程；往日程里添加',
  AppPermission.todos: '待办；往待办里添加，用户勾选完成时收到通知',
  AppPermission.grades: '成绩、学分进度',
  AppPermission.card: '校园卡余额与状态、宿舍电量',
  AppPermission.payments: '校园卡流水与账单、缴费与发放',
  AppPermission.records: '空间预约、办事大厅申请、报修、访客、参加过的活动、评教',
  AppPermission.location: '用户在哪栋楼、离校内某处多远、步行几分钟，或坐标。只在用户正看着应用时能取，every、on、磁贴里取不到',
  AppPermission.conversations: '用户与 Remi 以前的对话',
  AppPermission.me: '姓名、学号与院系',
  AppPermission.apps: '别的应用的对外数据与动作（scopes 里还要写 app:<编号>）',
  AppPermission.school: '以用户的身份访问学校网站（scopes 里还要写 school:<主机>）',
  AppPermission.notify: '发送通知。要先在界面上调 permission(\'notify\').request()；没有允许时不发、不报错',
  AppPermission.ai: '调用用户设置的模型',
};
