import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../agent/agents.dart';
import '../../agent/citations.dart';
import '../../agent/followups.dart' show visibleAnswer;
import '../../agent/tasks/task.dart' show UserWords;
import '../../agent/long_answer.dart';
import '../../agent/speech.dart' show SaidMessage;
import '../../agent/tasks/task_log.dart';
import '../../agent/tasks/task_result.dart';
import '../../agent/views.dart' show ViewItem;
import '../../agent/tools/message_agent.dart' show messageAgentName;
import '../../agent/workspace.dart' show fileInWorkspace;
import '../../design/floating.dart';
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
import '../booking/room_timeline.dart' show clockText;
import '../today/tiles/tile_specs.dart' show TodayNav;
import 'answer_markdown.dart' show plainText;
import 'chat/chat_frame.dart';
import 'chat/chat_input.dart';
import 'chat/chat_motion.dart';
import 'chat/chat_reply.dart';
import 'chat/chat_scroll.dart';
import 'chat/made_file.dart';
import 'citation_views.dart' show SourcesRow, showSources;
import 'fold_row.dart';
import 'result_page.dart';
import 'step_lines.dart';
import 'streaming_text.dart';
import 'task_child.dart' show TaskCards;
import 'work_list.dart';

/// 主对话交办的一件事自己的页面。可以在这里接着说，办的途中可以停止。
///
/// 最上面是名字、现在怎么样了和结果，结果一份一行，点开在另一页看（`result_page.dart`）；下面是从头到尾的
/// 对话。看过、满意了，由用户按「完成」。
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
  await tellSpawned(ref, id, l10n.jobContinue);
}

/// 撤销结果的最后一次修改。主对话手里也有一份全文，要告诉它。
Future<TaskResults> undoSpawned(WidgetRef ref, String id, {required String name}) async {
  await undoTaskResult(ref, id);
  ref.read(assistantChatProvider.notifier).note('用户撤销了「$name」结果的上一次修改，已恢复成修改前的内容。');
  return ref.read(taskResultsProvider(id).future);
}

/// 停下来：主对话那边也要知道，免得以为还在办。
void stopSpawned(WidgetRef ref, String id, {required String name}) {
  ref.read(runningTasksProvider).find(id)?.stop();
  ref.read(assistantChatProvider.notifier).note('用户停止了「$name」。');
}

