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
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import 'agenda_actions.dart';
import 'agenda_format.dart';
import 'event_when.dart';
import 'repeat_sheet.dart';

/// 添加或修改自己的日程。
class EventEditor extends ConsumerStatefulWidget {
  const EventEditor._({this.event, this.repeat = _once, required this.start, required this.end});

  /// 正在改的那条，添加时为 null。
  final AgendaEvent? event;

  /// 打开时的重复规则。
  final RepeatChoice repeat;
  final DateTime start;
  final DateTime end;

  /// 不重复。改成重复时默认放假跳过。
  static const RepeatChoice _once = (rule: null, skipHolidays: true);

  /// 在 [day] 添加一条：今天从下一个整点起，别的日子从 9:00 起，一小时。选好了哪一段的用
  /// [from] 到 [to]。
  static Future<void> add(BuildContext context, DateTime day, {DateTime? from, DateTime? to}) {
    final now = DateTime.now();
    final hour = dateOf(day) == dateOf(now) ? (now.hour < 23 ? now.hour + 1 : 23) : 9;
    final start = from ?? DateTime(day.year, day.month, day.day, hour);
    return showRucSheet<void>(
      context: context,
      builder: (_) => EventEditor._(start: start, end: to ?? start.add(const Duration(hours: 1))),
    );
  }

  static Future<void> edit(BuildContext context, AgendaEvent event) {
    final book = ProviderScope.containerOf(context, listen: false).read(agendaBookProvider).value;
    return showRucSheet<void>(
      context: context,
      builder: (_) => EventEditor._(
        event: event,
        repeat: (book == null ? null : eventRepeat(book, event)) ?? _once,
        start: event.start,
        end: event.end,
      ),
    );
  }

  @override
  ConsumerState<EventEditor> createState() => _EventEditorState();
}

class _EventEditorState extends ConsumerState<EventEditor> {
  late final _title = TextEditingController(text: widget.event?.title ?? '');
  late final _place = TextEditingController(text: widget.event?.place ?? '');
  late EventWhen _when =
      EventWhen.of(widget.start, widget.end, allDay: widget.event?.allDay ?? false);
  late RepeatChoice _repeat = widget.repeat;
  bool _saving = false;

  ByCalendar? get _rule => _repeat.rule as ByCalendar?;
  DateTime get _day => dateOf(_when.storedStart);
  bool get _moved => _day != dateOf(widget.start);

  @override
  void dispose() {
    _title.dispose();
    _place.dispose();
    super.dispose();
  }

  /// 换了日子，每周只有一天的、每月的跟着换。
  void _setWhen(EventWhen next) => setState(() {
        final before = _day;
        _when = next;
        if (_rule case ByCalendar(:final repeat, :final until) when _day != before) {
          _repeat = (rule: ByCalendar(repeat.movedTo(_day), until: until), skipHolidays: _repeat.skipHolidays);
        }
      });

  Future<void> _pickRepeat() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final picked = await showEventRepeat(context, now: _repeat, day: _day);
    if (picked != null && mounted) setState(() => _repeat = picked);
  }

  /// 要做的修改。null 是选「改哪几次」时关掉了，空的是没有改动。
  Future<List<AgendaChange>?> _changes() async {
    final l10n = L10n.of(context);
    final event = widget.event;
    final title = _title.text.trim();
    final place = _place.text.trim();
    final start = _when.storedStart;
    final end = _when.storedEnd;
    final rule = _rule;
    final repeat = rule?.repeat.from(_day);
    if (event == null) {
      return [
        AddEvent(
          SingleEvent(title: title, place: place.isEmpty ? null : place, start: start, end: end, allDay: _when.allDay),
          repeat: repeat,
          until: rule?.until,
          skipHolidays: _repeat.skipHolidays,
        ),
      ];
    }
    final was = widget.repeat.rule as ByCalendar?;
    if (was == null) {
      return [
        UpdateEvent(event.id, title: title, place: place, start: start, end: end, allDay: _when.allDay),
        if (repeat != null)
          RescheduleEvent(event.id, repeat, until: rule!.until, skipHolidays: _repeat.skipHolidays),
      ];
    }

    // 只写改了的：没改的几样，别的几次单独改过的要留着。
    final newTitle = title == event.title ? null : title;
    final newPlace = place == (event.place ?? '') ? null : place;
    final retimed = start != event.start || end != event.end;
    // 跟着日子自动换的不算用户改了规则：可以只挪这一次。
    final followed = _moved ? was.repeat.movedTo(_day) : was.repeat;
    final reruled = repeat == null ||
        !repeat.sameAs(followed, _day) ||
        rule!.until != was.until ||
        _repeat.skipHolidays != widget.repeat.skipHolidays;
    if (newTitle == null && newPlace == null && !retimed && !reruled) return const [];
    final scope = await showScopeSheet(
      context,
      title: l10n.repeatEditTitle,
      day: event.start,
      scopes: [
        if (!reruled) EditScope.one,
        // 一周几天的，挪了日子又没说以后在哪几天，只能是挪这一次。
        if (reruled || !_moved || !followed.sameAs(was.repeat, _day)) ...[EditScope.following, EditScope.all],
      ],
    );
    if (scope == null) return null;
    // 改以后几次的钟点时日子不动，挪日子由换规则来做。
    final shift = scope == EditScope.one ? 0 : daysBetween(start, event.start);
    DateTime at(DateTime t) => DateTime(t.year, t.month, t.day + shift, t.hour, t.minute);
    return [
      if (newTitle != null || newPlace != null || retimed)
        UpdateEvent(event.id, title: newTitle, place: newPlace, start: at(start), end: at(end), scope: scope),
      if (scope != EditScope.one && (reruled || _moved))
        RescheduleEvent(
          event.id,
          repeat,
          until: rule?.until,
          skipHolidays: _repeat.skipHolidays,
          day: _moved ? _day : null,
          scope: scope,
        ),
    ];
  }

  Future<void> _save() async {
    final l10n = L10n.of(context);
    FocusManager.instance.primaryFocus?.unfocus();
    final changes = await _changes();
    if (changes == null || !mounted) return;
    if (changes.isEmpty) return Navigator.of(context).pop();
    setState(() => _saving = true);
    final done = await changeAgenda(
      context,
      ref,
      changes,
      say: (result) => widget.event == null
          ? l10n.todoAdded
          : result.dropped.isEmpty
              ? l10n.agendaSaved
              : l10n.agendaSavedDropped(result.dropped.length),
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
    final never = _rule != null && _rule!.repeat.from(_day).firstHit(_day, until: _rule!.until) == null;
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
        onPressed: _title.text.trim().isEmpty || !_when.ordered || never ? null : () => unawaited(_save()),
      ),
      children: [
        RucSheetGroup(children: [
          field(_title, l10n.agendaFieldTitle, autofocus: widget.event == null),
          field(_place, l10n.agendaFieldPlace),
        ]),
        RucSheetGroup(
          children: [
            ...eventWhenRows(
              context,
              _when,
              _setWhen,
              // 重复的那种，全天与否是整个系列的事，单改一次改不了。
              allDayLocked: widget.event?.repeats ?? false,
            ),
            RucSheetOption(
              label: l10n.repeatTitle,
              value: repeatText(l10n, _rule, term: ref.watch(agendaTermProvider)),
              chevron: true,
              onTap: () => unawaited(_pickRepeat()),
            ),
          ],
        ),
        if (!_when.ordered || never)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
            child: Text(_when.ordered ? l10n.repeatNothing : l10n.agendaEndBeforeStart, style: t.rowMeta.copyWith(color: c.brand)),
          ),
      ],
    );
  }
}
