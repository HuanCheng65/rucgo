import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/agenda.dart';
import 'due_sheet.dart';
import 'todo_row.dart';
import 'todo_tidy.dart';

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

  bool _sending = false;

  /// 上一次没存下来的原因。面板挡着提示条，写在输入框下面。
  String? _error;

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
    if (text.isEmpty || _sending) return;
    _sending = true;
    if (_error != null) setState(() => _error = null);
    try {
      // 写了截止的照写的，没写的用默认的。
      final done = await addTodoText(
        context,
        ref,
        text,
        about: widget.link,
        due: _defaultDue(),
        quiet: true,
        onFailed: (reason) {
          if (mounted) setState(() => _error = reason);
        },
      );
      // 存的这会儿又接着写了的不清。
      if (done && mounted && _text.text.trim() == text) setState(_text.clear);
    } finally {
      _sending = false;
    }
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
    // 勾掉的留在原处，不挪到最后去；新添加的接在输入框上面。
    final order = {for (final (i, id) in _seen.indexed) id: i};
    rows.sort((a, b) => order[a.id]!.compareTo(order[b.id]!));
    return RucMenuFocus(child: RucSheetGroup(
      label: l10n.todosTitle,
      children: [
        // 合成一项，各行自己带着线：行增减时线跟着一起收放。
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RucColumnChanges(
              children: [
                for (final todo in rows)
                  Column(
                    key: ValueKey(todo.id),
                    children: [TodoRow(todo: todo, quiet: true, showCourse: false), const Divider()],
                  ),
              ],
            ),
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
                RucSwitcher(
                  fast: true,
                  scale: true,
                  alignment: Alignment.center,
                  child: _text.text.trim().isNotEmpty
                      ? IconButton(
                          key: const ValueKey('send'),
                          icon: Icon(Icons.arrow_upward_rounded, size: 22, color: c.textPrimary),
                          tooltip: l10n.todoAdd,
                          onPressed: _add,
                        )
                      : const SizedBox(key: ValueKey('none'), width: Gap.l),
                ),
              ],
            ),
            RucMaybe(
              child: switch (_error) {
                final error? => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Divider(),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
                        child: Text(error, style: context.type.rowMeta.copyWith(color: c.brand)),
                      ),
                    ],
                  ),
                null => null,
              },
            ),
          ],
        ),
      ],
    ));
  }
}
