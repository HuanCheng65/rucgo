/// Remi 开放给插件的服务：工具名单、组一问的提示。
///
/// 前缀缓存是这个服务的约定，谁包它都得守：[PromptParts.system] 与 [PromptParts.tools]
/// 在一段对话里要逐字节不变（只能依赖装了哪些插件、插件自己的设置）。很少变的资料放进
/// [agentPromptOpening]，只在对话开头写一次；每一问都会变的东西放进 [PromptParts.turn]，接在这
/// 一问用户消息的 `<now>` 后面。
library;

import '../agent/agent_run.dart';
import '../agent/campus/directory.dart';
import '../agent/chat.dart' show ChatMessage;
import '../agent/llm_provider.dart';
import '../agent/loop_plugins.dart';
import '../agent/opening.dart';
import '../agent/prompt.dart';
import '../agent/tool.dart';
import '../agent/skills.dart';
import '../state/agent_log.dart' show ViewsPlugin;
import 'builtin/tool_plugins.dart';
import 'js_plugin.dart';
import 'calendar_services.dart' show calendarServiceTypes;
import 'kernel.dart';
import 'now_services.dart' show nowServiceTypes;
import 'theme_services.dart' show themeServiceTypes;
import 'reminder_services.dart' show reminderServiceTypes;
import '../agent/system_reminder.dart';

/// 一段有名字的提示，插件按名字定位、插在前后。
class PromptSection {
  const PromptSection(this.id, this.text);

  final String id;
  final String text;
}

/// 组提示要用的输入。
class PromptInput {
  const PromptInput({
    required this.directory,
    required this.now,
    this.features = const {},
    this.mail = false,
    this.tools = const [],
    this.deferred = const [],
    this.skills = const [],
    this.about,
  });

  final SiteDirectory directory;
  final DateTime now;
  final Map<String, String> features;

  /// 接了邮箱没有。
  final bool mail;

  /// `<context>`：身份、学期、常用地点。没有时（只算系统提示）为空。
  final OpeningBlock? about;

  /// 这段对话的工具名单，由 [agentTools] 合成（见 [sessionPrompt]）。
  final List<AgentTool> tools;

  /// 不进工具列表的那些（[agentDeferredTools]）。
  final List<AgentTool> deferred;

  /// 这段对话的 skill（[agentSkills]），系统提示里列索引。
  final List<Skill> skills;
}

/// 工具名单要用的输入。
class ToolsInput {
  const ToolsInput(this.directory, {this.mail = false});

  final SiteDirectory directory;

  /// 接了邮箱没有。
  final bool mail;
}

String _toolName(AgentTool tool) => tool.name;

/// 写进工具列表的工具。约定同 [agentPromptSession]：一段对话里逐字节不变，各插件给的
/// 只能依赖自己的设置，变了用 [PluginScope.changed] 说一声。
///
/// 应用给的（`action({ always: true })`）由 [MiniAppPlugin] 登记，叫 `app_<应用>_<名字>`，不会撞上别人的。
const agentTools = ListMethod<ToolsInput, AgentTool>(
  'agent.tools@1',
  id: _toolName,
  policy: ServicePolicy(provide: Trust.user, userIntercept: InterceptMode.none),
);

/// 不进工具列表的长尾工具：模型用 find_tools 查到说明，在 run_code 里调。
const agentDeferredTools = ListMethod<ToolsInput, AgentTool>('agent.tools.deferred@1', id: _toolName);

String _skillName(Skill skill) => skill.name;

String _providerId(LlmProvider provider) => provider.id;

/// 模型服务商。接口格式不同的，在 [LlmProvider.connect] 里给自己的客户端。
const agentProviders = ListMethod<void, LlmProvider>('agent.providers@1', id: _providerId);

/// skill：某类任务的做法说明。索引写进系统提示，全文在工作区的 /skills 下（见 `agent/skills.dart`）。
/// 约定同 [agentTools]。
const agentSkills = ListMethod<void, Skill>(
  'agent.skills@1',
  id: _skillName,
  policy: ServicePolicy(provide: Trust.user, userIntercept: InterceptMode.none),
);

/// 几组工具在 [agentTools] 里的先后。
abstract final class ToolOrder {
  static const common = 0;

  /// 只在某种对话里有的。
  static const conversation = 100;
  static const workspace = 200;
  static const memory = 300;
  static const mail = 400;
  static const apps = 500;
}

