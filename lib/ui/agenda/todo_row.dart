import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../miniapp/apps.dart' show miniAppByCaller;
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import 'agenda_actions.dart';
import 'agenda_format.dart';
import 'todo_sheet.dart';
import 'todo_tidy.dart';

/// 一件待办：左边勾选圈，右边内容与截止。
///
/// 学校系统来的不能在这里勾，圈的位置放图标，行尾给去办的入口；长按可以隐藏。
class TodoRow extends ConsumerStatefulWidget {
  const TodoRow({super.key, required this.todo, this.quiet = false, this.showCourse = true});

  final AgendaTodo todo;

  /// 截止前面写不写是哪门课的；已经在这门课里时不写。
  final bool showCourse;

  /// 勾选以后不出提示条。在面板里用：提示条会被面板挡住，而且那里勾掉的还留在原处，
  /// 再点一下就恢复。
  final bool quiet;

  @override
  ConsumerState<TodoRow> createState() => _TodoRowState();
}

class _TodoRowState extends ConsumerState<TodoRow> {
  /// 刚点过，圈先画成点过的样子，等看清了再动。
  bool? _ticked;

  @override
  void didUpdateWidget(TodoRow old) {
    super.didUpdateWidget(old);
    if (old.todo.done != widget.todo.done || old.todo.id != widget.todo.id) _ticked = null;
  }

  Future<void> _tick() async {
    if (_ticked != null) return;
    final todo = widget.todo;
    unawaited(HapticFeedback.lightImpact());
    setState(() => _ticked = !todo.done);
    await Future<void>.delayed(Motion.page);
    if (!mounted) return;
    final result = await changeAgenda(
      context,
      ref,
      [todo.done ? ReopenTodo(todo.id) : CompleteTodo(todo.id)],
      say: todo.done || widget.quiet ? null : settledText(L10n.of(context), todo),
    );
    // 没存下来，圈回到原样。
    if (result == null && mounted) setState(() => _ticked = null);
  }

  void _hide() => unawaited(
      changeAgenda(context, ref, [HideItem(widget.todo.id)], said: L10n.of(context).todoHidden));

  @override
  Widget build(BuildContext context) => PluginWrap.item(
    point: todoItem,
    slots: todoSlots,
    rowInset: TodoTick.width,
    data: widget.todo,
    onOpen: _open,
    builder: _body,
  );

  void _open() => widget.todo.can.contains(AgendaCan.edit)
      ? unawaited(TodoSheet.open(context, widget.todo))
      : unawaited(openAgendaItem(context, widget.todo));

  Widget _body(BuildContext context, PluginItem<AgendaTodo> item) {
    final todo = widget.todo;
    final can = todo.can;
    if (!can.contains(AgendaCan.hide)) return _row(context, item, null);
    final l10n = L10n.of(context);
    return RucLongPressMenu(
      semanticLabel: todo.title,
      groups: () => [
        [RucMenuItem(icon: Icons.visibility_off_outlined, label: l10n.todoHide, onTap: _hide)],
      ],
      builder: (context, open) => _row(context, item, open),
    );
  }

