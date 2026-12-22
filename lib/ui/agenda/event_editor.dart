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
import 'agenda_actions.dart';
import 'event_when.dart';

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
  late EventWhen _when =
      EventWhen.of(widget.start, widget.end, allDay: widget.event?.allDay ?? false);
  bool _saving = false;

  @override
  void dispose() {
    _title.dispose();
    _place.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l10n = L10n.of(context);
    final event = widget.event;
    final title = _title.text.trim();
    final place = _place.text.trim();
    final start = _when.storedStart;
    final end = _when.storedEnd;
    setState(() => _saving = true);
    final done = await changeAgenda(
      context,
      ref,
      [
        if (event == null)
          AddEvent(SingleEvent(title: title, place: place.isEmpty ? null : place, start: start, end: end, allDay: _when.allDay))
        else
          UpdateEvent(
            event.id,
            title: title,
            place: place,
            start: start,
            end: end,
            allDay: _when.allDay,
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
        onPressed: _title.text.trim().isEmpty || !_when.ordered ? null : () => unawaited(_save()),
      ),
      children: [
        RucSheetGroup(children: [
          field(_title, l10n.agendaFieldTitle, autofocus: widget.event == null),
          field(_place, l10n.agendaFieldPlace),
        ]),
        RucSheetGroup(
          children: eventWhenRows(
            context,
            _when,
            (next) => setState(() => _when = next),
            // 重复的那种，全天与否是整个系列的事，单改一次改不了。
            allDayLocked: widget.event?.repeats ?? false,
          ),
        ),
        if (!_when.ordered)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
            child: Text(l10n.agendaEndBeforeStart, style: t.rowMeta.copyWith(color: c.brand)),
          ),
      ],
    );
  }
}
