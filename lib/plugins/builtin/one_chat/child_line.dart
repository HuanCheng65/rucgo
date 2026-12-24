/// 主对话给单独办事的 Agent 发消息：正在办的当场送到，已经停下的带着原来的记录接着办。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/children.dart';
import '../../../agent/tasks/task.dart';
import '../../../agent/tool.dart';
import '../../../state/assistant.dart';
import '../../../state/chat_log.dart';
import '../../../state/plugins.dart' show pluginKernelProvider;
import 'mailbox.dart';

/// Remi 与同一件事连着互发几条、用户都没有说话时，要先告诉用户。
const _unattended = 5;

List<AgentKind> agentKindsOf(Ref ref) => ref.read(pluginKernelProvider).get(agentKinds, null);

AgentKind? agentKindOf(Ref ref, String id) => agentKindsOf(ref).where((k) => k.id == id).firstOrNull;

class ChatChildLine implements ChildLine {
  ChatChildLine(this._ref, this._box);

  final Ref _ref;
  final Mailbox _box;

  /// 用户最后一次说话以后，Remi 自己给各件事发过几条。
  final _alone = <String, int>{};

  @override
  Future<({String name, bool running})> send(String to, {UserWords? words, required String message}) async {
    final (kind, id) = _parse(to);
    final child = await kind.find(id) ?? (throw ToolArgumentError('没有编号为 $id 的${kind.label}'));
    if (words != null) {
      _alone.clear();
    } else if ((_alone[to] = (_alone[to] ?? 0) + 1) > _unattended) {
      throw const ToolUnavailable('已经和它来回了好几次，用户都不知道。先把情况告诉用户');
    }
    final letter = MainMessage(
      at: _ref.read(assistantClockProvider)(),
      words: words == null
          ? null
          : UserWords(text: words.text, at: words.at, question: words.question ?? _asked(to)),
      text: message,
    );
    final running = child.since != null;
    final key = await _box.keep({'to': to, 'message': letter.toJson()});
    unawaited(child.deliver(letter, onSeen: () => _box.settle(key)));
    return (name: child.name, running: running);
  }

  /// 上次没送到的接着送。那件事已经没有了也算送完。
  Future<void> resume(String to, MainMessage message, {required void Function() onSeen}) async {
    final (kind, id) = _parse(to);
    final child = await kind.find(id);
    child == null ? onSeen() : await child.deliver(message, onSeen: onSeen);
  }

  (AgentKind, String) _parse(String to) {
    final at = to.indexOf(':');
    final kind = at < 0 ? null : agentKindOf(_ref, to.substring(0, at));
    if (kind != null && at + 1 < to.length) return (kind, to.substring(at + 1));
    throw ToolArgumentError('to 写成 ${[for (final k in agentKindsOf(_ref)) '${k.id}:编号'].join(' 或 ')}');
  }

  /// 它最近一次在这段对话里问了用户、还没有回答：用户这句话回答的就是那个问题。
  String? _asked(String to) {
    for (final e in _ref.read(assistantChatProvider.notifier).events.reversed) {
      if (e is! MessagePosted) continue;
      final part = e.children.where((c) => c.address == to).firstOrNull;
      if (part == null) continue;
      return part.outcome == ChildOutcome.asking && e.text.isNotEmpty ? e.text : null;
    }
    return null;
  }
}
