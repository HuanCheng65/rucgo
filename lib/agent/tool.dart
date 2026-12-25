/// 工具的公共部分：参数读取、短编号、报错文本、按站点排队、执行器。
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../mail/mail_desk.dart';
import '../net/http_client.dart';
import '../plugins/kernel.dart' show Blocked, Kernel;
import '../state/campus_actions.dart' show ActionStopped, withoutActionPrompt;
import '../systems/finance/finance_repository.dart';
import '../systems/booking/booking.dart';
import '../systems/reserve/reserve.dart';
import '../systems/graduate/evaluation.dart' show EvaluationSubmitStopped, GsappRejected;
import '../systems/undergraduate/evaluation.dart' show JwRejected;
import '../web/search.dart' show WebSearchUnavailable;
import 'agent_run.dart';
import 'assistant_data.dart';
import 'authorization.dart';
import 'hall_history.dart';
import 'campus/session.dart';
import '../actions/campus.dart';
import '../capabilities/capability.dart' show CapabilityError;
import 'chat.dart';
import 'agents.dart' show AgentOutbox;
import 'code_mode.dart';
import 'hall_filling.dart';
import 'loop_plugins.dart' show loopKernel;
import 'mail_draft.dart';
import 'places/amap.dart';
import 'places/campus_places.dart';
import 'places/location.dart';
import 'repair_filling.dart';
import 'results.dart';
import 'skills.dart';
import 'tasks/task.dart' show UserWords;
import 'tasks/task_store.dart';
import 'tools/ask_user.dart';
import 'tools/build_app.dart' show AppBuildStarter;
import 'tools/spawn_agent.dart' show AgentSpawner;
import 'tools/mini_app_tools.dart' show MiniAppSource;
import 'tools/workspace_tools.dart' show WorkspaceBashTool;
import 'workspace.dart';
import 'system_reminder.dart';

/// 一个工具。按「要办的事」设计，不照着接口一个个包。
abstract class AgentTool {
  const AgentTool();

  /// 带领域前缀的名字，如 `day_overview`。
  String get name;

  /// 写给模型看的中文说明：什么时候用、给什么、得到什么。
  String get description;

  /// 参数的 JSON Schema。
  Map<String, Object?> get parameters;

  /// 会访问的后端站点。同一站点的调用排队执行，见 [SiteQueue]。
  Set<String> get sites;

  /// 会改动学校系统或本机数据（下单、改表、记下一条）。这类调用没做成时不给重试：
  /// 失败也可能已经做了一半，再来一次可能做两遍。与 [consequence] 是两回事：记下一条
  /// 记忆是写，但只改本机，不过授权关。
  bool get writes => false;

  /// 后果等级，决定要不要过授权关（见 `authorization.dart`）。reversible 与 irreversible
  /// 的工具要继承 [WriteTool]，由授权关决定怎么办。
  Consequence get consequence => Consequence.read;

  /// 这一步在查什么。参数不对时也要给得出来：过程行先于执行出现。
  StepTopic topic(ToolArgs args, ToolContext context);

  Future<ToolOutput> run(ToolArgs args, ToolContext context);

  /// 参数换成规范写法，只用来认出同一轮里意思相同的几次调用（见 `AgentLoop`），发给
  /// 模型的参数与历史不改。默认原样；有默认值、有几种写法的参数（学期）由工具自己换。
  Future<Map<String, Object?>> normalize(ToolArgs args, ToolContext context) async => args.raw;

  /// 返回结构，TypeScript 写法（字段后加 ? 表示可能没有），给不在工具列表里、要在
  /// run_code 里调用的工具写：模型写代码时还没见过结果，靠它知道有哪些字段。
  String? get returns => null;

  /// 拿到 [output] 以后通常接着用哪几个工具（名字），如查到空间以后预约。不在工具列表里的，
  /// 说明和参数由 [ToolBox] 附在这次的结果里，模型不用再查一次。
  Iterable<String> leadsTo(ToolOutput output) => const [];

  ToolSpec get spec => ToolSpec(name: name, description: description, parameters: parameters, returns: returns);
}

/// 办理类工具 `returns` 里共有的字段，见系统提示的 actions 一段。
const actionReturns = 'status: "done" | "waiting" | "incomplete" | "denied", note?: string, next?: string, '
    'missing?: string[], reason?: string, how_to_pass?: string';

/// 做成待确认卡片时结果里共有的字段。[button] 是卡片上办理的那个按钮。
Map<String, Object?> waiting(String button) => {
      'status': 'waiting',
      'note': '已放到回复下方的待确认卡片，用户按「$button」后才会办理。',
    };

/// 会办理的工具（预约、取消、提交）：先查实参数（[prepare]），由授权关决定直接办理、
/// 退回给助手还是做成待确认卡片，见 [ToolBox.run]。
abstract class WriteTool extends AgentTool {
  const WriteTool();

  @override
  bool get writes => true;

  /// 查实参数。不用办理（参数不全、只是列出来）时给 [NoAction]，要办理时给 [WriteStep]。
  Future<Prepared> prepare(ToolArgs args, ToolContext context);

