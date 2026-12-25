import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agents.dart';
import '../../agent/citations.dart';
import '../../agent/followups.dart' show visibleAnswer;
import '../../agent/tasks/task.dart' show UserWords;
import '../../agent/tasks/task_log.dart';
import '../../agent/views.dart' show TextPart, ViewItem;
import '../../agent/workspace.dart' show fileInWorkspace;
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/page_transitions.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/agents.dart';
import '../../state/assistant.dart';
import '../../state/child_now.dart';
import '../../state/tasks.dart';
import '../../state/voice.dart';
import '../failure.dart';
import '../today/tiles/tile_specs.dart' show TodayNav;
import 'assistant_labels.dart' show stepDone;
import 'chat/chat_frame.dart';
import 'chat/chat_input.dart';
import 'chat/chat_motion.dart';
import 'chat/chat_reply.dart';
import 'chat/chat_scroll.dart';
import 'chat/made_file.dart';
import 'citation_views.dart' show SourcesRow;
import 'task_child.dart' show TaskCards;

/// 主对话交办的一件事自己的页面：用户说了什么、一步步怎么办的、结果全文、交来的文件。可以在这里接着
/// 说，办的途中可以停止。
class SpawnedPage extends ConsumerStatefulWidget {
  const SpawnedPage({super.key, required this.id, required this.name, required this.nav});

  /// 从 [context] 那张卡展开，返回时收回去。
  static Future<void> open(BuildContext context, ChildPart part, {required TodayNav nav}) => Navigator.of(context).push(
        RucExpandRoute<void>(
          origin: RucExpandRoute.originOf(context),
          radius: Radii.card,
          builder: (_) => SpawnedPage(id: part.id, name: part.name, nav: nav),
        ),
      );

  final String id;
  final String name;
  final TodayNav nav;

  @override
  ConsumerState<SpawnedPage> createState() => _SpawnedPageState();
}

/// 用户在界面上让停着的一件接着办：等于对它说「继续」。
Future<void> resumeSpawned(WidgetRef ref, String id) async {
  final l10n = L10n.of(ref.context);
  await _tell(ref, id, l10n.jobContinue);
}

Future<bool> _tell(WidgetRef ref, String id, String text, {List<File> files = const [], String? question}) async {
  final agents = ref.read(agentsProvider);
  final now = ref.read(assistantClockProvider)();
  final record = await agents.latest(generalKind, id);
  if (record == null) return false;
  unawaited(
    agents.send(
      AgentMessage(
        from: AgentAddress.main,
        to: record.id,
        at: now,
        words: UserWords(text: text, at: now, question: question),
        files: files.isEmpty ? const [] : await agents.accept(record, files),
      ),
    ),
  );
  return true;
}

class _SpawnedPageState extends ConsumerState<SpawnedPage> with TickerProviderStateMixin {
  BuildContext? _here() => mounted ? context : null;

  late final _scroll = ChatScroll(
    vsync: this,
    context: _here,
    topLine: () => MediaQuery.paddingOf(context).top + barHeight + Gap.s,
    busy: () => _running != null,
  );
  late final _input = ChatInput(vsync: this, voice: ref.read(voiceSessionProvider), context: _here);

  /// 能停止时顶栏右边有「停止」。
  final _stoppable = ValueNotifier(false);

  /// 正在办的那一次。停下以后留到记录读出来，中间不空一下。
  RunningTask? _running;

  /// 说了话、它还没开始办的几句。
  final _said = <String>[];
  Object? _failed;

  NotifierProvider<AssistantChat, ChatState> get _chat => taskChatProvider(widget.id);