/// 用户在它自己的页面上说的话。它停下来问的，带上问的是什么。
Future<void> tellSpawned(WidgetRef ref, String id, String text, {List<File> files = const [], String? question, String? about, String? viewing}) async {
  final agents = ref.read(agentsProvider);
  final now = ref.read(assistantClockProvider)();
  final task = await ref.read(taskStoreProvider).get(id);
  final record = task == null ? null : await agents.latest(agentTypeOf(task), id);
  if (record == null) return;
  unawaited(
    agents.send(
      AgentMessage(
        from: AgentAddress.main,
        to: record.id,
        at: now,
        words: UserWords(text: text, at: now, question: question, about: about, viewing: viewing),
        files: files.isEmpty ? const [] : await agents.accept(record, files),
      ),
    ),
  );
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

  /// 正在办的那一次。停下以后留到记录读出来，中间不空一下。
  RunningTask? _running;

  /// 页面开着时刚办完的那一次：过程从正在办的样子收起来。
  DateTime? _landed;

  /// 说了话、它还没开始办的几句。
  final _said = <UserWords>[];

  /// 结果的各版；还没读出来为空。
  TaskResults? _results;

  /// 有能单独打开看的结果。
  bool _hasDocs = false;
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
    super.dispose();
  }

  late final RunningTasks _tasks = ref.read(runningTasksProvider);

  Future<void> _load() async {
    final l10n = L10n.of(context);
    final notifier = ref.read(_chat.notifier)..mainCampus = l10n.campusMain;
    try {
      await notifier.loadTask(l10n);
      if (!mounted) return;
      ref.invalidate(taskResultsProvider(widget.id));
      final results = await ref.read(taskResultsProvider(widget.id).future);
      if (!mounted) return;
      _results = results;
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
    final now = ref.read(assistantClockProvider)();
    setState(() {
      _said.add(UserWords(text: text, at: now));
    });
    _scroll.follow();
    await tellSpawned(
      ref,
      widget.id,
      text,
      files: [for (final f in files) f.source],
      question: last != null && last.entry.end == TaskRunEnd.asking ? last.entry.text : null,
    );
  }

  Future<void> _undo() async {
    final results = await undoSpawned(ref, widget.id, name: widget.name);
    if (mounted) setState(() => _results = results);
  }

  Future<void> _finish() async {
    await reviewTask(ref, widget.id);
    if (!mounted) return;
    final results = await ref.read(taskResultsProvider(widget.id).future);
    if (mounted) setState(() => _results = results);
  }

  void _stop() => stopSpawned(ref, widget.id, name: widget.name);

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
    final next = ref.watch(taskUpcomingProvider(widget.id)).value;
    // 接着办的那一次还会标注以前找到的来源。
    final sources = {for (final run in runs) ...run.entry.sources};
    final idle = running == null && _said.isEmpty;
    // 正在改的跟着变。
    final live = running?.results ?? const <String, String>{};
    final docs = {for (final d in _results?.docs ?? const <TaskResult>[]) d.path: d.text, ...live};
    _hasDocs = docs.isNotEmpty;
    final handed = [
      for (final (i, run) in runs.indexed)
        for (final path in run.entry.files)
          // 改过的文件只留最后交来的那一次。
          if (!runs.skip(i + 1).any((r) => r.entry.files.contains(path)))
            if (_fileAt(path) case final file?) (at: run.entry.at, file: file),
    ];
    // 停在半路的那一次。
    bool stoppedHere(int i) =>
        idle && i == runs.length - 1 && (stage == ChildStage.stopped || stage == ChildStage.failed);
    final talk = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_failed case final error?) RucFailure(error: error, onRetry: _load),
        for (final (i, run) in runs.indexed) ...[
          _Run(
            key: ValueKey(run.entry.at),
            woke: run.entry.said == null ? run.entry.at : null,
            words: [?run.entry.said, ...run.entry.heard],
            given: [for (final path in run.entry.given) ?_fileAt(path)],
            steps: _linesOf(run.entry),
            work: _summary(l10n, run.entry) == null && !stoppedHere(i) ? const [] : _workOf(run.entry),
            stopped: stoppedHere(i),
            summary: _summary(l10n, run.entry),
            landed: run.entry.at == _landed,
            text: _textOf(run.entry),
            sources: sources,
            fileAt: _fileAt,
            nav: widget.nav,
            undo: _results?.undone.contains(run.entry.at) ?? false
                ? const _Undo.done()
                : idle && _results?.undoable == run.entry.at
                ? _Undo(_undo)
                : null,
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
        ],
        if (running != null) ...[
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
                woke: running.woken ? running.since : null,
                words: running.words,
                given: [for (final path in running.files) ?_fileAt(path)],
                steps: [...steps, ?thinking],
                work: work,
                thinking: thinking,
                text: over ? _brief(_lastSaid(reply)) : '',
                sources: {...sources, ...?reply?.items},
                fileAt: _fileAt,
                nav: widget.nav,
              );
            },
          ),
        ],
        if (_said.isNotEmpty) ...[
          _Run(words: _said, fileAt: _fileAt, nav: widget.nav),
        ],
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
              child: Wrap(
                spacing: Gap.s,
                runSpacing: Gap.s,
                children: [
                  ChatOption(label: l10n.jobContinue, height: 44, primary: true, onTap: () => _send(l10n.jobContinue)),
                  if (last?.error case final error?)
                    ChatOption(label: l10n.actionCopyError, height: 44, onTap: () => copyError(context, error)),
                ],
              ),
            ),
          ),
        SizedBox(key: _scroll.endKey, height: Gap.l),
      ],
    );
    // 刚说了话，还没开始办的也算在办。
    final at = idle ? stage : ChildStage.working;
    final reviewed = _results?.reviewed ?? false;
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
      actions: [
        RucSwitcher(
          glass: true,
          scale: true,
          alignment: Alignment.centerRight,
          child: _tasks.find(widget.id) != null
              ? _BarPill(key: const ValueKey('stop'), l10n.assistantStop, onTap: _stop)
              : at == ChildStage.done && _results != null && !reviewed && (next == null || docs.length + handed.length > 0)
              ? _BarPill(key: const ValueKey('finish'), l10n.jobFinish, primary: true, onTap: _finish)
              : const SizedBox(key: ValueKey('none')),
        ),
      ],
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Stage(at, reviewed: reviewed, waiting: next != null && docs.isEmpty && handed.isEmpty),
              RucExpand(
                open: next != null && idle,
                builder: (context) => next == null
                    ? const SizedBox.shrink()
                    : Container(
                        alignment: AlignmentDirectional.centerStart,
                        padding: const EdgeInsets.fromLTRB(_inset, Gap.xs, _inset, 0),
                        child: Text(
                          switch (next.reason) {
                            final reason? => l10n.jobNextFor(_moment(l10n, next.at), reason),
                            null => l10n.jobNext(_moment(l10n, next.at)),
                          },
                          style: context.type.rowMeta.copyWith(color: context.colors.textSecondary),
                        ),
                      ),
              ),
              if (docs.length + handed.length > 0)
                ChatAppear(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, Gap.xs),
                    child: MadeFiles(
                      [for (final h in handed) h.file],
                      docs: [
                        for (final MapEntry(key: path, value: text) in docs.entries)
                          resultRow(
                            text,
                            name: widget.name,
                            updated: !reviewed && (_results?.updated.contains(path) ?? false),
                            open: (row) => unawaited(
                              ResultPage.open(row, id: widget.id, name: widget.name, nav: widget.nav, path: path, fromTask: true),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              talk,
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

  /// 它说的话，带着来源标注。结果全文在上面，这里只留前面几句。
  String _textOf(TaskRunEntry entry) {
    final text = entry.answer.isNotEmpty ? entry.answer : entry.text;
    return longResult(entry) == null ? _titled(text) : _brief(text);
  }

  /// 有结果的，全文在那一份里。
  String _brief(String text) => _hasDocs && longAnswer(text) != null ? briefOf(text) : text;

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

  /// 过程收起来以后的那一行；一步都没做的为空，过程也不用画。
  static String? _summary(L10n l10n, TaskRunEntry entry) {
    final n = entry.calls > 0 ? entry.calls : entry.steps.length;
    if (n == 0) return null;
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

/// 「12月28日 08:00」，今天的只写时刻。
String _moment(L10n l10n, DateTime at) {
  final now = DateTime.now();
  final clock = clockText(Duration(hours: at.hour, minutes: at.minute));
  return DateUtils.isSameDay(at, now) ? clock : '${l10n.taskDay(at)} $clock';
}

/// 内容离屏幕两边的距离，同大标题。
const _inset = pageInset + Gap.xs;

/// 名字下面的一行：现在怎么样了。
class _Stage extends StatelessWidget {
  const _Stage(this.stage, {required this.reviewed, this.waiting = false});

  /// 还没读出来为空。
  final ChildStage? stage;
  final bool reviewed;

  /// 还没有结果可看，定了以后再办。
  final bool waiting;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final (label, color) = switch (stage) {
      null => ('', c.textSecondary),
      ChildStage.working => (l10n.jobWorking, c.textPrimary),
      ChildStage.asking => (l10n.jobAsking, c.warning),
      ChildStage.done when waiting => (l10n.jobWaiting, c.textSecondary),
      ChildStage.done when reviewed => (l10n.jobDone, c.textSecondary),
      ChildStage.done => (l10n.jobToReview, c.positive),
      ChildStage.stopped => (l10n.jobStopped, c.textSecondary),
      ChildStage.failed => (l10n.jobFailed, c.warning),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _inset),
      child: RucSwitcher(
        fast: true,
        alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
        child: Text(
          label,
          key: ValueKey(label),
          style: context.type.label.copyWith(color: color, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

/// 顶栏右边的一颗：「停止」是玻璃，「完成」是实心。
class _BarPill extends StatelessWidget {
  const _BarPill(this.label, {super.key, required this.onTap, this.primary = false});

  final String label;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l + 2),
      child: Center(
        widthFactor: 1,
        child: Text(
          label,
          maxLines: 1,
          style: context.type.button.copyWith(fontSize: 15, color: primary ? c.background : c.textPrimary),
        ),
      ),
    );
    return Semantics(
      button: true,
      child: RucPressScale(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Padding(
            // 与顶栏的其他按钮一样，两边各留 2。
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: primary
              ? Container(
                  height: 44,
                  decoration: ShapeDecoration(color: c.textPrimary, shape: const StadiumBorder()),
                  child: text,
                )
              : GlassContainer(
                  useOwnLayer: true,
                  settings: rucReduceTransparency(context) ? floatingGlassSettings(context) : null,
                  height: 44,
                  shape: const LiquidRoundedSuperellipse(borderRadius: 22),
                  child: text,
                ),
          ),
        ),
      ),
    );
  }
}

/// 「撤销」，或撤销以后写的「已撤销」。
class _Undo {
  const _Undo(this.onTap);
  const _Undo.done() : onTap = null;

  final VoidCallback? onTap;
}

/// 一份结果的一行：标题与正文开头。
MadeDoc resultRow(String text, {required String name, required void Function(BuildContext context) open, bool updated = false}) {
  final (:title, :body) = resultParts(stripCites(text), name: name);
  return (title: title, preview: plainText(body).split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '').trim(), updated: updated, onTap: open);
}

/// 办的一次：用户的话、过程、结果、文件、办出的卡片。
class _Run extends StatelessWidget {
  const _Run({
    super.key,
    required this.words,
    required this.fileAt,
    required this.nav,
    this.woke,
    this.given = const [],
    this.steps = const [],
    this.work = const [],
    this.thinking,
    this.stopped = false,
    this.landed = false,
    this.summary,
    this.text = '',
    this.sources = const {},
    this.undo,
    this.cards,
  });

  /// 到了时间、有了新记录自己醒来的，那一刻。用户叫它办的为空。
  final DateTime? woke;
  final List<UserWords> words;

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

  /// 这一次改了结果的。
  final _Undo? undo;
  final Widget? cards;
  final File? Function(String path) fileAt;
  final TodayNav nav;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final citations = Citations.of(text, (id) => sources[id]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (woke case final woke?)
          Padding(
            padding: const EdgeInsets.fromLTRB(_inset, Gap.xl, _inset, 0),
            child: Text(
              _moment(l10n, woke),
              textAlign: TextAlign.center,
              style: context.type.rowMeta.copyWith(color: context.colors.textSecondary),
            ),
          ),
        for (final (i, file) in given.indexed)
          Padding(
            padding: EdgeInsets.fromLTRB(pageInset + 56, i == 0 ? Gap.l : Gap.xs, pageInset, 0),
            child: MadeFile(file),
          ),
        for (final (i, said) in words.indexed)
          if (said.text.isNotEmpty)
            Padding(
              key: ValueKey('said$i'),
              padding: EdgeInsets.only(top: i == 0 && given.isEmpty ? Gap.l : Gap.xs),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: Gap.xs,
                children: [
                  if (said.about case final about?)
                    Padding(
                      padding: const EdgeInsets.only(left: pageInset + 56, right: _inset),
                      child: Text(
                        about,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: context.type.rowMeta.copyWith(color: context.colors.textSecondary),
                      ),
                    ),
                  UserBubble(said.text, color: context.colors.bubble, radius: Radii.card),
                ],
              ),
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
            child: Padding(
              padding: const EdgeInsets.only(left: pageInset, right: 36),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
                  decoration: ShapeDecoration(color: context.colors.surface, shape: rucShape(Radii.card)),
                  child: StreamingText(
                    text: text.trim(),
                    streaming: false,
                    compact: true,
                    style: context.type.body.copyWith(color: context.colors.textPrimary),
                    citations: citations,
                    onCite: (n) => showSources(context, citations, focus: n),
                  ),
                ),
              ),
            ),
          ),
        if (!citations.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(_inset, Gap.s, _inset, 0),
            child: SourcesRow(citations: citations),
          ),
        if (undo case final undo?)
          Padding(
            padding: EdgeInsets.fromLTRB(undo.onTap == null ? _inset : pageInset, Gap.s, _inset, 0),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: undo.onTap == null
                  ? Text(l10n.assistantUndone, style: context.type.rowMeta.copyWith(color: context.colors.textSecondary))
                  : ChatOption(label: l10n.assistantUndo, height: 44, onTap: undo.onTap!),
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
            builder: (context) {
              final line = _Step(step, last: i == steps.length - 1);
              // 新做的一步才淡入；点开看以前的，跟着展开就够了。
              return widget.summary == null && !_open ? ChatAppear(child: line) : line;
            },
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
