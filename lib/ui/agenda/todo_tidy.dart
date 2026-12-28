/// 随手写的一句先照原样进待办，再由模型就地整理：缩短标题，补上截止与课程。
///
/// 整理不了（没设模型、断网、超时）就保持原样，不打扰用户。整理好了可以改回原文。
library;

import 'dart:async';
import 'dart:developer' show log;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../agenda/quick_due.dart';
import '../../agent/model_usage.dart';
import '../../design/motion_kit.dart';
import '../../intake/recognize.dart';
import '../../l10n/l10n.dart';
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import '../../state/assistant_config.dart';
import '../../state/portal.dart';
import '../failure.dart';
import '../intake/intake_kind.dart' show IntakeContext;
import 'agenda_actions.dart';
import 'intake_kinds.dart';

/// 整理完的样子。[undo] 退回整理之前，[count] 是整理成了几件。
typedef TodoTidied = ({List<AgendaChange> undo, String title, int count});

/// 正在整理的那几件的编号。
final todoTidyingProvider = NotifierProvider<TodoTidying, Set<String>>(TodoTidying.new, name: 'todoTidying');

class TodoTidying extends Notifier<Set<String>> {
  /// 过了这么久就不等了：隔太久才变样，用户会莫名其妙。
  static const limit = Duration(seconds: 20);

  @override
  Set<String> build() => const {};

  /// 照 [text] 整理 [id] 这一件。[about] 是从哪门课、哪条日程的页面添加的，关联不改。
  ///
  /// 这期间用户改过、完成了、删掉了的不动，返回 null。
  Future<TodoTidied?> tidy(String id, String text, {AgendaLink? about}) async {
    final before = (await ref.read(agendaBookProvider.future)).todoOf(id);
    if (before == null) return null;
    state = {...state, id};
    final stop = Completer<void>();
    final timer = Timer(limit, stop.complete);
    try {
      final changes = await _changes(before, text, about, stop.future);
      final now = (await ref.read(agendaBookProvider.future)).todoOf(id);
      if (now == null || now.doneAt != null || now.series != null || now.title != before.title || !_sameDue(now.due, before.due)) {
        return null;
      }
      if (changes.isEmpty) return (undo: const <AgendaChange>[], title: now.title, count: 1);
      final result = await ref.read(agendaChangeProvider)(changes);
      return (undo: result.undo, title: result.book.todoOf(id)!.title, count: changes.length);
    } finally {
      timer.cancel();
      state = {...state}..remove(id);
    }
  }

  Future<List<AgendaChange>> _changes(
      PersonalTodo before, String text, AgendaLink? about, Future<void> stop) async {
    final config = await ref.read(assistantConfigProvider.future);
    final courses = await ref.read(scheduleCoursesProvider.future).then(
        (all) => {for (final c in all.values) c.course}.toList(),
        onError: (Object _) => const <String>[]);
    // 写在待办里的就是待办，不改成别的种类。
    final found = await recognize(
      ref.read(singleModelProvider)(config.llm.forUse(ModelUseKind.add)),
      kinds: [const TodoIntake().spec],
      text: text,
      courses: courses,
      now: DateTime.now(),
      cancelled: stop,
    );
    if (found.isEmpty) return const [];
    final ahead = found.any((f) => f.course != null || f.values.flag('next_class'))
        ? await ref.read(agendaAheadProvider.future).onError((_, _) => const [])
        : const <AgendaEvent>[];
    final context = IntakeContext(now: DateTime.now(), ahead: ahead);
    final read = [
      for (final f in found)
        () {
          final course = about ?? (f.course == null ? null : findCourse(f.course!, ahead));
          return (title: f.title, quote: f.quote, about: [?course], due: readDue(f.values, course, context));
        }(),
    ];
    final first = read.first;
    // 模型没读出截止时，留着已经认出来的。
    final due = first.due ?? before.due;
    if (read.length == 1 && first.title == before.title && _sameDue(due, before.due) && first.about.length == before.about.length) {
      return const [];
    }
    TodoOrigin origin(String? quote) => TodoOrigin(kind: 'text', quote: quote ?? text);
    return [
      UpdateTodo(
        before.id,
        title: first.title,
        due: () => due,
        about: first.about,
        origin: () => origin(read.length == 1 ? text : first.quote),
      ),
      for (final r in read.skip(1))
        AddTodo(r.title, due: r.due, about: r.about, origin: origin(r.quote), by: 'remi'),
    ];
  }
}

