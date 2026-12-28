import 'dart:async';

import 'package:flutter/material.dart';

import '../../agenda/repeat.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../settings/settings_widgets.dart' show RucSwitch;
import 'agenda_format.dart';

/// 编辑中的起止，不可变。
class EventWhen {
  const EventWhen({required this.start, required this.end, this.allDay = false});

  /// 从存着的起止来：全天的存的是到后一天零点，这里 [end] 是最后一天（含）。
  factory EventWhen.of(DateTime start, DateTime end, {required bool allDay}) => allDay
      ? EventWhen(
          start: start.add(const Duration(hours: 9)), end: addDays(end, -1).add(const Duration(hours: 10)), allDay: true)
      : EventWhen(start: start, end: end);

  /// 全天时只看日期；切回来钟点还在。
  final DateTime start;
  final DateTime end;
  final bool allDay;

  bool get ordered => allDay ? !dateOf(end).isBefore(dateOf(start)) : end.isAfter(start);

  /// 存的写法。
  DateTime get storedStart => allDay ? dateOf(start) : start;
  DateTime get storedEnd => allDay ? addDays(end, 1) : end;

  /// 改开始时结束跟着走，时长不变。
  EventWhen withStart(DateTime at) {
    final length = end.difference(start);
    return EventWhen(start: at, end: at.add(length.isNegative ? const Duration(hours: 1) : length), allDay: allDay);
  }

  EventWhen withEnd(DateTime at) => EventWhen(start: start, end: at, allDay: allDay);
  EventWhen withAllDay(bool value) => EventWhen(start: start, end: end, allDay: value);
}

/// 选一天，钟点照 [at] 的。
Future<DateTime?> pickEventDay(BuildContext context, DateTime at) async {
  final l10n = L10n.of(context);
  final today = dateOf(DateTime.now());
  final picked = await showRucDatePicker(
    context,
    initialDate: at,
    firstDate: DateTime(at.isBefore(today) ? at.year - 1 : today.year - 1),
    lastDate: DateTime(today.year + 3, 12, 31),
    confirm: l10n.actionDone,
    dismiss: l10n.actionCancel,
  );
  return picked == null ? null : DateTime(picked.year, picked.month, picked.day, at.hour, at.minute);
}

/// 「全天」「开始」「结束」三行，放在一个 [RucSheetGroup] 里。[allDayLocked] 时不能改全天。
List<Widget> eventWhenRows(
  BuildContext context,
  EventWhen when,
  ValueChanged<EventWhen> onChanged, {
  bool allDayLocked = false,
}) {
  final l10n = L10n.of(context);
  final t = context.type;
  final now = DateTime.now();

  Future<void> pick(DateTime at, EventWhen Function(DateTime) change, {required bool time}) async {
    final DateTime? next;
    if (time) {
      final picked = await showRucTimePicker(
        context,
        initialTime: TimeOfDay.fromDateTime(at),
        confirm: l10n.actionDone,
        dismiss: l10n.actionCancel,
      );
      next = picked == null ? null : DateTime(at.year, at.month, at.day, picked.hour, picked.minute);
    } else {
      next = await pickEventDay(context, at);
    }
    if (next != null && context.mounted) onChanged(change(next));
  }

  Widget row(String label, DateTime at, EventWhen Function(DateTime) change) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: RucSheetOption.height),
        child: Padding(
          padding: const EdgeInsets.only(left: Gap.l, right: Gap.s),
          child: Row(
            children: [
              Expanded(child: Text(label, style: t.rowTitle)),
              _Value(text: fullDayText(l10n, at, now), onTap: () => unawaited(pick(at, change, time: false))),
              // 改成全天：钟点往行尾收掉，日期跟着靠过去。
              TweenAnimationBuilder<double>(
                tween: Tween(end: when.allDay ? 0 : 1),
                duration: Motion.of(context, Motion.enter),
                curve: Motion.enterCurve,
                builder: (context, t, clock) => t == 0
                    ? const SizedBox.shrink()
                    : ClipRect(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          widthFactor: t,
                          child: Opacity(opacity: t, child: clock),
                        ),
                      ),
                child: IgnorePointer(
                  ignoring: when.allDay,
                  child: _Value(text: clockText(at), onTap: () => unawaited(pick(at, change, time: true))),
                ),
              ),
            ],
          ),
        ),
      );

  return [
    if (!allDayLocked)
      RucSheetOption(
        label: l10n.agendaAllDay,
        trailing: RucSwitch(value: when.allDay, onChanged: (v) => onChanged(when.withAllDay(v))),
        onTap: () => onChanged(when.withAllDay(!when.allDay)),
      ),
    row(l10n.agendaFieldStart, when.start, when.withStart),
    row(l10n.agendaFieldEnd, when.end, when.withEnd),
  ];
}

class _Value extends StatelessWidget {
  const _Value({required this.text, required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        customBorder: rucShape(Radii.inner),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.s),
            child: Center(
              widthFactor: 1,
              child: RucSwitcher(
                resize: true,
                alignment: AlignmentDirectional.centerEnd.resolve(Directionality.of(context)),
                child: Text(
                  text,
                  key: ValueKey(text),
                  style: context.type.body.copyWith(color: context.colors.textPrimary),
                ),
              ),
            ),
          ),
        ),
      );
}