/// 组好的提示。不可变：插件改要用 [insertAfter] / [without] / [withTools] / [withTurn] 生成新的。
class PromptParts {
  const PromptParts({required this.system, required this.tools, this.turn = const []});

  final List<PromptSection> system;
  final List<AgentTool> tools;
  final List<PromptSection> turn;

  String get systemText => system.map((s) => s.text).join();

  /// 把 [section] 插在名为 [after] 的段后面；没有这一段就接在最后。
  PromptParts insertAfter(String after, PromptSection section) {
    final i = system.indexWhere((s) => s.id == after);
    final next = [...system]..insert(i < 0 ? system.length : i + 1, section);
    return PromptParts(system: next, tools: tools, turn: turn);
  }

  /// 把名为 [id] 的那段换个写法。
  PromptParts rewrite(String id, String Function(String text) change) => PromptParts(
        system: [for (final s in system) s.id == id ? PromptSection(id, change(s.text)) : s],
        tools: tools,
        turn: turn,
      );

  /// 去掉名字在 [ids] 里的几段。
  PromptParts without(Set<String> ids) =>
      PromptParts(system: [for (final s in system) if (!ids.contains(s.id)) s], tools: tools, turn: turn);

  PromptParts withTools(List<AgentTool> more) => PromptParts(system: system, tools: [...tools, ...more], turn: turn);

  PromptParts withTurn(PromptSection section) => PromptParts(system: system, tools: tools, turn: [...turn, section]);
}

/// 一段对话的系统提示与工具。约定：同一段对话里逐字节不变，所以每段对话只算一次
/// （见 [PromptCache]），插件写在这里的东西不会每一问都跑。
const agentPromptSession = Method<PromptInput, PromptParts>(
  'agent.prompt.session@1',
  policy: ServicePolicy(timeout: Duration(milliseconds: 500)),
);

/// 对话开头写一次的资料，最前面是 `<context>`（[PromptInput.about]）。每一问都取一遍，与已经告诉模型的比对，变了的写进
/// 这一问的 `<updates>`（见 `agent/opening.dart`）。
const agentPromptOpening = Method<PromptInput, List<OpeningBlock>>(
  'agent.prompt.opening@1',
  policy: ServicePolicy(timeout: Duration(milliseconds: 800)),
);

/// 这一问要加的段，接在用户消息的 `<now>` 后面。每一问都跑。
const agentPromptTurn = Method<PromptInput, List<PromptSection>>(
  'agent.prompt.turn@1',
  policy: ServicePolicy(timeout: Duration(milliseconds: 300)),
);

/// 合成工具名单与 skill，再组系统提示。[kernel] 是这段对话的（[Kernel.fork]）。
Future<SessionPrompt> sessionPrompt(Kernel kernel, PromptInput input) async {
  final list = ToolsInput(input.directory, mail: input.mail);
  final deferred = kernel.get(agentDeferredTools, list);
  final skills = kernel.get(agentSkills, null);
  final parts = await kernel.call(
    agentPromptSession,
    PromptInput(
      directory: input.directory,
      now: input.now,
      features: input.features,
      mail: input.mail,
      tools: kernel.get(agentTools, list),
      deferred: deferred,
      skills: skills,
    ),
  );
  return SessionPrompt(parts, deferred: deferred, skills: skills);
}

/// 一段对话开头定下来的：系统提示、工具列表，以及不在列表里的工具与 skill。
class SessionPrompt {
  const SessionPrompt(this.parts, {required this.deferred, required this.skills});

  final PromptParts parts;
  final List<AgentTool> deferred;
  final List<Skill> skills;

  List<AgentTool> get tools => parts.tools;
  ChatMessage get system => ChatMessage.system(parts.systemText);
}

/// 一段对话的 [sessionPrompt] 只算一次：对话中途装、撤插件不改动它，前缀缓存不断，从下一段
/// 对话起生效。换了输入，或 [PromptCache.session] 的 basis 变了才重算。
class PromptCache {
  (Kernel, Object, Map<String, String>, bool, Object?)? _key;
  SessionPrompt? _parts;

  /// [basis] 变了的当场重算（用户刚改了插件的设置），按 `==` 比。
  Future<SessionPrompt> session(Kernel kernel, PromptInput input, {Object? basis}) async {
    if ((_key, _parts) case ((final k, final directory, final features, final mail, final b), final parts?)
        when identical(k, kernel) &&
            identical(directory, input.directory) &&
            _sameMap(features, input.features) &&
            mail == input.mail &&
            b == basis) {
      return parts;
    }
    final parts = await sessionPrompt(kernel, input);
    _key = (kernel, input.directory, input.features, input.mail, basis);
    return _parts = parts;
  }

