import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agents.dart';
import '../../agent/citations.dart';
import '../../agent/followups.dart' show visibleAnswer;
import '../../agent/tasks/task.dart' show UserWords;
import '../../agent/long_answer.dart';
import '../../agent/speech.dart' show SaidMessage;
import '../../agent/tasks/task_log.dart';
import '../../agent/views.dart' show TextPart, ViewItem;
import '../../agent/tools/message_agent.dart' show messageAgentName;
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
import 'chat/chat_frame.dart';
import 'chat/chat_input.dart';
import 'chat/chat_motion.dart';
import 'chat/chat_reply.dart';
import 'chat/chat_scroll.dart';
import 'chat/made_file.dart';
import 'citation_views.dart' show SourcesRow;
import 'fold_row.dart';
import 'step_lines.dart';
import 'task_child.dart' show TaskCards;
import 'work_list.dart';

/// 主对话交办的一件事自己的页面：用户说了什么、结果全文、交来的文件，过程收成一行。可以在这里接着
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

  /// 页面开着时刚办完的那一次：过程从正在办的样子收起来。
  DateTime? _landed;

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
      if (_tasks.busy(widget.id)) return;
      _landed = _running != null ? _runs().lastOrNull?.entry.at : null;
      _running = null;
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
    } else {
      // 停下了，还在等主对话把结果告诉用户：结果先放出来。
      setState(() {});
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
                  steps: _linesOf(run.entry),
                  work: _workOf(run.entry),
                  stopped: idle && i == runs.length - 1 && (stage == ChildStage.stopped || stage == ChildStage.failed),
                  summary: _summary(l10n, run.entry),
                  landed: run.entry.at == _landed,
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
                    final trace = reply?.trace ?? const [];
                    final work = workParts(l10n, trace, from: running.unfinished);
                    final steps = work.isEmpty ? stepLines(l10n, trace) : [for (final w in work) ...w.lines];
                    final over = _tasks.find(widget.id) == null;
                    final thinking = !over && stage == ChildStage.working && !steps.any((s) => s.live)
                        ? (text: l10n.assistantThinking, denied: null, live: true, count: 0)
                        : null;
                    return _Run(
                      words: [for (final w in running.words) w.text],
                      given: [for (final path in running.files) ?_fileAt(path)],
                      steps: [...steps, ?thinking],
                      work: work,
                      thinking: thinking,
                      text: over ? _lastSaid(reply) : '',
                      sources: {...sources, ...?reply?.items},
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

  static List<StepLine> _linesOf(TaskRunEntry entry) =>
      [for (final s in entry.steps) (text: s.text, denied: s.denied, live: false, count: 1)];

  static List<WorkPart> _workOf(TaskRunEntry entry) {
    final lines = _linesOf(entry).iterator;
    return [
      for (final w in entry.work)
        (step: w.step, lines: [for (var i = 0; i < w.steps && lines.moveNext(); i++) lines.current]),
    ];
  }

  /// 带来源标注的那份。
  static String _resultOf(TaskRunEntry entry) => _titled(entry.answer.isNotEmpty ? entry.answer : entry.text);

  /// 第一行加粗的标题照标题排。
  static String _titled(String text) => switch (longAnswer(text)) {
        (lead: '', :final title, :final body) => '## $title\n\n$body',
        _ => text,
      };

  /// 停下前发给主对话的最后一条，没有发的是它直接写的话。
  static String _lastSaid(ReplyTurn? reply) {
    final sent = reply?.steps.where((s) => s.call.name == messageAgentName).lastOrNull;
    return _titled((sent == null ? null : SaidMessage.read(sent.call.arguments)?.text) ?? visibleAnswer(reply?.text ?? ''));
  }

  static String _summary(L10n l10n, TaskRunEntry entry) {
    final n = entry.calls > 0 ? entry.calls : entry.steps.length;
    return switch (entry.took) {
      final took? when took.inSeconds > 0 => l10n.jobStepsTook(n, _length(l10n, took)),
      _ => l10n.jobSteps(n),
    };
  }

  static String _length(L10n l10n, Duration took) => switch (took.inMinutes) {
        0 => l10n.assistantTraceSeconds(took.inSeconds),
        final m when m < 60 => l10n.scheduleMinutes(m),
        final m => l10n.scheduleHoursMinutes(m ~/ 60, m % 60),
      };
}

/// 内容离屏幕两边的距离，同大标题。
const _inset = pageInset + Gap.xs;

/// 办的一次：用户的话、过程、结果、文件、办出的卡片。
class _Run extends StatelessWidget {
  const _Run({
    super.key,
    required this.words,
    required this.fileAt,
    required this.nav,
    this.given = const [],
    this.steps = const [],
    this.work = const [],
    this.thinking,
    this.stopped = false,
    this.landed = false,
    this.summary,
    this.text = '',
    this.sources = const {},
    this.files = const [],
    this.cards,
  });

  final List<String> words;
  final List<File> given;
  final List<StepLine> steps;

  /// 列了清单的，[steps] 归在各项下面。
  final List<WorkPart> work;

  /// 两步之间，正在想。
  final StepLine? thinking;

  /// 停在半路，还没接着办。
  final bool stopped;

  /// 刚办完：先画正在办的样子，再收起。
  final bool landed;

  /// 办完了：过程只留这一行。正在办的为空。
  final String? summary;
  final String text;

  /// [text] 里标注得到的来源，按编号。
  final Map<String, ViewItem> sources;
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
        if (steps.isNotEmpty || work.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(_inset, Gap.l, _inset, 0),
            child: _Landing(
              landed: landed,
              builder: (context, settled) {
                final summary = settled ? this.summary : null;
                return work.isEmpty
                    ? _Steps(steps, summary: summary)
                    : WorkList(work, thinking: thinking, summary: summary, stopped: stopped);
              },
            ),
          ),
        if (text.trim().isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: summary == null || steps.isEmpty ? Gap.l : Gap.xs),
            child: AnswerParts(
              parts: [TextPart(text)],
              streaming: false,
              citations: citations,
              fileAt: fileAt,
              nav: nav,
            ),
          ),
        if (!citations.isEmpty)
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

/// [landed] 时第一帧还没落定，下一帧落定。
class _Landing extends StatefulWidget {
  const _Landing({required this.landed, required this.builder});

  final bool landed;
  final Widget Function(BuildContext context, bool settled) builder;

  @override
  State<_Landing> createState() => _LandingState();
}

class _LandingState extends State<_Landing> {
  late bool _settled = !widget.landed;

  @override
  void initState() {
    super.initState();
    if (_settled) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _settled = true);
    });
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _settled);
}

