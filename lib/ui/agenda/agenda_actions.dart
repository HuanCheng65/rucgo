/// 界面上改日程与待办的共用部分：做一组修改、说一句结果、给出撤销。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/book.dart';
import '../../design/motion_kit.dart';
import '../../l10n/l10n.dart';
import '../../state/agenda.dart';
import '../failure.dart';
import '../entries.dart';
import 'agenda_format.dart';

/// 做 [changes]。[said] 是做完说的一句，带「撤销」；不给就不说。要看结果才知道说什么的给
/// [say]。存不下去时说明原因，返回 null；面板开着时提示条会被它挡住，给 [onFailed] 由面板
/// 自己写出来。撤销做成以后调 [onUndone]。
///
/// 要用的东西在动手之前拿好：点了「删除」页面或面板就关了，结果回来时它们已经不在。
Future<AgendaResult?> changeAgenda(BuildContext context, WidgetRef ref, List<AgendaChange> changes,
    {String? said,
    String Function(AgendaResult result)? say,
    VoidCallback? onUndone,
    ValueChanged<String>? onFailed}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    return await changeAgendaOrThrow(context, ref, changes, said: said, say: say, onUndone: onUndone);
  } on Object catch (error) {
    final text = l10n.todoChangeFailed(errorReason(l10n, error));
    onFailed != null ? onFailed(text) : messenger.showRucSnackBar(text, replace: true);
    return null;
  }
}

/// 同 [changeAgenda]，存不下去时照样抛出：面板开着时提示条会被它挡住，由面板自己说明。
Future<AgendaResult> changeAgendaOrThrow(BuildContext context, WidgetRef ref, List<AgendaChange> changes,
    {String? said, String Function(AgendaResult result)? say, VoidCallback? onUndone}) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final change = ref.read(agendaChangeProvider);
  final result = await change(changes);
  if (said ?? say?.call(result) case final text?) {
    messenger.showRucSnackBar(
      text,
      replace: true,
      action: SnackBarAction(
        label: l10n.todoUndo,
        onPressed: () async {
          try {
            await change(result.undo);
            onUndone?.call();
          } on Object catch (error) {
            messenger.showRucSnackBar(l10n.todoChangeFailed(errorReason(l10n, error)), replace: true);
          }
        },
      ),
    );
  }
  return result;
}

/// 了结 [todo] 以后说的一句：重复的写上下次是什么时候。[skipped] 是跳过。
String Function(AgendaResult) settledText(L10n l10n, AgendaTodo todo, {bool skipped = false}) => (result) {
      final next = todo.repeats ? result.book.todoOf(todo.id)?.currentDue : null;
      final at = dueText(l10n, next, DateTime.now(), short: true);
      return at == null
          ? (skipped ? l10n.todoSkipped : l10n.todoDone)
          : (skipped ? l10n.todoSkippedNext(at) : l10n.todoDoneNext(at));
    };

/// 去 [item] 对应的那个功能。
Future<void> openAgendaItem(BuildContext context, AgendaItem item) async {
  final open = item.open;
  final feature = open == null ? null : ProviderScope.containerOf(context, listen: false).read(appEntriesProvider).feature(open);
  final openItem = feature?.openItem, id = item.openId;
  await (openItem != null && id != null ? openItem(context, id) : feature?.open(context));
}