  /// 写操作只经授权关执行，不直接调这里。
  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) =>
      throw StateError('$name 要经授权关执行（ToolBox.run），不能直接调用 run');
}

/// 当前模型能不能看图（图片输入），按接口地址与模型记在设置里。
///
/// 没检测过的当作能看：真看不了的，带图的请求会被服务端以 400 拒绝，对话循环去掉图片
/// 重发，成功了就记下（[rejected]）。
abstract interface class ImageSupport {
  /// 发不发图：能看或没检测过为真，记为看不了为假。
  bool get sends;

  /// 带图的请求被拒，去掉图片重发成功了：记下这个模型看不了图。
  void rejected();
}

/// 一次执行能用的东西。
class ToolContext {
  ToolContext({
    required this.data,
    required this.refs,
    required this.now,
    HallFillings? fillings,
    RepairFillings? repairs,
    TaskStore? tasks,
    CampusSession? campus,
    AuthStore? auth,
    HallHistory? history,
    this.said = const [],
    this.words = const [],
    this.taskId,
    this.images,
    this.places,
    this.locator,
    this.builds,
    this.outbox,
    this.spawner,
    this.workspace,
    this.mail,
    this.mailClosed,
    this.drafts,
    AmapClient Function(String key)? amapClient,
  })  : _amapClient = amapClient ?? AmapClient.new,
        fillings = fillings ?? HallFillings(),
        repairs = repairs ?? RepairFillings(),
        tasks = tasks ?? MemoryTaskStore(),
        campus = campus ?? CampusSession(),
        auth = auth ?? MemoryAuthStore(),
        history = history ?? MemoryHallHistory();

  final AssistantData data;

  /// 本次对话的短编号表。
  final RefTable refs;

  /// 本次对话里正在填的申请。
  final HallFillings fillings;

  /// 本次对话里正在填的报修单。
  final RepairFillings repairs;

  /// 自动任务存在哪。
  final TaskStore tasks;

  /// 本次对话里读过的学校网页、允许读的网址。
  final CampusSession campus;

  /// 授权设置：申请要看声明确认过没有、事项提交过没有。
  final AuthStore auth;

  /// 交上去的申请表：申请卡的「往次填写」、沿用上次的都从这里取。
  final HallHistory history;

  /// 这段对话里用户本人说过的话（每问的原话、对追问的回答），按先后。别人的手机号、
  /// 证件号这类不能编的信息，要能在这里原样找到。
  final List<String> said;

  /// 用户本人说过的话连同时刻（回答提问的连同问题），按先后。建自动任务时原话要从
  /// 这里逐字摘。
  final List<UserWords> words;

  /// 在自动任务的对话里时，那个任务的编号（task_next、task_done 用）；别的对话为空。
  final String? taskId;

  /// 当前模型能不能看图。为空时当作看不了：工具不去取图。
  final ImageSupport? images;

  /// 校内地点表与高德 Key，place_search 用。为空时查不了地点。
  final PlaceSource? places;

  /// 用户在哪（工具里的「我」）。后台的自动任务不取位置，为空。
  final Locator? locator;

  /// 这段对话的工作区（/work、/skills、/apps），文件工具在里面干活，太长的工具结果存在
  /// 这里。为空时文件工具用不了，长结果照旧截断。
  final ChatWorkspace? workspace;

  /// 用户接进来的邮箱，按设置里允许的范围取。没接邮箱、现在不能读时为空。
  final MailDesk? mail;

  /// 接了邮箱、现在不能读时，为什么。
  final String? mailClosed;

  /// 本次对话里起草的邮件。
  final MailDrafts? drafts;

  /// 开始做应用（build_app）。只有前台的主对话有。
  final AppBuildStarter? builds;

  /// 给别的 Agent 或主对话发消息的口子（message_agent）。用户正看着 Agent 的对话时为空：直接说就行。
  final AgentOutbox? outbox;

  /// 启动、停止 Agent 的口子（spawn_agent、stop_agent）。只有主对话有。
  final AgentSpawner? spawner;

  final AmapClient Function(String key) _amapClient;

  /// 用 [key] 调高德的客户端。测试里换成假的。
  AmapClient amap(String key) => _amapClient(key);

  final DateTime now;

  DateTime get today => DateTime(now.year, now.month, now.day);
}

/// 后端站点的名字，[AgentTool.sites] 用。
abstract final class Sites {
  static const portal = 'portal';
  static const undergraduate = 'jw';
  static const graduate = 'graduate';
  static const booking = 'booking';
  static const hall = 'hall';
  static const smartcard = 'smartcard';
  static const finance = 'finance';

  /// 食堂热度与体育场馆人流，不用登录的公开看板。
  static const crowd = 'crowd';

  /// 学务中心（活动报名、素拓积分）。
  static const activities = 'activities';

  /// 课程平台 OBE。
  static const obe = 'obe';

  /// 人大通（访客预约）。
  static const visitor = 'visitor';
}

// ---------------------------------------------------------------------------
// 参数
// ---------------------------------------------------------------------------

