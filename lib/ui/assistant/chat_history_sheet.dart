import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/chat_store.dart';
import '../../agent/memory.dart' show matchesAll;
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../state/chat_history.dart';
import '../async_view.dart';
import '../booking/room_timeline.dart' show clockText;
import '../format.dart';

/// 在对话记录里选了什么。
sealed class ChatPick {
  const ChatPick();
}

class NewChat extends ChatPick {
  const NewChat();
}

class OpenChat extends ChatPick {
  const OpenChat(this.id);

  final String id;
}

/// 对话记录：Remi 顶栏打开的底部面板。上面搜索，下面按今天、昨天、本周、更早分组，
/// 每行是第一问（或改过的名字）、时刻与最后一张卡的结果，行尾「⋯」重命名、删除。
Future<ChatPick?> showChatHistory(BuildContext context) =>
    showRucSheet<ChatPick>(context: context, builder: (_) => const _ChatHistorySheet());

class _ChatHistorySheet extends ConsumerStatefulWidget {
  const _ChatHistorySheet();

  @override
  ConsumerState<_ChatHistorySheet> createState() => _ChatHistorySheetState();
}

class _ChatHistorySheetState extends ConsumerState<_ChatHistorySheet> {
  final _query = TextEditingController();

  @override
  void initState() {
    super.initState();
    // 只在本机里找，边输边筛。
    _query.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final now = ref.read(assistantClockProvider)();
    final current = ref.read(assistantChatProvider.notifier).conversation;
    Widget note(String text) => Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.xl),
          child: Text(text, style: t.body.copyWith(color: c.textTertiary), textAlign: TextAlign.center),
        );
    return RucSheetFrame(
      title: l10n.chatHistoryTitle,
      trailing: (label: l10n.assistantNewChat, onTap: () => Navigator.of(context).pop(const NewChat())),
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: Gap.m),
          child: RucSearchField(controller: _query, hint: l10n.chatHistorySearch, onSubmitted: (_) {}),
        ),
        RucAsync(
          value: ref.watch(chatListProvider),
          onRetry: () => ref.invalidate(chatListProvider),
          data: (all) {
            // 删光了、搜不到：清单与这句话之间淡换。
            Widget state(String key, Widget child) =>
                RucSwitcher(fast: true, child: KeyedSubtree(key: ValueKey(key), child: child));
            if (all.isEmpty) return state('empty', note(l10n.chatHistoryEmpty));
            final words = _query.text.trim();
            final shown = [
              for (final chat in all)
                if (words.isEmpty || matchesAll('${chat.title}\n${chat.text}', words)) chat,
            ];
            if (shown.isEmpty) return state('none', note(l10n.chatHistoryNoMatch));
            final groups = <_Group, List<ChatSummary>>{};
            for (final chat in shown) {
              (groups[_groupOf(chat.updated, now)] ??= []).add(chat);
            }
            // 删掉一段：那一行收起，下面的补上，这一组空了连名字一起收走。边输边筛的换了一批，
            // 直接换：每打一个字收放一遍跟不上手。
            return state(
              'list',
              RucColumnChanges(
                key: ValueKey(words),
                children: [
                  for (final group in _Group.values)
                    if (groups[group] case final chats?)
                      RucSheetGroup(
                        key: ValueKey(group),
                        label: group.label(l10n),
                        children: [
                          RucColumnChanges(
                            children: [
                              for (final (i, chat) in chats.indexed)
                                Column(
                                  key: ValueKey(chat.id),
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    if (i > 0) const Divider(),
                                    _ChatRow(chat: chat, current: chat.id == current, now: now, today: group == _Group.today),
                                  ],
                                ),
                            ],
                          ),
                        ],
                      ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

enum _Group {
  today,
  yesterday,
  thisWeek,
  earlier;

  String label(L10n l10n) => switch (this) {
        today => l10n.chatGroupToday,
        yesterday => l10n.chatGroupYesterday,
        thisWeek => l10n.chatGroupThisWeek,
        earlier => l10n.chatGroupEarlier,
      };
}

/// 按自然日分：本周从这周一算起，今天、昨天不算在里面。
_Group _groupOf(DateTime at, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(at.year, at.month, at.day);
  final days = today.difference(day).inDays;
  if (days <= 0) return _Group.today;
  if (days == 1) return _Group.yesterday;
  if (days < now.weekday) return _Group.thisWeek;
  return _Group.earlier;
}

class _ChatRow extends ConsumerWidget {
  const _ChatRow({required this.chat, required this.current, required this.now, required this.today});

  final ChatSummary chat;

  /// 这段正开着：没按的待确认卡还能按。
  final bool current;
  final DateTime now;
  final bool today;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final at = chat.updated;
    final time = today ? clockText(Duration(hours: at.hour, minutes: at.minute)) : formatDate(l10n, at, now: now);
    final result = chat.result;
    return InkWell(
      onTap: () => Navigator.of(context).pop(OpenChat(chat.id)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.xs, Gap.s),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(chat.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowTitle),
                  Text(time, style: t.rowMeta.copyWith(color: c.textSecondary)),
                ],
              ),
            ),
            if (result != null) ...[
              const SizedBox(width: Gap.s),
              _ResultTag(result: result, current: current),
            ],
            RucMenu(
              semanticLabel: l10n.chatMore,
              groups: [
                [
                  RucMenuItem(icon: Icons.edit_outlined, label: l10n.chatRename, onTap: () => _rename(context, ref)),
                ],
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

  Future<void> _rename(BuildContext context, WidgetRef ref) async {
    final title = await showRucSheet<String>(context: context, builder: (_) => _RenameSheet(title: chat.title));
    if (title == null || title.trim().isEmpty || title.trim() == chat.title) return;
    await ref.read(assistantChatProvider.notifier).renameChat(chat.id, title);
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      title: l10n.chatDeleteTitle,
      body: l10n.chatDeleteBody,
      confirm: l10n.chatDelete,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!ok) return;
    await ref.read(assistantChatProvider.notifier).deleteChat(chat.id);
  }
}

/// 行尾的结果：待确认用警示色，办成的用绿色，取消、过期的浅灰。
class _ResultTag extends StatelessWidget {
  const _ResultTag({required this.result, required this.current});

  final ChatResult result;
  final bool current;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final (text, tone) = switch (result) {
      ChatResult.booked => (l10n.chatResultBooked, c.positive),
      ChatResult.submitted => (l10n.chatResultSubmitted, c.positive),
      ChatResult.done => (l10n.chatResultDone, c.positive),
      ChatResult.cancelled => (l10n.chatResultCancelled, null),
      ChatResult.pending when current => (l10n.chatResultPending, c.warning),
      ChatResult.pending => (l10n.chatResultExpired, null),
      ChatResult.unsubmitted => (l10n.chatResultPending, c.warning),
    };
    return RucStatusTag(label: text, tone: tone);
  }
}

class _RenameSheet extends StatefulWidget {
  const _RenameSheet({required this.title});

  final String title;

  @override
  State<_RenameSheet> createState() => _RenameSheetState();
}

class _RenameSheetState extends State<_RenameSheet> {
  late final _text = TextEditingController(text: widget.title)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.title.length);

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final done = _text.text.trim().isEmpty ? null : () => Navigator.of(context).pop(_text.text.trim());
    return RucSheetFrame(
      title: l10n.chatRename,
      action: RucButton(label: l10n.actionDone, primary: true, onPressed: done),
      children: [
        RucSheetGroup(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
              child: TextField(
                controller: _text,
                autofocus: true,
                style: t.rowTitle,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => done?.call(),
                decoration: InputDecoration.collapsed(
                  hintText: l10n.chatRenameHint,
                  hintStyle: t.rowTitle.copyWith(color: c.textTertiary),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
