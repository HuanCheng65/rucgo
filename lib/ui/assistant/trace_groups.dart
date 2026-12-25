/// 过程（[TraceItem]）排成时间线上的一条条：同样的查询并成一条，代码里调的工具写成它办的那件事。
library;

import '../../agent/code_mode.dart';
import '../../agent/results.dart';
import '../../state/assistant.dart';

/// 时间线上的一条。
sealed class TraceEntry {
  const TraceEntry();
}

/// 思考、调工具前说的话、用户在卡片上做成的一步：各自一条。
class PlainEntry extends TraceEntry {
  const PlainEntry(this.item);

  final TraceItem item;
}

/// 加载了哪几个工具。
class LoadEntry extends TraceEntry {
  const LoadEntry(this.steps);

  final List<StepView> steps;

  /// 工具的编号，不重复。
  Set<String> get tools => {
        for (final s in steps)
          for (final f in s.run?.output?.found ?? const <Finding>[]) f.label,
      };
}

/// 办的一件事：直接调的一步，或一段代码。
class WorkEntry extends TraceEntry {
  const WorkEntry(this.groups, {this.code});

  /// 一段代码里调了几种工具的，一种一组；还没调到工具的为空。
  final List<StepGroup> groups;

  /// 调它们的那段代码；直接调的为空。
  final StepView? code;

  Iterable<StepView> get steps => [for (final g in groups) ...g.steps, ?code];

  /// 代码原文。
  String? get source => switch (code) {
        final StepView s => switch (decodeArgs(s.call.arguments)?['code']) {
            final String text when text.trim().isNotEmpty => text.trim(),
            _ => null,
          },
        _ => null,
      };
}

/// 查同一样东西的几步。
class StepGroup {
  const StepGroup(this.steps);

  final List<StepView> steps;

  StepTopic get topic => steps.first.topic;
}

/// 并成一条的依据：同一天同一栋楼的空教室、读网页、别的查同一样东西。要改动东西的不并。
String _key(StepView step) => switch (step.topic) {
      _ when step.writes => step.id,
      ClassroomsTopic(:final date, :final building) => 'classrooms $date $building',
      CampusReadTopic() => 'read',
      final topic => '${step.call.name} ${topic.toJson()}',
    };

List<StepGroup> _groups(Iterable<StepView> steps) {
  final groups = <String, List<StepView>>{};
  for (final s in steps) {
    (groups[_key(s)] ??= []).add(s);
  }
  return [for (final g in groups.values) StepGroup(g)];
}

/// 代码里调的一步，编号是「那段代码的编号~第几次」，见 `ToolBox`。
String? _codeOf(StepView step) => switch (step.id.indexOf('~')) {
      < 0 => null,
      final at => step.id.substring(0, at),
    };

List<TraceEntry> traceEntries(List<TraceItem> trace) {
  final inner = <String, List<StepView>>{};
  for (final s in trace.whereType<StepView>()) {
    if (_codeOf(s) case final id?) (inner[id] ??= []).add(s);
  }
  final codes = {for (final s in trace.whereType<StepView>()) if (s.topic is CodeTopic) s.id};
  final out = <TraceEntry>[];
  for (final item in trace) {
    if (item is! StepView) {
      out.add(PlainEntry(item));
    } else if (codes.contains(_codeOf(item))) {
      continue;
    } else if (item.topic is CodeTopic) {
      out.add(WorkEntry(_groups(inner[item.id] ?? const []), code: item));
    } else if (item.topic is FindToolsTopic) {
      if (out.lastOrNull case LoadEntry(:final steps)) {
        out.last = LoadEntry([...steps, item]);
      } else {
        out.add(LoadEntry([item]));
      }
    } else if (out.lastOrNull case WorkEntry(code: null, groups: [final group]) when _key(group.steps.first) == _key(item)) {
      out.last = WorkEntry([StepGroup([...group.steps, item])]);
    } else {
      out.add(WorkEntry([StepGroup([item])]));
    }
  }
  return out;
}

/// 读网页那一步读的是哪个编号（工具结果里的 `id`）。
String? readId(StepView step) => switch (step.run?.output?.data) {
      {'id': final String id} => id,
      _ => null,
    };
