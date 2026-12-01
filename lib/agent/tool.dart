/// 工具的公共部分：参数读取、短编号、报错文本、按站点排队、执行器。
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../net/http_client.dart';
import '../systems/finance/finance_repository.dart';
import '../systems/booking/booking.dart';
import '../systems/reserve/reserve.dart';
import '../systems/undergraduate/evaluation.dart';
import 'assistant_data.dart';
import 'campus/session.dart';
import 'chat.dart';
import 'hall_filling.dart';
import 'memory.dart';
import 'results.dart';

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
  /// 失败也可能已经做了一半，再来一次可能做两遍。
  bool get writes => false;

  /// 这一步在查什么。参数不对时也要给得出来：过程行先于执行出现。
  StepTopic topic(ToolArgs args, ToolContext context);

  Future<ToolOutput> run(ToolArgs args, ToolContext context);

  /// 参数换成规范写法，只用来认出同一轮里意思相同的几次调用（见 `AgentLoop`），发给
  /// 模型的参数与历史不改。默认原样；有默认值、有几种写法的参数（学期）由工具自己换。
  Future<Map<String, Object?>> normalize(ToolArgs args, ToolContext context) async => args.raw;

  ToolSpec get spec => ToolSpec(name: name, description: description, parameters: parameters);
}

/// 一次执行能用的东西。
class ToolContext {
  ToolContext({
    required this.data,
    required this.refs,
    required this.now,
    HallFillings? fillings,
    this.memory,
    this.conversations,
    CampusSession? campus,
  })  : fillings = fillings ?? HallFillings(),
        campus = campus ?? CampusSession();

  final AssistantData data;

  /// 记忆与以前的对话。关掉「使用记忆」时为空，记忆的几个工具也不给模型。
  final MemoryStore? memory;
  final ConversationLog? conversations;

  /// 本次对话的短编号表。
  final RefTable refs;

  /// 本次对话里正在填的申请。
  final HallFillings fillings;

  /// 本次对话里读过的学校网页、允许读的网址。
  final CampusSession campus;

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
  const ToolRun({required this.content, this.output, this.failure, this.error});

  final String content;
  final ToolOutput? output;

  /// 整个调用没做成时发回模型的那句话。
  final String? failure;

  /// 取数时学校系统那边出的错，界面据此写给用户看的原因。参数不对、这件事办不了这
  /// 类模型自己的问题为空：用户看到的只是「未完成」。
  final Object? error;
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

/// 按名字找工具、读参数、排队执行。
class ToolBox {
  ToolBox(this.tools, {required this.context});

  final List<AgentTool> tools;
  final ToolContext context;
  final _queue = SiteQueue();

  List<ToolSpec> get specs => [for (final t in tools) t.spec];

  AgentTool? _find(String name) => tools.where((t) => t.name == name).firstOrNull;

  /// 这次调用没做成时能不能在界面上重试，见 [AgentTool.writes]。
  bool retryable(ToolCall call) => _find(call.name)?.writes == false;

  /// 只查不改的工具：同一轮里参数一样的几次调用可以只执行一次，见 `AgentLoop`。
  bool readOnly(ToolCall call) => _find(call.name)?.writes == false;

  /// 认同一次调用用的键：工具名加规范化后的参数（[AgentTool.normalize]，再去掉空值、
  /// 键排序、字符串去首尾空白）。参数读不出来的原样比。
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

  StepTopic topic(ToolCall call) {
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
  Future<ToolRun> run(ToolCall call) async {
    final tool = _find(call.name);
    if (tool == null) {
      return _failed('没有名为 ${call.name} 的工具。可用的有：${[for (final t in tools) t.name].join('、')}');
    }
    final args = ToolArgs.parse(call.arguments);
    if (args.invalid case final String invalid) return _failed(invalid);
    try {
      final output = await _queue.run(tool.sites, () => tool.run(args, context));
      return ToolRun(content: encodeToolResult(output.data), output: output);
    } on ToolArgumentError catch (error) {
      return _failed('参数有误：${error.message}');
    } on ToolUnavailable catch (error) {
      return _failed(error.message);
    } catch (error) {
      return _failed(describeFailure(error), error: error);
    }
  }

  ToolRun _failed(String message, {Object? error}) =>
      ToolRun(content: encodeToolResult({'error': message}), failure: message, error: error);
}