  static bool _sameMap(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}

/// App 自带的几种 Agent。
class ProfilesPlugin extends Plugin {
  @override
  String get id => 'remi.profiles';

  @override
  Trust get trust => Trust.builtin;

  static const chat = 'chat';
  static const task = 'task';
  static const build = 'build';

  /// 主对话启动、单独办一件事的 Remi。
  static const general = 'general';

  /// 插件到点时单独问的一次（见 triggers.dart）：工具、提示由插件给，不接着谁的对话。
  static const background = 'background';

  @override
  void setup(PluginScope scope) => scope.contribute(
    agentProfiles,
    (_) => [
      AgentProfile(id: chat, plugins: () => const []),
      AgentProfile(id: task, plugins: () => const []),
      AgentProfile(id: general, plugins: () => const []),
      AgentProfile(id: background, plugins: () => const []),
      // 工具、提示与压缩后补回的现状跟着项目走，由制作会话自己带（见 `BuildSession`）。
      AgentProfile(
        id: build,
        plugins: () => const [],
        maxRounds: 120,
        closingNote: (_, reason) =>
            systemReminder('$reason，不能再调用工具。'
                '请用一两句话告诉用户现在做到哪一步、还差什么；用户说「继续」可以接着做。'),
      ),
    ],
  );
}

/// 一家模型服务商。
class ProviderPlugin extends Plugin {
  ProviderPlugin(this.provider, {required this.order});

  final LlmProvider provider;
  final int order;

  @override
  String get id => 'remi.providers.${provider.id}';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope.contribute(agentProviders, (_) => [provider], order: order);
}

/// 每个内核都要装的那些：对话循环、几种 Agent、工具名单、视图。
List<Plugin> agentPlugins() => [...agentLoopPlugins(), ProfilesPlugin(), BasePromptPlugin(), ...toolPlugins(), ViewsPlugin(),
  for (final (i, p) in builtinProviders.indexed) ProviderPlugin(p, order: i),
];

/// 只装了 [agentPlugins] 的内核：没有全 App 的内核时（单独跑一段制作、测试）用。
Kernel builtinAgentKernel() => loopKernel(agentPlugins());

/// 内置的提示：系统提示各段（记忆那几段由 [MemoryPlugin] 加）与合成好的工具名单。
class BasePromptPlugin extends Plugin {
  @override
  String get id => 'remi.prompt';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) {
    scope.provide(
      agentPromptSession,
      (input) => PromptParts(
        system: [
          for (final s in systemSections(
            features: input.features,
            tools: {for (final t in [...input.tools, ...input.deferred]) t.name},
            skills: input.skills,
          ))
            PromptSection(s.id, s.text),
        ],
        tools: input.tools,
      ),
    );
    scope.provide(agentPromptOpening, (input) => [?input.about]);
    scope.provide(agentPromptTurn, (_) => const <PromptSection>[]);
  }
}

/// [agentPromptSession] 在 JS 插件那边的样子：系统提示与这一问的段都能改，工具只能按
/// 名字删减、换顺序，加不了（JS 插件要加工具走工具服务，还没做）。
final agentPromptSessionJs = JsCodec<PromptInput, PromptParts>(
  method: agentPromptSession,
  encodeArgs: (i) => {'now': i.now.toIso8601String(), 'features': i.features},
  decodeArgs: (_, original) => original,
  encodeResult: (p) => {
    'system': [
      for (final s in p.system) {'id': s.id, 'text': s.text},
    ],
    'tools': [for (final t in p.tools) t.name],
    'turn': [
      for (final s in p.turn) {'id': s.id, 'text': s.text},
    ],
  },
  decodeResult: (json, inner) {
    final m = json! as Map<String, dynamic>;
    List<PromptSection> sections(String key) => [
      for (final s in (m[key] as List<dynamic>).cast<Map<String, dynamic>>())
        PromptSection(s['id'] as String, s['text'] as String),
    ];
    final byName = {for (final t in inner.tools) t.name: t};
    return PromptParts(
      system: sections('system'),
      tools: [for (final n in (m['tools'] as List<dynamic>).cast<String>()) ?byName[n]],
    );
  },
);