/// 模型给的参数不合要求。原话发回模型，由它改了再调。
class ToolArgumentError implements Exception {
  const ToolArgumentError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 这件事在当前状态下查不了（身份不对、没绑定宿舍），原话发回模型。
class ToolUnavailable implements Exception {
  const ToolUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 模型给的参数，按类型取，类型不对就抛 [ToolArgumentError] 并说清该怎么给。
class ToolArgs {
  ToolArgs(this.raw);

  /// 从模型给的 JSON 文本读。读不出来时 [raw] 为空、[invalid] 记下原因。
  factory ToolArgs.parse(String text) {
    try {
      final json = jsonDecode(text);
      if (json is Map<String, dynamic>) return ToolArgs(json);
      return ToolArgs(const {})..invalid = '参数应是一个 JSON 对象，收到的是：$text';
    } on FormatException {
      return ToolArgs(const {})..invalid = '参数不是合法的 JSON：$text';
    }
  }

  final Map<String, dynamic> raw;
  String? invalid;

  String? string(String key) {
    final value = raw[key];
    if (value == null) return null;
    if (value is! String) throw ToolArgumentError('$key 应是字符串');
    final text = value.trim();
    return text.isEmpty ? null : text;
  }

  int? integer(String key) {
    final value = raw[key];
    if (value == null) return null;
    if (value is int) return value;
    if (value is num && value == value.roundToDouble()) return value.toInt();
    if (value is String) {
      if (int.tryParse(value.trim()) case final int parsed) return parsed;
    }
    throw ToolArgumentError('$key 应是整数');
  }

  bool flag(String key) {
    final value = raw[key];
    if (value == null) return false;
    if (value is bool) return value;
    throw ToolArgumentError('$key 应是 true 或 false');
  }

  List<String>? strings(String key) {
    final value = raw[key];
    if (value == null) return null;
    if (value is! List || value.any((v) => v is! String)) {
      throw ToolArgumentError('$key 应是字符串数组');
    }
    return value.cast<String>();
  }

  /// 形如 `2026-11-30` 的日期。
  DateTime? date(String key) {
    final text = string(key);
    if (text == null) return null;
    final match = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$').firstMatch(text);
    if (match == null) throw ToolArgumentError('$key 应写成 YYYY-MM-DD，如 2026-11-30，收到的是「$text」');
    return DateTime(int.parse(match[1]!), int.parse(match[2]!), int.parse(match[3]!));
  }

  /// 形如 `14:30` 的时刻，返回距零点的时长。
  Duration? clock(String key) {
    final text = string(key);
    if (text == null) return null;
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(text);
    final hour = match == null ? null : int.parse(match[1]!);
    final minute = match == null ? null : int.parse(match[2]!);
    if (hour == null || minute == null || hour > 24 || minute > 59) {
      throw ToolArgumentError('$key 应写成 HH:MM，如 14:30，收到的是「$text」');
    }
    return Duration(hours: hour, minutes: minute);
  }

  /// 取值只能是 [allowed] 里的几个。
  Set<String>? choices(String key, Set<String> allowed) {
    final list = strings(key);
    if (list == null) return null;
    final unknown = list.where((v) => !allowed.contains(v)).toList();
    if (unknown.isNotEmpty) {
      throw ToolArgumentError('$key 里的 ${unknown.join('、')} 不认得，只能是 ${allowed.join('、')}');
    }
    return list.toSet();
  }
}

// ---------------------------------------------------------------------------
// 短编号
// ---------------------------------------------------------------------------

/// 发给模型的短编号（`n_1`、`sp_2`）与真实对象的对照表，一次对话一张。
///
/// 模型只看得到短编号，看不到学校系统的原始标识：那些十几位的数字它抄错一位，就成
/// 了另一条记录。要回到对象时由执行器查这张表。
class RefTable {
  final _byKey = <String, String>{};
  final _values = <String, Object>{};
  final _counters = <String, int>{};

  /// 给 [value] 一个编号。同一个 [key]（同一条通知、同一间房）再出现时给同一个编号。
  String put(String prefix, Object key, Object value) {
    final full = '$prefix:$key';
    final existing = _byKey[full];
    if (existing != null) {
      _values[existing] = value;
      return existing;
    }
    final n = (_counters[prefix] ?? 0) + 1;
    _counters[prefix] = n;
    final id = '${prefix}_$n';
    _byKey[full] = id;
    _values[id] = value;
    return id;
  }

  /// 重开旧对话时：[text]（存着的历史）里出现过的编号都不再发。旧编号指的东西没有
  /// 跟着存下来，新查到的要是拿到同一个号，模型照旧对话里的号一用就错到别处去。
  ///
  /// 工具结果是编码过的 JSON，「`\nm_1`」里的编号读出来是「nm_1」：字母部分的每个
  /// 后缀都算一种前缀，多跳过几个号无妨。
  void skipPast(String text) {
    for (final m in RegExp(r'\b([a-z]+)_(\d+)\b').allMatches(text)) {
      final (letters, n) = (m.group(1)!, int.parse(m.group(2)!));
      for (var i = 0; i < letters.length; i++) {
        final prefix = letters.substring(i);
        if (n > (_counters[prefix] ?? 0)) _counters[prefix] = n;
      }
    }
  }

