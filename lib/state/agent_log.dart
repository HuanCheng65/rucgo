/// 一段对话的记录开放成服务：读发生过的事（[AgentLog.events]）、读从它算出来的各种样子
/// （[agentViews]），往里记自己的事，或留一句话给模型。记录只追加，改不了、删不了。
///
/// 只在一段对话的内核里有（`AgentConversation`）。
library;

import '../plugins/kernel.dart';
import 'chat_log.dart';

/// 一份有名字的视图。插件给的 [ChatView.fold] 出错时这份视图从此读不到，不影响对话。
class NamedView {
  const NamedView(this.name, this.view);

  final String name;
  final ChatView<Object?> view;
}

String _viewName(NamedView view) => view.name;

const agentViews = ListMethod<void, NamedView>('agent.views@1', id: _viewName);

/// 这段对话的记录。
const agentLog = SyncMethod<void, AgentLog>('agent.log@1', policy: ServicePolicy(intercept: InterceptMode.none));

/// 记录里添了一件事，已经在里面了。
const agentLogAdded = Event<ChatEvent>('agent.log.added');

class AgentLog {
  AgentLog({required this._log, required this._add, required this._now});

  final ChatLog Function() _log;
  final void Function(ChatEvent event) _add;
  final DateTime Function() _now;
  late final Kernel _kernel;

  List<ChatEvent> get events => _log().events;

  /// 名为 [name] 的视图现在的样子。
  Object? read(String name) {
    final found = _kernel.get(agentViews, null).where((v) => v.name == name).firstOrNull;
    if (found == null) throw StateError('没有叫 $name 的视图');
    return switch (_log().of(_Guarded(found.view))) {
      (:final value, error: null) => value,
      (value: _, :final error?) => throw StateError('视图 $name 算不出来：$error'),
    };
  }

  /// 记一件自己的事，随对话存下，重开时还在。[data] 要能写成 JSON。模型看不到它，要告诉
  /// 模型用 [note]。
  void record(Plugin plugin, String kind, Map<String, Object?> data) =>
      _add(PluginRecorded(_now(), plugin: plugin.id, kind: kind, data: data));

  /// 留一句话，下一问时随消息告诉模型。
  void note(String text) => _add(ModelNoteAdded(_now(), text));
}

typedef _Computed = ({Object? value, Object? error});

/// 插件的视图跟着每件事往前走，出错不能带倒往日志里记事的一方。
class _Guarded implements ChatView<_Computed> {
  const _Guarded(this.view);

  final ChatView<Object?> view;

  @override
  _Computed get initial => (value: view.initial, error: null);

  @override
  _Computed fold(_Computed state, ChatEvent event) {
    if (state.error != null) return state;
    try {
      return (value: view.fold(state.value, event), error: null);
    } on Object catch (e) {
      return (value: null, error: e);
    }
  }

  @override
  bool operator ==(Object other) => other is _Guarded && identical(other.view, view);

  @override
  int get hashCode => identityHashCode(view);
}

/// App 自带的几份视图。
class ViewsPlugin extends Plugin {
  @override
  String get id => 'builtin.views';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope.contribute(
    agentViews,
    (_) => const [
      NamedView('turns', turnsView),
      NamedView('history', historyView),
      NamedView('words', wordsView),
      NamedView('notes', pendingNotesView),
      NamedView('prompt', promptView),
    ],
  );
}

/// 把一段对话的记录装进它的内核。
class ConversationLogPlugin extends Plugin {
  ConversationLogPlugin(this.log);

  final AgentLog log;

  @override
  String get id => 'builtin.log';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) {
    log._kernel = scope.kernel;
    scope.provideSync(agentLog, (_) => log);
  }
}
