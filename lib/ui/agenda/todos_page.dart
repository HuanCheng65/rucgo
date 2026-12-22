import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agenda/repeat.dart';
import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import '../../state/evaluation.dart';
import '../failure.dart';
import '../assistant/assistant_settings_page.dart';
import 'agenda_actions.dart';
import 'found_todos_sheet.dart';
import 'source_notes.dart';
import 'todo_row.dart';

/// 待办：按截止分成今天、本周、以后、无截止，过了期的在今天里。做完的收在最后，底部直接
/// 添加。
class TodosPage extends ConsumerStatefulWidget {
  const TodosPage({super.key});

  @override
  ConsumerState<TodosPage> createState() => _TodosPageState();
}

class _TodosPageState extends ConsumerState<TodosPage> {
  final _text = TextEditingController();
  bool _showDone = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    final done = await changeAgenda(context, ref, [AddTodo(text)]);
    if (done != null && mounted) setState(_text.clear);
  }

  /// 剪贴板里的群消息、通知交给 Remi 整理。
  Future<void> _paste() async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      messenger.showRucSnackBar(l10n.todoClipboardEmpty, replace: true);
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await FoundTodosSheet.open(
      context,
      FoundSource.text(text),
      onAdd: (changes) => changeAgendaOrThrow(context, ref, changes, said: l10n.todoAddedCount(changes.length)),
      onSettings: () => AssistantSettingsPage.open(context),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final todos = ref.watch(agendaTodosProvider);
    final book = ref.watch(agendaBookProvider);
    final today = dateOf(DateTime.now());
    final sunday = addDays(mondayOf(today), 6);
    final groups = <String, List<AgendaTodo>>{};
    for (final todo in todos.open) {
      final day = todo.due?.date;
      final name = day == null
          ? l10n.todoGroupNone
          : !day.isAfter(today)
              ? l10n.todoGroupToday
              : !day.isAfter(sunday)
                  ? l10n.todoGroupWeek
                  : l10n.todoGroupLater;
      (groups[name] ??= []).add(todo);
    }

    Widget grouped(List<AgendaTodo> list) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, todo) in list.indexed)
              RucGroupedItem(
                key: ValueKey(todo.id),
                first: i == 0,
                last: i == list.length - 1,
                child: TodoRow(todo: todo),
              ),
          ],
        );

    return Scaffold(
      // 学校来源的待办长按有菜单。
      body: RucMenuFocus(child: RucPage(
        title: l10n.todosTitle,
        onRefresh: () async {
          ref.invalidate(evaluationBatchesProvider);
          ref.invalidate(evaluationRoundProvider);
          await ref.read(evaluationReminderProvider.future).then<void>((_) {}, onError: (_) {});
        },
        bottomBar: _AddBar(
          controller: _text,
          enabled: !book.hasError,
          onChanged: () => setState(() {}),
          onAdd: _add,
          onPaste: _paste,
        ),
        children: [
          if (book.hasError)
            // 读坏了就停在这里，不当成没有待办。
            RucFailure(error: book.error!, onRetry: () => ref.invalidate(agendaBookProvider))
          else if (!todos.ready)
            RucMessage.loading()
          else ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageInset),
              child: AgendaSourceNotes(sources: todos.sources),
            ),
            if (todos.open.isEmpty) RucMessage(text: l10n.todosEmpty),
            for (final (i, MapEntry(:key, :value)) in groups.entries.indexed) ...[
              RucSectionLabel(text: key, first: i == 0),
              grouped(value),
            ],
            if (todos.done.isNotEmpty) ...[
              const SizedBox(height: Gap.m),
              _DoneHeader(
                count: todos.done.length,
                open: _showDone,
                onTap: () => setState(() => _showDone = !_showDone),
              ),
              RucExpand(open: _showDone, builder: (_) => grouped(todos.done)),
            ],
            const SizedBox(height: Gap.xl),
          ],
        ],
      )),
    );
  }
}

class _DoneHeader extends StatelessWidget {
  const _DoneHeader({required this.count, required this.open, required this.onTap});

  final int count;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      expanded: open,
      button: true,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 44,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
            child: Row(
              children: [
                Text(L10n.of(context).todoDoneCount('$count'), style: context.type.label),
                const SizedBox(width: Gap.xs),
                AnimatedRotation(
                  turns: open ? 0.5 : 0,
                  duration: Motion.enter,
                  curve: Motion.enterCurve,
                  child: Icon(Icons.expand_more_rounded, size: 18, color: c.textSecondary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 底部的输入条。
class _AddBar extends StatelessWidget {
  const _AddBar({required this.controller, required this.enabled, required this.onChanged, required this.onAdd, required this.onPaste});

  final TextEditingController controller;
  final bool enabled;
  final VoidCallback onChanged;
  final Future<void> Function() onAdd;
  final Future<void> Function() onPaste;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final filled = controller.text.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.s),
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.field)),
        padding: const EdgeInsets.only(left: Gap.l, right: Gap.xs),
        child: Row(
          children: [
            Expanded(
              child: RucTextField.inline(
                controller: controller,
                enabled: enabled,
                hint: l10n.todoAdd,
                textInputAction: TextInputAction.done,
                onChanged: (_) => onChanged(),
                onSubmitted: (_) => unawaited(onAdd()),
              ),
            ),
            RucSwitcher(
              fast: true,
              alignment: Alignment.center,
              child: filled
                  ? IconButton.filled(
                      key: const ValueKey('add'),
                      onPressed: onAdd,
                      tooltip: l10n.todoAdd,
                      style: IconButton.styleFrom(
                        backgroundColor: c.textPrimary,
                        foregroundColor: c.surface,
                        fixedSize: const Size(44, 44),
                      ),
                      icon: const Icon(Icons.arrow_upward_rounded, size: 22),
                    )
                  : IconButton(
                      key: const ValueKey('paste'),
                      onPressed: enabled ? onPaste : null,
                      tooltip: l10n.todoPaste,
                      style: IconButton.styleFrom(fixedSize: const Size(44, 44)),
                      icon: Icon(Icons.content_paste_rounded, size: 22, color: c.textPrimary),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
