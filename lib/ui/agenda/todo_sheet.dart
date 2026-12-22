import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agenda/repeat.dart';
import '../../design/components.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/agenda.dart';
import 'agenda_actions.dart';
import 'agenda_format.dart';
import 'due_sheet.dart';

/// 一件待办的详情：改内容与截止，看它出自哪句话，删除，标为完成。
class TodoSheet extends ConsumerStatefulWidget {
  const TodoSheet._({required this.todo, required this.title});

  final AgendaTodo todo;
  final TextEditingController title;

  static Future<void> open(BuildContext context, AgendaTodo todo) async {
    final title = TextEditingController(text: todo.title);
    final container = ProviderScope.containerOf(context, listen: false);
    await showRucSheet<void>(context: context, builder: (_) => TodoSheet._(todo: todo, title: title));
    // 关上就存，不另设「保存」。清空了算没改。点了删除、完成的已经不在，改名跟着作罢。
    final text = title.text.trim();
    final still = container.read(agendaTodosProvider).open.any((t) => t.id == todo.id);
    if (still && text.isNotEmpty && text != todo.title) {
      await container
          .read(agendaChangeProvider)([UpdateTodo(todo.id, title: text, scope: _scope(todo))]);
    }
  }

  /// 重复的只改眼下这一件。
  static EditScope? _scope(AgendaTodo todo) => todo.repeats ? EditScope.one : null;

  @override
  ConsumerState<TodoSheet> createState() => _TodoSheetState();
}

class _TodoSheetState extends ConsumerState<TodoSheet> {
  late AgendaTodo _todo = widget.todo;

  Future<void> _editDue() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final course = _todo.about.where((l) => l.to.startsWith(courseId(''))).firstOrNull;
    final picked = await showDueSheet(context, due: _todo.due, course: course);
    if (picked == null || !mounted) return;
    await changeAgenda(context, ref, [UpdateTodo(_todo.id, due: () => picked.due, scope: TodoSheet._scope(_todo))]);
  }

  /// 连同改过的名字一起做，撤销时一起退回。
  void _finish(AgendaChange change, String said) {
    final text = widget.title.text.trim();
    unawaited(changeAgenda(
      context,
      ref,
      [
        if (text.isNotEmpty && text != widget.todo.title)
          UpdateTodo(_todo.id, title: text, scope: TodoSheet._scope(_todo)),
        change,
      ],
      said: said,
    ));
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    // 截止改过、课调走了，这里跟着变。
    _todo = ref.watch(agendaTodosProvider).open.where((x) => x.id == _todo.id).firstOrNull ?? _todo;
    final quote = _todo.origin?.quote;
    return RucSheetFrame(
      header: RucTextField.inline(
        controller: widget.title,
        style: t.heading,
        minLines: 1,
        maxLines: 4,
        textInputAction: TextInputAction.done,
      ),
      action: Row(
        children: [
          Expanded(
            child: RucButton(
              label: l10n.todoDelete,
              muted: true,
              onPressed: () => _finish(RemoveItem(_todo.id, scope: TodoSheet._scope(_todo)), l10n.todoDeleted),
            ),
          ),
          const SizedBox(width: Gap.s),
          Expanded(
            child: RucButton(
              label: l10n.todoComplete,
              primary: true,
              onPressed: () => _finish(CompleteTodo(_todo.id), l10n.todoDone),
            ),
          ),
        ],
      ),
      children: [
        RucSheetGroup(children: [
          RucSheetOption(
            label: l10n.todoDue,
            value: dueText(l10n, _todo.due, DateTime.now()) ?? l10n.todoDueNone,
            chevron: true,
            onTap: _editDue,
          ),
          for (final link in _todo.about)
            RucSheetOption(
              label: link.to.startsWith(courseId('')) ? l10n.todoCourse : l10n.todoAbout,
              value: link.title,
            ),
        ]),
        if (quote != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
            child: Text(quote, style: t.body.copyWith(color: c.textSecondary)),
          ),
      ],
    );
  }
}
