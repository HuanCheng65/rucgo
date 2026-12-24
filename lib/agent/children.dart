/// 主对话之外单独办事的对话：自动任务、做应用。它们各有自己的记录、工具与上下文，办出结果、要用户
/// 决定或没办成时向主对话交代一次（[childReport]），由主对话的 Remi 告诉用户；用户在主对话里说的话
/// 再转给它们（[ChildLine]）。过程不进主对话。
library;

import 'package:flutter/foundation.dart' show immutable;

import '../plugins/kernel.dart';
import 'tasks/task.dart' show UserWords;

enum ChildKind { task, build }

enum ChildOutcome {
  /// 办好了，或查到了要告诉用户的。
  done,

  /// 停下来等用户决定。
  asking,

  /// 没办成。
  failed,
}

/// 主对话里的一条说的是哪件事：卡片与点开的去处都由它找到。
@immutable
class ChildPart {
  const ChildPart({required this.kind, required this.id, required this.name, required this.outcome, this.run});

  final ChildKind kind;

  /// 任务编号，或制作的项目编号。
  final String id;
  final String name;
  final ChildOutcome outcome;

  /// 自动任务的哪一次（`TaskRunEntry.at`）：那一次放出的卡片跟着显示。
  final DateTime? run;

  /// 告诉模型的编号，转话时用。
  String get address => '${kind.name}:$id';

  bool sameChild(ChildPart other) => kind == other.kind && id == other.id;

  Map<String, Object?> toJson() =>
      {'kind': kind.name, 'id': id, 'name': name, 'outcome': outcome.name, 'run': ?run?.toIso8601String()};

  factory ChildPart.fromJson(Map<String, dynamic> json) => ChildPart(
        kind: ChildKind.values.byName(json['kind'] as String),
        id: json['id'] as String,
        name: json['name'] as String,
        outcome: ChildOutcome.values.byName(json['outcome'] as String),
        run: switch (json['run']) {
          final String at => DateTime.parse(at),
          _ => null,
        },
      );
}

/// 向主对话交代的一次。
@immutable
class ChildReport {
  const ChildReport({required this.part, required this.key, required this.text, this.options = const []});

  final ChildPart part;

  /// 同一次只交代一回。
  final String key;

  /// 它自己写的结论或问题。主对话的模型没有回应时，直接显示这段。
  final String text;

  /// 问题的选项。
  final List<String> options;
}

/// 向主对话交代一次，返回主对话收不收：不收的照旧只在它自己的页面里。只由 App 自带的插件定。
const childReport = Method<ChildReport, bool>(
  'agent.child.report@1',
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

/// 把用户在主对话里说的话转给一件事。
abstract interface class ChildLine {
  /// [to] 是 [ChildPart.address]。[words] 是用户的原话，核对授权只认它；[note] 是主对话补充的情况，
  /// 不算用户说的。返回那件事的名字。找不到时抛 `ToolArgumentError`。
  Future<String> send(String to, {required UserWords words, String note = ''});
}
