import 'package:flutter/material.dart';

import '../../agenda/agenda.dart';
import '../../agenda/repeat.dart';
import '../../plugins/details.dart';
import '../../plugins/points.dart';
import '../../plugins/ui.dart';
import '../../design/menu.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'agenda_format.dart';
import 'todo_row.dart';

/// 按天看时，星期条下面的那一段：当天的日程一条一块，此刻一条线，最后是当天截止的待办。
class DayAgenda extends StatelessWidget {
  const DayAgenda({
    super.key,
    required this.day,
    required this.now,
    required this.events,
    required this.todos,
    required this.tintOf,
    required this.lessonOf,
    required this.onEvent,
  });

  final DateTime day;
  final DateTime now;

  /// 按开始时刻排好，全天的在前。
  final List<AgendaEvent> events;
  final List<AgendaTodo> todos;
  final CourseTint? Function(AgendaEvent) tintOf;

  /// 是一节课时交给插件的样子，别的日程为 null。
  final LessonProps? Function(AgendaEvent) lessonOf;
  final void Function(AgendaEvent) onEvent;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final timed = [for (final e in events) if (!e.allDay) e];
    // 线画在第一条还没结束的上面；都结束了画在最后。没有带时刻的就不画。
    final nowAt = dateOf(now) != day || timed.isEmpty
        ? null
        : timed.indexWhere((e) => e.end.isAfter(now));
    final line = _NowLine(now: now);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (events.isEmpty)
          Container(
            padding: const EdgeInsets.all(Gap.xl + 2),
            decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
            child: Text(l10n.agendaEmptyDay, style: t.heading),
          ),
        for (final e in events)
          if (e.allDay) _block(e),
        for (final (i, e) in timed.indexed) ...[
          if (nowAt == i) line,
          _block(e),
        ],
        if (nowAt == -1) line,
        if (todos.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.m, Gap.xs, Gap.s),
            child: Text(l10n.todosTitle, style: t.label),
          ),
          Material(
            color: c.surface,
            shape: rucShape(Radii.card),
            clipBehavior: Clip.antiAlias,
            child: RucMenuFocus(
              child: Column(
                children: [for (final todo in todos) TodoRow(key: ValueKey(todo.id), todo: todo)],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _block(AgendaEvent e) => Padding(
        padding: const EdgeInsets.only(bottom: Gap.m - 2),
        child: Opacity(
          opacity: e.end.isAfter(now) ? 1 : 0.5,
          child: wrapEvent(
            e,
            lessonOf(e),
            onOpen: () => onEvent(e),
            (item) => _EventBlock(item: item, event: e, day: day, tint: tintOf(e), onTap: () => onEvent(e)),
          ),
        ),
      );
}

/// 日程里的一条让插件包一层。[lesson] 是一节课时交给插件的样子；别的日程、对不上节次的课为 null，照日程交。
/// [block] 是周网格上的一块，否则是按天看的一条。
/// 两种用同一套空位的名字，[build] 不用分。
Widget wrapEvent(
  AgendaEvent event,
  LessonProps? lesson,
  Widget Function(PluginItem<Object?> item) build, {
  required VoidCallback onOpen,
  bool block = false,
}) => lesson == null
    ? PluginWrap.item(
        point: block ? agendaBlock : agendaEvent,
        slots: eventSlots,
        data: event,
        onOpen: onOpen,
        builder: (_, item) => build(item),
      )
    : PluginWrap.item(
        point: block ? timetableBlock : timetableLesson,
        slots: lessonSlots,
        data: lesson,
        onOpen: onOpen,
        builder: (_, item) => build(item),
      );

/// 应用给这门课换了颜色就用换的，否则是 [look]。
({Color surface, Color text}) itemLook(RucColors c, PluginItem<Object?> item, ({Color surface, Color text}) look) =>
    switch (item.course) {
      final i? => (surface: c.courses[i % c.courses.length].surface, text: c.courses[i % c.courses.length].text),
      null => look,
    };

class _EventBlock extends StatelessWidget {
  const _EventBlock({required this.item, required this.event, required this.day, required this.tint, required this.onTap});

  final PluginItem<Object?> item;
  final AgendaEvent event;
  final DateTime day;
  final CourseTint? tint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final look = itemLook(context.colors, item, eventLook(context.colors, event, tint));
    final lesson = item.data is LessonProps;
    final soft = look.text.withValues(alpha: 0.78);
    String? detail(String label) => event.details.where((d) => d.label == label).firstOrNull?.value;
    final meta = [
      if (item.text(lesson ? 'room' : 'place', event.place ?? '') case final place when place.isNotEmpty) place,
      if (detail('periods') case final p?) l10n.agendaPeriods(p),
      if (lesson ? item.text('teachers', detail('teacher') ?? '') : detail('teacher') case final who? when who.isNotEmpty) who,
      if (detail('seat') case final seat?) l10n.agendaSeat(seat),
    ].join(' · ');
    // 跨零点的，第二天从 00:00 写起。
    final start = event.start.isBefore(day) ? day : event.start;
    final ends = !event.end.isAfter(addDays(day, 1));

    return Material(
      color: look.surface,
      shape: rucShape(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: Gap.xl, vertical: event.allDay ? Gap.l : Gap.xl),
          child: Row(
            crossAxisAlignment: event.allDay ? CrossAxisAlignment.center : CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 58,
                child: event.allDay
                    ? Text(l10n.agendaAllDay, style: t.label.copyWith(color: soft))
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(clockText(start), style: t.figureM.copyWith(color: look.text)),
                          const SizedBox(height: Gap.s),
                          Text(ends ? clockText(event.end) : '24:00', style: t.figureS.copyWith(color: soft)),
                        ],
                      ),
              ),
              const SizedBox(width: Gap.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    item.withAfterTitle(
                      context,
                      ink: look.text,
                      Text(
                        item.text(lesson ? 'name' : 'title', event.title),
                        style: item.title((event.allDay ? t.rowTitle : t.heading).copyWith(color: look.text)),
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: Gap.xs),
                      Text(meta, style: t.rowMeta.copyWith(color: soft)),
                    ],
                    item.belowInfo(ink: look.text),
                  ],
                ),
              ),
              item.topRight(ink: look.text, padding: const EdgeInsets.only(left: Gap.s)),
            ],
          ),
        ),
      ),
    );
  }
}

class _NowLine extends StatelessWidget {
  const _NowLine({required this.now});

  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.m - 2),
      child: Row(
        children: [
          Text(clockText(now), style: context.type.figureS.copyWith(fontSize: 12, color: c.brand)),
          const SizedBox(width: Gap.s),
          Expanded(
            child: Container(height: 2, decoration: ShapeDecoration(color: c.brand, shape: const StadiumBorder())),
          ),
        ],
      ),
    );
  }
}