bool _sameDue(TodoDue? a, TodoDue? b) => a?.deadline == b?.deadline && a?.anchor?.to == b?.anchor?.to;

/// 有没有设好模型。读不出设置的当没有，照原样添加不需要它。
Future<bool> canTidy(WidgetRef ref) async {
  try {
    return (await ref.read(assistantConfigProvider.future)).llm.complete;
  } on Object catch (error, stack) {
    log('读不出模型设置，待办照原样添加', error: error, stackTrace: stack);
    return false;
  }
}

/// 添加随手写的 [text]，进了列表就返回，整理在后面接着做。没存下来返回 false。
///
/// [due] 是没写截止时用的，[about] 是从哪里添加的。[quiet] 不出提示条，在面板里用。撤销了
/// 添加以后调 [onUndone]。没存下来的原因默认出提示条，给了 [onFailed] 就交给它。
Future<bool> addTodoText(
  BuildContext context,
  WidgetRef ref,
  String text, {
  AgendaLink? about,
  TodoDue? due,
  List<AgendaEvent> ahead = const [],
  bool quiet = false,
  VoidCallback? onUndone,
  ValueChanged<String>? onFailed,
}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final tidying = ref.read(todoTidyingProvider.notifier);
  final change = ref.read(agendaChangeProvider);
  final smart = await canTidy(ref);
  if (!context.mounted) return false;

  final quick = _quick(text, about, ahead);
  final title = quick?.title ?? text;
  final links = [?about ?? quick?.course];
  final plain = !smart && title != text;
  final done = await changeAgenda(
    context,
    ref,
    [
      AddTodo(
        title,
        due: quick?.due ?? due,
        about: links,
        origin: title == text ? null : TodoOrigin(kind: 'text', quote: text),
      ),
    ],
    said: quiet || plain ? null : l10n.todoAdded,
    onUndone: onUndone,
    onFailed: onFailed,
  );
  if (done == null) return false;
  final id = done.added.single;

  void settled(TodoTidied tidied) {
    // 在面板里、已经离开这一页的不说。
    if (quiet || tidied.title == text || !context.mounted || ModalRoute.of(context)?.isCurrent == false) return;
    messenger.showRucSnackBar(
      tidied.count == 1 ? l10n.todoTidied : l10n.todoTidiedCount(tidied.count),
      replace: true,
      action: SnackBarAction(
        label: l10n.todoKeepOriginal,
        onPressed: () async {
          try {
            await change([
              ...tidied.undo,
              UpdateTodo(id, title: text, due: () => null, about: [?about], origin: () => null),
            ]);
          } on Object catch (error) {
            messenger.showRucSnackBar(l10n.todoChangeFailed(errorReason(l10n, error)), replace: true);
          }
        },
      ),
    );
  }

  if (!smart) {
    settled((undo: const [], title: title, count: 1));
    return true;
  }
  unawaited(() async {
    try {
      if (await tidying.tidy(id, text, about: about) case final tidied?) settled(tidied);
    } on Object catch (error, stack) {
      // 已经照原样添加了，整理不成不算出错。
      log('待办没有整理成', error: error, stackTrace: stack);
      settled((undo: const [], title: title, count: 1));
    }
  }());
  return true;
}

/// 本地认出的截止。「下次课前」要知道是哪门课才算得出，算不出的当没认出来。
({String title, TodoDue? due, AgendaLink? course})? _quick(String text, AgendaLink? about, List<AgendaEvent> ahead) {
  final now = DateTime.now();
  final quick = quickDue(text, now);
  if (quick == null) return null;
  if (quick.due case final due?) return (title: quick.title, due: due, course: null);
  // 从一门课的页面添加的，就是那门课，截止用它给的。
  if (about != null) return (title: quick.title, due: null, course: null);
  final names = {
    for (final e in ahead)
      if (e.kind == EventKind.course && text.contains(e.title)) e.title,
  }.toList()
    ..sort((a, b) => b.length - a.length);
  final course = names.isEmpty ? null : findCourse(names.first, ahead);
  final due = course == null ? null : TodoDue.anchored(DueAnchor(to: course.to, after: now), ahead);
  return due == null ? null : (title: quick.title, due: due, course: course);
}
