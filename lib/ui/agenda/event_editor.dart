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
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import '../../state/form_drafts.dart';
import '../unsaved.dart';
import 'agenda_actions.dart';
import 'agenda_format.dart';
import 'event_when.dart';
import 'repeat_sheet.dart';

/// 填了一半的日程，见 [formDraftsProvider]。
/// [event] 是开始改时的那一条：之后它在别处改过，这份草稿就不能再用，否则一保存把那次修改盖掉。
typedef EventDraft = ({String title, String place, EventWhen when, RepeatChoice repeat, AgendaEvent? event});

/// 添加或修改自己的日程。
class EventEditor extends ConsumerStatefulWidget {
  const EventEditor._({this.event, this.repeat = _once, required this.start, required this.end, this.draft});

  /// 正在改的那条，添加时为 null。
  final AgendaEvent? event;

  /// 打开时的重复规则。
  final RepeatChoice repeat;
  final DateTime start;
  final DateTime end;

  /// 上次填了一半关掉的，接着填。
  final EventDraft? draft;

  /// 不重复。改成重复时默认放假跳过。
  static const RepeatChoice _once = (rule: null, skipHolidays: true);

  /// 在 [day] 添加一条：今天从下一个整点起，别的日子从 9:00 起，一小时。选好了哪一段的用
  /// [from] 到 [to]。上次没存的标题、地点接着用；日子照这次点的，免得记到上次那天去。
  /// [resume]（提示条上的「继续编辑」）连时间一起照上次的。
  static Future<void> add(BuildContext context, DateTime day, {DateTime? from, DateTime? to, bool resume = false}) {
    final now = DateTime.now();
    final hour = dateOf(day) == dateOf(now) ? (now.hour < 23 ? now.hour + 1 : 23) : 9;
    final start = from ?? DateTime(day.year, day.month, day.day, hour);
    final end = to ?? start.add(const Duration(hours: 1));
    return _show(context, null, (draft) {
      final same = draft != null && from == null && dateOf(draft.when.storedStart) == dateOf(day);
      final kept = draft == null || resume || same
          ? draft
          : (
              title: draft.title,
              place: draft.place,
              when: EventWhen.of(start, end, allDay: false),
              repeat: _once,
              event: null,
            );
      return EventEditor._(start: start, end: end, draft: kept);
    });
  }

  static Future<void> edit(BuildContext context, AgendaEvent event) {
    final book = ProviderScope.containerOf(context, listen: false).read(agendaBookProvider).value;
    return _show(
      context,
      event,
      (draft) => EventEditor._(
        event: event,
        repeat: (book == null ? null : eventRepeat(book, event)) ?? _once,
        start: event.start,
        end: event.end,
        draft: draft?.event == null || !_same(draft!.event!, event) ? null : draft,
      ),
    );
  }

  /// 打开面板，关上时填了一半的给一次接着填的机会，见 `ui/unsaved.dart`。
  static Future<void> _show(
      BuildContext context, AgendaEvent? event, EventEditor Function(EventDraft? draft) editor) async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    final drafts = ProviderScope.containerOf(context, listen: false).read(formDraftsProvider);
    final key = _draftKey(event);
    final draft = drafts[key] as EventDraft?;
    await showRucSheet<void>(context: context, builder: (_) => editor(draft));
    if (!drafts.containsKey(key)) return;
    offerKeepEditing(messenger, l10n, () {
      if (!navigator.mounted) return;
      unawaited(event == null
          ? add(navigator.context, DateTime.now(), resume: true)
          : edit(navigator.context, event));
    });
  }

  static bool _same(AgendaEvent a, AgendaEvent b) =>
      a.title == b.title && a.place == b.place && a.start == b.start && a.end == b.end && a.allDay == b.allDay;

  static String _draftKey(AgendaEvent? event) => 'event:${event?.id ?? 'new'}';

  @override
  ConsumerState<EventEditor> createState() => _EventEditorState();
}

class _EventEditorState extends ConsumerState<EventEditor> {
  late final _title = TextEditingController(text: widget.draft?.title ?? widget.event?.title ?? '');
  late final _place = TextEditingController(text: widget.draft?.place ?? widget.event?.place ?? '');
  late EventWhen _when = widget.draft?.when ??
      EventWhen.of(widget.start, widget.end, allDay: widget.event?.allDay ?? false);
  late RepeatChoice _repeat = widget.draft?.repeat ?? widget.repeat;
  late final Map<String, Object> _drafts = ref.read(formDraftsProvider);
  bool _saving = false;

  /// 存好了，关上时不留草稿。
  bool _saved = false;

  /// 上一次没存下来的原因。面板挡着提示条，写在面板里。
  String? _error;

  ByCalendar? get _rule => _repeat.rule as ByCalendar?;
  DateTime get _day => dateOf(_when.storedStart);
  bool get _moved => _day != dateOf(widget.start);

  /// 没保存就关掉：填过的留下，没改动、清空了的不留。只改了时间的新日程不算填过。
  void _keep() {
    final title = _title.text.trim(), place = _place.text.trim();
    final event = widget.event;
    final changed = event == null
        ? title.isNotEmpty || place.isNotEmpty
        : title != event.title ||
            place != (event.place ?? '') ||
            _when.storedStart != widget.start ||
            _when.storedEnd != widget.end ||
            _when.allDay != event.allDay ||
            _repeat != widget.repeat;
    final key = EventEditor._draftKey(event);
    if (_saved || !changed) {
      _drafts.remove(key);
    } else {
      _drafts[key] = (title: _title.text, place: _place.text, when: _when, repeat: _repeat, event: event);
    }
  }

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
    if (changes.isEmpty) {
      _saved = true;
      return Navigator.of(context).pop();
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final done = await changeAgenda(
      context,
      ref,
      changes,
      say: (result) => widget.event == null
          ? l10n.todoAdded
          : result.dropped.isEmpty
              ? l10n.agendaSaved
              : l10n.agendaSavedDropped(result.dropped.length),
      onFailed: (reason) => _error = reason,
    );
    if (!mounted) return;
    if (done == null) {
      setState(() => _saving = false);
    } else {
      _saved = true;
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

    return PopScope(
      // 正在存的时候关掉，存好的那条又会被当成没存的草稿留下。
      canPop: !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _keep();
      },
      child: RucSheetFrame(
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
        RucMaybe(
          child: _when.ordered && !never && _error == null
              ? null
              : Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
                  child: Text(
                    !_when.ordered ? l10n.agendaEndBeforeStart : (never ? l10n.repeatNothing : _error!),
                    style: t.rowMeta.copyWith(color: c.brand),
                  ),
                ),
        ),
      ],
    ));
  }
}
