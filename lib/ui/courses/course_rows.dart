/// 「我的课程」与每门课的页面共用的几种行。
library;

import 'package:flutter/material.dart';

import '../../agenda/agenda.dart';
import '../../agenda/repeat.dart' show daysBetween;
import '../../courses/my_course.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/homework.dart';
import '../../plugins/ui.dart';
import '../agenda/agenda_format.dart';
import '../format.dart';
import '../handin/handin_widgets.dart';

/// 连着的几行合成一块。多一行、少一行时从原处展开、收起，所以会增减的行要有自己的 key。
///
/// 给了 [rest] 就是先只列 [children]，[more]（[CourseMoreRow]）替其余的占着位置；点开以后
/// [more] 给 null，其余的从它那里接着展开。
class CourseGroup extends StatelessWidget {
  const CourseGroup({super.key, required this.children, this.rest, this.more});

  final List<Widget> children;
  final List<Widget>? rest;
  final Widget? more;

  @override
  Widget build(BuildContext context) {
    final rest = this.rest;
    if (rest == null) return _rows(children);
    final more = this.more;
    final after = more != null || rest.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _rows(children, after: after),
        RucExpand(open: more == null && rest.isNotEmpty, builder: (_) => _rows(rest, before: children.isNotEmpty)),
        RucMaybe(child: more == null ? null : RucGroupedItem(first: children.isEmpty, last: true, child: more)),
      ],
    );
  }

  /// [before]、[after] 是上面、下面还接着别的行。
  static Widget _rows(List<Widget> rows, {bool before = false, bool after = false}) => RucColumnChanges(
        children: [
          for (final (i, child) in rows.indexed)
            RucGroupedItem(
              key: child.key ?? ValueKey(i),
              first: i == 0 && !before,
              last: i == rows.length - 1 && !after,
              child: child,
            ),
        ],
      );
}

/// 分区里没有东西时的一句。
class CourseNone extends StatelessWidget {
  const CourseNone(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xs, pageInset, 0),
        child: Text(text, style: context.type.label),
      );
}

/// 一项作业：列在哪里、什么样子由 [builder] 画，应用改的、加的放在里面。
class HomeworkRow extends StatelessWidget {
  const HomeworkRow({super.key, required this.data, required this.onOpen, required this.builder, this.rowInset = Gap.l});

  final HomeworkProps data;
  final VoidCallback onOpen;
  final double rowInset;
  final Widget Function(PluginItem<HomeworkProps> item) builder;

  @override
  Widget build(BuildContext context) => PluginWrap.item(
        point: homeworkItem,
        rowInset: rowInset,
        data: data,
        onOpen: onOpen,
        builder: (_, item) => builder(item),
      );
}

/// 一行：名字，下面一句，行尾的值与箭头。
class CourseRow extends StatelessWidget {
  const CourseRow({
    super.key,
    required this.title,
    this.meta,
    this.leading,
    this.value,
    this.action,
    this.busy = false,
    this.item,
    this.onTap,
  });

  final String title;
  final String? meta;
  final Widget? leading;

  /// 行尾的文字按钮，替掉 [value] 与箭头。
  final ({String label, VoidCallback onTap})? action;
  final String? value;

  /// 正在取，行尾的箭头换成转圈。
  final bool busy;

  /// 应用能改的那一种（作业、课件）才有。
  final PluginItem<Object?>? item;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return _Row(
      item: item,
      onTap: onTap,
      title: title,
      meta: meta,
      leading: leading,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (action == null)
            RucSwitcher(
              fast: true,
              alignment: Alignment.centerRight,
              child: switch (value) {
                null => const SizedBox.shrink(),
                final value => Padding(
                    key: ValueKey(value),
                    padding: const EdgeInsets.only(right: Gap.s),
                    child: Text(value, style: t.rowMeta),
                  ),
              },
            ),
          if (action case final action?)
            // 按钮自带的留白伸到行的边距里，字与别的行右边对齐。好几行连着，不用红字。
            Transform.translate(
              offset: const Offset(Gap.m, 0),
              child: RucTextButton(label: action.label, onPressed: action.onTap, color: context.colors.textPrimary),
            )
          else
            RucSwitcher(
              fast: true,
              alignment: Alignment.center,
              child: busy
                  ? const RucSpinner(size: 20)
                  : Icon(Icons.chevron_right_rounded, size: 20, color: context.colors.textTertiary),
            ),
        ],
      ),
    );
  }
}