  @override
  void initState() {
    super.initState();
    _input;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(runningTasksProvider).addListener(_onRunning);
      _onRunning();
      unawaited(_load());
    });
  }

  @override
  void dispose() {
    _tasks.removeListener(_onRunning);
    _scroll.dispose();
    _input.dispose();
    _stoppable.dispose();
    super.dispose();
  }

  late final RunningTasks _tasks = ref.read(runningTasksProvider);

  Future<void> _load() async {
    final l10n = L10n.of(context);
    final notifier = ref.read(_chat.notifier)..mainCampus = l10n.campusMain;
    try {
      await notifier.loadTask(l10n);
      _failed = null;
    } on Object catch (error) {
      _failed = error;
    }
    if (!mounted) return;
    setState(() {
      if (!_tasks.busy(widget.id)) _running = null;
    });
  }

  void _onRunning() {
    if (!mounted) return;
    final now = _tasks.find(widget.id);
    _stoppable.value = now != null;
    if (now != null) {
      if (identical(now, _running)) return;
      setState(() {
        _running = now;
        _said.clear();
      });
      _scroll.wake();
    } else if (!_tasks.busy(widget.id) && _running != null) {
      unawaited(_load());
    }
  }

  Future<void> _send(String text) async {
    if (!_input.sendable(text)) return;
    final files = _input.files.take();
    if (files.isNotEmpty) ref.read(attachNoticeProvider.notifier).seen();
    _input.text.clear();
    final last = _runs().lastOrNull;
    setState(() => _said.add(text));
    _scroll.follow();
    await _tell(
      ref,
      widget.id,
      text,
      files: [for (final f in files) f.source],
      question: last != null && last.entry.end == TaskRunEnd.asking ? last.entry.text : null,
    );
  }

  /// 停下来：主对话那边也要知道，免得以为还在办。
  void _stop() {
    _tasks.find(widget.id)?.stop();
    ref.read(assistantChatProvider.notifier).note('用户停止了「${widget.name}」。');
  }

  Iterable<TaskRunTurn> _runs() => ref.read(_chat).turns.whereType<TaskRunTurn>();

  File? _fileAt(String path) {
    final store = ref.read(taskStoreProvider);
    return fileInWorkspace(path, work: store.workDir(widget.id), files: store.filesDir(widget.id));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final runs = ref.watch(_chat.select((s) => s.turns)).whereType<TaskRunTurn>().toList();
    final now = ref.watch(spawnedNowProvider(widget.id));
    final running = _running;
    final stage = now?.stage;
    final last = runs.lastOrNull?.entry;
    // 接着办的那一次还会标注以前找到的来源。
    final sources = {for (final run in runs) ...run.entry.sources};
    final idle = running == null && _said.isEmpty;
    return ChatFrame(
      scroll: _scroll,
      input: _input,
      title: widget.name,
      keepBar: true,
      latestAside: true,
      ready: true,
      empty: false,
      busy: false,
      intro: false,
      hint: l10n.messageReply,
      onSend: _send,
      onStop: _stop,
      actions: [RucBarTextAction(label: l10n.assistantStop, shown: _stoppable, onPressed: _stop)],
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_failed case final error?) RucFailure(error: error, onRetry: _load),
              for (final (i, run) in runs.indexed)
                _Run(
                  key: ValueKey(run.entry.at),
                  words: [for (final w in [?run.entry.said, ...run.entry.heard]) w.text],
                  given: [for (final path in run.entry.given) ?_fileAt(path)],
                  steps: [for (final s in run.entry.steps) (text: s.text, note: s.denied, live: false)],
                  text: _resultOf(run.entry),
                  sources: sources,
                  // 改过的文件只留在最后交来的那一次。
                  files: [
                    for (final path in run.entry.files)
                      if (!runs.skip(i + 1).any((r) => r.entry.files.contains(path))) ?_fileAt(path),
                  ],
                  fileAt: _fileAt,
                  nav: widget.nav,
                  cards: run.cards.isEmpty
                      ? null
                      : TaskCards(
                          ChildPart(
                            kind: generalKind,
                            id: widget.id,
                            name: widget.name,
                            outcome: ChildOutcome.done,
                            run: run.entry.at,
                          ),
                        ),
                ),
              if (running != null)
                ListenableBuilder(
                  listenable: running,
                  builder: (context, _) {
                    final reply = running.reply;
                    final steps = [for (final s in reply?.steps ?? const <StepView>[]) (s, stepDone(l10n, s.topic))];
                    final text = visibleAnswer(reply?.text ?? '');
                    return _Run(
                      words: [for (final w in running.words) w.text],
                      given: [for (final path in running.files) ?_fileAt(path)],
                      steps: [
                        for (final (s, label) in steps) (text: label, note: null, live: s.run == null && stage == ChildStage.working),
                        if (text.isEmpty && steps.every((s) => s.$1.run != null) && stage == ChildStage.working)
                          (text: l10n.assistantThinking, note: null, live: true),
                      ],
                      text: text,
                      sources: {...sources, ...?reply?.items},
                      streaming: true,
                      files: const [],
                      fileAt: _fileAt,
                      nav: widget.nav,
                    );
                  },
                ),
              if (_said.isNotEmpty) _Run(words: _said, fileAt: _fileAt, nav: widget.nav),
              if (idle && stage == ChildStage.asking && last != null && last.options.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(_inset, Gap.m, _inset, 0),
                  child: AskOptions(
                    ask: AskView(callId: '', question: last.text, options: last.options),
                    onAnswer: _send,
                    onOther: _input.focus.requestFocus,
                    height: 44,
                  ),
                ),
              if (idle && (stage == ChildStage.stopped || stage == ChildStage.failed))
                Padding(
                  padding: const EdgeInsets.fromLTRB(_inset, Gap.l, _inset, 0),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: ChatOption(label: l10n.jobContinue, height: 44, primary: true, onTap: () => _send(l10n.jobContinue)),
                  ),
                ),
              SizedBox(key: _scroll.endKey, height: Gap.l),
            ],
          ),
        ),
      ],
    );
  }

  /// 另写了完整结果的放全文；说给主对话的那几句是它的摘要，不再重复。
  static String _resultOf(TaskRunEntry entry) => entry.answer.isNotEmpty ? entry.answer : entry.text;
}

