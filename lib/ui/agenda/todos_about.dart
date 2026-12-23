import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agenda/quick_due.dart';
import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/agenda.dart';
import 'agenda_actions.dart';
import 'due_sheet.dart';
import 'todo_row.dart';

/// 详情面板里的「待办」一组：关联到这门课、这条日程的，最后一行直接添加。
class TodosAbout extends ConsumerStatefulWidget {
  const TodosAbout({super.key, required this.link, this.event});

  /// 新添加的关联到它。
  final AgendaLink link;

  /// 从哪条日程点进来的。从课程清单进来的没有。
  final AgendaEvent? event;

  @override
  ConsumerState<TodosAbout> createState() => _TodosAboutState();
}

class _TodosAboutState extends ConsumerState<TodosAbout> {
  final _text = TextEditingController();

  /// 这次打开以后见过的，勾掉了也留在原处。
  final _seen = <String>{};

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  bool get _isCourse => widget.link.to.startsWith(courseId(''));

  /// 课默认下次课前，别的默认它开始之前。算不出来、已经开始了的没有截止。
  TodoDue? _defaultDue() {
    if (_isCourse) return nextClassDue(ref, widget.link.to);
    final event = widget.event;
    final now = DateTime.now();
    if (event == null || event.allDay || !event.start.isAfter(now)) return null;
    return TodoDue.at(event.start, anchor: DueAnchor(to: event.id, after: now));
  }

  Future<void> _add() async {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    // 写了截止的照写的，没写的用默认的。
    final quick = quickDue(text, DateTime.now());
    final due = quick?.due ?? _defaultDue();
    final done =
        await changeAgenda(context, ref, [AddTodo(quick?.title ?? text, due: due, about: [widget.link])]);
    if (done != null && mounted) setState(_text.clear);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final all = ref.watch(agendaTodosProvider);
    // 要算「下次课前」，先让它取着。
    final ahead = ref.watch(agendaAheadProvider).value ?? const <AgendaEvent>[];
    List<AgendaTodo> about(List<AgendaTodo> todos) => _isCourse
        ? todosAbout(widget.link.to, todos, ahead)
        : widget.event == null
            ? const []
            : todosOf(widget.event!, todos);
    final open = about(all.open);
    _seen.addAll([for (final t in open) t.id]);
    final rows = [
      ...open,
      for (final t in about(all.done))
        if (_seen.contains(t.id)) t,
    ];
    return RucMenuFocus(child: RucSheetGroup(
      label: l10n.todosTitle,
      children: [
        for (final todo in rows) TodoRow(key: ValueKey(todo.id), todo: todo, quiet: true, showCourse: false),
        Row(
          children: [
            SizedBox(
              width: TodoTick.width,
              height: RucSheetOption.height,
              child: Icon(Icons.add_rounded, size: 22, color: c.textSecondary),
            ),
            Expanded(
              child: RucTextField.inline(
                controller: _text,
                hint: l10n.todoAdd,
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => unawaited(_add()),
              ),
            ),
            if (_text.text.trim().isNotEmpty)
              IconButton(
                icon: Icon(Icons.arrow_upward_rounded, size: 22, color: c.textPrimary),
                tooltip: l10n.todoAdd,
                onPressed: _add,
              )
            else
              const SizedBox(width: Gap.l),
          ],
        ),
      ],
    ));
  }
}
