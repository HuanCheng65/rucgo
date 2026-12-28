import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agenda/repeat.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/agenda.dart';
import '../format.dart';
import '../settings/settings_widgets.dart' show RucSwitch;
import 'agenda_format.dart';

/// 选好的重复规则。[rule] 为 null 是不重复；日程只有按日期的一种，待办多两种。
typedef RepeatChoice = ({TodoRepeat? rule, bool skipHolidays});

/// [event] 这一次照什么规则重复。不重复的为 null。
RepeatChoice? eventRepeat(AgendaBook book, AgendaEvent event) {
  final series = book.eventOf(event.id)?.series;
  final original = event.original;
  if (series == null || original == null || !series.scheduled(original)) return null;
  final segment = series.segmentOf(original);
  return (rule: ByCalendar(segment.repeat, until: series.until), skipHolidays: segment.skipHolidays);
}

/// 改日程的重复规则，[day] 是它在哪天。关掉不改返回 null。
Future<RepeatChoice?> showEventRepeat(BuildContext context, {required RepeatChoice now, required DateTime day}) =>
    showRucSheet<RepeatChoice>(context: context, builder: (_) => _RepeatSheet(now: now, day: day, event: true));

/// 改待办的重复规则，[day] 是截止在哪天。[before] 是关联的课，有它才能选「每次课前」。
Future<RepeatChoice?> showTodoRepeat(BuildContext context,
        {required TodoRepeat? now, required DateTime day, AgendaLink? before}) =>
    showRucSheet<RepeatChoice>(
      context: context,
      builder: (_) => _RepeatSheet(now: (rule: now, skipHolidays: false), day: day, before: before, event: false),
    );

/// 改或删重复日程时选哪几次。关掉返回 null。[day] 是这一次在哪天。
Future<EditScope?> showScopeSheet(
  BuildContext context, {
  required String title,
  required DateTime day,
  List<EditScope> scopes = EditScope.values,
}) =>
    showRucSheet<EditScope>(
      context: context,
      builder: (sheet) {
        final l10n = L10n.of(sheet);
        return RucSheetFrame(
          title: title,
          children: [
            RucSheetGroup(children: [
              for (final scope in scopes)
                RucSheetOption(
                  label: switch (scope) {
                    EditScope.one => l10n.repeatOnlyThis,
                    EditScope.following => l10n.repeatFollowing,
                    EditScope.all => l10n.repeatAll,
                  },
                  value: scope == EditScope.one ? formatDate(l10n, day, now: DateTime.now()) : null,
                  onTap: () => Navigator.of(sheet).pop(scope),
                ),
            ]),
          ],
        );
      },
    );

class _RepeatSheet extends ConsumerStatefulWidget {
  const _RepeatSheet({required this.now, required this.day, required this.event, this.before});

  final RepeatChoice now;
  final DateTime day;
  final bool event;
  final AgendaLink? before;

  @override
  ConsumerState<_RepeatSheet> createState() => _RepeatSheetState();
}

class _RepeatSheetState extends ConsumerState<_RepeatSheet> {
  late TodoRepeat? _rule = widget.now.rule;
  late bool _skipHolidays = widget.now.skipHolidays;

  static const _gaps = [1, 3, 7, 14, 30];

  /// 这个学期，[_RepeatSheet.day] 已经过了学期末的不算。
  AgendaTerm? _term() {
    final term = ref.watch(agendaTermProvider);
    return term == null || widget.day.isAfter(term.lastDay) ? null : term;
  }

  void _set(TodoRepeat? rule) => setState(() => _rule = rule);

  /// 换成按 [repeat] 重复，结束的日期照旧；原来不是按日期的，默认到学期末。
  void _byCalendar(Repeat repeat, AgendaTerm? term) => _set(ByCalendar(
        repeat,
        until: switch (_rule) { ByCalendar(:final until) => until, _ => term?.lastDay },
      ));

  void _until(DateTime? until) => _set(ByCalendar((_rule! as ByCalendar).repeat, until: until));

  Future<void> _pickUntil(DateTime? until) async {
    final l10n = L10n.of(context);
    final first = widget.day;
    final picked = await showRucDatePicker(
      context,
      initialDate: until == null || until.isBefore(first) ? first : until,
      firstDate: first,
      lastDate: DateTime(first.year + 3, 12, 31),
      confirm: l10n.actionDone,
      dismiss: l10n.actionCancel,
    );
    if (picked != null && mounted) _until(dateOf(picked));
  }

