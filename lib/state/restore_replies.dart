/// 把对话记录里的各问还原成界面上的 [ReplyTurn]：重开一段接着问、往上翻以前的对话都用它。
library;

import 'dart:typed_data';

import '../agent/chat_cards.dart' show rebuildChatCard;
import '../agent/chat_store.dart';
import '../agent/results.dart';
import '../agent/tasks/task_log.dart';
import '../agent/tool.dart';
import '../l10n/l10n.dart';
import 'assistant.dart';
import 'reply_archive.dart';

/// [log] 里各问（[ChatTurnEntry]）照记录还原，一一对应。[pendingAsk] 是还没答的那次提问的调用
/// 编号，给了就能接着答。
Future<List<ReplyTurn>> restoreReplies(
  String id,
  List<TaskLogEntry> log, {
  required ChatStore store,
  required ToolContext context,
  required L10n l10n,
  String? pendingAsk,
}) async {
  final entries = [for (final e in log) if (e is ChatTurnEntry) e];
  final cards = latestCardState(log);
  // 回答里放过的图另存着：先读出来，读不到的那张不画。
  final images = <String, Uint8List>{
    for (final e in entries)
      if (e.reply case final Map<String, dynamic> reply)
        for (final name in archivedImages(reply))
          if (await store.file(id, name) case final Uint8List bytes) name: bytes,
  };
  // 没答的问题在最后一条带着提问的记录上（之后答它的一问出错了，也还在那里）。
  final askedAt = entries.lastIndexWhere((e) => e.ask != null);
  final replies = <ReplyTurn>[];
  for (final (i, e) in entries.indexed) {
    final (cards: snapshots, :groups, :acted) = cards[e.at]!;
    final rebuilt = [for (final s in snapshots) await rebuildChatCard(s, context: context, l10n: l10n)];
    final ask = switch (e.ask) {
      (:final question, :final options) when pendingAsk != null && i == askedAt =>
        AskView(callId: pendingAsk, question: question, options: options),
      _ => null,
    };
    // 记着当时完整样子的照原样还原；以前的记录只有文字、过程行的几句话与卡片
    // （[legacyReply]）。两种都还原成 [ReplyTurn]，与当场同一套画法。
    final restored = switch ((e.reply, groups)) {
          (final Map<String, dynamic> reply, final List<int> groups) when groups.fold(0, (a, b) => a + b) == rebuilt.length =>
            restoreReply(reply, cards: _split(rebuilt, groups), images: images, acted: acted),
          _ => null,
        } ??
        legacyReply(e, rebuilt, failed: l10n.chatTurnFailed, acted: acted);
    replies.add(
      ReplyTurn(
        text: restored.text,
        trace: restored.trace,
        status: restored.status,
        error: restored.error,
        suggestions: restored.suggestions,
        ask: ask,
        limit: restored.limit,
        started: e.at,
        elapsed: restored.elapsed,
        restored: snapshots,
        groups: e.reply != null && groups != null ? groups : [for (final _ in rebuilt) 1],
      ),
    );
  }
  return replies;
}

List<List<AssistantCard>> _split(List<AssistantCard> cards, List<int> groups) {
  var at = 0;
  return [
    for (final n in groups) cards.sublist(at, at += n),
  ];
}