/// 一组里先列几行，点它列出其余的。
class CourseMoreRow extends StatelessWidget {
  const CourseMoreRow({super.key, required this.text, required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: SizedBox(height: 48, child: Center(child: Text(text, style: context.type.label))),
      );
}

/// 一个文件，或以文件代表的一次提交。
class CourseFileRow extends StatelessWidget {
  const CourseFileRow({
    super.key,
    required this.file,
    required this.title,
    required this.meta,
    this.busy = false,
    this.item,
    this.onTap,
  });

  /// 名字从行的左边多远开始。
  static const inset = Gap.l + FileBadge.width + Gap.m;

  /// 文件名，行首的小图按它的格式画。
  final String file;
  final String title;
  final String meta;
  final bool busy;
  final PluginItem<Object?>? item;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) =>
      CourseRow(title: title, meta: meta, leading: FileBadge(file), busy: busy, item: item, onTap: onTap);
}

/// 有截止的一件事：右边写还剩几天、几点截止。
class CourseDueRow extends StatelessWidget {
  const CourseDueRow({super.key, required this.title, this.course, this.due, this.item, this.onTap});

  final String title;

  /// 哪门课的。已经在那门课里时不写。
  final String? course;
  final TodoDue? due;
  final PluginItem<Object?>? item;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final due = this.due;
    final left = due == null ? null : dueLeft(l10n, due, DateTime.now());
    return _Row(
      item: item,
      onTap: onTap,
      title: title,
      meta: course,
      trailing: left == null
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(left.left, style: t.button.copyWith(color: left.near ? c.brand : null)),
                const SizedBox(height: Gap.xs),
                Text(left.at, style: t.rowMeta.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
              ],
            ),
    );
  }
}

/// 截止还有多久，与具体时刻。[near] 是今明两天截止或已经过了。
({String left, String at, bool near}) dueLeft(L10n l10n, TodoDue due, DateTime now) {
  final days = daysBetween(now, due.date);
  final day = formatDate(l10n, due.date, now: now);
  final at = due.at;
  final clock = at == null ? null : clockText(at);
  final whole = clock == null ? day : l10n.agendaDayTime(day, clock);
  if (!due.deadline.isAfter(now)) return (left: l10n.courseOverdue, at: whole, near: true);
  return switch (days) {
    0 => (left: l10n.agendaToday, at: clock ?? day, near: true),
    1 => (left: l10n.agendaTomorrow, at: clock ?? day, near: true),
    2 => (left: l10n.courseDayAfter, at: clock ?? day, near: false),
    _ => (left: l10n.courseDaysLeft(days), at: whole, near: false),
  };
}

class _Row extends StatelessWidget {
  const _Row({required this.title, this.meta, this.leading, this.trailing, this.item, this.onTap});

  final String title;
  final String? meta;
  final Widget? leading;
  final Widget? trailing;
  final PluginItem<Object?>? item;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final name = Text(title, style: item?.title(t.rowTitle) ?? t.rowTitle, maxLines: 2, overflow: TextOverflow.ellipsis);
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 62),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s),
          child: Row(
            children: [
              if (leading case final leading?) ...[leading, const SizedBox(width: Gap.m)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    item?.withAfterTitle(name) ?? name,
                    if (meta case final meta? when meta.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(meta, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                    ?item?.belowInfo(),
                  ],
                ),
              ),
              if (trailing case final trailing?) ...[const SizedBox(width: Gap.m), trailing],
            ],
          ),
        ),
      ),
    );
  }
}

/// 「周二 第 7–8 节」，几次课之间用列举的标点。没有排课是空的。
String slotsText(L10n l10n, List<CourseSlot> slots) =>
    {for (final s in slots) _slot(l10n, s)}.join(l10n.timetableWeeksSeparator);

/// 每次课一行，带教室。
String slotsWithRooms(L10n l10n, List<CourseSlot> slots) => [
      for (final s in slots) s.room.isEmpty ? _slot(l10n, s) : l10n.courseSlotRoom(_slot(l10n, s), s.room),
    ].join('\n');

String _slot(L10n l10n, CourseSlot s) => l10n.courseSlot(
    weekdayName(l10n, s.weekday), s.from == s.to ? l10n.agendaPeriods('${s.from}') : l10n.timetablePeriods(s.from, s.to));
