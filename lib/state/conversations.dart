/// 主对话作为一份大家共用的东西：列出各段、读一段、往里放一条，没打开的也能放。
///
/// 什么时候另起一段由插件定（[conversationSplit]），App 自带的那份一直接着原来那段。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/agent_session.dart' show AgentSession;
import '../agent/chat.dart' show ChatMessage;
import '../agent/chat_store.dart';
import '../agent/children.dart';
import '../agent/tasks/task_log.dart';
import '../agent/tools/ask_user.dart' show AskUserTool;
import '../agent/tools/format.dart' show two;
import '../plugins/kernel.dart';
import 'assistant.dart';
import 'chat_history.dart';
import 'chat_log.dart' show MessagePosted, lastMoved;
import 'plugins.dart';

/// 要往一段对话里接新的一条时，那段现在的样子。
class SplitInput {
  const SplitInput({required this.now, required this.last, required this.history, required this.posting});

  final DateTime now;

  /// 那段里最后一件事的时刻。
  final DateTime last;

  /// 那段发给模型的历史。
  final List<ChatMessage> history;

  /// 接的是别处放进来的一条；为假是用户问了一句。
  final bool posting;
}

/// 该不该另起一段。只由 App 自带的插件定。
const conversationSplit = SyncMethod<SplitInput, bool>(
  'conversation.split@1',
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

/// 存着的各段里，哪些能往里接、算在主对话里。只由 App 自带的插件定。
const conversationOwn = SyncMethod<List<ChatSummary>, List<ChatSummary>>(
  'conversation.own@1',
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

/// 主对话是不是一段一直延续的对话：是的话，以前的某一段不单独打开。只由 App 自带的插件定。
const conversationContinuous = SyncMethod<void, bool>(
  'conversation.continuous@1',
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

/// 从前某段对话里的第几问（从 0 数）。
typedef EarlierQuestion = ({String conversation, int question});

/// 这段对话里模型还看得到从前哪几问用户的话：核对授权时也要看到它们，用户昨天说的「先别交」才
/// 不会漏。插件只说是哪几问，原话由 App 从对话记录里取，标成以前的话，只能用来收紧，放行不了。
///
/// 每一问都问一次，多给出的接在后面，给过的不会收回。只由 App 自带的插件定。
const agentEarlierWords = Method<String, List<EarlierQuestion>>(
  'agent.check.earlier@1',
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

/// 一直接着原来那段，用户点「新对话」才另起。
class KeepConversationPlugin extends Plugin {
  @override
  String get id => 'remi.conversation';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope
    ..provideSync(conversationSplit, (_) => false)
    ..provideSync(conversationOwn, (all) => all)
    ..provideSync(conversationContinuous, (_) => false)
    ..provide(agentEarlierWords, (_) => const <EarlierQuestion>[])
    ..provideSync(childLinked, (_) => false)
    ..provide(childReport, (_) => null);
}

/// 对话的编号：开始的时刻。
String conversationName(DateTime at) =>
    '${at.year}${two(at.month)}${two(at.day)}-${two(at.hour)}${two(at.minute)}${two(at.second)}';

final conversationsProvider = Provider<Conversations>((ref) {
  final conversations = Conversations(ref);
  ref.onDispose(conversations._arrivals.close);
  return conversations;
}, name: 'conversations');

class Conversations {
  Conversations(this._ref);

  final Ref _ref;
  Future<void> _tail = Future.value();
  final _arrivals = StreamController<String>.broadcast();

  /// 往没打开的一段里放进了一条，给出那段的编号：开着的页面据此显示出来。
  Stream<String> get arrivals => _arrivals.stream;

  ChatStore get _store => _ref.read(chatStoreProvider);

  /// 存着的各段，最近的在前。
  Future<List<ChatSummary>> all() => _store.all();

  /// 一段的记录。
  Future<List<TaskLogEntry>> log(String id) => _store.log(id);

  /// [questions] 里用户当时的原话，按说的先后。对话已经删了、没有那一问的不在里面。
  Future<Map<EarlierQuestion, ChatTurnEntry>> words(Iterable<EarlierQuestion> questions) async {
    final found = <(EarlierQuestion, ChatTurnEntry)>[];
    for (final id in {for (final q in questions) q.conversation}) {
      final turns = (await log(id)).whereType<ChatTurnEntry>().toList();
      for (final q in questions) {
        if (q.conversation == id && q.question >= 0 && q.question < turns.length) found.add((q, turns[q.question]));
      }
    }
    found.sort((a, b) => a.$2.at.compareTo(b.$2.at));
    return {for (final (q, turn) in found) q: turn};
  }

  /// 往主对话里放一条，不是在回答用户：界面上是 Remi 说的一段，下一问时模型知道自己发过它；
  /// 不算用户说的话，不能拿来当授权。
  ///
  /// [source] 是谁放的（插件编号），[key] 是它自己的编号：同一处的同一条只放一次。[to] 是放进
  /// 哪一段，不给就接在最近那段后面（该另起一段时另起）。那段正在回答时，等答完再接上。
  ///
  /// [children] 是这一条说的几件单独办的事，[options] 是其中要用户回答的选项，[received] 是 Remi 收到
  /// 什么才说了这一条。[text] 为空的只让模型记得 [received]，界面上不显示，也不为它另起一段。
  ///
  /// 返回放进了哪一段。用户关了「保存对话记录」、又没有开着的对话时没有地方放，为空。
  Future<String?> post({
    required String source,
    required String key,
    required String text,
    String? to,
    List<ChildPart> children = const [],
    List<String> options = const [],
    String received = '',
  }) {
    // 一条一条来：两处同时放时，查重与另起一段都要看到前一条。
    final result = _tail.then((_) => _post(
          (at) => MessagePosted(
                at,
                source: source,
                key: key,
                text: text,
                children: children,
                options: options,
                received: received,
              ),
          source,
          key,
          to,
        ));
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<String?> _post(MessagePosted Function(DateTime at) write, String source, String key, String? to) async {
    final all = await _store.all();
    final chat = _ref.read(assistantChatProvider.notifier);
    if (chat.hasPosted(source, key)) return chat.conversation;
    for (final c in all) {
      if (c.posted.contains((source: source, key: key))) return c.id;
    }
    if (to != null && to != chat.conversation && !all.any((c) => c.id == to)) throw StateError('没有编号为 $to 的对话');

    final now = _ref.read(assistantClockProvider)();
    final message = write(now);
    final silent = message.text.isEmpty;
    final latest = to ?? chat.conversation ?? _open(all).firstOrNull?.id;
    var target = latest;
    if (to == null && !silent && latest != null && await _split(latest, now)) target = null;
    if (silent && target == null) return null;

    // 上面等的时候用户可能打开、换掉了对话：以现在开着的为准。
    if (target != null && target == chat.conversation) {
      chat.post(message);
      _ref.invalidate(chatListProvider);
      return target;
    }
    if (!_ref.read(chatHistorySettingsProvider).save) return null;
    if (target == null) {
      final name = conversationName(now);
      target = name;
      for (var n = 2; all.any((c) => c.id == target) || target == chat.conversation; n++) {
        target = '$name-$n';
      }
    }
    await _store.append(target!, PostedEntry(
      now,
      source: source,
      key: key,
      text: message.text,
      children: message.children,
      options: message.options,
      received: message.received,
    ));
    if (silent) return target;
    _ref.invalidate(chatListProvider);
    if (!_arrivals.isClosed) _arrivals.add(target);
    return target;
  }

  /// 现在放一条进来会接在哪一段后面；要另起一段、还没有对话的为空。
  Future<String?> next() async {
    final latest = _ref.read(assistantChatProvider.notifier).conversation ?? _open(await _store.all()).firstOrNull?.id;
    return latest == null || await _split(latest, _ref.read(assistantClockProvider)()) ? null : latest;
  }

  /// 后台的 isolate 往里放过东西，这边不知道：放进了开着的那段就补上，放进了别的就报出来，开着的
  /// 页面自己换。返回开着的那段有没有补上东西。
  Future<bool> sync() async {
    final latest = _open(await _store.all()).firstOrNull;
    if (latest == null || latest.posted.isEmpty || _arrivals.isClosed) return false;
    final chat = _ref.read(assistantChatProvider.notifier);
    if (latest.id != chat.conversation) {
      _arrivals.add(latest.id);
      return false;
    }
    final posted = (await _store.log(latest.id)).whereType<PostedEntry>().toList();
    return chat.conversation == latest.id && chat.absorb(posted);
  }

  List<ChatSummary> _open(List<ChatSummary> all) => _ref.read(pluginKernelProvider).get(conversationOwn, all);

  Future<bool> _split(String id, DateTime now) async {
    final open = _ref.read(assistantChatProvider.notifier).conversation == id;
    // 正在回答的那段不断开，答完再接上。
    if (open && _ref.read(assistantChatProvider).busy) return false;
    final log = open ? const <TaskLogEntry>[] : await _store.log(id);
    final events = open ? _ref.read(assistantChatProvider.notifier).events : null;
    final history = open ? _ref.read(assistantChatProvider).history : chatHistory(log);
    // 停在提问上的那段还在等用户回答，不另起。
    if (AgentSession.pendingAsk(history, AskUserTool.toolName) != null) return false;
    return _ref.read(pluginKernelProvider).get(
      conversationSplit,
      SplitInput(
        now: now,
        last: (open ? lastMoved(events!) : log.where((e) => e is! PluginEntry).lastOrNull?.at) ?? now,
        history: history,
        posting: true,
      ),
    );
  }
}