  Widget _row(BuildContext context, PluginItem<AgendaTodo> item, VoidCallback? onLongPress) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final todo = widget.todo;
    final now = DateTime.now();
    final on = _ticked ?? todo.done;
    final repeat = todo.done || !todo.repeats
        ? null
        : ref.watch(agendaBookProvider.select((b) => b.value?.todoOf(todo.id)?.series?.repeat));
    final (:due, :rule) = todo.done
        ? (due: null, rule: null)
        : repeat == null
            ? (due: todo.lapsed ? l10n.todoLapsed(dueText(l10n, todo.due, now)!) : dueText(l10n, todo.due, now), rule: null)
            : repeatingDueText(l10n, repeat, todo.due, now, term: ref.watch(agendaTermProvider));
    final course = widget.showCourse && !todo.done
        ? todo.about.where((l) => l.to.startsWith(courseId(''))).firstOrNull?.title
        : null;
    final go = todo.done ? null : openText(l10n, todo.open);
    final tidying = !todo.done && ref.watch(todoTidyingProvider.select((ids) => ids.contains(todo.id)));
    final title = item.text('title', todo.title);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (todo.can.contains(AgendaCan.complete))
          TodoTick(on: on, label: todo.done ? l10n.todoReopen : l10n.todoMarkDone, onTap: _tick)
        else
          SizedBox(
            width: TodoTick.width,
            height: TodoTick.height,
            child: Icon(
              switch (todo.source) {
                AgendaSource.evaluation => Icons.rate_review_outlined,
                AgendaSource.handin || AgendaSource.obe => Icons.description_outlined,
                final app when AgendaSource.isApp(app) => miniAppByCaller(app)?.icon ?? Icons.extension_outlined,
                AgendaSource.fees => Icons.receipt_long_outlined,
                AgendaSource.repair => Icons.build_outlined,
                _ => Icons.school_outlined,
              },
              size: 22,
              color: c.textSecondary,
            ),
          ),
        Expanded(
          child: InkWell(
            // 办完的学校事项没有可看的；交过的作业能看交了什么。
            onTap: todo.done && !const {AgendaSource.handin, AgendaSource.obe}.contains(todo.source) ? null : _open,
            onLongPress: onLongPress,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: TodoTick.height),
              child: Padding(
                padding: EdgeInsets.fromLTRB(0, Gap.m, go == null ? Gap.l : Gap.s, Gap.m),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    item.withAfterTitle(
                      context,
                      AnimatedDefaultTextStyle(
                      duration: Motion.press,
                      curve: Motion.pressCurve,
                      style: DefaultTextStyle.of(context)
                          .style
                          .merge(item.title(t.rowTitle))
                          .copyWith(color: on ? c.textSecondary : c.textPrimary),
                      // 整理好的换上来时淡入。
                      child: RucSwitcher(
                        alignment: AlignmentDirectional.topStart.resolve(Directionality.of(context)),
                        child: tidying
                            ? RucShimmerText(
                                title,
                                key: const ValueKey('tidying'),
                                style: t.rowTitle,
                                base: c.textSecondary,
                                highlight: c.textPrimary,
                                maxLines: null,
                              )
                            : Text(title, key: ValueKey(title)),
                      ),
                      ),
                    ),
                    if (course != null || due != null || rule != null) ...[
                      const SizedBox(height: 2),
                      Text.rich(
                        TextSpan(children: [
                          if (course != null) TextSpan(text: due == null && rule == null ? course : '$course，'),
                          if (due != null) TextSpan(text: due, style: TextStyle(color: todoDueColor(c, todo, now))),
                          if (rule != null) TextSpan(text: due == null ? rule : '，$rule'),
                        ]),
                        style: t.rowMeta.copyWith(color: c.textSecondary),
                      ),
                    ],
                    item.belowInfo(),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (go != null)
          SizedBox(
            height: due == null && course == null ? TodoTick.height : 64,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.only(right: Gap.xs),
                child: RucTextButton(label: go, onPressed: () => unawaited(openAgendaItem(context, todo))),
              ),
            ),
          ),
      ],
    );
  }
}

/// 勾选圈：点得到的范围 48，圈 22。
class TodoTick extends StatelessWidget {
  const TodoTick({super.key, required this.on, required this.label, required this.onTap});

  final bool on;
  final String label;
  final VoidCallback onTap;

  static const width = 48.0;
  static const height = 48.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      label: label,
      button: true,
      checked: on,
      child: InkResponse(
        onTap: onTap,
        radius: 22,
        child: SizedBox(
          width: width,
          height: height,
          child: Center(
            child: AnimatedContainer(
              duration: Motion.press,
              curve: Motion.pressCurve,
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: on ? c.textPrimary : c.textPrimary.withValues(alpha: 0),
                border: Border.all(color: on ? c.textPrimary : c.textTertiary, width: 1.6),
              ),
              child: AnimatedOpacity(
                duration: Motion.press,
                opacity: on ? 1 : 0,
                child: Icon(Icons.check_rounded, size: 15, color: c.surface),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