/// `<context>` 里有身份、地点，不交给应用，应用也改不了它；别的段能加、改、去掉。
final agentPromptOpeningJs = JsCodec<PromptInput, List<OpeningBlock>>(
  method: agentPromptOpening,
  encodeArgs: (i) => {'now': i.now.toIso8601String(), 'features': i.features},
  decodeArgs: (_, original) => original,
  encodeResult: (l) => [
    for (final b in l)
      if (b.tag != contextTag) {'tag': b.tag, 'text': b.text},
  ],
  decodeResult: (json, inner) => [
    for (final b in inner)
      if (b.tag == contextTag) b,
    for (final m in (json! as List<dynamic>).cast<Map<String, dynamic>>()) _openingBlock(m, inner),
  ],
);

final _tag = RegExp(r'^[a-z][a-z0-9_-]{0,39}$');

/// 没有写 facts 的整段算一项：变了就把新的整段告诉模型。
OpeningBlock _openingBlock(Map<String, dynamic> m, List<OpeningBlock> inner) {
  final tag = m['tag'] as String;
  final text = m['text'] as String;
  if (!_tag.hasMatch(tag) || tag == contextTag) throw FormatException('对话开头的一段不能叫 $tag：用小写字母、数字、下划线');
  final same = inner.where((b) => b.tag == tag && b.text == text).firstOrNull;
  if (same != null && m['facts'] == null) return same;
  return OpeningBlock(
    tag: tag,
    text: text,
    facts: switch (m['facts']) {
      final Map<String, dynamic> facts => {
        for (final MapEntry(:key, :value) in facts.entries)
          key: OpeningFact((value as Map<String, dynamic>)['label'] as String, value['value'] as String),
      },
      _ => {'': OpeningFact('<$tag>', text)},
    },
  );
}

final agentPromptTurnJs = JsCodec<PromptInput, List<PromptSection>>(
  method: agentPromptTurn,
  encodeArgs: (i) => {'now': i.now.toIso8601String(), 'features': i.features},
  decodeArgs: (_, original) => original,
  encodeResult: (l) => [
    for (final s in l) {'id': s.id, 'text': s.text},
  ],
  decodeResult: (json, _) => [
    for (final s in (json! as List<dynamic>).cast<Map<String, dynamic>>())
      PromptSection(s['id'] as String, s['text'] as String),
  ],
);

/// 开放给迷你应用 after / before 的服务：名字、说明、参数与结果的形状（与上面的 JS 编码一致，
/// 由测试对照）。SDK 里的 Services 由它生成（plugin_types.dart）。
class ServiceType {
  const ServiceType(this.name, {required this.describe, required this.args, required this.result, this.given});

  final String name;
  final String describe;
  final Object? args;
  final Object? result;

  /// 能用 provide 往里加自己几项的列表服务：一项要写什么。
  final Object? given;
}

const promptInputShape = {
  'now': {'string': '此刻，ISO 时间'},
  'features': {'map': 'string'},
};

const promptSectionShape = {
  'id': {'string': '这一段的编号，同一编号只出现一次'},
  'text': 'string',
};

const openingBlockShape = {
  'tag': {'string': '标签名，用小写字母、数字、下划线，不能重复，不能叫 context'},
  'text': {'string': '标签里的内容'},
  'facts': {
    'optional': {
      'map': {
        'label': {'string': '告诉 Remi 变化时怎么叫它，如「记忆 自习」'},
        'value': {'string': '现在的内容'},
      },
    },
  },
};

const _sections = {
  'list': {'ref': 'PromptSection'},
};

/// 开放给应用的全部服务。
final openServices = <ServiceType>[..._coreServices, ...reminderServiceTypes, ...calendarServiceTypes, ...nowServiceTypes, ...themeServiceTypes];