  /// [put] 给过的编号，没给过为空。
  String? idOf(String prefix, Object key) => _byKey['$prefix:$key'];

  /// 只要一个编号、不存对象：只供界面引用、不交给别的工具的数据（一节课、一门成绩）。
  /// 交给 [get] 时报「没有编号」。
  String name(String prefix, Object key) {
    final full = '$prefix:$key';
    if (_byKey[full] case final String existing) return existing;
    final n = (_counters[prefix] ?? 0) + 1;
    _counters[prefix] = n;
    return _byKey[full] = '${prefix}_$n';
  }

  /// 存着的某一类对象，按编号先后。
  List<(String, T)> all<T extends Object>() => [
        for (final MapEntry(:key, :value) in _values.entries)
          if (value is T) (key, value),
      ];

  /// 查编号，查不到或类型不对时为 null。只给过程行取名字用，执行时用 [get]。
  T? peek<T extends Object>(String id) => switch (_values[id]) {
        final T value => value,
        _ => null,
      };

  /// 查编号。没有这个编号，或者它指的不是 [T]，抛 [ToolArgumentError]。
  T get<T extends Object>(String id, String what) {
    final value = _values[id];
    if (value == null) {
      throw ToolArgumentError('没有编号为 $id 的$what。编号只在本次对话里有效，请先用查询工具取得。');
    }
    if (value is! T) throw ToolArgumentError('$id 不是$what的编号');
    return value;
  }
}

// ---------------------------------------------------------------------------
// 报错
// ---------------------------------------------------------------------------

/// 一次取数失败，写给模型的那句话：发生了什么、下一步怎么办。
///
/// 学校系统给了原话的照样带上。认不出的错误把错误本身的文字原样交出去，不改写成
/// 一句笼统的「失败」。
String describeFailure(Object error) => switch (error) {
      SecondFactorRequired() => '需要完成二次身份验证。请用户在 App 里重新登录并完成验证后再问。',
      SessionExpired() => '登录已失效。请用户在 App 里重新登录后再问。',
      BookingRejected(:final message) => '预约系统拒绝了请求：$message',
      GsappRejected(:final message, :final code) => '研究生系统拒绝了请求：${message.isEmpty ? 'code=$code' : message}',
      EvaluationSubmitStopped(:final submitted, :final course, :final cause) =>
        '已提交 ${[for (final c in submitted) c.name].join('、')}；${course.name} 提交失败：${describeFailure(cause)}',
      JwRejected(:final message) => '教务系统拒绝了请求：$message',
      ReserveRejected(:final message) => '办事大厅拒绝了请求：$message',
      CampusNetworkOnly() => '财务系统只在校园网里开放，现在连不上。请用户连上校园网后再问。',
      SiteUnreachable(:final host, :final reason, :final triedHttps) => '连不上 $host（$reason${triedHttps ? '，http 与 https 都试过' : ''}）。'
          '从用户现在的网络访问不了这个网站：可能它只在校园网里开放，也可能用户的网络断了；'
          '同一次里别的学校网站取得到时，问题在这个网站，重试没用，不要再读它的页面。'
          '跟用户说「连不上这个网站」，不要说成网络不可用；要用户自己看原文时，在提到这一页的句末标上它的编号。',
      DioException(:final requestOptions) when isOffline(error) =>
        '连不上 ${requestOptions.uri.host}（${connectFailure(error)}）。可能这个系统只在校园网里开放，也可能用户的网络断了。'
            '请用户检查网络后重试；同一次里别的系统取得到时，问题在这个系统。',
      WebSearchUnavailable(:final reason, :final blocked) => '无法搜索：$reason。告诉用户现在搜索不了，不要当作没有结果。'
          '${blocked == null ? '' : '用户完成验证后可以继续，前往验证的按钮由 App 放在回答下方，不用写。'}',
      ActionStopped(:final by, :final reason) => '没有办理：用户装的应用「$by」拦下了，原因是：$reason。把原因告诉用户，不要再试。',
      _ => '出错了：$error',
    };

/// 一类数据取不到时放进结果里的那一项。
Map<String, Object?> failureEntry(String what, Object error) => {'what': what, 'reason': describeFailure(error)};

// ---------------------------------------------------------------------------
// 排队
// ---------------------------------------------------------------------------

/// 同一个站点的调用一个接一个地跑，不同站点之间并行。
///
/// jyc 那份预约站对每个接口约 1.4 秒才放行一次；一轮里模型可能同时要好几样东西，
/// 并发打过去必然撞上限流。一个调用可能要好几个站点，一次把它们都占上：先把自己
/// 排进每个站点的队尾，再等前面的都完成，不会两个调用互相等。
class SiteQueue {
  final _tails = <String, Future<void>>{};

