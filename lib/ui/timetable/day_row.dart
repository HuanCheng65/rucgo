import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../agenda/agenda.dart';
import '../../agenda/repeat.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/points.dart';
import '../../plugins/ui.dart';
import '../agenda/agenda_format.dart';
import '../agenda/event_wrap.dart';
import '../agenda/todo_row.dart';
import '../format.dart';
import 'schedule_plan.dart';

/// 日期列的宽，也是一天最矮的高：有没有安排，日期都是同一个写法、排在同一处。
/// 与每一行离屏幕左右的边一起，栏头与每一天照同一组数排，才对得齐。
const dayColumn = 44.0;
const _rowInset = EdgeInsets.fromLTRB(Gap.xs, Gap.xs, Gap.xs + 2, Gap.xs);
const _rowMargin = Gap.xs + 2;

/// 过去的内容淡到几成。
const _pastOpacity = 0.55;

/// 三栏的栏头：上午、下午、晚上。
class DayPartHeads extends StatelessWidget {
  const DayPartHeads({super.key});

  static double heightOf(BuildContext context) => MediaQuery.textScalerOf(context).scale(12) * 1.3 + Gap.s + 2;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final style = context.type.rowMeta.copyWith(fontSize: 12);
    return SizedBox(
      height: heightOf(context),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          _rowMargin + _rowInset.left + dayColumn + Gap.xs, 0, _rowMargin + _rowInset.right, 0),
        child: Row(
          spacing: Gap.xs,
          children: [
            for (final part in DayPart.values)
              Expanded(child: Text(part.label(l10n), maxLines: 1, overflow: TextOverflow.ellipsis, style: style)),
          ],
        ),
      ),
    );
  }
}

/// 一天。收着时是上午、下午、晚上三栏，一件一块，课名与教室写全；点日期在原地展开成当天的
/// 清单，写起止、教师与空出来的时间。
class DayRow extends StatelessWidget {
  const DayRow({
    super.key,
    required this.day,
    required this.plan,
    required this.now,
    required this.open,
    required this.onToggle,
    this.adding,
    required this.onPick,
    required this.onAdd,
    this.notice,
  });

  final DateTime day;
  final SchedulePlan plan;
  final DateTime now;

  /// 展开到几成，0 是三栏，1 是清单。
  final Animation<double> open;
  final VoidCallback onToggle;

  /// 点过哪一栏的空处，那里摆着加号。
  final DayPart? adding;

  /// 点了哪一栏的空处。已经摆着加号时是收掉它（null）。
  final void Function(DayPart? part) onPick;

  /// 添加日程，时间已经定好。null 是不能添加（对不上日期的课表）。
  final void Function(DateTime from, DateTime to)? onAdd;

