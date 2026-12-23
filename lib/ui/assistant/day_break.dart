import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../format.dart';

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

/// 一段式对话里两天之间的日期。
class DayBreak extends ConsumerWidget {
  const DayBreak({super.key, required this.day});

  final DateTime day;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Semantics(
        header: true,
        child: Text(
          chatDayName(L10n.of(context), day, now: ref.watch(assistantClockProvider)()),
          textAlign: TextAlign.center,
          style: context.type.rowMeta.copyWith(color: context.colors.textTertiary),
        ),
      );
}