  void _flip(WeeklyRepeat rule, int weekday) {
    final next = {...rule.weekdays};
    if (!next.remove(weekday)) next.add(weekday);
    // 至少留一天。
    if (next.isEmpty) return;
    unawaited(HapticFeedback.selectionClick());
    final term = ref.read(agendaTermProvider);
    _byCalendar(WeeklyRepeat(start: rule.start, weekdays: next, every: rule.every), term);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final term = _term();
    final day = widget.day;
    final rule = _rule;
    final calendar = rule is ByCalendar ? rule : null;
    final repeat = calendar?.repeat;
    final weekly = repeat is WeeklyRepeat ? repeat : null;
    final before = widget.before;
    final nothing =
        calendar != null && calendar.repeat.from(day).firstHit(day, until: calendar.until) == null;

    return RucSheetFrame(
      title: l10n.repeatTitle,
      action: RucButton(
        label: l10n.actionDone,
        primary: true,
        onPressed: nothing
            ? null
            : () => Navigator.of(context).pop((rule: rule, skipHolidays: _skipHolidays)),
      ),
      children: [
        RucSheetGroup(children: [
          RucSheetOption(label: l10n.repeatNone, selected: rule == null, onTap: () => _set(null)),
          if (before != null)
            RucSheetOption(
              label: before.to.startsWith(courseId('')) ? l10n.repeatEachClass : l10n.repeatEachTime,
              value: before.title,
              selected: rule is BeforeEach,
              onTap: () => _set(BeforeEach(before.to)),
            ),
          RucSheetOption(
            label: l10n.repeatDaily,
            value: repeat is DailyRepeat && repeat.every > 1 ? l10n.repeatEveryDays(repeat.every) : null,
            selected: repeat is DailyRepeat,
            onTap: () => repeat is DailyRepeat ? null : _byCalendar(DailyRepeat(start: day), term),
          ),
          _Unfold(
            open: weekly != null,
            top: RucSheetOption(
              label: l10n.repeatWeekly,
              selected: weekly != null || repeat is TermWeeksRepeat,
              onTap: () =>
                  weekly != null ? null : _byCalendar(WeeklyRepeat(start: day, weekdays: {day.weekday}), term),
            ),
            child: _Weekdays(
              chosen: weekly?.weekdays ?? {day.weekday},
              onTap: (d) => weekly == null ? null : _flip(weekly, d),
            ),
          ),
          RucSheetOption(
            label: l10n.repeatMonthly,
            value: repeat is MonthlyRepeat ? l10n.repeatMonthDay(repeat.day) : null,
            selected: repeat is MonthlyRepeat,
            onTap: () => repeat is MonthlyRepeat ? null : _byCalendar(MonthlyRepeat(start: day, day: day.day), term),
          ),
          if (!widget.event)
            _Unfold(
              open: rule is AfterDone,
              top: RucSheetOption(
                label: l10n.repeatAfterDone,
                selected: rule is AfterDone,
                onTap: () => rule is AfterDone ? null : _set(const AfterDone(7)),
              ),
              child: _Choice(
                label: l10n.repeatGap,
                value: l10n.repeatDays(rule is AfterDone ? rule.days : 7),
                options: [
                  for (final n in {..._gaps, if (rule is AfterDone) rule.days}.toList()..sort())
                    (l10n.repeatDays(n), rule is AfterDone && rule.days == n, () => _set(AfterDone(n))),
                ],
              ),
            ),
        ]),
        RucMaybe(
          child: calendar == null
              ? null
              : RucSheetGroup(children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 只有每周的才有周次：连同它下面的线一起展开、收起。
                      RucMaybe(
                        child: weekly == null || (term == null && weekly.every <= 1)
                            ? null
                            : Column(
                                children: [
                                  _Choice(
                                    label: l10n.repeatWeeks,
                                    value: weeksText(l10n, weekly, term) ?? l10n.repeatWeekly,
                                    options: _weeks(l10n, weekly, term),
                                  ),
                                  const Divider(),
                                ],
                              ),
                      ),
                      _Choice(
                        label: l10n.repeatEnd,
                        value: switch (calendar.until) {
                          null => l10n.repeatEndNever,
                          final until when until == term?.lastDay => l10n.repeatEndTerm,
                          final until => formatDate(l10n, until, now: DateTime.now()),
                        },
                        options: [
                          if (term != null)
                            (l10n.repeatEndTerm, calendar.until == term.lastDay, () => _until(term.lastDay)),
                          (l10n.repeatEndNever, calendar.until == null, () => _until(null)),
                          (
                            l10n.repeatEndOn,
                            calendar.until != null && calendar.until != term?.lastDay,
                            () => unawaited(_pickUntil(calendar.until)),
                          ),
                        ],
                      ),
                    ],
                  ),
                  if (widget.event)
                    RucSheetOption(
                      label: l10n.repeatSkipHolidays,
                      trailing: RucSwitch(
                          value: _skipHolidays, onChanged: (v) => setState(() => _skipHolidays = v)),
                      onTap: () => setState(() => _skipHolidays = !_skipHolidays),
                    ),
                ]),
        ),
        RucExpand(
          open: nothing,
          builder: (_) => Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
            child: Text(l10n.repeatNothing, style: t.rowMeta.copyWith(color: c.brand)),
          ),
        ),
      ],
    );
  }

  /// 「周次」可选的几项。隔两周以上的只有 Remi 会设，照原样留一项。
  List<(String, bool, VoidCallback)> _weeks(L10n l10n, WeeklyRepeat rule, AgendaTerm? term) {
    (String, bool, VoidCallback) option(String label, bool on, int every, DateTime start) =>
        (label, on, () => _byCalendar(WeeklyRepeat(start: start, weekdays: rule.weekdays, every: every), term));
    final monday = mondayOf(widget.day);
    return [
      option(l10n.repeatWeekly, rule.every == 1, 1, widget.day),
      if (term != null)
        for (final odd in [true, false])
          option(
            odd ? l10n.repeatOddWeeks : l10n.repeatEvenWeeks,
            rule.every == 2 && isOddWeek(rule.start, term) == odd,
            2,
            isOddWeek(monday, term) == odd ? widget.day : addDays(monday, 7),
          ),
      if (rule.every > 2 || (rule.every == 2 && term == null))
        option(l10n.repeatEveryWeeks(rule.every), true, rule.every, rule.start),
    ];
  }
}