  /// 哪里没取到的说明，写在这一天的最上面。
  final Widget? notice;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final today = plan.dated && day == dateOf(now);
    final notes = plan.notesOn(day);
    final allDay = plan.allDayOn(day);
    // 各建一次，变的过程中每一帧只换高度与深浅。
    Widget? parts, detail;
    return Container(
      margin: const EdgeInsets.fromLTRB(_rowMargin, 0, _rowMargin, 2),
      padding: _rowInset,
      decoration: today ? ShapeDecoration(color: c.surface.withValues(alpha: 0.5), shape: rucShape(Radii.control)) : null,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Gap.xs,
        children: [
          AnimatedBuilder(
            animation: open,
            builder: (context, _) => _DateCell(
              day: day,
              dated: plan.dated,
              today: today,
              quiet: plan.freeOn(day) || (plan.dated && day.isBefore(dateOf(now))),
              expanded: open.value > 0.5,
              onTap: onToggle,
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ?notice,
                for (final note in notes) _Note(note),
                for (final e in allDay) _AllDay(event: e, plan: plan, past: _past(e)),
                AnimatedBuilder(
                  animation: open,
                  builder: (context, _) {
                    final t = open.value;
                    return _Morph(
                      t: t,
                      from: t >= 1 ? null : Opacity(opacity: (1 - t * 2.5).clamp(0, 1), child: parts ??= _parts(context)),
                      to: t <= 0
                          ? null
                          : Opacity(opacity: const Interval(0.3, 1).transform(t.clamp(0, 1)), child: detail ??= _detail(context)),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool _past(AgendaEvent e) => plan.dated && !e.end.isAfter(now);

  Widget _parts(BuildContext context) {
    final timed = plan.timedOn(day);
    final todos = plan.todosOn(day);
    DayPart partOf(AgendaTodo t) => switch (t.due!.at) {
      final at? => DayPart.of(at.hour * 60 + at.minute),
      // 只说了哪天的，到那天结束。
      null => DayPart.evening,
    };
    return Builder(
      builder: (context) {
        // 空处不分格子各接各的：一栏里有东西、别的栏更高时，下面空着的那段也算这一栏的。
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: onAdd == null
              ? null
              : (d) => onPick(
                  adding != null ? null : DayPart.values[(d.localPosition.dx / context.size!.width * 3).floor().clamp(0, 2)]),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: dayColumn),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: Gap.xs,
              children: [
                for (final part in DayPart.values)
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 3,
                          children: [
                            for (final e in timed)
                              if (DayPart.of(minuteOn(day, e.start)) == part) _EventCell(event: e, day: day, plan: plan, now: now),
                            for (final t in todos)
                              if (partOf(t) == part) _TodoCell(todo: t, onTap: () => plan.onTodo(t)),
                          ],
                        ),
                        _AddHere(
                          shown: adding == part,
                          gap: timed.any((e) => DayPart.of(minuteOn(day, e.start)) == part) || todos.any((t) => partOf(t) == part)
                              ? 3
                              : 0,
                          onTap: () => _addIn(part),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _addIn(DayPart part) {
    final (from, to) = plan.slotIn(day, part);
    onAdd!(from, to);
  }

  /// 空多久才写出来。
  static const _gap = 75;

  Widget _detail(BuildContext context) {
    final l10n = L10n.of(context);
    final timed = plan.timedOn(day);
    final todos = plan.todosOn(day);
    final rows = <Widget>[];
    DateTime? free;
    for (final e in timed) {
      if (free != null && onAdd != null && e.start.difference(free).inMinutes >= _gap && e.start.isAfter(now)) {
        final from = free, until = e.start;
        final to = from.add(const Duration(minutes: 90));
        rows.add(_Free(
          label: l10n.scheduleFree(_length(l10n, until.difference(from))),
          onTap: () => onAdd!(from, to.isAfter(until) ? until : to),
        ));
      }
      rows.add(_EventLine(event: e, day: day, plan: plan, now: now));
      if (free == null || e.end.isAfter(free)) free = e.end;
    }
    if (timed.isEmpty && todos.isEmpty && plan.allDayOn(day).isEmpty) {
      rows.add(_Free(
        label: l10n.scheduleNothing,
        onTap: onAdd == null || day.isBefore(dateOf(now)) ? null : () => _addIn(DayPart.morning),
      ));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (timed.isNotEmpty) _DayBar(day: day, events: timed, plan: plan, now: now),
        for (final row in rows) Padding(padding: const EdgeInsets.only(bottom: 3), child: row),
        // 勾掉以后这一行从原位收起，下面的跟着收上来。最后一条也是，所以没有时也留着这一层。
        RucMenuFocus(
          child: RucColumnChanges(
            children: [
              for (final todo in todos)
                Padding(
                  key: ValueKey(todo.id),
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Material(
                    type: MaterialType.transparency,
                    shape: _outline(context, Radii.control),
                    clipBehavior: Clip.antiAlias,
                    child: TodoRow(todo: todo),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

String _length(L10n l10n, Duration d) {
  final (h, m) = (d.inMinutes ~/ 60, d.inMinutes % 60);
  return h == 0
      ? l10n.scheduleMinutes(m)
      : m == 0
      ? l10n.scheduleHours(h)
      : l10n.scheduleHoursMinutes(h, m);
}

/// 待办只描边：它没有占着时间。
ShapeBorder _outline(BuildContext context, double radius) => RoundedSuperellipseBorder(
  borderRadius: BorderRadius.circular(radius),
  side: BorderSide(color: context.colors.textTertiary.withValues(alpha: 0.5)),
);

/// 正在进行的，还有多久结束。不知道什么时候结束的不写。
String? _endsIn(L10n l10n, SchedulePlan plan, AgendaEvent e, DateTime now) =>
    plan.dated && e.endKnown && !e.start.isAfter(now) && e.end.isAfter(now)
    // 不足一分钟的按一分钟，不写「0 分钟后结束」。
    ? l10n.scheduleEndsIn(_length(l10n, Duration(minutes: (e.end.difference(now).inSeconds / 60).ceil())))
    : null;

/// 这一块的底色与字色。过去的往页面底色淡，直接算出颜色，不套一层透明度。
({Color surface, Color text}) _look(BuildContext context, PluginItem<Object?> item, SchedulePlan plan, AgendaEvent e, bool past,
    {bool today = false}) {
  final c = context.colors;
  var look = itemLook(c, item, eventLook(c, e, plan.tintOf(e)));
  // 深色下今天那一行的底与卡片底太近，自己的日程会看不出是一块。
  if (today && look.surface == c.surface && Theme.of(context).brightness == Brightness.dark) {
    look = (surface: c.surfaceMuted, text: look.text);
  }
  if (!past) return look;
  Color fade(Color color, Color under) => Color.alphaBlend(color.withValues(alpha: _pastOpacity), under);
  final surface = fade(look.surface, c.background);
  return (surface: surface, text: fade(look.text, surface));
}

class _DateCell extends StatelessWidget {
  const _DateCell({
    required this.day,
    required this.dated,
    required this.today,
    required this.quiet,
    required this.expanded,
    required this.onTap,
  });

  final DateTime day;
  final bool dated;
  final bool today;

  /// 没有安排，或已经过去：日期用浅色。深色的就是还有事的日子。
  final bool quiet;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final ink = today ? c.background : (quiet ? c.textTertiary : c.textPrimary);
    final weekday = Text(
      weekdayName(l10n, day.weekday),
      maxLines: 1,
      style: t.cellMeta.copyWith(color: today ? c.background : (quiet ? c.textTertiary : c.textSecondary)),
    );
    return Semantics(
      button: true,
      expanded: expanded,
      label: dated ? l10n.agendaFullDay(formatDate(l10n, day), weekdayName(l10n, day.weekday)) : weekdayName(l10n, day.weekday),
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: today ? c.textPrimary : Colors.transparent,
        shape: rucShape(Radii.concentric(Radii.control, Gap.xs)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: dayColumn,
            height: dayColumn,
            child: Padding(
              // 字号放大时缩到放得下，不贴边。
              padding: const EdgeInsets.all(3),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 3,
                  children: [
                    weekday,
                    if (dated) Text('${day.day}', style: t.figureS.copyWith(fontSize: 18, color: ink)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 校历备注。照原样写出来，不替课表下判断：哪几节真的停，两处数据都没有写。
class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 3),
    child: DecoratedBox(
      decoration: ShapeDecoration(color: context.colors.surfaceMuted, shape: rucShape(Radii.mark + 2)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.s, vertical: 2),
        child: Text(text, style: context.type.rowMeta.copyWith(fontSize: 12)),
      ),
    ),
  );
}

/// 全天的日程，横跨三栏的一条。
class _AllDay extends StatelessWidget {
  const _AllDay({required this.event, required this.plan, required this.past});

  final AgendaEvent event;
  final SchedulePlan plan;
  final bool past;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 3),
    child: wrapEvent(event, plan.lessonOf(event), onOpen: () => plan.onEvent(event), (item) {
      final t = context.type;
      final look = _look(context, item, plan, event, past);
      final place = item.text('place', event.place ?? '');
      return _Pressable(
        color: look.surface,
        shape: rucShape(Radii.inner),
        onTap: () => plan.onEvent(event),
        padding: const EdgeInsets.symmetric(horizontal: Gap.s, vertical: Gap.xs + 1),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  item.withAfterTitle(
                    ink: look.text,
                    Text.rich(
                      TextSpan(children: [
                        TextSpan(text: item.text('title', event.title)),
                        if (place.isNotEmpty)
                          TextSpan(text: '  $place', style: TextStyle(fontSize: 11, color: look.text.withValues(alpha: 0.78))),
                      ]),
                      style: item.title(_cellTitle(t, look.text)),
                    ),
                  ),
                  item.belowInfo(ink: look.text, small: true),
                ],
              ),
            ),
            item.topRight(ink: look.text, small: true, padding: const EdgeInsets.only(left: Gap.xs)),
          ],
        ),
      );
    }),
  );
}

TextStyle _cellTitle(RucTypography t, Color color) => t.cellTitle.copyWith(fontSize: 13, color: color);

/// 能点的一块，按下去微微缩一点。
class _Pressable extends StatelessWidget {
  const _Pressable({required this.color, required this.shape, required this.onTap, required this.padding, required this.child});

  final Color? color;
  final ShapeBorder shape;
  final VoidCallback? onTap;
  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => RucPressScale(
    scale: 0.97,
    enabled: onTap != null,
    child: Material(
      type: color == null ? MaterialType.transparency : MaterialType.canvas,
      color: color,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
    ),
  );
}

const _cellPadding = EdgeInsets.fromLTRB(6, 5, 6, 6);

/// 三栏里的一块：课名、开始时刻与教室，写全不截断。
class _EventCell extends StatelessWidget {
  const _EventCell({required this.event, required this.day, required this.plan, required this.now});

  final AgendaEvent event;
  final DateTime day;
  final SchedulePlan plan;
  final DateTime now;

  @override
  Widget build(BuildContext context) => wrapEvent(event, plan.lessonOf(event), onOpen: () => plan.onEvent(event), (item) {
    final l10n = L10n.of(context);
    final t = context.type;
    final look = _look(context, item, plan, event, plan.dated && !event.end.isAfter(now), today: plan.dated && day == dateOf(now));
    final lesson = item.data is LessonProps;
    final place = item.text(lesson ? 'room' : 'place', event.place ?? '');
    final soft = t.cellMeta.copyWith(height: 1.25, color: look.text.withValues(alpha: 0.82));
    final ends = _endsIn(l10n, plan, event, now);
    return _Pressable(
      color: look.surface,
      shape: rucShape(Radii.inner),
      onTap: () => plan.onEvent(event),
      padding: _cellPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(item.text(lesson ? 'name' : 'title', event.title), style: item.title(_cellTitle(t, look.text))),
              ),
              item.topRight(ink: look.text, small: true, padding: const EdgeInsets.only(left: 2)),
            ],
          ),
          item.afterTitle(ink: look.text, small: true, padding: const EdgeInsets.only(top: 2)),
          const SizedBox(height: 2),
          Text.rich(
            TextSpan(children: [
              TextSpan(
                text: clockText(event.start.isBefore(day) ? day : event.start),
                style: t.figureS.copyWith(fontSize: 11, height: 1.25, color: soft.color),
              ),
              // 只知道几点开考的，块里要说清楚。
              if (!event.endKnown) TextSpan(text: ' ${l10n.agendaExamStarts}'),
              if (place.isNotEmpty) TextSpan(text: ' $place'),
            ]),
            style: soft,
          ),
          if (ends != null) Text(ends, style: soft.copyWith(color: look.text, fontWeight: FontWeight.w600)),
          item.belowInfo(ink: look.text, small: true, padding: const EdgeInsets.only(top: 2)),
        ],
      ),
    );
  });
}

class _TodoCell extends StatelessWidget {
  const _TodoCell({required this.todo, required this.onTap});

  final AgendaTodo todo;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final at = todo.due?.at;
    return _Pressable(
      color: null,
      shape: _outline(context, Radii.inner),
      onTap: onTap,
      padding: _cellPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 2,
        children: [
          Text(todo.title, style: _cellTitle(t, c.textPrimary)),
          Text(at == null ? l10n.todoDue : l10n.scheduleDueAt(clockText(at)), style: t.cellMeta.copyWith(height: 1.25)),
        ],
      ),
    );
  }
}

/// 点过空处以后摆在那里的加号，再点一下才添加：滚动时误碰不会弹出面板。
///
/// 每天三栏各有一个，绝大多数从来不出现：没出现过的什么都不建。
class _AddHere extends StatefulWidget {
  const _AddHere({required this.shown, required this.gap, required this.onTap});

  final bool shown;

  /// 离上面那一块多远，上面没有东西时是 0。
  final double gap;
  final VoidCallback onTap;

  @override
  State<_AddHere> createState() => _AddHereState();
}

class _AddHereState extends State<_AddHere> with SingleTickerProviderStateMixin {
  AnimationController? _c;
  CurvedAnimation? _t;

  @override
  void initState() {
    super.initState();
    if (widget.shown) _start(1);
  }

  void _start(double value) {
    final c = _c = AnimationController(vsync: this, value: value, duration: Motion.exit)
      ..addStatusListener((status) {
        // 收完把它从树上拿掉。
        if (status == AnimationStatus.dismissed && mounted) setState(() {});
      });
    _t = CurvedAnimation(parent: c, curve: Motion.enterCurve, reverseCurve: Motion.backCurve);
  }

  @override
  void didUpdateWidget(_AddHere old) {
    super.didUpdateWidget(old);
    if (old.shown == widget.shown) return;
    if (_c == null) _start(0);
    widget.shown ? _c!.forward() : _c!.reverse();
  }

  @override
  void dispose() {
    _t?.dispose();
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = _t;
    if (t == null || (!widget.shown && _c!.isDismissed)) return const SizedBox.shrink();
    final c = context.colors;
    // 减少动态效果时只淡入淡出，不长高、不缩放。
    final reduced = Motion.reduced(context);
    return AnimatedBuilder(
      animation: t,
      builder: (context, child) => Align(
        alignment: Alignment.topCenter,
        heightFactor: reduced ? 1 : t.value,
        child: Opacity(
          opacity: t.value,
          child: Transform.scale(scale: reduced ? 1 : 0.94 + 0.06 * t.value, child: child),
        ),
      ),
      child: IgnorePointer(
        ignoring: !widget.shown,
        child: Padding(
          padding: EdgeInsets.only(top: widget.gap),
          child: _button(context, c),
        ),
      ),
    );
  }

  Widget _button(BuildContext context, RucColors c) {
    final onTap = widget.onTap;
    return Semantics(

        button: true,
        label: L10n.of(context).agendaAdd,
        excludeSemantics: true,
        onTap: onTap,
        child: CustomPaint(
          painter: _Dashed(c.textTertiary),
          child: Material(
            type: MaterialType.transparency,
            shape: rucShape(Radii.inner),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox(height: dayColumn, child: Icon(Icons.add_rounded, size: 20, color: c.textSecondary)),
            ),
          ),
        ),
    );
  }
}

class _Dashed extends CustomPainter {
  _Dashed(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = rucShape(Radii.inner).getOuterPath((Offset.zero & size).deflate(0.75));
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = color;
    for (final m in path.computeMetrics()) {
      // 一段实一段空，正好分完一圈，接头处不出半截。
      final step = m.length / (m.length / 7).round();
      for (var at = 0.0; at < m.length - 0.1; at += step) {
        canvas.drawPath(m.extractPath(at, at + step * 0.55), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_Dashed old) => old.color != color;
}

/// 这一天哪些时候被占着，今天标出此刻。
class _DayBar extends StatelessWidget {
  const _DayBar({required this.day, required this.events, required this.plan, required this.now});

  final DateTime day;
  final List<AgendaEvent> events;
  final SchedulePlan plan;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final spans = [for (final e in events) (minuteOn(day, e.start), minuteOn(day, e.end), e)];
    // 平常画 8:00 到 22:00，有更早更晚的就放宽。
    final from = spans.fold(8 * 60, (m, s) => s.$1 < m ? s.$1 : m);
    final to = spans.fold(22 * 60, (m, s) => s.$2 > m ? s.$2 : m);
    double at(int minute) => ((minute - from) / (to - from)).clamp(0.0, 1.0);
    final here = plan.dated && day == dateOf(now) ? now.hour * 60 + now.minute : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, Gap.xs, 2, Gap.s),
      child: SizedBox(
        height: 8,
        child: DecoratedBox(
          decoration: ShapeDecoration(color: c.surfaceMuted, shape: rucShape(Radii.mark)),
          child: ClipPath(
            clipper: ShapeBorderClipper(shape: rucShape(Radii.mark)),
            child: LayoutBuilder(
              builder: (context, box) => Stack(
                children: [
                  for (final (start, end, e) in spans)
                    Positioned(
                      top: 0,
                      bottom: 0,
                      left: at(start) * box.maxWidth,
                      width: ((at(end) - at(start)) * box.maxWidth - 1).clamp(2, double.infinity),
                      child: ColoredBox(
                        color: switch (plan.tintOf(e)) {
                          // 课程的底色太淡，细细一条看不清，往字色加深一点。
                          final tint? when e.kind == EventKind.course => Color.lerp(tint.surface, tint.text, 0.28)!,
                          _ => e.kind == EventKind.exam ? c.textPrimary : c.textTertiary,
                        },
                      ),
                    ),
                  if (here != null && here >= from && here <= to)
                    Positioned(
                      key: const ValueKey('now-line'),
                      top: 0,
                      bottom: 0,
                      left: at(here) * box.maxWidth - 1,
                      width: 2,
                      child: ColoredBox(color: c.brand),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 展开以后的一条：左边起止，右边课名、教室与教师。
class _EventLine extends StatelessWidget {
  const _EventLine({required this.event, required this.day, required this.plan, required this.now});

  final AgendaEvent event;
  final DateTime day;
  final SchedulePlan plan;
  final DateTime now;

  @override
  Widget build(BuildContext context) => wrapEvent(event, plan.lessonOf(event), onOpen: () => plan.onEvent(event), (item) {
    final l10n = L10n.of(context);
    final t = context.type;
    final look = _look(context, item, plan, event, plan.dated && !event.end.isAfter(now), today: plan.dated && day == dateOf(now));
    final soft = look.text.withValues(alpha: 0.8);
    final lesson = item.data is LessonProps;
    String? detail(String label) => event.details.where((d) => d.label == label).firstOrNull?.value;
    final who = lesson ? item.text('teachers', detail('teacher') ?? '') : detail('teacher') ?? '';
    final meta = [
      item.text(lesson ? 'room' : 'place', event.place ?? ''),
      who,
      if (detail('seat') case final seat?) l10n.agendaSeat(seat),
    ].where((s) => s.isNotEmpty).join('，');
    final ends = _endsIn(l10n, plan, event, now);
    return _Pressable(
      color: look.surface,
      shape: rucShape(Radii.control),
      onTap: () => plan.onEvent(event),
      padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: MediaQuery.textScalerOf(context).scale(50),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 跨零点的，第二天从 00:00 写起。
                Text(clockText(event.start.isBefore(day) ? day : event.start),
                    style: t.figureS.copyWith(fontSize: 14, height: 1.5, color: look.text)),
                Text(
                  !event.endKnown
                      ? l10n.agendaExamStarts
                      : event.end.isAfter(addDays(day, 1))
                      ? '24:00'
                      : clockText(event.end),
                  style: event.endKnown
                      ? t.figureS.copyWith(
                          fontSize: 12,
                          height: 1.4,
                          fontWeight: FontWeight.w500,
                          fontVariations: const [FontVariation.weight(500)],
                          color: soft)
                      : t.rowMeta.copyWith(fontSize: 12, color: soft),
                ),
              ],
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                item.withAfterTitle(
                  ink: look.text,
                  Text(
                    item.text(lesson ? 'name' : 'title', event.title),
                    style: item.title(t.rowTitle.copyWith(height: 1.35, color: look.text)),
                  ),
                ),
                if (meta.isNotEmpty) Text(meta, style: t.rowMeta.copyWith(height: 1.4, color: soft)),
                if (ends != null)
                  Text(ends, style: t.rowMeta.copyWith(height: 1.4, color: look.text, fontWeight: FontWeight.w600)),
                item.belowInfo(ink: look.text),
              ],
            ),
          ),
          item.topRight(ink: look.text, padding: const EdgeInsets.only(left: Gap.s)),
        ],
      ),
    );
  });
}

/// 两件事之间空出来的一段，点了就在这段时间添加。
class _Free extends StatelessWidget {
  const _Free({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      type: MaterialType.transparency,
      shape: rucShape(Radii.inner),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.m),
            child: Row(
              children: [
                Expanded(child: Text(label, style: context.type.rowMeta.copyWith(color: c.textTertiary))),
                if (onTap != null) Icon(Icons.add_rounded, size: 18, color: c.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _Side { from, to }

/// 从 [from] 变成 [to]：两块都按各自的样子排好，整块的高度随 [t] 从一个走到另一个，多出来的
/// 裁掉。只给了一个时就是它。
class _Morph extends SlottedMultiChildRenderObjectWidget<_Side, RenderBox> {
  const _Morph({required this.t, this.from, this.to});

  final double t;
  final Widget? from;
  final Widget? to;

  @override
  Iterable<_Side> get slots => _Side.values;

  @override
  Widget? childForSlot(_Side slot) => slot == _Side.from ? from : to;

  @override
  _RenderMorph createRenderObject(BuildContext context) => _RenderMorph()..t = t;

  @override
  void updateRenderObject(BuildContext context, _RenderMorph renderObject) => renderObject.t = t;
}

class _RenderMorph extends RenderBox with SlottedContainerRenderObjectMixin<_Side, RenderBox> {
  double _t = 0;
  set t(double value) {
    if (value == _t) return;
    _t = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final loose = BoxConstraints.tightFor(width: constraints.maxWidth);
    double? measure(_Side side) => switch (childForSlot(side)) {
      final child? => (child..layout(loose, parentUsesSize: true)).size.height,
      null => null,
    };
    final from = measure(_Side.from), to = measure(_Side.to);
    final height = from == null || to == null ? from ?? to ?? 0 : from + (to - from) * _t;
    size = constraints.constrain(Size(constraints.maxWidth, height));
  }

  final _clip = LayerHandle<ClipRectLayer>();

  @override
  void paint(PaintingContext context, Offset offset) {
    void all(PaintingContext context, Offset offset) {
      for (final child in children) {
        context.paintChild(child, offset);
      }
    }

    // 只在变的过程中裁：停下来以后按住的水波与阴影不该被切掉。
    if (children.length < 2) {
      _clip.layer = null;
      all(context, offset);
    } else {
      _clip.layer = context.pushClipRect(needsCompositing, offset, Offset.zero & size, all, oldLayer: _clip.layer);
    }
  }

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    // 变到一半时点得到的是正在出来的那一块。
    final child = _t > 0.5 ? childForSlot(_Side.to) ?? childForSlot(_Side.from) : childForSlot(_Side.from) ?? childForSlot(_Side.to);
    return child?.hitTest(result, position: position) ?? false;
  }
}
