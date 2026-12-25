/// 主对话作为一份大家共用的东西：列出各段、读一段、往里放一条，没打开的也能放。
///
/// 什么时候另起一段由插件定（[conversationPlace]），App 自带的那份一直接着原来那段。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/agent_session.dart' show AgentSession;
import '../agent/chat.dart' show ChatMessage;
import '../agent/chat_store.dart';
import '../agent/agents.dart';
import '../agent/speech.dart';
import '../agent/tasks/task_log.dart';
import '../agent/tools/ask_user.dart' show AskUserTool;
import '../agent/tools/format.dart' show two;
import '../plugins/kernel.dart';
import 'assistant.dart';
import 'chat_history.dart';
import 'chat_log.dart' show MessagePosted, lastMoved;
import 'plugins.dart';

/// 主对话里最近的那段，在要接新的一条时的样子：由谁开的、最后一件事的时刻、发给模型的历史。
typedef LatestChat = ({String? openedBy, DateTime last, List<ChatMessage> history});

/// 新的一条（用户问的一句、别处放进来的）要接进主对话。还没有对话时 [latest] 为空。
class PlaceInput {
  const PlaceInput({required this.now, required this.latest});

  final DateTime now;
  final LatestChat? latest;
}

/// 接在哪：[fresh] 是另起一段，另起的那段记成由 [opener]（插件编号）开的，App 自己开的为空。
typedef ChatPlace = ({bool fresh, String? opener});

/// 新的一条接在哪段对话。只由 App 自带的插件定。
const conversationPlace = SyncMethod<PlaceInput, ChatPlace>(
  'conversation.place@1',
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

/// 这段对话是不是接着同一天的几段连成一份：列出时按天写，删也按天删。没说的各是一段。只由 App 自带
/// 的插件定。
const conversationDaily = SyncMethod<ChatSummary, bool>(
  'conversation.daily@1',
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
    ..provideSync(conversationPlace, (input) => (fresh: input.latest == null, opener: null))
    ..provideSync(conversationDaily, (_) => false)
    ..provide(agentEarlierWords, (_) => const <EarlierQuestion>[]);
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

  /// 新的一条接在 [latest] 后面，还是另起一段。
  ChatPlace place(LatestChat? latest) => _ref
      .read(pluginKernelProvider)
      .get(conversationPlace, PlaceInput(now: _ref.read(assistantClockProvider)(), latest: latest));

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
  /// 什么才说了这一条。分成几条说的给 [messages]，不给 [text]。[text] 为空的只让模型记得 [received]，界面上不显示，也不为它另起一段。
  ///
  /// 返回放进了哪一段。用户关了「保存对话记录」、又没有开着的对话时没有地方放，为空。
  Future<String?> post({
    required String source,
    required String key,
    String? text,
    List<SaidMessage> messages = const [],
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
                text: text ?? joinSaid(messages),
                messages: messages,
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
    final latest = to ?? chat.conversation ?? all.firstOrNull?.id;
    var target = latest;
    if (to == null && !silent && latest != null && await _fresh(latest, now)) target = null;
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
    if (target != latest) {
      if (place(null).opener case final opener?) await _store.append(target!, ChatOpenedEntry(now, opener));
    }
    await _store.append(target!, PostedEntry(
      now,
      source: source,
      key: key,
      text: message.text,
      children: message.children,
      options: message.options,
      received: message.received,
      messages: message.messages,
    ));
    if (silent) return target;
    _ref.invalidate(chatListProvider);
    if (!_arrivals.isClosed) _arrivals.add(target);
    return target;
  }

  /// 现在放一条进来会接在哪一段后面；要另起一段、还没有对话的为空。
  Future<String?> next() async {
    final latest = _ref.read(assistantChatProvider.notifier).conversation ?? (await _store.all()).firstOrNull?.id;
    return latest == null || await _fresh(latest, _ref.read(assistantClockProvider)()) ? null : latest;
  }

  /// 后台的 isolate 往里放过东西，这边不知道：放进了开着的那段就补上，放进了别的就报出来，开着的
  /// 页面自己换。返回开着的那段有没有补上东西。
  Future<bool> sync() async {
    final latest = (await _store.all()).firstOrNull;
    if (latest == null || latest.posted.isEmpty || _arrivals.isClosed) return false;
    final chat = _ref.read(assistantChatProvider.notifier);
    if (latest.id != chat.conversation) {
      _arrivals.add(latest.id);
      return false;
    }
    final posted = (await _store.log(latest.id)).whereType<PostedEntry>().toList();
    return chat.conversation == latest.id && chat.absorb(posted);
  }

  Future<bool> _fresh(String id, DateTime now) async {
    final chat = _ref.read(assistantChatProvider.notifier);
    // 正在回答的那段不断开，答完再接上。
    if (chat.conversation == id) {
      final open = _ref.read(assistantChatProvider);
      return !open.busy && _over((openedBy: chat.openedBy, last: lastMoved(chat.events) ?? now, history: open.history));
    }
    return over(await _store.log(id));
  }

  /// 存着的一段，新的一条不再接在它后面。
  bool over(List<TaskLogEntry> log) => _over((
        openedBy: openerOf(log),
        last: log.where((e) => e is! PluginEntry && e is! ChatOpenedEntry).lastOrNull?.at ?? _ref.read(assistantClockProvider)(),
        history: chatHistory(log),
      ));

  // 停在提问上的那段还在等用户回答，不另起。
  bool _over(LatestChat latest) =>
      AgentSession.pendingAsk(latest.history, AskUserTool.toolName) == null && place(latest).fresh;
}
