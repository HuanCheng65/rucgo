import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../agent/quoted.dart';
import '../../../../agent/views.dart';
import '../../../../agent/workspace.dart' show fileInWorkspace;
import '../../../../design/tokens.dart';
import '../../../../state/assistant.dart';
import '../../../../state/chat_history.dart' show chatStoreProvider;
import '../../../../ui/assistant/chat/chat_messages.dart' show ChatMessages, featureIds;
import '../../../../ui/assistant/chat/chat_item.dart';
import '../../../../ui/assistant/chat/chat_reply.dart';
import '../../../../ui/assistant/child_views.dart' show lastTold;
import '../../../../ui/today/tiles/tile_specs.dart' show TodayNav;
import '../past_chats.dart';
import 'ally_item.dart';
import 'day_break.dart';

/// 以前的各段，见 [PastChats]。只看：选项、重试都不给。
class PastView extends ConsumerWidget {
  const PastView({super.key, required this.nav, required this.placeKey, required this.found, required this.onSettled, this.only, this.jobKey, this.onQuote, this.onReact});

  /// 见 [AllyItem]。单独看一段时用普通页的画法，不要。
  final GlobalKey Function(String subject)? jobKey;
  final ValueChanged<QuotedMessage>? onQuote;
  final void Function(String chat, ReplyTurn reply, int index, String emoji)? onReact;

  /// 只看这一段，不看接在上面的各段。
  final PastChat? only;

  final TodayNav nav;
  final GlobalKey Function(DateTime at) placeKey;
  final ValueNotifier<DateTime?> found;

  /// 又读出来一批，或某一段换了样子。
  final VoidCallback onSettled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chats = switch (only) { final chat? => [chat], null => ref.watch(pastChatsProvider).shown };
    ref.listen(pastChatsProvider, (_, _) => onSettled());
    final features = featureIds(ref);
    final store = ref.watch(chatStoreProvider);
    // 开着的那段里又说到了的事，只留一张的卡片在那边。只认这几个编号，不跟着逐字更新重建。
    final live = only != null
        ? const <String>{}
        : {...ref.watch(assistantChatProvider.select((s) => lastTold(s.turns).keys.join('|'))).split('|')};
    final told = lastTold([for (final chat in chats) ...chat.turns]);
    var index = -1;
    final children = <Widget>[];
    final taken = <DateTime>{};
    List<ChatTurn>? before;
    for (final chat in chats) {
      // 单独看一段时标题已经写了日期，点日期删当天对话也不是说它。
      final breaks = only == null ? dayBreaks(chat.turns, after: before) : const <int, DateTime>{};
      final above = before?.lastOrNull;
      before = chat.turns;
      final places = questionStarts(chat.turns, taken);
      var seen = <String, ViewItem>{};
      for (final (i, turn) in chat.turns.indexed) {
        index++;
        final at = index;
        final last = i > 0 ? chat.turns[i - 1] : above;
        if (breaks[i] case final day?) children.add(DaySpace(child: DayBreak(day: day)));
        final item = ChatItem(
          turn: turn,
          index: i,
          earlier: seen,
          features: features,
          fileAt: (path) => fileInWorkspace(path, work: store.workDir(chat.id), files: store.filesDir(chat.id)),
          nav: nav,
        );
        children.add(
          Padding(
            key: ValueKey('${chat.id}/$i'),
            padding: only == null
                ? EdgeInsets.only(top: itemGap(chat.turns, i, before: above, breaks: breaks.keys.toSet()))
                : const EdgeInsets.only(bottom: Gap.l),
            child: RepaintBoundary(
              child: spotlit(
                places[i],
                placeKey,
                found,
                only == null
                    ? AllyItem(
                        item: item,
                        before: last,
                        isLatest: (subject) => told[subject] == at && !live.contains(subject),
                        jobKey: jobKey!,
                        onQuote: onQuote,
                        after: chat.turns.elementAtOrNull(i + 1),
                        onReact: onReact == null ? null : (reply, index, emoji) => onReact!(chat.id, reply, index, emoji),
                      )
                    : ChatMessages.plain(item),
              ),
            ),
          ),
        );
        if (turn is ReplyTurn) seen = mergeItems(seen, turn.items);
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}
