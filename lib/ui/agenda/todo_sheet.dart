import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agenda/repeat.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import '../failure.dart';
import 'agenda_actions.dart';
import 'agenda_format.dart';
import 'due_sheet.dart';
import 'repeat_sheet.dart';

/// 一件待办的详情：改内容与截止，看它出自哪句话，删除，标为完成。
class TodoSheet extends ConsumerStatefulWidget {
  const TodoSheet._({required this.todo, required this.title});

  final AgendaTodo todo;
  final TextEditingController title;

  static Future<void> open(BuildContext context, AgendaTodo shown) async {
    final todo = shown.change?.before as AgendaTodo? ?? shown;
    final title = TextEditingController(text: todo.title);
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    final settled = await showRucSheet<bool>(context: context, builder: (_) => TodoSheet._(todo: todo, title: title));
    // 关上就存，不另设「保存」。清空了算没改。点了删除、完成、跳过的，改名已经一起做了。
    final text = title.text.trim();
    if (settled == true || text.isEmpty) return;
    // 换过重复规则的编号跟着变。
    final now = _latest(container.read(agendaBookProvider).value, todo);
    if (now != null && now.title != text) {
      try {
        await container.read(agendaChangeProvider)([UpdateTodo(now.id, title: text, scope: _renaming(now))]);
      } on Object catch (error) {
        messenger.showRucSnackBar(l10n.todoChangeFailed(errorReason(l10n, error)), replace: true);
      }
    }
  }

  /// [todo] 此刻的样子，已经不在、做完了的为 null。
  static AgendaTodo? _latest(AgendaBook? book, AgendaTodo todo) =>
      book?.todoOf(todo.id)?.items().where((t) => !t.done).firstOrNull;

  /// 名字从眼下这一件起都改，截止只挪这一件。
  static EditScope? _renaming(AgendaTodo todo) => todo.repeats ? EditScope.following : null;

  @override
  ConsumerState<TodoSheet> createState() => _TodoSheetState();
}

class _TodoSheetState extends ConsumerState<TodoSheet> {
  late AgendaTodo _todo = widget.todo;

  /// 上一次改截止、重复没存下来的原因。面板挡着提示条，写在面板里。
  String? _error;

  Future<void> _change(List<AgendaChange> changes) async {
    if (_error != null) setState(() => _error = null);
    await changeAgenda(context, ref, changes, onFailed: (reason) {
      if (mounted) setState(() => _error = reason);
    });
  }

  AgendaLink? get _course => _todo.about.where((l) => l.to.startsWith(courseId(''))).firstOrNull;

  Future<void> _editDue() async {
    FocusManager.instance.primaryFocus?.unfocus();
    // 重复的只挪这一件，没有「下次课前」：那是「每次课前」的事。
    final picked = await showDueSheet(context, due: _todo.due, course: _todo.repeats ? null : _course);
    if (picked == null || !mounted) return;
    await _change([UpdateTodo(_todo.id, due: () => picked.due, scope: _todo.repeats ? EditScope.one : null)]);
  }

