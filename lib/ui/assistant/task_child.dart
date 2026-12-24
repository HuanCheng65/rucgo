/// 自动任务在主对话里的样子。卡片就是任务对话里的那几张，在哪边按都一样。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/actions.dart' show TaskConfirm;
import '../../agent/children.dart';
import '../../agent/tasks/task.dart' show UserWords;
import '../../background/refresh.dart' show tellTaskFromChat;
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../state/tasks.dart';
import 'action_cards.dart' show ConfirmScope;
import 'child_looks.dart';
import 'child_open.dart';
import 'result_cards.dart';

const taskLook = ChildLook(kind: taskKind, header: _header, open: _open, card: _TaskCards.new);

String _header(L10n l10n, String name, String time) => l10n.childTask(name, time);

void _open(BuildContext context, WidgetRef ref, ChildPart part) => ChildOpen.of(context)?.call(part.id);

/// 任务那一次放出的卡片，从任务自己的对话里取。
class _TaskCards extends ConsumerStatefulWidget {
  const _TaskCards(this.part);

  final ChildPart part;

  @override
  ConsumerState<_TaskCards> createState() => _TaskCardsState();
}

class _TaskCardsState extends ConsumerState<_TaskCards> {
  bool _asked = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked) return;
    _asked = true;
    final l10n = L10n.of(context);
    // 改提供者的状态不能在建页面的途中。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // 任务删掉了：没有卡片可放。
      if (await ref.read(taskStoreProvider).get(widget.part.id) == null || !mounted) return;
      final notifier = ref.read(taskChatProvider(widget.part.id).notifier)..mainCampus = l10n.campusMain;
      await notifier.loadTask(l10n);
    });
  }

  /// 按「办理」：等于用户在主对话里说「办理：那一步」，任务办完由主对话告诉用户。
  bool _press(TaskConfirm confirm) {
    final now = ref.read(assistantClockProvider)();
    unawaited(
      tellTaskFromChat(
        ProviderScope.containerOf(context, listen: false),
        widget.part.id,
        MainMessage(at: now, words: UserWords(text: '办理：${confirm.intent}', at: now)),
        pressed: (tool: confirm.tool, intent: confirm.intent),
      ),
    );
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final turns = ref.watch(taskChatProvider(widget.part.id).select((s) => s.turns));
    final runs = turns.whereType<TaskRunTurn>().toList();
    final at = runs.indexWhere((t) => t.entry.at == widget.part.run);
    if (at < 0) return const SizedBox.shrink();
    // 后来照用户的话改办过，这一次的已经不算了。
    if (runs.skip(at + 1).any((t) => t.entry.said != null && t.cards.isNotEmpty)) return const SizedBox.shrink();
    return ConfirmScope(
      onPress: _press,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final card in runs[at].cards)
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
              child: ResultCard(card: card),
            ),
        ],
      ),
    );
  }
}
