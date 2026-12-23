import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agenda/quick_due.dart';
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
import '../../state/obe.dart' show obeContentProvider;
import '../failure.dart';
import '../intake/intake_actions.dart';
import 'agenda_actions.dart';
import 'agenda_format.dart';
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

  /// 点掉过的那句不再认，改了字才重新认。
  String? _plain;

  /// 输入里写的截止。「下次课前」要写出是哪门课才算得出。
  ({String title, TodoDue due, AgendaLink? course})? _quick(List<AgendaEvent> ahead) {
    final text = _text.text.trim();
    if (text.isEmpty || text == _plain) return null;
    final now = DateTime.now();
    final quick = quickDue(text, now);
    if (quick == null) return null;
    if (quick.due case final due?) return (title: quick.title, due: due, course: null);
    final names = {
      for (final e in ahead)
        if (e.kind == EventKind.course && text.contains(e.title)) e.title,
    }.toList()
      ..sort((a, b) => b.length - a.length);
    final course = names.isEmpty ? null : findCourse(names.first, ahead);
    final due = course == null ? null : TodoDue.anchored(DueAnchor(to: course.to, after: now), ahead);
    return due == null ? null : (title: quick.title, due: due, course: course);
  }

  Future<void> _add(({String title, TodoDue due, AgendaLink? course})? quick) async {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    final done = await changeAgenda(context, ref, [
      quick == null ? AddTodo(text) : AddTodo(quick.title, due: quick.due, about: [?quick.course]),
    ]);
    if (done != null && mounted) setState(_text.clear);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final todos = ref.watch(agendaTodosProvider);
    final book = ref.watch(agendaBookProvider);
    final today = dateOf(DateTime.now());
    // 写到「课前」才要知道往后的课。
    final quick = _quick(
        _text.text.contains('课') ? ref.watch(agendaAheadProvider).value ?? const [] : const []);
    final sunday = addDays(mondayOf(today), 6);
    final groups = <String, List<AgendaTodo>>{};
    for (final todo in todos.open) {
      final day = todo.due?.date;
      final name = todo.lapsed
          ? l10n.courseOverdue
          : day == null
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
          ref.invalidate(obeContentProvider);
          await ref.read(evaluationReminderProvider.future).then<void>((_) {}, onError: (_) {});
        },
        bottomBar: _AddBar(
          controller: _text,
          enabled: !book.hasError,
          onChanged: () => setState(() {}),
          due: quick == null ? null : dueText(l10n, quick.due, DateTime.now()),
          onDropDue: () => setState(() => _plain = _text.text.trim()),
          onAdd: () => _add(quick),
          onPaste: () => intakeClipboard(context),
          onImages: () => intakeImages(context),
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
  const _AddBar({required this.controller, required this.enabled, required this.onChanged, required this.due, required this.onDropDue, required this.onAdd, required this.onPaste, required this.onImages});

  final TextEditingController controller;
  final bool enabled;
  final VoidCallback onChanged;

  /// 认出来的截止，点一下就不要。
  final String? due;
  final VoidCallback onDropDue;
  final Future<void> Function() onAdd;
  final Future<void> Function() onPaste;
  final Future<void> Function() onImages;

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
            if (due case final due? when filled)
              Semantics(
                button: true,
                label: l10n.todoDueDrop(due),
                excludeSemantics: true,
                child: InkWell(
                  onTap: onDropDue,
                  customBorder: rucShape(Radii.inner),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Gap.s, vertical: Gap.m),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(due, style: context.type.rowMeta.copyWith(color: c.brand)),
                        const SizedBox(width: Gap.xs),
                        Icon(Icons.close_rounded, size: 14, color: c.textTertiary),
                      ],
                    ),
                  ),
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
                  : Row(
                      key: const ValueKey('intake'),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (icon, label, onTap) in [
                          (Icons.image_outlined, l10n.intakePhoto, onImages),
                          (Icons.content_paste_rounded, l10n.todoPaste, onPaste),
                        ])
                          IconButton(
                            onPressed: enabled ? onTap : null,
                            tooltip: label,
                            style: IconButton.styleFrom(fixedSize: const Size(44, 44)),
                            icon: Icon(icon, size: 22, color: c.textPrimary),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
