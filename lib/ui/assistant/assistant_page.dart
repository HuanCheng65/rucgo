import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/results.dart';
import '../../agent/tasks/task.dart' show AgentTask;
import '../../design/page.dart';
import '../../l10n/l10n.dart';
import '../../plugins/points.dart';
import '../../state/assistant.dart';
import '../../state/assistant_prefill.dart';
import '../../state/identity.dart';
import '../../state/tasks.dart';
import '../../state/term_calendar.dart';
import '../../systems/portal/identity.dart';
import '../today/tiles/tile_specs.dart';
import 'action_cards.dart' show TaskEditScope;
import 'assistant_settings_page.dart';
import 'chat/chat_frame.dart';
import 'chat/chat_messages.dart';
import 'chat/chat_page_parts.dart';
import 'chat_history_sheet.dart';
import 'child_open.dart';
import 'intro_examples.dart';
import 'spawned_page.dart';

void Function()? openRemiTab;

/// 助手：一段一段的对话，可以换新的，也能从对话记录里打开以前的；[task] 是某个自动任务的对话。
/// 各处零件在 `chat/`。
class AssistantPage extends ConsumerStatefulWidget {
  const AssistantPage({
    super.key,
    required this.nav,
    this.listen = false,
    this.task,
    this.active = true,
    this.listenRequests,
  });

  /// 入口里要切到课表、校园卡标签页时用。
  final TodayNav nav;

  /// 一个自动任务的那段对话（原型第 3、4 屏）；主对话为空。
  final String? task;

