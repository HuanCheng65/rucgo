/// 过程排成一行行字：每一行写做了什么，同类的几步并成一行。时间线（`step_timeline.dart`）的标题也从这里取。
library;

import '../../agent/results.dart';
import '../../l10n/l10n.dart';
import '../../plugins/replaceable.dart' show remiToolName;
import '../../state/assistant.dart';
import 'assistant_labels.dart';
import 'trace_groups.dart';

/// 一行。[denied] 是没通过核对的原因，[live] 是正在做，[count] 是并了几步。
typedef StepLine = ({String text, String? denied, bool live, int count});

/// [trace] 里做过的几步。最后交结果的那条消息不算：下面就是它。
List<StepLine> stepLines(L10n l10n, Iterable<TraceItem> trace) {
  final steps = [for (final t in trace) if (t is StepView && !t.speech && t.topic is! StepsTopic) t];
  if (steps.lastOrNull?.topic is TellMainTopic) steps.removeLast();
  return [
    for (final entry in traceEntries(steps))
      ...switch (entry) {
        LoadEntry(:final steps) => [_line(l10n, loadedTitle(l10n, entry), steps)],
        WorkEntry(groups: [final group]) => [_line(l10n, _counted(l10n, group), group.steps)],
        // 一段代码里查了几样的，写这段代码办的事。
        WorkEntry(:final code) => [_line(l10n, stepDone(l10n, code!.topic), [code])],
        PlainEntry() => const <StepLine>[],
      },
  ];
}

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