  Future<void> _editRepeat(TodoRepeat? now) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final due = _todo.due;
    final day = due?.date ?? dateOf(DateTime.now());
    final picked = await showTodoRepeat(
      context,
      now: now,
      day: day,
      before: now is BeforeEach ? _todo.about.where((l) => l.to == now.target).firstOrNull ?? _course : _course,
    );
    if (picked == null || !mounted) return;
    final at = due?.at;
    final rule = switch (picked.rule) {
      ByCalendar(:final repeat, :final until) => ByCalendar(
          repeat.from(day),
          until: until,
          clock: at == null ? null : Duration(hours: at.hour, minutes: at.minute),
        ),
      final other => other,
    };
    final same = switch ((now, rule)) {
      (null, null) => true,
      (final AfterDone a, final AfterDone b) => a.days == b.days,
      (final BeforeEach a, final BeforeEach b) => a.target == b.target,
      (final ByCalendar a, final ByCalendar b) => a.until == b.until && b.repeat.sameAs(a.repeat, day),
      _ => false,
    };
    if (!same) await _change([RescheduleTodo(_todo.id, rule)]);
  }

  /// 连同改过的名字一起做，撤销时一起退回。
  void _finish(AgendaChange change, String Function(AgendaResult) say) {
    final text = widget.title.text.trim();
    unawaited(changeAgenda(
      context,
      ref,
      [
        if (text.isNotEmpty && text != _todo.title)
          UpdateTodo(_todo.id, title: text, scope: TodoSheet._renaming(_todo)),
        change,
      ],
      say: say,
    ));
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    // 截止与规则改过、课调走了，这里跟着变。换规则以后编号可能不同，按本机存的认。
    final book = ref.watch(agendaBookProvider).value;
    final latest = TodoSheet._latest(book, _todo) ?? _todo;
    // 开着的时候整理好了：名字没动过就跟着换。
    ref.listen(agendaBookProvider, (_, next) {
      final title = TodoSheet._latest(next.value, _todo)?.title;
      if (title != null && title != _todo.title && widget.title.text.trim() == _todo.title) widget.title.text = title;
    });
    final shown = ref.watch(agendaTodosProvider).open.where((x) => x.id == latest.id).firstOrNull ?? latest;
    // 编辑的是存着的那一份，不是迷你应用改过的。
    _todo = shown.change?.before as AgendaTodo? ?? shown;
    final stored = book?.todoOf(_todo.id);
    final repeat = _todo.repeats ? stored?.series?.repeat : null;
    final now = DateTime.now();
    final next = repeat == null || repeat is AfterDone
        ? null
        : stored!.nextDue(
            now,
            repeat is BeforeEach
                ? startsOf(repeat.target, ref.watch(agendaAheadProvider).value ?? const [])
                : const []);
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
              danger: true,
              onPressed: () => _finish(
                  RemoveItem(_todo.id, scope: _todo.repeats ? EditScope.following : null), (_) => l10n.todoDeleted),
            ),
          ),
          const SizedBox(width: Gap.s),
          Expanded(
            child: RucButton(
              label: l10n.todoComplete,
              primary: true,
              onPressed: () => _finish(CompleteTodo(_todo.id), settledText(l10n, _todo)),
            ),
          ),
        ],
      ),
      children: [
        RucSheetGroup(children: [
          RucSheetOption(
            label: l10n.todoDue,
            value: dueText(l10n, _todo.due, now, short: repeat is BeforeEach) ?? l10n.todoDueNone,
            // 每次课前的截止由课定。
            chevron: repeat is! BeforeEach,
            onTap: repeat is BeforeEach ? null : _editDue,
          ),
          for (final link in _todo.about)
            RucSheetOption(
              label: link.to.startsWith(courseId('')) ? l10n.todoCourse : l10n.todoAbout,
              value: link.title,
            ),
          // 设了重复才有「跳过这次」：连同它上面的线一起展开、收起。
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RucSheetOption(
                label: l10n.repeatTitle,
                value: repeatText(l10n, repeat, term: ref.watch(agendaTermProvider)),
                chevron: true,
                onTap: () => unawaited(_editRepeat(repeat)),
              ),
              if (shown.change case final change?) ...[
                const Divider(),
                RucSheetOption(label: l10n.agendaFieldChangedBy, value: appName(change.app)),
              ],
              RucMaybe(
                child: repeat == null || repeat is AfterDone
                    ? null
                    : Column(
                        children: [
                          const Divider(),
                          RucSheetOption(
                            label: l10n.repeatSkip,
                            value: next == null ? null : l10n.repeatNext(dueText(l10n, next, now, short: true)!),
                            onTap: () => _finish(SkipTodo(_todo.id), settledText(l10n, _todo, skipped: true)),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ]),
        RucMaybe(
          child: switch (_error) {
            final error? => Padding(
                padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
                child: Text(error, style: t.rowMeta.copyWith(color: c.brand)),
              ),
            null => null,
          },
        ),
        PluginSlot(point: todoDetail, data: shown),
        if (quote != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
            child: Text(quote, style: t.body.copyWith(color: c.textSecondary)),
          ),
      ],
    );
  }
}
