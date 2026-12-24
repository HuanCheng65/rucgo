import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design/dialogs.dart';
import '../../../../design/menu.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../chats.dart';
import '../../../../state/assistant.dart';
import '../../../../state/chat_history.dart' show startedOn;
import '../../../../ui/format.dart';

/// 哪几条前面要写日期：第几条 → 哪一天。[after] 是接在谁后面，同一天的不再写。
Map<int, DateTime> dayBreaks(List<ChatTurn> turns, {List<ChatTurn>? after}) {
  var day = after == null ? null : _days(after).lastOrNull;
  final out = <int, DateTime>{};
  for (final (i, d) in _days(turns).indexed) {
    if (d != null && d != day) out[i] = day = d;
  }
  return out;
}

/// 每一条是哪一天的。用户的话没有记时刻，跟着它的回答。
List<DateTime?> _days(List<ChatTurn> turns) => [
      for (final (i, turn) in turns.indexed)
        switch (turn is ReplyTurn ? turn : turns.elementAtOrNull(i + 1)) {
          ReplyTurn(started: final at?) => DateTime(at.year, at.month, at.day),
          _ => null,
        },
    ];

/// 今天、昨天，更早的写日期。
String chatDayName(L10n l10n, DateTime day, {required DateTime now}) =>
    switch (DateTime(now.year, now.month, now.day).difference(DateTime(day.year, day.month, day.day)).inHours) {
      < 12 => l10n.chatGroupToday,
      < 36 => l10n.chatGroupYesterday,
      _ => formatDate(l10n, day, now: now),
    };

/// 只写日期，不能点：这一天还没有对话。
class DayLabel extends StatelessWidget {
  const DayLabel({super.key, required this.day, required this.now});

  final DateTime day;
  final DateTime now;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.xl, vertical: Gap.m),
          child: Text(
            chatDayName(L10n.of(context), day, now: now),
            style: context.type.rowMeta.copyWith(color: context.colors.textTertiary),
          ),
        ),
      );
}

/// 日期与上下两条之间多空一点：它隔开的是两天。
class DaySpace extends StatelessWidget {
  const DaySpace({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.only(top: Gap.m, bottom: Gap.xs), child: child);
}

/// 一段式对话里两天之间的日期。点了可以删掉那天的对话。
class DayBreak extends ConsumerWidget {
  const DayBreak({super.key, required this.day});

  final DateTime day;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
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
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: toggle,
            child: DayLabel(day: day, now: ref.watch(assistantClockProvider)()),
          ),
        ),
      ),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final l10n = L10n.of(context);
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