  Future<T> run<T>(Set<String> sites, Future<T> Function() task) async {
    final done = Completer<void>();
    final before = [for (final site in sites) _tails[site] ?? Future<void>.value()];
    for (final site in sites) {
      _tails[site] = done.future;
    }
    try {
      await Future.wait(before);
      return await task();
    } finally {
      done.complete();
    }
  }
}

// ---------------------------------------------------------------------------
// 执行器
// ---------------------------------------------------------------------------

/// 一次工具调用的结果：发回模型的文本，以及交给界面的东西（失败时为空）。
class ToolRun {
  const ToolRun({
    required this.content,
    this.output,
    this.failure,
    this.error,
    this.auth,
    this.halt = false,
    this.done = false,
    this.after = AfterStep.read,
  });

  final String content;
  final ToolOutput? output;

  /// 整个调用没做成时发回模型的那句话。
  final String? failure;

  /// 取数时学校系统那边出的错，界面据此写给用户看的原因。参数不对、这件事办不了这
  /// 类模型自己的问题为空：用户看到的只是「未完成」。
  final Object? error;

  /// 授权关拦下了这一步（没通过核对、核对没完成、次数到了上限）：过程行上以警示色写
  /// 出原因。放行的、按办理方式做成卡片的为空。
  final AuthNote? auth;

  /// 这一轮到此为止（核对没通过的次数到了上限），见 `AgentLimit.checks`。
  final bool halt;

  /// 要改动东西的这一步真的办了：放行并做成。做成待确认卡片的、只是查的为假。
  final bool done;

  final AfterStep after;

  /// 换掉发回模型的文本，别的不变。
  ToolRun replacing(String content) =>
      ToolRun(content: content, output: output, failure: failure, error: error, auth: auth, halt: halt, done: done, after: after);
}

/// 一次结果超过多少字就存进工作区（见 `SpillPlugin`），存下时交回开头多少字。
const spillLimit = 20000;
const spillHead = 3000;

/// 一次调用里又调了别的工具（run_code 里的 `tools.名字(...)`）：开始时 [run] 为空，做完时给出
/// 结果。对话循环把它们当成普通的步骤报给界面，过程行上一步一行。
typedef StepSink = void Function(ToolCall call, StepTopic topic, ToolRun? run);

/// 对话循环（`AgentLoop`）用到的工具这一侧：有哪些工具、怎么执行、过程行上写什么、
/// 哪个调用是在问用户。Remi 的 [ToolBox] 与写应用的工具各自实现它，共用同一个循环
/// （压缩、重复调用保护、收尾）。
abstract interface class ToolHost {
  List<ToolSpec> get specs;

  /// 只查不改：同一轮里参数一样的几次调用可以只执行一次。
  bool readOnly(ToolCall call);

  /// 认同一次调用用的键（[readOnly] 的调用去重时用）。
  Future<String> callKey(ToolCall call);

  /// 过程行上的主题。
  StepTopic topic(ToolCall call);

  /// 执行一次调用。出错也要变成发回模型的一句话，不抛出。其中又调了别的工具的，经
  /// [steps] 报出来。
  Future<ToolRun> run(ToolCall call, {Future<void>? cancelled, StepSink? steps});

  /// [call] 是问用户的调用、参数也对时，读出问题与选项；别的调用为空。循环遇到这一轮
  /// 只有它一个调用时停下等用户。
  ({String question, List<String> options})? readAsk(ToolCall call);
}

Object? _clean(Object? v) => switch (v) {
      final Map<dynamic, dynamic> m => {
          for (final k in m.keys.map((k) => '$k').toList()..sort())
            if (_clean(m[k]) case final c? when !_empty(c)) k: c,
        },
      final List<dynamic> l => [for (final e in l) _clean(e)],
      final String s => s.trim(),
      _ => v,
    };

bool _empty(Object v) => switch (v) {
      final String s => s.isEmpty,
      final List<dynamic> l => l.isEmpty,
      final Map<dynamic, dynamic> m => m.isEmpty,
      _ => false,
    };

/// 一段代码里最多直接办理几步，再多的转成待确认卡片。
const codeWriteLimit = 3;

/// 在代码里调工具时，zone 里放着这一段代码已经直接办理了几步。
const _codeRun = #codeRun;

/// 正在跑的一段代码。
class _CodeRun {
  /// 已经直接办理了几步。
  int done = 0;

  /// 其中的工具接着要用哪几个工具，见 [AgentTool.leadsTo]。
  final next = <String>{};
}

/// 按名字找工具、读参数、排队执行。
class ToolBox implements ToolHost {
  ToolBox(
    this.tools, {
    required this.context,
    this.authorization,
    this.deferred = const [],
    this.codeRuntime,
    this.apps,
    Kernel? kernel,
  }) : kernel = kernel ?? _loop;

  /// 授权与代码里调的工具经过它（见 [agentAuthorize]、[agentToolRun]）。不给就只有 App 自带的。
  final Kernel kernel;
  static final _loop = loopKernel();

  final List<AgentTool> tools;
  final ToolContext context;

  /// 不进工具列表的工具：模型用 find_tools 查到，在 run_code 里调。
  final List<AgentTool> deferred;

  /// 用户装的迷你应用公开的数据和动作：与 [deferred] 一样用 find_tools 找、在 run_code 里调。
  /// 每次 find_tools、run_code 现查，装、删应用不改工具列表与说明。
  final MiniAppSource? apps;
  var _apps = const <AgentTool>[];