/// 内容离屏幕两边的距离，同大标题。
const _inset = pageInset + Gap.xs;

/// 办的一次：用户的话、几步、结果、文件、办出的卡片。
class _Run extends StatelessWidget {
  const _Run({
    super.key,
    required this.words,
    required this.fileAt,
    required this.nav,
    this.given = const [],
    this.steps = const [],
    this.text = '',
    this.sources = const {},
    this.streaming = false,
    this.files = const [],
    this.cards,
  });

  final List<String> words;
  final List<File> given;
  final List<({String text, String? note, bool live})> steps;
  final String text;

  /// [text] 里标注得到的来源，按编号。
  final Map<String, ViewItem> sources;
  final bool streaming;
  final List<File> files;
  final Widget? cards;
  final File? Function(String path) fileAt;
  final TodayNav nav;

  @override
  Widget build(BuildContext context) {
    final citations = Citations.of(text, (id) => sources[id]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, file) in given.indexed)
          Padding(
            padding: EdgeInsets.fromLTRB(pageInset + 56, i == 0 ? Gap.l : Gap.xs, pageInset, 0),
            child: MadeFile(file),
          ),
        for (final (i, said) in words.indexed)
          if (said.isNotEmpty)
            Padding(
              key: ValueKey('said$i'),
              padding: EdgeInsets.only(top: i == 0 && given.isEmpty ? Gap.l : Gap.xs),
              child: UserBubble(said, color: context.colors.bubble, radius: Radii.card),
            ),
        if (steps.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(_inset, Gap.xl, _inset, 0),
            child: _Steps(steps),
          ),
        if (text.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: Gap.l),
            child: AnswerParts(
              parts: [TextPart(text)],
              streaming: streaming,
              citations: citations,
              fileAt: fileAt,
              nav: nav,
            ),
          ),
        if (!streaming && !citations.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(_inset, Gap.s, _inset, 0),
            child: SourcesRow(citations: citations),
          ),
        if (files.isNotEmpty)
          ChatAppear(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
              child: MadeFiles(files),
            ),
          ),
        ?cards,
      ],
    );
  }
}

/// 办过的几步，一条线串起来；正在做的那一步有光扫过。
class _Steps extends StatelessWidget {
  const _Steps(this.steps);

  static const _dot = 8.0;

  /// 圆点占的宽，线在它的正中。
  static const _lead = _dot + Gap.xs * 2;

  final List<({String text, String? note, bool live})> steps;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = context.type.body.copyWith(height: 22 / 15);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, step) in steps.indexed)
          ChatAppear(
            key: ValueKey(i),
            child: Stack(
              children: [
                if (i < steps.length - 1)
                  PositionedDirectional(
                    start: (_lead - 1.5) / 2,
                    top: 18,
                    bottom: -Gap.xs,
                    width: 1.5,
                    child: ColoredBox(color: c.border),
                  ),
                PositionedDirectional(
                  start: (_lead - _dot) / 2,
                  top: 7,
                  child: Container(
                    width: _dot,
                    height: _dot,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: step.note != null ? c.warning : step.live ? c.textPrimary : c.textTertiary,
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsetsDirectional.only(start: _lead + Gap.s, bottom: i == steps.length - 1 ? 0 : Gap.m + 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (step.live)
                        RucShimmerText(
                          step.text,
                          style: style,
                          base: c.textTertiary,
                          highlight: c.textPrimary,
                          maxLines: null,
                        )
                      else
                        Text(step.text, style: style),
                      if (step.note case final note?)
                        Text(note, style: context.type.rowMeta.copyWith(color: c.warning)),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
