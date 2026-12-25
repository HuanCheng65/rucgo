/// 步骤清单：一件事要做好几步时，模型先列出来，做一步更新一步，用户看着它了解进展。制作应用与主对话
/// 交办的事共用。
library;

import 'package:flutter/foundation.dart' show immutable;

import '../chat.dart';
import '../handoff.dart';
import '../results.dart';
import '../tool.dart';
import '../system_reminder.dart';

const todoName = 'todo';

/// 清单上的一步。
@immutable
class WorkStep {
  const WorkStep(this.text, this.status);

  final String text;

  /// [statuses] 里的一个。
  final String status;

  static const statuses = ['pending', 'in_progress', 'done'];

  bool get done => status == 'done';
  bool get active => status == 'in_progress';

  /// 读一次调用的参数，写得不对的抛 [ToolArgumentError]。
  static List<WorkStep> read(Object? items) {
    if (items is! List) throw const ToolArgumentError('items 要是数组，每项 {text, status}');
    return [
      for (final (i, item) in items.indexed)
        switch (item) {
          {'text': final String text, 'status': final String status} when text.trim().isNotEmpty =>
            statuses.contains(status)
                ? WorkStep(text.trim(), status)
                : throw ToolArgumentError('items[$i] 的 status 只能是 ${statuses.join('、')}'),
          _ => throw ToolArgumentError('items[$i] 要是 {text, status}'),
        },
    ];
  }

  /// 更新以后告诉模型的。
  static String result(List<WorkStep> steps) => switch (steps.where((s) => !s.done).length) {
        0 => '清单已更新，全部完成',
        final left => '清单已更新，还有 $left 项',
      };
}

/// 清单上正在做的一步，写给别的模型看：「核对入职时间（第 3 步，共 4 步）」。没有正在做的为空。
String? activeStep(List<WorkStep> steps) => switch (steps.indexWhere((s) => s.active)) {
      -1 => null,
      final i => '${steps[i].text}（第 ${i + 1} 步，共 ${steps.length} 步）',
    };

/// 清单办到第几步：给用户看的「3/4」与那一步写的话。没有正在做的时，[text] 为空，[at] 是做完了几步。
typedef WorkProgress = ({String? text, int at, int of});

/// 没有列清单为空。
WorkProgress? workProgress(List<WorkStep> steps) {
  if (steps.isEmpty) return null;
  final active = steps.indexWhere((s) => s.active);
  final at = active >= 0 ? active + 1 : steps.where((s) => s.done).length;
  return (text: active < 0 ? null : steps[active].text, at: at.clamp(1, steps.length), of: steps.length);
}

/// 交接时带上的清单。
HandoffState stepsHandoff(List<WorkStep> Function() steps) => HandoffState('steps', () async {
      final all = steps();
      if (all.isEmpty) return null;
      return [
        '<steps>',
        for (final s in all) '- [${s.done ? 'x' : s.active ? '>' : ' '}] ${s.text}',
        '</steps>',
      ].join('\n');
    });

/// 现在的清单，与它多久没有更新：还有没做完的、连着做了 [nudgeAfter] 次别的都没更新时，在结果后面提醒
/// 一句（不改提示词与工具，前缀缓存不变）。
class WorkSteps {
  WorkSteps({required this.nudgeAfter, List<ChatMessage> history = const []}) : _all = _last(history);

  /// 停下以后接着办的，从历史里最后一次更新接上。
  static List<WorkStep> _last(List<ChatMessage> history) => stepsIn(history.reversed.expand((m) => m.toolCalls.reversed));

  /// [history] 停下时没做完的清单，接着办时先用它；都做完了、没列过为空。
  static List<WorkStep> unfinished(List<ChatMessage> history) => switch (_last(history)) {
        final steps when steps.any((s) => !s.done) => steps,
        _ => const [],
      };

  /// 几次调用里最后更新成的清单，[calls] 后做的在前。没有列过为空。
  static List<WorkStep> stepsIn(Iterable<ToolCall> calls) {
    for (final call in calls) {
      if (call.name != todoName) continue;
      try {
        return WorkStep.read(ToolArgs.parse(call.arguments).raw['items']);
      } on ToolArgumentError {
        // 那次写错了，没有更新。
      }
    }
    return const [];
  }

  final int nudgeAfter;

  List<WorkStep> get all => _all;
  List<WorkStep> _all;
  var _since = 0;

  void update(List<WorkStep> steps) {
    _all = steps;
    _since = 0;
  }

  /// 做了一次别的，返回要接在它的结果后面的提醒。
  String? worked() {
    _since++;
    if (_since < nudgeAfter || _all.every((s) => s.done)) return null;
    _since = 0;
    final current = _all.where((s) => s.active).firstOrNull ?? _all.firstWhere((s) => !s.done);
    return '\n\n${systemReminder('步骤清单已经 $nudgeAfter 次操作没有更新，清单上正在做的是「${current.text}」。'
        '用户看着这张清单了解进展：做完的项标 done，把正在做的标 in_progress，再接着做。')}';
  }
}

class TodoTool extends AgentTool {
  const TodoTool(this.steps);

  /// 清单放在哪；只要说明、不真的执行时为空。
  final WorkSteps? steps;

  @override
  String get name => todoName;

  @override
  String get description => '''
列出并更新办理这件事的步骤。用户在界面上看着它了解进展。
- 需要三步以上时，开始前先列出来，一般 3 到 6 步。一两步能办完的不用。
- 每一步写要得到什么，如「核对每位老师的入职时间」，不写「搜索」「读网页」。
- 每次交整张清单。同一时间只有一步是 in_progress，做完马上标 done，再开始下一步。
- 途中发现要增加或不需要的步骤，随时修改。没有做完的不标 done。''';

  @override
  Map<String, Object?> get parameters => const {
        'type': 'object',
        'properties': {
          'items': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'text': {'type': 'string', 'description': '这一步，写给用户看的一句话'},
                'status': {'type': 'string', 'enum': WorkStep.statuses},
              },
              'required': ['text', 'status'],
            },
          },
        },
        'required': ['items'],
      };

  @override
  Set<String> get sites => const {};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const StepsTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final all = WorkStep.read(args.raw['items']);
    steps?.update(all);
    return ToolOutput(data: {'note': WorkStep.result(all)});
  }
}