/// 过程：办完以后收成一行；正在办时留着最近几步，更早的收成一行。点那一行全部展开。
class _Steps extends StatefulWidget {
  const _Steps(this.steps, {this.summary});

  /// 正在办时留着几步，正在做的算在内。
  static const _recent = 3;

  final List<StepLine> steps;
  final String? summary;

  @override
  State<_Steps> createState() => _StepsState();
}

class _StepsState extends State<_Steps> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final steps = widget.steps;
    final hidden = widget.summary != null ? steps.length : (steps.length - _Steps._recent).clamp(0, steps.length);
    final label = widget.summary ?? l10n.jobEarlierSteps(steps.take(hidden).fold(0, (n, s) => n + s.count));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RucExpand(
          open: hidden > 0,
          builder: (context) => FoldRow(label: label, open: _open, onTap: () => setState(() => _open = !_open)),
        ),
        for (final (i, step) in steps.indexed)
          RucExpand(
            key: ValueKey(i),
            open: _open || i >= hidden,
            builder: (context) => ChatAppear(child: _Step(step, last: i == steps.length - 1)),
          ),
        // 与下面的结果隔开。
        RucExpand(open: _open && widget.summary != null, builder: (_) => const SizedBox(height: Gap.l)),
      ],
    );
  }
}

/// 一步，与下一步之间连着线；正在做的那一步有光扫过。
class _Step extends StatelessWidget {
  const _Step(this.step, {required this.last});

  static const _dot = 8.0;

  /// 圆点占的宽，线在它的正中。
  static const _lead = _dot + Gap.xs * 2;

  final StepLine step;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = context.type.body.copyWith(height: 22 / 15);
    return Stack(
      children: [
        PositionedDirectional(
          start: (_lead - 1.5) / 2,
          top: 18,
          bottom: 0,
          width: 1.5,
          child: last ? const SizedBox.shrink() : ColoredBox(color: c.border),
        ),
        PositionedDirectional(
          start: (_lead - _dot) / 2,
          top: 7,
          child: Container(
            width: _dot,
            height: _dot,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: step.denied != null ? c.warning : step.live ? c.textPrimary : c.textTertiary,
            ),
          ),
        ),
        Padding(
          padding: EdgeInsetsDirectional.only(start: _lead + Gap.s, bottom: last ? 0 : Gap.m + 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (step.live)
                RucShimmerText(step.text, style: style, base: c.textTertiary, highlight: c.textPrimary, maxLines: null)
              else
                Text(step.text, style: style),
              if (step.denied case final note?) Text(note, style: context.type.rowMeta.copyWith(color: c.warning)),
            ],
          ),
        ),
      ],
    );
  }
}