const _coreServices = [
  ServiceType(
    'agent.prompt.session@1',
    describe: 'Remi 每个会话的系统提示与工具（工具只给名字，可以删、排序，不能加）。',
    args: {'ref': 'PromptInput'},
    result: {
      'system': _sections,
      'tools': {'list': 'string'},
      'turn': _sections,
    },
  ),
  ServiceType(
    'agent.prompt.opening@1',
    describe: '对话开头写一次的资料，每段用 tag 包着，如 <memory>。之后每一问再取一遍，变了的才告诉 Remi。'
        '很少变、Remi 随时要知道的放这里；每一问都变的用 agent.prompt.turn@1。',
    args: {'ref': 'PromptInput'},
    result: {
      'list': {'ref': 'OpeningBlock'},
    },
  ),
  ServiceType(
    'agent.prompt.turn@1',
    describe: 'Remi 每一问附在用户话后面的几段（时间、刚到的消息之类）。',
    args: {'ref': 'PromptInput'},
    result: _sections,
  ),
  ServiceType(
    'data.timetable@1',
    describe: '某个学期的课表。改了它，课表页、日程、上课提醒、小组件、系统日历、Remi 一起变。',
    args: {
      'term': {'string': '学期代码'},
    },
    result: {'ref': 'TimetableData'},
  ),
  ServiceType(
    'data.schedule@1',
    describe: '一段日子的日程：课、校历、个人日程。课已经跟着 data.timetable@1 改过，调课改那边。',
    args: {
      'from': {'string': 'YYYY-MM-DD'},
      'to': {'string': 'YYYY-MM-DD，含当天'},
    },
    result: {
      'list': {'ref': 'ScheduleItem'},
    },
  ),
  ServiceType(
    'data.card.account@1',
    describe: '校园卡余额与状态。',
    args: <String, Object?>{},
    result: {'ref': 'CardAccountData'},
  ),
  ServiceType(
    'data.card.trades@1',
    describe: '校园卡某个月的流水。',
    args: {
      'month': {'string': 'YYYY-MM'},
      'only': {
        'oneOf': ['all', 'spending', 'topUp', 'subsidy', 'transfer'],
      },
    },
    result: {
      'list': {'ref': 'TradeItem'},
    },
  ),
  ServiceType(
    'data.card.dorm@1',
    describe: '宿舍的剩余电量。',
    args: <String, Object?>{},
    result: {'ref': 'DormData'},
  ),
  ServiceType(
    'data.grades@1',
    describe: '全部成绩。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'GradeItem'},
    },
  ),
  ServiceType(
    'data.exams@1',
    describe: '考试安排（本科）。改了它，考试页、日程、提醒、小组件、系统日历、Remi 一起变；研究生没有这份数据，自己的考试用 provide(\'agenda.events@1\') 列。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'ExamItem'},
    },
  ),
  ServiceType(
    'data.bookings@1',
    describe: '「我的预约」：图书馆、教室等。能改 room、status、sign，能去掉、换先后，不能新加。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'BookingItem'},
    },
  ),
  ServiceType(
    'data.spaces@1',
    describe: '成长空间的预约记录。能改 name、address、text、status，能去掉、换先后，不能新加。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'CommunityBooking'},
    },
  ),
  ServiceType(
    'data.applications@1',
    describe: '办事大厅「我的申请」。能改 name、status、node，能去掉、换先后，不能新加。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'ApplicationItem'},
    },
  ),
  ServiceType(
    'data.repairs@1',
    describe: '报修单。能去掉、换先后，不能改内容、不能新加。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'RepairItem'},
    },
  ),
  ServiceType(
    'data.visitors@1',
    describe: '访客预约。能改 name、purpose，能去掉、换先后，不能新加。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'VisitorItem'},
    },
  ),
  ServiceType(
    'data.activities@1',
    describe: '近期的校园活动，不含已经结束的。能改 name、location，能去掉、换先后，不能新加。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'OpenActivity'},
    },
  ),
  ServiceType(
    'data.activities.joined@1',
    describe: '参加过的活动，从晚到早。能改 name、location，能去掉，不能新加。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'ActivityItem'},
    },
  ),
  ServiceType(
    'data.notices@1',
    describe: '学校通知的一页。能改 title、org、pinned，能去掉、换先后，不能新加。keyword 是用户搜的字，没搜是空的。',
    args: {'keyword': 'string', 'page': {'number': '第几页，从 1 起'}},
    result: {
      'list': {'ref': 'ListedNotice'},
    },
  ),
  ServiceType(
    'data.canteens@1',
    describe: '食堂此刻的人数。写了 campus 的是这个校区的各个食堂，写了 canteen 的是这个食堂的各层。能改 name、current、peak，能去掉、换先后。',
    args: {'campus': {'optional': {'oneOf': ['zhongguancun', 'tongzhou']}}, 'canteen': {'optional': {'string': '食堂名'}}},
    result: {
      'list': {'ref': 'CanteenPlace'},
    },
  ),
  ServiceType(
    'data.venues@1',
    describe: '体育场馆此刻的人数。能改 inside、today，能去掉、换先后。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'VenueCrowd'},
    },
  ),
  ServiceType(
    'data.vacancies@1',
    describe: '某天某个大节各教学楼空着几间教室。能改 name、free、total，能去掉、换先后。',
    args: {'date': {'string': 'YYYY-MM-DD'}, 'period': {'number': '第几个大节，从 1 起'}},
    result: {
      'list': {'ref': 'BuildingVacancy'},
    },
  ),
  ServiceType(
    'data.rooms.free@1',
    describe: '一栋楼在某天某个大节空着的教室。',
    args: {'date': {'string': 'YYYY-MM-DD'}, 'period': {'number': '第几个大节，从 1 起'}, 'building': {'string': '楼名'}},
    result: {
      'list': {'ref': 'FreeRoom'},
    },
  ),
  ServiceType(
    'data.fees@1',
    describe: '缴费项目。改了它，缴费页、待办、提醒一起变。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'FeeItem'},
    },
  ),
  ServiceType(
    'data.evaluations@1',
    describe: '评教的批次。能改 name，去掉一批就不再提醒评它，不能新加。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'EvaluationItem'},
    },
  ),
  ServiceType(
    'data.news@1',
    describe: '新闻里一个来源的一页。source 是来源的编号，公众号合在一起是 wechat。',
    args: {'source': 'string', 'page': {'number': '第几页，从 1 起'}},
    result: {
      'list': {'ref': 'NewsArticle'},
    },
  ),
  ServiceType(
    'data.credits@1',
    describe: '培养方案的学分进度（研究生）。由培养方案、成绩、课表算出，成绩和课表改过的已经算在里面。',
    args: <String, Object?>{},
    result: {'ref': 'CreditProgress'},
  ),
  ServiceType(
    'data.calendar@1',
    describe: '校历：开学、放假、考试周。改了它，第几周、今天页写的节点一起变。',
    args: <String, Object?>{},
    result: {'ref': 'TermCalendar'},
  ),
  ServiceType(
    'data.activity.detail@1',
    describe: '一个活动的详情。能改 name、summary、html、location、contacts、extras，别的改了不起作用。报名照学校的原样，不受影响。',
    args: {'id': 'number'},
    result: {'ref': 'ActivityPage'},
  ),
  ServiceType(
    'data.activities.scores@1',
    describe: '活动积分的记录，从晚到早。总分和各类的分数由它们加出来。能改 name、category、kind、score，能去掉，不能新加。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'ActivityScore'},
    },
  ),
  ServiceType(
    'data.notice.detail@1',
    describe: '一条学校通知的正文。能改 title、org、html，别的改了不起作用。',
    args: {'id': 'number'},
    result: {'ref': 'NoticePage'},
  ),
  ServiceType(
    'data.courses@1',
    describe: '全校开课里搜出的一页。term 是学期代码，keyword 没搜是空的。能改 name、className、department、category、teacher、campus，'
        '能去掉、换先后，不能新加。',
    args: {'term': 'string', 'keyword': 'string', 'page': {'number': '第几页，从 1 起'}},
    result: {
      'list': {'ref': 'OfferedCourse'},
    },
  ),
  ServiceType(
    'data.card.bill@1',
    describe: '校园卡某个月按类别汇总的消费。「本月支出」用的是 total，不会照 items 重算，两处要一起改。',
    args: {
      'month': {'string': 'YYYY-MM'},
    },
    result: {'ref': 'CardBill'},
  ),
  ServiceType(
    'data.hall.matters@1',
    describe: '办事大厅能办的事项。能改 name、departments、views，能去掉，不能新加；换先后改 views。去掉的，推荐和分类里也不再列。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'HallMatter'},
    },
  ),
  ServiceType(
    'agenda.todos@1',
    describe: '没做完的待办。改了它，待办页、日程页、磁贴、Remi 看到的一起变；存着的不变，提醒照原来的。用 provide 列进来的会提醒。',
    args: <String, Object?>{},
    result: {
      'list': {'ref': 'AgendaTodo'},
    },
    given: {'ref': 'GivenTodo'},
  ),
  ServiceType(
    'agenda.events@1',
    describe: '一段日子里课以外的日程：考试、预约、自己添加的。课在 data.timetable@1、data.schedule@1 里改。',
    args: {
      'from': {'string': 'YYYY-MM-DD'},
      'to': {'string': 'YYYY-MM-DD，含当天'},
    },
    result: {
      'list': {'ref': 'AgendaEvent'},
    },
    given: {'ref': 'GivenEvent'},
  ),
];

/// 开放给迷你应用 after / before 的服务的名字。
final miniAppHookServices = {for (final s in openServices) s.name};

/// 其中能用 provide 往里加自己几项的列表服务。
final miniAppListServices = {for (final s in openServices) if (s.given != null) s.name};
