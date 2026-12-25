/// 单独办事的 Agent 怎么启动、找回、互发消息（`agent/agents.dart` 的三样服务）。
///
/// 启动过的都记在手机上，隔一天再打开，编号照样找得到。消息先存下再送，App 中途被关掉的下次接着送。
library;

import 'dart:async';
import 'dart:io' show File;
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/agents.dart';
import '../agent/tasks/task.dart' show UserWords;
import '../agent/tool.dart';
import '../agent/tools/spawn_agent.dart' show AgentSpawner;
import '../plugins/kernel.dart';
import 'assistant.dart';
import 'chat_log.dart' show MessagePosted;
import 'json_records.dart';
import 'outgoing.dart';
import 'plugins.dart' show pluginKernelProvider;

/// 启动过的 Agent。
final agentRecordsProvider = Provider<JsonRecords>((ref) => MemoryJsonRecords(), name: 'agentRecords');

/// 没送到的消息。
final agentMailProvider = Provider<JsonRecords>((ref) => MemoryJsonRecords(), name: 'agentMail');

/// 同一件事留最近几个 Agent：更早的不会再有人给它发消息。
const _keptPerSubject = 3;

/// 隔了这么久的不留。
const _keptFor = Duration(days: 90);

/// Remi 与同一个 Agent 连着互发几条、用户都没有说话时，要先告诉用户。
const _unattended = 5;

const _noFiles = '这种 Agent 不能接收文件，把需要的内容写进文字';

final agentsProvider = Provider<Agents>((ref) {
  final agents = Agents(ref);
  ref.onDispose(agents._outgoing.dispose);
  return agents;
}, name: 'agents');

class Agents implements AgentSpawner {
  Agents(this._ref);

  final Ref _ref;
  late final _outgoing = Outgoing(_ref.read(agentMailProvider), _now);
  final _letters = Expando<String>();
  static final _random = Random();

  /// 主对话发消息的口子。
  late final AgentOutbox main = _MainOutbox(this);

  JsonRecords get _records => _ref.read(agentRecordsProvider);
  Kernel get _kernel => _ref.read(pluginKernelProvider);
  DateTime _now() => _ref.read(assistantClockProvider)();

  AgentType? _type(String id) => _kernel.get(agentTypes, null).where((t) => t.id == id).firstOrNull;

  /// 启动过的，早的在前。
  Future<List<AgentRecord>> all() async => [
        for (final r in await _records.all()) AgentRecord.fromJson(r.record),
      ]..sort((a, b) => a.at.compareTo(b.at));

  @override
  Future<AgentRecord?> find(String id) async => (await all()).where((a) => a.id == id).firstOrNull;

  /// 最近办 [subject] 的那个。
  Future<AgentRecord?> latest(String type, String subject) async =>
      (await all()).where((a) => a.type == type && a.subject == subject).lastOrNull;

  /// 把 [files] 交给 [record] 那一件，返回写进消息的路径。收不了文件的抛 `ToolArgumentError`。
  Future<List<String>> accept(AgentRecord record, List<File> files) async => switch (_type(record.type)?.accept) {
        final accept? => await accept(record.subject, files),
        null => throw const ToolArgumentError(_noFiles),
      };

  /// 给一个新的 Agent 编号，定下它的上级。
  Future<AgentRecord> start(AgentRequest request) => _kernel.call(agentStart, request);

  @override
  Future<AgentRecord> spawn({
    required String type,
    required String description,
    required String prompt,
    List<UserWords> words = const [],
    UserWords? asked,
    List<File> files = const [],
  }) async {
    final found = _type(type);
    if (found == null || found.use == null) {
      throw ToolArgumentError('没有叫 $type 的 Agent');
    }
    if (files.isNotEmpty && found.accept == null) throw const ToolArgumentError(_noFiles);
    final request = AgentRequest(
      type: type,
      name: description,
      subject: '',
      prompt: prompt,
      words: words,
      asked: asked ?? words.lastOrNull,
      files: files,
    );
    final ready = request.copyWith(subject: await found.prepare!(request));
    final record = await start(ready);
    found.run!(record, ready);
    return record;
  }

  @override
  Future<String> stop(String id) async {
    final record = await find(id) ?? (throw ToolArgumentError('没有编号为 $id 的 Agent'));
    final agent = await _type(record.type)?.find(record.subject);
    return agent?.stop() ?? false
        ? '已停止「${record.name}」，不会再发来结果。同一个要求中有先办完、还没有告诉用户的，现在告诉用户。'
        : '「${record.name}」没有在办理，不用停止。';
  }

  /// 正在办的、停下来等用户回答的。
  Future<List<(AgentRecord, RunningAgent)>> unfinished() async {
    final known = await all();
    return [
      for (final type in _kernel.get(agentTypes, null))
        for (final agent in type.active())
          if (known.where((a) => a.type == type.id && a.subject == agent.subject).lastOrNull case final record?
              when record.reports)
            (record, agent),
    ];
  }