  /// 打开一个自动任务的对话（点通知、自动任务页点一行）。
  ///
  /// 主对话交办的一件事后来定了时间的，打开它自己的页面。
  static Future<void> openTask(BuildContext context, TodayNav nav, String task) async {
    final found = await ProviderScope.containerOf(context, listen: false).read(taskStoreProvider).get(task);
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => found != null && found.spawned
            ? SpawnedPage(id: task, name: found.name, nav: nav)
            : AppPages.remi.of(
                AssistantPage(nav: nav, task: task),
                data: RemiPageProps(active: true, task: task, openCard: nav.openCard, openTimetable: nav.openTimetable),
              ),
      ),
    );
  }

  /// 一进来就开始轻点录音：读屏在底栏圆钮上选了「语音提问」（读屏没法长按）。
  final bool listen;

  /// 主对话是外壳的第五页（底栏右边的圆钮），一直建着：切走时为 false。
  final bool active;

  /// 外壳每加一，这一页就开始轻点录音（读屏在圆钮上选了「语音提问」）。
  final ValueListenable<int>? listenRequests;

  @override
  ConsumerState<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends ConsumerState<AssistantPage> with TickerProviderStateMixin, ChatPageParts {
  @override
  NotifierProvider<AssistantChat, ChatState> get chat =>
      widget.task == null ? assistantChatProvider : taskChatProvider(widget.task!);

  @override
  bool get active => widget.active;

  @override
  bool get empty => ref.read(chat).turns.isEmpty;

  @override
  bool get takesPrefill => widget.task == null;

  @override
  ValueListenable<int>? get listenRequests => widget.listenRequests;

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.listen) input.listen();
      widget.task == null ? _showPicked() : unawaited(_loadTask());
    });
  }

  @override
  void didUpdateWidget(AssistantPage old) {
    super.didUpdateWidget(old);
    if (widget.active != old.active) activeChanged();
  }

  Future<void> _loadTask() async {
    final l10n = L10n.of(context);
    final notifier = ref.read(chat.notifier)..mainCampus = l10n.campusMain;
    await notifier.loadTask(l10n);
    if (mounted) scroll.toEnd();
  }

  /// 别处点开的一段。
  void _showPicked() {
    if (widget.task != null || ref.read(chatToShowProvider) == null) return;
    if (ref.read(chatToShowProvider.notifier).take() case final id?) unawaited(_open(id));
  }

  Future<void> _open(String id) async {
    final l10n = L10n.of(context);
    scroll.restart();
    await ref.read(chat.notifier).openChat(id, l10n: l10n, mainCampus: l10n.campusMain);
    if (mounted) scroll.toEnd();
  }

  void _startNew() {
    scroll.restart();
    ref.read(chat.notifier).reset();
  }

  /// 对话记录：点一段回到那段对话，接着问；点「新对话」换成新的。
  Future<void> _openHistory() async {
    final picked = await showChatHistory(context);
    if (picked == null || !mounted) return;
    switch (picked) {
      case NewChat():
        _startNew();
      case OpenChat(:final id):
        await _open(id);
    }
  }

  void _send(String text) {
    if (!input.sendable(text)) return;
    final first = empty;
    if (first) remi.fly();
    input.text.clear();
    // 第一问不往上推：大标题留在原处，大 Remi 飞进去。往后各问推到顶上。
    scroll.follow(anchor: !first);
    ask(text);
  }

  /// 任务卡上按了「修改」：改任务是对助手说一句、由它重建，输入框里先写好开头，
  /// 交给用户接着说。
  void _editTask(AgentTask task) => input.write(L10n.of(context).taskEditPrefill(task.name));

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final state = ref.watch(chat);
    ref.listen(chat, (_, _) => scroll.wake());
    ref.listen(assistantPrefillProvider, (_, _) => takePrefill());
    // 取走要改提供者，等这一轮通知完。
    ref.listen(chatToShowProvider, (_, _) => scheduleMicrotask(() => mounted ? _showPicked() : null));
    final taskName = widget.task == null
        ? null
        : ref.watch(tasksProvider).value?.where((t) => t.id == widget.task).firstOrNull?.name ?? '';
    final last = state.turns.lastOrNull;
    return ChildOpen(
      nav: widget.nav,
      openTask: (id) => unawaited(AssistantPage.openTask(context, widget.nav, id)),
      child: TaskEditScope(
        onEdit: _editTask,
        child: ChatFrame(
          scroll: scroll,
          input: input,
          remi: remi,
          title: taskName ?? l10n.assistantName,
          ready: ref.watch(assistantConfigProvider).value?.llm.complete ?? false,
          empty: state.turns.isEmpty,
          intro: widget.task == null,
          busy: state.busy,
          examples: state.turns.isEmpty && widget.task == null ? introLabels(ref, l10n) : const [],
          suggestions: suggestionsAfter(last),
          suggestionsKey: state.turns.length,
          hint: composerHint(l10n, state),
          onSend: _send,
          onStop: () => ref.read(chat.notifier).stop(),
          actions: [
            if (widget.task == null) ...[
              RucBarAction(icon: Icons.history_rounded, tooltip: l10n.chatHistoryTitle, onPressed: _openHistory),
              if (state.turns.isNotEmpty)
                RucBarAction(icon: Icons.add_rounded, tooltip: l10n.assistantNewChat, onPressed: _startNew),
            ],
            RucBarAction(
              icon: Icons.tune_rounded,
              tooltip: l10n.assistantSettingsTitle,
              onPressed: () => AssistantSettingsPage.open(context),
            ),
          ],
          slivers: [
            SliverToBoxAdapter(
              child: ChatMessages(
                chat: chat,
                scroll: scroll,
                nav: widget.nav,
                onAnswer: _send,
                onOther: input.focus.requestFocus,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 空页的示例：只用已经在内存里的校历，不为它去取。
List<String> introLabels(WidgetRef ref, L10n l10n) => [
  for (final e in introExamples(
    ref.read(assistantClockProvider)(),
    // 提示说的 provider.exist 在 3.5 里还没有。
    // ignore: deprecated_member_use
    ref.exists(termCalendarProvider) ? ref.watch(termCalendarProvider).value : null,
    student: ref.watch(accountProvider).value?.current.level != StudyLevel.other,
  ))
    e.label(l10n),
];

/// 答完以后接着问的几条。
List<String> suggestionsAfter(ChatTurn? last) => switch (last) {
  ReplyTurn(status: ReplyStatus.done, :final suggestions) => suggestions,
  _ => const [],
};

/// 输入框里的提示：接着重新打开的对话说、改刚起草的邮件时各有一句，平常的为空。
String? composerHint(L10n l10n, ChatState chat) {
  if (chat.turns.any((t) => t is ReplyTurn && t.restored != null)) return l10n.assistantContinueHint;
  return mailHint(l10n, chat);
}

/// 改刚起草的邮件时输入框里的提示，别的时候为空。
String? mailHint(L10n l10n, ChatState chat) {
  // 最近这一问放着一份没发出的邮件草稿：接着说的多半是怎么改它。
  return switch (chat.turns.lastOrNull) {
    ReplyTurn(:final cards) when cards.any((card) => card is MailDraftCard && card.draft.editable) =>
      l10n.assistantMailInputHint,
    _ => null,
  };
}