  Future<void> _loadApps() async {
    final apps = this.apps;
    if (apps == null) return;
    try {
      _apps = await apps.tools();
    } on Object {
      // 读不出清单的当作没有应用，不耽误别的工具。
      _apps = const [];
    }
  }

  bool get _findable => deferred.isNotEmpty || apps != null;

  /// 给了才有 run_code：读出 assets/miniapp/runtime.js。
  final Future<String> Function()? codeRuntime;

  /// 这段对话里与授权有关的事实。有 [WriteTool] 时必须给。
  final AuthSession? authorization;
  final _queue = SiteQueue();

  @override
  List<ToolSpec> get specs => [
        for (final t in tools) t.spec,
        if (codeRuntime != null) runCodeSpec,
        if (codeRuntime != null && _findable) findToolsSpec,
      ];

  @override
  ({String question, List<String> options})? readAsk(ToolCall call) {
    if (call.name != AskUserTool.toolName) return null;
    final args = ToolArgs.parse(call.arguments);
    if (args.invalid != null) return null;
    try {
      return AskUserTool.read(args);
    } on ToolArgumentError {
      return null;
    }
  }

  AgentTool? _find(String name) =>
      tools.where((t) => t.name == name).firstOrNull ??
      deferred.where((t) => t.name == name).firstOrNull ??
      _apps.where((t) => t.name == name).firstOrNull;

  /// 在代码里调得到的工具：问用户的不行（要停下来等回答）。
  AgentTool? _callable(String name) => name == AskUserTool.toolName ? null : _find(name);

  /// 这次调用没做成时能不能在界面上重试，见 [AgentTool.writes]。
  bool retryable(ToolCall call) => _find(call.name)?.writes == false;

  /// 只查不改的工具：同一轮里参数一样的几次调用可以只执行一次，见 `AgentLoop`。
  @override
  bool readOnly(ToolCall call) => call.name == findToolsName || _find(call.name)?.writes == false;

  /// 认同一次调用用的键：工具名加规范化后的参数（[AgentTool.normalize]，再去掉空值、
  /// 键排序、字符串去首尾空白）。参数读不出来的原样比。
  @override
  Future<String> callKey(ToolCall call) async {
    final tool = _find(call.name);
    final args = ToolArgs.parse(call.arguments);
    if (tool == null || args.invalid != null) return '${call.name} ${call.arguments}';
    Map<String, Object?> normalized;
    try {
      normalized = await tool.normalize(args, context);
    } on Object {
      // 规范化要取数（如本学期），取不到只是认不出写法不同的同一次调用：照原样比，
      // 各自执行。真正的错误由执行时报出来。
      normalized = args.raw;
    }
    return '${call.name} ${jsonEncode(_clean(normalized))}';
  }

  @override
  StepTopic topic(ToolCall call) {
    if (call.name == runCodeName) return CodeTopic(decodeArgs(call.arguments)?['title'] as String?);
    if (call.name == findToolsName) return FindToolsTopic(decodeArgs(call.arguments)?['query'] as String?);
    final tool = _find(call.name);
    if (tool == null) return const UnknownTopic();
    try {
      return tool.topic(ToolArgs.parse(call.arguments), context);
    } on ToolArgumentError {
      // 参数有毛病时过程行照样要有一句话；毛病本身在执行时报给模型。
      return tool.topic(ToolArgs(const {}), context);
    }
  }

  /// 执行一次调用。
  ///
  /// **这是工具出错的唯一归宿**：参数不对、取数失败、工具自己的缺陷，都在这里变成
  /// 一句发回模型的话，由模型告诉用户；同一句话也交给界面，在过程行上显示出来。
  /// 只有部分子系统失败的，由工具自己写进结果里，不走这里。
  ///
  /// 写操作（[WriteTool]）先查实参数，再过授权关（[agentAuthorize]），整个过程占着它的
  /// 站点：同一轮里先填的表填完了，才轮到提交去描述与核对。
  ///
  /// [cancelled] 完成（用户按了停止）以后，写操作不再办理：核对可能还在路上，结论回来时
  /// 用户已经看不到这一步了。
  @override
  Future<ToolRun> run(ToolCall call, {Future<void>? cancelled, StepSink? steps}) async {
    final raw = await _run(call, cancelled, steps);
    final run = raw.replacing(withoutReminders(raw.content));
    final output = run.output;
    final next = output == null ? const <String>[] : _find(call.name)?.leadsTo(output) ?? const <String>[];
    // 代码里调的：结果归代码处理，说明附在整段代码的结果后面。
    if (Zone.current[_codeRun] case final _CodeRun code) {
      code.next.addAll(next);
      return run;
    }
    return _withNext(run, next);
  }

  /// 这一问里说明已经附过的工具。
  final _told = <String>{};