  /// 送一条消息，见 [agentMessage]。
  Future<MessageReceipt?> send(AgentMessage message) async {
    final letter = await _outgoing.keep({'message': message.toJson()});
    return _send(message, letter);
  }

  Future<MessageReceipt?> _send(AgentMessage message, String letter) async {
    _letters[message] = letter;
    // 出错的不算送到：存着的那份还在，下次打开再送。
    final receipt = await _kernel.call(agentMessage, message);
    _outgoing.settle(letter);
    return receipt;
  }

  /// 上次没送到的接着送。
  Future<void> resume() => _outgoing.resume((id, letter) {
        if (letter['message'] case final Map<String, dynamic> message) {
          _send(AgentMessage.fromJson(message), id).ignore();
        } else {
          _outgoing.settle(id);
        }
      });

  Future<AgentRecord> _register(AgentRequest request) async {
    final known = await all();
    final now = _now();
    final same = [for (final a in known) if (a.type == request.type && a.subject == request.subject) a];
    for (final old in {
      ...same.take(max(0, same.length - _keptPerSubject + 1)),
      ...known.where((a) => now.difference(a.at) > _keptFor),
    }) {
      await _records.remove(old.id);
    }
    String id;
    do {
      id = _random.nextInt(0x10000).toRadixString(16).padLeft(4, '0');
    } while (known.any((a) => a.id == id));
    final record = AgentRecord(
      id: id,
      type: request.type,
      name: request.name,
      subject: request.subject,
      parent: request.parent ?? AgentAddress.user,
      at: now,
      asked: request.asked?.at,
    );
    await _records.put(id, record.toJson());
    return record;
  }

  /// 发给 Agent 的由它自己收；那件事已经没有了也算送完。发给用户的、主对话没有人收的为空。
  Future<MessageReceipt?> _deliver(AgentMessage message) async {
    if (message.to == AgentAddress.user || message.to == AgentAddress.main) return null;
    final record = await find(message.to);
    final agent = record == null ? null : await _type(record.type)?.find(record.subject);
    await agent?.deliver(message, onSeen: () {
      if (_letters[message] case final letter?) _outgoing.settle(letter);
    });
    return const MessageReceipt(null);
  }
}

class _MainOutbox implements AgentOutbox {
  _MainOutbox(this._agents);

  final Agents _agents;

  /// 用户最后一次说话以后，Remi 自己给各个 Agent 发过几条。
  final _alone = <String, int>{};

  @override
  Future<String> send(String to, String message, {UserWords? words, List<HandedFile> files = const []}) async {
    final record = await _agents.find(to) ?? (throw ToolArgumentError('没有编号为 $to 的 Agent'));
    final type = _agents._type(record.type);
    if (files.isNotEmpty && type?.accept == null) throw const ToolArgumentError(_noFiles);
    final agent = await type?.find(record.subject) ??
        (throw ToolArgumentError('「${record.name}」已经删除'));
    if (words != null) {
      _alone.clear();
    } else if ((_alone[to] = (_alone[to] ?? 0) + 1) > _unattended) {
      throw const ToolUnavailable('已经和它来回了好几次，用户都不知道。先把情况告诉用户');
    }
    final running = agent.since != null;
    final given = files.isEmpty ? const <String>[] : await type!.accept!(record.subject, [for (final f in files) f.file]);
    unawaited(_agents.send(AgentMessage(
      from: AgentAddress.main,
      to: to,
      at: _agents._now(),
      text: message,
      files: given,
      words: words == null
          ? null
          : UserWords(text: words.text, at: words.at, question: words.question ?? _asked(record)),
    )));
    return running ? '「${record.name}」正在办理，会在下一步之前看到。' : '「${record.name}」已接着办理。';
  }

  /// 它最近一次在主对话里问了用户、还没有回答：用户这句话回答的就是那个问题。
  String? _asked(AgentRecord record) {
    for (final e in _agents._ref.read(assistantChatProvider.notifier).events.reversed) {
      if (e is! MessagePosted || e.text.isEmpty) continue;
      final part = e.children.where((c) => c.kind == record.type && c.id == record.subject).firstOrNull;
      if (part == null) continue;
      return part.outcome == ChildOutcome.asking ? e.text : null;
    }
    return null;
  }
}

/// 三样服务的底：编号存盘，消息送到 Agent 手里。没有插件管时，上级是用户。
class AgentsPlugin extends Plugin {
  AgentsPlugin(this._ref);

  final Ref _ref;

  @override
  String get id => 'remi.agents';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..provide(agentStart, (request) => _ref.read(agentsProvider)._register(request))
    ..provide(agentMessage, (message) => _ref.read(agentsProvider)._deliver(message));
}
