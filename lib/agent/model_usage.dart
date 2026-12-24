/// 模型用量的账：每发一次请求记一行，写明做什么用的、哪个模型、用了多少。
///
/// 所有请求都经过 `LlmClient` 与语音识别的客户端，在那里统一记；做什么用由发起的地方写在
/// [LlmConfig.use] 上。只记数字与编号，不记内容，只存在本机。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' show log;
import 'dart:io';

import 'sse.dart' show TokenUsage;

/// 请求是为什么事发的。存在账里，名字不能改。
enum ModelUseKind {
  /// Remi 对话，编号是那段对话。
  chat,

  /// 制作迷你应用，编号是项目。
  build,

  /// 迷你应用自己调用，编号是应用。
  apps,

  /// 写邮件。
  write,

  /// 翻译邮件，点了「翻译」或打开信时自动译。
  translate,

  /// 从文字、图片添加日程与待办，整理待办。
  add,

  /// 语音识别。
  voice,

  /// 测试连接。
  test,

  /// 自动任务，编号是任务。
  task,

  /// 到点自己跑的（每日简报、变化提醒），编号是那件事。
  trigger,

  /// 从新邮件里认待处理的事。
  mail,

  /// 没写明的。
  other;

  /// 不是用户当下发起的。
  bool get automatic => this == task || this == trigger || this == mail;
}

class ModelUse {
  const ModelUse(this.kind, [this.id]);

  final ModelUseKind kind;
  final String? id;

  @override
  bool operator ==(Object other) => other is ModelUse && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);
}

/// 账上的一行。
class UsageRecord {
  const UsageRecord({
    required this.at,
    required this.use,
    required this.host,
    required this.model,
    this.input = 0,
    this.cached = 0,
    this.output = 0,
    this.thinking = false,
    this.seconds = 0,
    this.estimated = false,
  });

  UsageRecord.tokens(TokenUsage usage, {required this.at, required this.use, required this.host, required this.model, this.estimated = false})
    : input = usage.promptTokens - usage.cachedTokens,
      cached = usage.cachedTokens,
      output = usage.completionTokens,
      thinking = usage.reasoningTokens > 0,
      seconds = 0;

  final DateTime at;
  final ModelUse use;
  final String host;
  final String model;

  /// 没命中缓存的输入。
  final int input;

  /// 命中缓存的输入。
  final int cached;

  /// 输出，含思考。
  final int output;

  /// 这一次想过：有的服务思考时输出另有价格。
  final bool thinking;

  /// 语音识别的录音时长；它不按 token 算。
  final int seconds;

  /// 服务没报用量（中途停止、断线、不支持），按字数估的。
  final bool estimated;

  int get tokens => input + cached + output;

  Map<String, Object> toJson() => {
    't': at.millisecondsSinceEpoch,
    'k': use.kind.name,
    'id': ?use.id,
    'h': host,
    'm': model,
    if (input > 0) 'i': input,
    if (cached > 0) 'c': cached,
    if (output > 0) 'o': output,
    if (thinking) 'r': 1,
    if (seconds > 0) 's': seconds,
    if (estimated) 'e': 1,
  };

  factory UsageRecord.fromJson(Map<String, dynamic> json) => UsageRecord(
    at: DateTime.fromMillisecondsSinceEpoch(json['t'] as int),
    use: ModelUse(ModelUseKind.values.asNameMap()[json['k']] ?? ModelUseKind.other, json['id'] as String?),
    host: json['h'] as String,
    model: json['m'] as String,
    input: json['i'] as int? ?? 0,
    cached: json['c'] as int? ?? 0,
    output: json['o'] as int? ?? 0,
    thinking: json['r'] == 1,
    seconds: json['s'] as int? ?? 0,
    estimated: json['e'] == 1,
  );
}

/// 一个月一个文件，一行一次请求，只在末尾添：前台与后台两个 isolate 同时记也不会互相盖掉。
class ModelUsageLog {
  ModelUsageLog(this._root);

  /// 留多少个月。
  static const keep = 13;

  final Future<Directory> Function() _root;
  Future<void> _tail = Future.value();
  var _pruned = false;

  static String _name(DateTime month) => '${month.year}-${month.month.toString().padLeft(2, '0')}.jsonl';

  /// 记一行。记不下来不影响那次请求，只留一条日志。
  Future<void> add(UsageRecord record) => _tail = _tail.then((_) async {
    try {
      final dir = await _root();
      await dir.create(recursive: true);
      await File('${dir.path}/${_name(record.at)}').writeAsString('${jsonEncode(record.toJson())}\n', mode: FileMode.append);
      await _prune(dir, record.at);
    } on Object catch (error, stack) {
      log('用量没记下来', name: 'model_usage', error: error, stackTrace: stack);
    }
  });

  Future<void> _prune(Directory dir, DateTime now) async {
    if (_pruned) return;
    _pruned = true;
    final oldest = _name(DateTime(now.year, now.month - keep + 1));
    await for (final f in dir.list()) {
      if (f is File && f.uri.pathSegments.last.compareTo(oldest) < 0) await f.delete();
    }
  }

  /// [month] 那个月的全部，按记下的先后。
  Future<List<UsageRecord>> month(DateTime month) async {
    await _tail;
    final file = File('${(await _root()).path}/${_name(month)}');
    if (!await file.exists()) return const [];
    return [
      for (final line in const LineSplitter().convert(await file.readAsString()))
        ?_decode(line),
    ];
  }

  /// 写到一半被系统停掉的那一行不要，别的照算。
  static UsageRecord? _decode(String line) {
    try {
      return UsageRecord.fromJson(jsonDecode(line) as Map<String, dynamic>);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// 最早记到哪个月；还没记过为空。
  Future<DateTime?> first() async {
    await _tail;
    final dir = await _root();
    if (!await dir.exists()) return null;
    final names = [
      await for (final f in dir.list())
        if (RegExp(r'^\d{4}-\d{2}\.jsonl$').hasMatch(f.uri.pathSegments.last)) f.uri.pathSegments.last,
    ]..sort();
    if (names.isEmpty) return null;
    final [year, month] = names.first.split('.').first.split('-');
    return DateTime(int.parse(year), int.parse(month));
  }
}
