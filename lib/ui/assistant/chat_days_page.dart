import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/chat_store.dart';
import '../../agent/memory.dart' show matchesAll;
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/menu.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../state/chat_history.dart';
import '../async_view.dart';
import 'day_break.dart';

/// 选了哪一天，[chat] 是那天最早的一段。
typedef ChatDayPick = ({DateTime day, String chat});

/// 一段式对话的对话记录：一天一行，下面是那天问过什么；点一天回到对话里那一天。
class ChatDaysPage extends ConsumerStatefulWidget {
  const ChatDaysPage({super.key});

  static Future<ChatDayPick?> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<ChatDayPick>(builder: (_) => const ChatDaysPage()));

  @override
  ConsumerState<ChatDaysPage> createState() => _ChatDaysPageState();
}

class _ChatDaysPageState extends ConsumerState<ChatDaysPage> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final now = ref.read(assistantClockProvider)();
    return Scaffold(
      body: RucPage(
        title: l10n.chatHistoryTitle,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.l),
            child: RucSearchField(
              controller: _query,
              hint: l10n.chatHistorySearch,
              onPage: true,
              onChanged: (_) => setState(() {}),
            ),
          ),
          RucAsync(
            value: ref.watch(chatListProvider),
            onRetry: () => ref.invalidate(chatListProvider),
            data: (all) {
              if (all.isEmpty) return RucMessage(text: l10n.chatHistoryEmpty);
              final days = _daysOf(all, _query.text.trim());
              if (days.isEmpty) return RucMessage(text: l10n.chatHistoryNoMatch);
              return Column(
                children: [
                  for (final (i, d) in days.indexed)
                    RucGroupedItem(
                      first: i == 0,
                      last: i == days.length - 1,
                      child: _DayRow(day: d, now: now),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _Day {
  _Day(this.day);

  final DateTime day;

  /// 那天开始的各段，早的在前。
  final chats = <ChatSummary>[];
  final lines = <String>[];
}

/// 按开始的那天分，最近的在前。[words] 不为空时只留搜到的，附注写搜到的那几句。
List<_Day> _daysOf(List<ChatSummary> all, String words) {
  final days = <DateTime, _Day>{};
  for (final c in [...all]..sort((a, b) => a.started.compareTo(b.started))) {
    if (words.isNotEmpty && !matchesAll('${c.title}\n${c.text}', words)) continue;
    final at = DateTime(c.started.year, c.started.month, c.started.day);
    final day = days[at] ??= _Day(at);
    day.chats.add(c);
    final first = words.split(RegExp(r'\s+')).first.toLowerCase();
    day.lines.add(
      words.isEmpty
          ? c.title
          : c.text.split('\n').where((l) => l.toLowerCase().contains(first)).firstOrNull?.trim() ?? c.title,
    );
  }
  return days.values.toList().reversed.toList();
}

class _DayRow extends ConsumerWidget {
  const _DayRow({required this.day, required this.now});

  final _Day day;
  final DateTime now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: () => Navigator.of(context).pop((day: day.day, chat: day.chats.first.id)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.xs, Gap.s),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(chatDayName(l10n, day.day, now: now), style: t.rowTitle),
                  Text(
                    day.lines.join(l10n.timetableWeeksSeparator),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.rowMeta.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
            RucMenu(
              semanticLabel: l10n.chatMore,
              groups: [
                [
                  RucMenuItem(
                    icon: Icons.delete_outline_rounded,
                    label: l10n.chatDelete,
                    destructive: true,
                    onTap: () => _delete(context, ref),
                  ),
                ],
              ],
              triggerBuilder: (context, toggle) => IconButton(
                tooltip: l10n.chatMore,
                onPressed: toggle,
                icon: Icon(Icons.more_horiz_rounded, color: c.textTertiary),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final l10n = L10n.of(context);
    final chat = ref.read(assistantChatProvider.notifier);
    final ok = await showRucConfirm(
      context,
      title: l10n.chatDeleteTitle,
      body: l10n.chatDeleteDayBody,
      confirm: l10n.chatDelete,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!ok) return;
    for (final c in day.chats) {
      await chat.deleteChat(c.id);
    }
  }
}
