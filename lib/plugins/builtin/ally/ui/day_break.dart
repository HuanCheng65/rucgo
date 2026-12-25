import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design/dialogs.dart';
import '../../../../design/menu.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../chats.dart';
import '../../../../state/assistant.dart';
import '../../../../state/chat_history.dart' show startedOn;
import '../../../../ui/agenda/agenda_format.dart' show clockText;
import '../../../../ui/format.dart';

/// 对话停了一阵，再说话时上面写一次时间。[newDay] 是换了一天，写上日期。
typedef ChatPause = ({DateTime at, bool newDay});

/// 停了这么久才算一阵。
const _pause = Duration(minutes: 30);

/// 哪几条前面要写时间：第几条 → 写什么。[after] 是接在谁后面。
Map<int, ChatPause> chatPauses(List<ChatTurn> turns, {List<ChatTurn>? after}) {
  var last = after?.reversed.map(_ended).nonNulls.firstOrNull;
  final out = <int, ChatPause>{};
  for (final (i, turn) in turns.indexed) {
    // 用户的话没有记时刻，跟着它的回答；回答接在它后面，不再写。
    final at = switch (turn is ReplyTurn ? turn : turns.elementAtOrNull(i + 1)) {
      ReplyTurn(:final started) => started,
      _ => null,
    };
    if (at != null && (turn is UserTurn || i == 0 || turns[i - 1] is! UserTurn)) {
      final newDay = last == null || !DateUtils.isSameDay(at, last);
      if (newDay || at.difference(last) >= _pause) out[i] = (at: at, newDay: newDay);
    }
    last = _ended(turn) ?? last;
  }
  return out;
}

DateTime? _ended(ChatTurn turn) => turn is ReplyTurn ? turn.started?.add(turn.elapsed ?? Duration.zero) : null;

/// 今天、昨天，更早的写日期。
String chatDayName(L10n l10n, DateTime day, {required DateTime now}) =>
    switch (DateTime(now.year, now.month, now.day).difference(DateTime(day.year, day.month, day.day)).inHours) {
      < 12 => l10n.chatGroupToday,
      < 36 => l10n.chatGroupYesterday,
      _ => formatDate(l10n, day, now: now),
    };

/// 「今天 14:05」，同一天里的只写「14:05」。
class PauseLabel extends StatelessWidget {
  const PauseLabel({super.key, required this.pause, required this.now});

  final ChatPause pause;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final (:at, :newDay) = pause;
    final clock = clockText(at);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.xl, vertical: Gap.m),
        child: Text(
          newDay ? '${chatDayName(L10n.of(context), at, now: now)} $clock' : clock,
          style: context.type.rowMeta.copyWith(
            color: context.colors.textTertiary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

/// 时间与上下两条之间多空一点。
class PauseSpace extends StatelessWidget {
  const PauseSpace({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.only(top: Gap.m, bottom: Gap.xs), child: child);
}

/// 对话里写的一次时间。带日期的点了可以删掉那天的对话。
class PauseBreak extends ConsumerWidget {
  const PauseBreak(this.pause, {super.key});

  final ChatPause pause;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final label = PauseLabel(pause: pause, now: ref.watch(assistantClockProvider)());
    if (!pause.newDay) return label;
    return Center(
      child: RucMenu(
        semanticLabel: l10n.chatMore,
        groups: [
          [
            RucMenuItem(
              icon: Icons.delete_outline_rounded,
              label: l10n.chatDeleteDay,
              destructive: true,
              onTap: () => _delete(context, ref),
            ),
          ],
        ],
        triggerBuilder: (context, toggle) => Semantics(
          header: true,
          button: true,
          child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: toggle, child: label),
        ),
      ),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final l10n = L10n.of(context);
    final day = DateUtils.dateOnly(pause.at);
    final chat = ref.read(assistantChatProvider.notifier);
    final all = await ref.read(allyChatsProvider).all();
    if (!context.mounted) return;
    final started = startedOn(day, all);
    // 那天只有前一天夜里接过来的一段：删的是整段，说清楚。
    final ids = started.isNotEmpty
        ? started
        : [for (final c in all) if (c.started.isBefore(day) && !c.updated.isBefore(day)) c.id];
    final ok = await showRucConfirm(
      context,
      title: l10n.chatDeleteTitle,
      body: started.isEmpty ? l10n.chatDeleteBody : l10n.chatDeleteDayBody,
      confirm: l10n.chatDelete,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!ok) return;
    for (final id in ids) {
      await chat.deleteChat(id);
    }
  }
}