/// 选中以后在下面展开的一项。
class _Unfold extends StatelessWidget {
  const _Unfold({required this.open, required this.top, required this.child});

  final bool open;
  final Widget top;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          top,
          // 换成别的以后，收起的途中还是选着时的样子。
          RucMaybe(child: open ? child : null),
        ],
      );
}

/// 一行取值，点开菜单选。菜单从行尾的取值处展开，点整行都行。
class _Choice extends StatefulWidget {
  const _Choice({required this.label, required this.value, required this.options});

  final String label;
  final String value;
  final List<(String, bool, VoidCallback)> options;

  @override
  State<_Choice> createState() => _ChoiceState();
}

class _ChoiceState extends State<_Choice> {
  VoidCallback? _toggle;

  @override
  Widget build(BuildContext context) => RucSheetOption(
        label: widget.label,
        onTap: () => _toggle?.call(),
        trailing: RucMenu(
          semanticLabel: widget.label,
          groups: [
            [for (final (label, on, pick) in widget.options) RucMenuItem(label: label, selected: on, onTap: pick)],
          ],
          triggerBuilder: (context, toggle) {
            _toggle = toggle;
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                RucSwitcher(
                  resize: true,
                  alignment: AlignmentDirectional.centerEnd.resolve(Directionality.of(context)),
                  child: Text(widget.value, key: ValueKey(widget.value), style: context.type.body),
                ),
                const SizedBox(width: Gap.xs),
                Icon(Icons.unfold_more_rounded, size: 20, color: context.colors.textTertiary),
              ],
            );
          },
        ),
      );
}

/// 周一到周日七个圆，点一下选上或去掉。
class _Weekdays extends StatelessWidget {
  const _Weekdays({required this.chosen, required this.onTap});

  final Set<int> chosen;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final letters = l10n.repeatWeekdayLetters.split('');
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.s),
      child: Row(
        children: [
          for (var d = 1; d <= 7; d++)
            Expanded(
              child: Semantics(
                button: true,
                selected: chosen.contains(d),
                label: weekdayName(l10n, d),
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onTap(d),
                  child: SizedBox(
                    height: 48,
                    child: Center(
                      child: RucPressScale(
                        scale: 0.94,
                        child: AnimatedContainer(
                        duration: Motion.press,
                        curve: Motion.pressCurve,
                        width: 36,
                        height: 36,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: chosen.contains(d) ? c.textPrimary : c.surface,
                        ),
                        // 字色跟着底一起变。
                        child: AnimatedDefaultTextStyle(
                          duration: Motion.press,
                          curve: Motion.pressCurve,
                          style: context.type.rowTitle.copyWith(
                            fontSize: 14,
                            color: chosen.contains(d) ? c.surface : c.textPrimary,
                          ),
                          child: Text(letters[d - 1], textScaler: TextScaler.noScaling),
                        ),
                      ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