  /// 把 [names] 里不在工具列表中的几个工具的说明和参数附在结果后面，一问里每个只附一次。
  ToolRun _withNext(ToolRun run, Iterable<String> names) {
    if (codeRuntime == null) return run;
    final next = [
      for (final t in deferred)
        if (names.contains(t.name) && _told.add(t.name)) toolCard(t.spec),
    ];
    if (next.isEmpty) return run;
    final data = jsonDecode(run.content);
    return run.replacing(encodeToolResult({
      if (data is Map<String, Object?>) ...data else 'result': data,
      'next_tools': {'how': callInCode, 'tools': next},
    }));
  }

  Future<ToolRun> _run(ToolCall call, Future<void>? cancelled, StepSink? steps) async {
    if (call.name == runCodeName && codeRuntime != null) return _runCode(call, cancelled, steps);
    if (call.name == findToolsName && codeRuntime != null) {
      final query = decodeArgs(call.arguments)?['query'];
      await _loadApps();
      // 已经在工具列表里的（应用的常驻动作）不再列一遍。
      final listed = {for (final t in tools) t.name};
      final found = findTools([
        for (final t in [...deferred, ..._apps])
          if (!listed.contains(t.name)) t.spec,
      ], query is String ? query : null, skills: context.workspace?.skills ?? builtinSkills);
      return ToolRun(
        content: encodeToolResult(found),
        output: ToolOutput(
          data: found,
          // 过程里写加载了哪几个：工具的编号，界面换成名字。
          found: [
            if (found case {'tools': final List<Object?> tools})
              for (final t in tools)
                if (t case {'name': final String name}) Finding(name),
          ],
        ),
      );
    }
    if (_find(call.name) == null && call.name.startsWith('app_')) await _loadApps();
    final tool = _find(call.name);
    if (tool == null) {
      return _failed('没有名为 ${call.name} 的工具。可用的有：${[for (final t in tools) t.name].join('、')}');
    }
    final args = ToolArgs.parse(call.arguments);
    if (args.invalid case final String invalid) return _failed(invalid);
    try {
      if (tool is WriteTool) return await _queue.run(tool.sites, () => _write(tool, args, cancelled));
      var over = false;
      if (tool is WorkspaceBashTool) unawaited(cancelled?.then((_) => over ? null : context.workspace?.stopPython()));
      final ToolOutput output;
      try {
        output = await _queue.run(tool.sites, () => tool.run(args, context));
      } finally {
        over = true;
      }
      return ToolRun(content: encodeToolResult(output.data), output: output, after: output.after);
    } on ToolArgumentError catch (error) {
      return _failed('参数有误：${error.message}');
    } on ToolUnavailable catch (error) {
      return _failed(error.message);
    } on ActionRefused catch (error) {
      return _failed(switch (error.kind) {
        RefusalKind.arguments => '参数有误：${error.message}',
        RefusalKind.state => error.message,
        RefusalKind.elsewhere => '${error.message}，助手办不了。请用户在 App 的${error.where}里办理。',
      });
    } catch (error) {
      return _failed(describeFailure(error), error: error);
    }
  }

  /// 做成待确认卡片。[note] 写给模型：为什么没有直接办。
  static ToolRun _asCard(WriteStep step, String? note, {AuthNote? auth, bool halt = false}) {
    final card = step.card(PendingConfirm(intent: step.intent, scope: step.scope));
    final output = note == null
        ? card
        : ToolOutput(
            data: {
              ...(card.data as Map<String, Object?>),
              'note': [note, ?(card.data as Map<String, Object?>)['note']].join(),
            },
            counts: card.counts,
            missing: card.missing,
            found: card.found,
            cards: card.cards,
            items: card.items,
          );
    return ToolRun(content: encodeToolResult(output.data), output: output, auth: auth, halt: halt);
  }

