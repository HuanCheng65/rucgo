/// 过程排成一行行字：每一行写做了什么，同类的几步并成一行。时间线（`step_timeline.dart`）的标题也从这里取。
library;

import '../../agent/results.dart';
import '../../agent/tools/todo.dart' show WorkStep, WorkSteps;
import '../../l10n/l10n.dart';
import '../../plugins/replaceable.dart' show remiToolName;
import '../../state/assistant.dart';
import 'assistant_labels.dart';
import 'trace_groups.dart';

/// 一行。[denied] 是没通过核对的原因，[live] 是正在做，[count] 是并了几步。
typedef StepLine = ({String text, String? denied, bool live, int count});

/// [trace] 里做过的几步。最后交结果的那条消息不算：下面就是它。
List<StepLine> stepLines(L10n l10n, Iterable<TraceItem> trace) {
  final steps = _did(trace);
  return _lines(l10n, [for (final s in steps) if (s.topic is! StepsTopic) s]);
}

/// 清单上的一项，与为它做的几步。
typedef WorkPart = ({WorkStep step, List<StepLine> lines});

/// [trace] 里最后列出的清单，每一步归在当时正在做的那一项下面。没有列过清单为空。
///
/// [from] 是接着办时上次没做完的清单，这次还没更新过就用它。还没列清单时做的归第一项；那一项后来改了写法的，按排在第几归。
List<WorkPart> workParts(L10n l10n, Iterable<TraceItem> trace, {List<WorkStep> from = const []}) {
  var list = from;
  var current = switch (from.indexWhere((s) => s.active)) {
    -1 => (text: '', at: 0),
    final at => (text: from[at].text, at: at),
  };
  final done = <({String text, int at}), List<StepView>>{};
  for (final step in _did(trace)) {
    if (step.topic is! StepsTopic) {
      (done[current] ??= []).add(step);
      continue;
    }
    final next = WorkSteps.stepsIn([step.call]);
    if (next.isEmpty) continue;
    list = next;
    final active = next.indexWhere((s) => s.active);
    if (active >= 0) current = (text: next[active].text, at: active);
  }
  if (list.isEmpty) return const [];
  final parts = [for (final _ in list) <StepView>[]];
  for (final MapEntry(:key, :value) in done.entries) {
    final same = list.indexWhere((s) => s.text == key.text);
    parts[same >= 0 ? same : key.at.clamp(0, list.length - 1)].addAll(value);
  }
  return [for (final (i, step) in list.indexed) (step: step, lines: _lines(l10n, parts[i]))];
}

List<StepView> _did(Iterable<TraceItem> trace) {
  final steps = [for (final t in trace) if (t is StepView && !t.speech) t];
  final last = steps.lastIndexWhere((s) => s.topic is! StepsTopic);
  if (last >= 0 && steps[last].topic is TellMainTopic) steps.removeAt(last);
  return steps;
}

List<StepLine> _lines(L10n l10n, List<StepView> steps) => [
    for (final entry in traceEntries(steps))
      ...switch (entry) {
        LoadEntry(:final steps) => [_line(l10n, loadedTitle(l10n, entry), steps)],
        WorkEntry(groups: [final group]) => [_line(l10n, _counted(l10n, group), group.steps)],
        // 一段代码里查了几样的，写这段代码办的事。
        WorkEntry(:final code) => [_line(l10n, stepDone(l10n, code!.topic), [code])],
        PlainEntry() => const <StepLine>[],
      },
  ];

StepLine _line(L10n l10n, String text, List<StepView> steps) => (
      text: text,
      denied: [for (final s in steps) if (s.run?.auth case final auth?) authNote(l10n, auth)].firstOrNull,
      live: steps.any((s) => s.run == null),
      count: steps.length,
    );

String _counted(L10n l10n, StepGroup group) => switch (group.topic) {
      CampusReadTopic() || ClassroomsTopic() => groupTitle(l10n, group),
      _ when group.steps.length == 1 => groupTitle(l10n, group),
      _ => l10n.assistantStepTimes(groupTitle(l10n, group), group.steps.length),
    };

/// 查同一样东西的几步写什么。
String groupTitle(L10n l10n, StepGroup group) {
  if (group.topic is! CampusReadTopic || group.steps.length == 1) return stepDone(l10n, group.topic);
  final read = {for (final s in group.steps) if (s.run?.output != null) readId(s) ?? s.id}.length;
  return read == 0 ? l10n.assistantStepCampusRead : l10n.assistantStepPagesRead(read);
}

/// 加载了哪几个工具。
String loadedTitle(L10n l10n, LoadEntry entry) {
  final names = [for (final t in entry.tools) ?remiToolName(t)];
  if (names.isEmpty) return l10n.assistantStepLoadTools;
  final shown = names.take(3).join('、');
  return names.length > 3 ? l10n.assistantStepLoadedMany(shown, names.length) : l10n.assistantStepLoaded(shown);
}
