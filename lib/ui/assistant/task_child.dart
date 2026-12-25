/// 自动任务在主对话里的样子。卡片就是任务对话里的那几张，在哪边按都一样。
library;

import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../agent/actions.dart' show TaskConfirm;
import '../../agent/agents.dart';
import '../../agent/tasks/task.dart' show UserWords;
import '../../agent/tasks/task_result.dart' show TaskResults;
import '../../agent/workspace.dart' show fileInWorkspace;
import '../../background/refresh.dart' show tellTaskFromChat;
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant.dart';
import '../../state/child_now.dart';
import '../../state/tasks.dart';
import 'action_cards.dart' show ConfirmScope;
import '../background_notice.dart';
import 'child_looks.dart';
import 'child_open.dart';
import 'result_cards.dart';
import 'result_page.dart';
import 'spawned_page.dart';

const taskLook = ChildLook(
  kind: taskKind,
  header: _header,
  open: _open,
  card: TaskCards.new,
  fileAt: _fileAt,
  results: _resultsOf,
  openResult: _openResult,
);

/// 主对话启动、单独办一件事的：办到哪了由对话页放（[ChildLook.progress]），有了结果的那一条接着放办出的卡片。
const generalLook = ChildLook(
  kind: generalKind,
  header: _generalHeader,
  open: _openGeneral,
  card: _generalCard,
  now: _generalNow,
  progress: true,
  resume: _resume,
  fileAt: _fileAt,
  results: _resultsOf,
  openResult: _openResult,
);

String _header(L10n l10n, String name, String time) => l10n.childTask(name, time);

String _generalHeader(L10n l10n, String name, String time) => '$name $time'.trim();

void _open(BuildContext context, WidgetRef ref, ChildPart part) => ChildOpen.of(context)?.openTask(part.id);

void _openGeneral(BuildContext context, WidgetRef ref, ChildPart part) =>
    unawaited(SpawnedPage.open(context, part, nav: ChildOpen.of(context)!.nav));

Widget _generalCard(ChildPart part) => part.run == null ? const SizedBox.shrink() : TaskCards(part);

ProviderListenable<ChildNow?> _generalNow(String id) => spawnedNowProvider(id);

void _resume(WidgetRef ref, ChildPart part) => unawaited(resumeSpawned(ref, part.id));

ProviderListenable<TaskResults?> _resultsOf(String id) => taskResultsProvider(id).select((r) => r.value);

void _openResult(BuildContext context, WidgetRef ref, ChildPart part, String? path) =>
    unawaited(ResultPage.open(context, id: part.id, name: part.name, nav: ChildOpen.of(context)!.nav, path: path));

File? _fileAt(WidgetRef ref, String id, String path) {
  final store = ref.read(taskStoreProvider);
  return fileInWorkspace(path, work: store.workDir(id), files: store.filesDir(id));
}

/// 任务那一次放出的卡片，从任务自己的对话里取。
class TaskCards extends ConsumerStatefulWidget {
  const TaskCards(this.part, {super.key});

  final ChildPart part;

  @override
  ConsumerState<TaskCards> createState() => _TaskCardsState();
}

class _TaskCardsState extends ConsumerState<TaskCards> {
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
        AgentMessage(from: AgentAddress.main, to: widget.part.agent ?? '', at: now, words: UserWords(text: '办理：${confirm.intent}', at: now)),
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
          if (runs[at].entry.late != null)
            const BackgroundNotice(padding: EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0), framed: true),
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