  Future<ToolRun> _write(WriteTool tool, ToolArgs args, Future<void>? cancelled) async {
    final session = authorization ?? (throw StateError('${tool.name} 是写操作，ToolBox 没有给授权要的事实'));
    var stopped = false;
    unawaited(cancelled?.then((_) => stopped = true));
    final WriteStep step;
    switch (await tool.prepare(args, context)) {
      case NoAction(:final output):
        return ToolRun(content: encodeToolResult(output.data), output: output);
      case final WriteStep prepared:
        step = prepared;
    }
    Verdict verdict;
    try {
      verdict = await kernel.call(
        agentAuthorize,
        AuthorizeRequest(
          session: session,
          tool: tool.name,
          consequence: step.consequence ?? tool.consequence,
          step: step,
        ),
      );
    } on Blocked catch (blocked) {
      return _failed('没有办理：${blocked.reason}');
    } on Object catch (error) {
      // 管授权的插件不在或自己出错：不放行，交给用户确认。
      verdict = ToCard(CardReason.checkFailed, detail: '$error');
    }
    if (stopped) return _failed('用户停下了这一问，这一步没有办理。');
    // 一段代码里直接办理的步数有上限：超了的转成待确认卡片，免得一次批量办掉一大串。
    var batched = false;
    if (Zone.current[_codeRun] case final _CodeRun count when verdict is Allowed) {
      if (count.done >= codeWriteLimit) {
        verdict = const ToCard(CardReason.mode);
        batched = true;
      } else {
        count.done++;
      }
    }
    switch (verdict) {
      case Allowed():
        final ToolOutput output;
        try {
          // 用户不一定正看着：应用拦下来问要不要继续的，做成卡片等用户按，不弹框。
          output = await withoutActionPrompt(step.execute);
        } on ActionStopped catch (stopped) {
          if (!stopped.canContinue) return _failed(describeFailure(stopped));
          return _asCard(step, '用户装的应用「${stopped.by}」提醒：${stopped.reason}。这一步没有办理，已转为待确认卡片，由用户决定要不要照样办。'
              '在回答里说明这个原因。');
        }
        session.executed(step.intent);
        return ToolRun(content: encodeToolResult(output.data), output: output, done: true);
      case ToCard(:final reason, :final detail):
        final note = batched
            ? '一段代码里直接办理的已有 $codeWriteLimit 步，这一步已转为待确认卡片，由用户决定。'
            : switch (reason) {
                CardReason.limit => '这段对话里核对已多次没有通过，这一步已转为待确认卡片，由用户决定。'
                    '不要再调用会办理的工具，向用户说明还差什么。',
                CardReason.checkFailed => '这一步没能完成核对，已转为待确认卡片，由用户决定。',
                CardReason.repeated => '核对没有通过的这一步已转为待确认卡片，由用户决定。',
                CardReason.changed => '这一步与用户按「办理」确认的那一步不一样（确认的是：$detail），已转为待确认卡片。'
                    '在回答里说明哪里变了。',
                CardReason.mode || CardReason.needsUser => null,
              };
        return _asCard(
          step,
          note,
          auth: switch (reason) {
            CardReason.checkFailed => AuthNote(AuthNoteKind.checkFailed, detail: detail),
            CardReason.limit => AuthNote(AuthNoteKind.limit, detail: detail),
            _ => null,
          },
          halt: reason == CardReason.limit,
        );
      case Denied(:final reason, :final fix):
        return ToolRun(
          content: encodeToolResult({
            'status': 'denied',
            'reason': reason,
            'how_to_pass': ?fix,
          }),
          auth: AuthNote(AuthNoteKind.denied, detail: reason),
        );
      case Refused():
        return ToolRun(
          content: encodeToolResult({'error': '这一操作需要用户在对应页面自己办理，助手不能办理。'}),
          failure: '这一操作需要用户在对应页面自己办理',
          auth: const AuthNote(AuthNoteKind.refused),
        );
    }
  }

  /// run_code：跑模型写的代码，其中每次 `tools.名字(...)` 都按一次普通调用执行、报成一步。
  Future<ToolRun> _runCode(ToolCall call, Future<void>? cancelled, StepSink? steps) async {
    final args = decodeArgs(call.arguments);
    final code = args?['code'];
    if (code is! String || code.trim().isEmpty) return _failed('参数有误：code 要是一段代码');
    await _loadApps();
    var n = 0;
    var halt = false;
    final blocked = <String>[];
    final images = <ToolImage>[];
    final running = _CodeRun();
    final runtime = await codeRuntime!();
    final outcome = await runZoned(
      () => runCode(
        runtime: runtime,
        code: code,
        cancelled: cancelled,
        callTool: (name, input) async {
          final tool = _callable(name);
          if (tool == null) {
            throw CapabilityError(CapabilityError.notAvailable,
                '没有名为 $name 的工具${name == AskUserTool.toolName ? '（问用户要直接调用，不能在代码里调）' : ''}');
          }
          final sub = ToolCall(id: '${call.id}~${++n}', name: name, arguments: jsonEncode(input ?? const {}));
          final topic = this.topic(sub);
          steps?.call(sub, topic, null);
          final run = await runTool(kernel, ToolInvocation(host: this, call: sub, cancelled: cancelled, nested: true));
          steps?.call(sub, topic, run);
          images.addAll(run.output?.images ?? const []);
          halt = halt || run.halt;
          if (run.auth case final note?) {
            final what = switch (note.kind) {
              AuthNoteKind.denied => '核对没有通过',
              AuthNoteKind.refused => '只能由用户自己办理',
              AuthNoteKind.checkFailed || AuthNoteKind.limit => '已转为待确认卡片，由用户决定',
            };
            blocked.add('$name：$what${note.detail == null ? '' : '（${note.detail}）'}');
          }
          if (run.failure case final failure?) throw CapabilityError(CapabilityError.failed, failure);
          return jsonDecode(run.content);
        },
      ),
      zoneValues: {_codeRun: running},
    );
    // 有工作区时不截断：太长的由 `SpillPlugin` 存进 /work。
    final content = codeResult(outcome, blocked: blocked, limit: context.workspace == null ? codeResultLimit : null);
    final run = ToolRun(
      content: content,
      // 卡片、编号随各步自己的结果交给界面，这里只带图（要附给模型看）。
      output: ToolOutput(data: null, images: images),
      failure: outcome.error,
      // 代码里有一步因为核对多次没通过而停下：整个这一问也停下。
      halt: halt,
    );
    return _withNext(run, running.next);
  }

  ToolRun _failed(String message, {Object? error}) =>
      ToolRun(content: encodeToolResult({'error': message}), failure: message, error: error);
}
