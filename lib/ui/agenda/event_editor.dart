import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agenda/repeat.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../settings/settings_widgets.dart' show RucSwitch;
import 'agenda_actions.dart';
import 'agenda_format.dart';

/// 添加或修改自己的日程。
class EventEditor extends ConsumerStatefulWidget {
  const EventEditor._({this.event, required this.start, required this.end});

  /// 正在改的那条，添加时为 null。
  final AgendaEvent? event;
  final DateTime start;
  final DateTime end;

  /// 在 [day] 添加一条：今天从下一个整点起，别的日子从 9:00 起，一小时。
  static Future<void> add(BuildContext context, DateTime day) {
    final now = DateTime.now();
    final hour = dateOf(day) == dateOf(now) ? (now.hour < 23 ? now.hour + 1 : 23) : 9;
    final start = DateTime(day.year, day.month, day.day, hour);
    return showRucSheet<void>(
      context: context,
      builder: (_) => EventEditor._(start: start, end: start.add(const Duration(hours: 1))),
    );
  }

  static Future<void> edit(BuildContext context, AgendaEvent event) => showRucSheet<void>(
        context: context,
        builder: (_) => EventEditor._(event: event, start: event.start, end: event.end),
      );

  @override
  ConsumerState<EventEditor> createState() => _EventEditorState();
}

class _EventEditorState extends ConsumerState<EventEditor> {
  late final _title = TextEditingController(text: widget.event?.title ?? '');
  late final _place = TextEditingController(text: widget.event?.place ?? '');
  late bool _allDay = widget.event?.allDay ?? false;

  /// 全天时只看日期，[_end] 是最后一天（含）；切回来钟点还在。
  late DateTime _start = _allDay ? widget.start.add(const Duration(hours: 9)) : widget.start;
  late DateTime _end = _allDay ? addDays(widget.end, -1).add(const Duration(hours: 10)) : widget.end;
  bool _saving = false;

  @override
  void dispose() {
    _title.dispose();
    _place.dispose();
    super.dispose();
  }

  bool get _ordered => _allDay ? !dateOf(_end).isBefore(dateOf(_start)) : _end.isAfter(_start);

  /// 改开始时结束跟着走，时长不变。
  void _setStart(DateTime start) => setState(() {
        final length = _end.difference(_start);
        _start = start;
        _end = start.add(length.isNegative ? const Duration(hours: 1) : length);
      });

  Future<void> _pickDay({required bool end}) async {
    final l10n = L10n.of(context);
    final at = end ? _end : _start;
    final today = dateOf(DateTime.now());
    final picked = await showRucDatePicker(
      context,
      initialDate: at,
      firstDate: DateTime(at.isBefore(today) ? at.year - 1 : today.year - 1),
      lastDate: DateTime(today.year + 3, 12, 31),
      confirm: l10n.actionDone,
      dismiss: l10n.actionCancel,
    );
    if (picked == null || !mounted) return;
    final next = DateTime(picked.year, picked.month, picked.day, at.hour, at.minute);
    end ? setState(() => _end = next) : _setStart(next);
  }

  Future<void> _pickTime({required bool end}) async {
    final l10n = L10n.of(context);
    final at = end ? _end : _start;
    final picked = await showRucTimePicker(
      context,
      initialTime: TimeOfDay.fromDateTime(at),
      confirm: l10n.actionDone,
      dismiss: l10n.actionCancel,
    );
    if (picked == null || !mounted) return;
    final next = DateTime(at.year, at.month, at.day, picked.hour, picked.minute);
    end ? setState(() => _end = next) : _setStart(next);
  }

  Future<void> _save() async {
    final l10n = L10n.of(context);
    final event = widget.event;
    final title = _title.text.trim();
    final place = _place.text.trim();
    final start = _allDay ? dateOf(_start) : _start;
    final end = _allDay ? addDays(_end, 1) : _end;
    setState(() => _saving = true);
    final done = await changeAgenda(
      context,
      ref,
      [
        if (event == null)
          AddEvent(SingleEvent(title: title, place: place.isEmpty ? null : place, start: start, end: end, allDay: _allDay))
        else
          UpdateEvent(
            event.id,
            title: title,
            place: place,
            start: start,
            end: end,
            allDay: _allDay,
            scope: event.repeats ? EditScope.one : null,
          ),
      ],
      said: event == null ? l10n.todoAdded : null,
    );
    if (!mounted) return;
    if (done == null) {
      setState(() => _saving = false);
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final now = DateTime.now();

    Widget when(String label, DateTime at, {required bool end}) => ConstrainedBox(
          constraints: const BoxConstraints(minHeight: RucSheetOption.height),
          child: Padding(
            padding: const EdgeInsets.only(left: Gap.l, right: Gap.s),
            child: Row(
              children: [
                Expanded(child: Text(label, style: t.rowTitle)),
                _Value(text: fullDayText(l10n, at, now), onTap: () => _pickDay(end: end)),
                if (!_allDay) _Value(text: clockText(at), onTap: () => _pickTime(end: end)),
              ],
            ),
          ),
        );

    Widget field(TextEditingController controller, String hint, {bool autofocus = false}) => RucTextField.inline(
          controller: controller,
          hint: hint,
          autofocus: autofocus,
          padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.l - 2),
          onChanged: (_) => setState(() {}),
        );

    return RucSheetFrame(
      title: widget.event == null ? l10n.agendaAdd : l10n.agendaEdit,
      action: RucButton(
        label: widget.event == null ? l10n.agendaAddDo : l10n.todoSave,
        primary: true,
        busy: _saving,
        onPressed: _title.text.trim().isEmpty || !_ordered ? null : () => unawaited(_save()),
      ),
      children: [
        RucSheetGroup(children: [
          field(_title, l10n.agendaFieldTitle, autofocus: widget.event == null),
          field(_place, l10n.agendaFieldPlace),
        ]),
        RucSheetGroup(children: [
          // 重复的那种，全天与否是整个系列的事，单改一次改不了。
          if (!(widget.event?.repeats ?? false))
            RucSheetOption(
              label: l10n.agendaAllDay,
              trailing: RucSwitch(value: _allDay, onChanged: (v) => setState(() => _allDay = v)),
              onTap: () => setState(() => _allDay = !_allDay),
            ),
          when(l10n.agendaFieldStart, _start, end: false),
          when(l10n.agendaFieldEnd, _end, end: true),
        ]),
        if (!_ordered)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
            child: Text(l10n.agendaEndBeforeStart, style: t.rowMeta.copyWith(color: c.brand)),
          ),
      ],
    );
  }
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
            child: Center(widthFactor: 1, child: Text(text, style: context.type.body.copyWith(color: context.colors.textPrimary))),
          ),
        ),
      );
}
