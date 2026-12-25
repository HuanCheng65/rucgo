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
import '../../agent/tasks/task_result.dart';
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
import 'answer_markdown.dart' show plainText;
import 'chat/chat_frame.dart';
import 'chat/chat_input.dart';
import 'chat/chat_motion.dart';
import 'chat/chat_reply.dart';
import 'chat/chat_scroll.dart';
import 'chat/made_file.dart';
import 'citation_views.dart' show SourcesRow, showSources;
import 'fold_row.dart';
import 'step_lines.dart';
import 'streaming_text.dart';
import 'talk_sheet.dart';
import 'task_child.dart' show TaskCards;
import 'work_list.dart';

/// 主对话交办的一件事自己的页面。可以在这里接着说，办的途中可以停止。
///
/// 有了结果以后，结果排在上面，对话收在底部，拉上来看整段（见 `talk_sheet.dart`）；点结果里的一段，
/// 接着说的就是那一段。还没有结果时整页是对话。
class SpawnedPage extends ConsumerStatefulWidget {
  const SpawnedPage({super.key, required this.id, required this.name, required this.nav, this.showing});

  /// 从 [context] 那张卡展开，返回时收回去。
  static Future<void> open(BuildContext context, ChildPart part, {required TodayNav nav, String? showing}) => Navigator.of(context).push(
        RucExpandRoute<void>(
          origin: RucExpandRoute.originOf(context),
          radius: Radii.card,
          builder: (_) => SpawnedPage(id: part.id, name: part.name, nav: nav, showing: showing),
        ),
      );

  final String id;
  final String name;
  final TodayNav nav;

  /// 从哪一份结果点进来的，返回时回到来处；为空时先列出全部。
  final String? showing;

  @override
  ConsumerState<SpawnedPage> createState() => _SpawnedPageState();
}

/// 用户在界面上让停着的一件接着办：等于对它说「继续」。
Future<void> resumeSpawned(WidgetRef ref, String id) async {
  final l10n = L10n.of(ref.context);
  await _tell(ref, id, l10n.jobContinue);
}

Future<bool> _tell(WidgetRef ref, String id, String text, {List<File> files = const [], String? question, String? about, String? viewing}) async {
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
        words: UserWords(text: text, at: now, question: question, about: about, viewing: viewing),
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
    topLine: () => TalkSheet.topOf(context) + (_split ? TalkSheet.handleHeight : 0),
    busy: () => _running != null,
    onMeasured: (_) => _measureTalk(),
  );
  late final _input = ChatInput(vsync: this, voice: ref.read(voiceSessionProvider), context: _here);

  /// 能停止时顶栏右边有「停止」。
  final _stoppable = ValueNotifier(false);

  /// 正在办的那一次。停下以后留到记录读出来，中间不空一下。
  RunningTask? _running;

  /// 页面开着时刚办完的那一次：过程从正在办的样子收起来。
  DateTime? _landed;

  /// 说了话、它还没开始办的几句。
  final _said = <UserWords>[];

  /// 结果的各版；还没读出来为空。
  TaskResults? _results;

  /// 有几份结果时，正在看哪一份；为空时列出全部。
  late String? _chosen = widget.showing;

  /// 页面上显示的是哪一份；没有结果、列着全部时为空。
  String? _showing;

  /// 这一次先改到的是哪一份：换了就切过去给用户看。
  String? _touched;

  /// 点中的是结果里的哪一段。
  String? _picked;

  /// 结果与对话分成了上下两层。
  bool _split = false;
  TalkRest _rest = TalkRest.low;

  /// 对话的最后一组从哪开始。
  final _lastGroup = GlobalKey();

  /// 最后一次里，用户的话以下从哪开始。
  final _lastReply = GlobalKey();
  final _talk = GlobalKey();
  double _low = 0;
  double _min = 0;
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
      _touched = null;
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
    final now = ref.read(assistantClockProvider)();
    final about = _picked;
    setState(() {
      _said.add(UserWords(text: text, at: now, about: about, viewing: _showing));
      _picked = null;
      if (_rest == TalkRest.min) _rest = TalkRest.low;
    });
    _scroll.follow();
    await _tell(
      ref,
      widget.id,
      text,
      files: [for (final f in files) f.source],
      question: last != null && last.entry.end == TaskRunEnd.asking ? last.entry.text : null,
      about: about,
      viewing: _showing,
    );
  }

  /// 撤销结果的最后一次修改。主对话手里也有一份全文，要告诉它。
  Future<void> _undo() async {
    await undoTaskResult(ref, widget.id);
    if (!mounted) return;
    _chosen = _showing;
    ref.read(assistantChatProvider.notifier).note('用户撤销了「${widget.name}」结果的上一次修改，已恢复成修改前的内容。');
    final results = await ref.read(taskResultsProvider(widget.id).future);
    if (mounted) setState(() => _results = results);
  }

  /// 看哪一份；为空回到目录。
  void _view(String? path) => setState(() {
        _chosen = path;
        _picked = null;
      });

  void _pick(String text) => setState(() {
        _picked = _picked == text ? null : text;
        if (_picked != null && _rest == TalkRest.full) _rest = TalkRest.low;
      });

  /// 对话露出多少：最后一组露得全就露全，太长的露出末尾。
  void _measureTalk() {
    if (!_split) return;
    final top = ChatScroll.topOf(_lastGroup), end = ChatScroll.topOf(_scroll.endKey);
    if (top == null || end == null) return;
    final reserved = _scroll.reserved - TalkSheet.liftOf(context);
    final reply = ChatScroll.topOf(_lastReply);
    var shown = end - top + TalkSheet.handleHeight;
    // 整组放不下时从用户的话下面露起，气泡不会切掉一半：它的下沿正好藏在把手不透明的那段后面。
    if (shown > _mostTalk && reply != null) shown = end - reply + Gap.xl + Gap.m;
    final low = reserved + shown.clamp(_leastTalk, _mostTalk);
    final min = reserved + Gap.s;
    if ((low - _low).abs() < 0.5 && (min - _min).abs() < 0.5) return;
    setState(() {
      _low = low;
      _min = min;
    });
  }

  static const _leastTalk = 72.0;
  static const _mostTalk = 238.0;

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
    // 正在改的跟着变。
    final live = running?.results ?? const <String, String>{};
    final docs = {for (final d in _results?.docs ?? const <TaskResult>[]) d.path: d.text, ...live};
    if (live.keys.firstOrNull case final path? when path != _touched) {
      _touched = path;
      // 改的是以前交过的：切过去，看得到改在哪。
      if (_results?.docs.any((d) => d.path == path) ?? false) _chosen = path;
    }
    final showing = _showing = docs.length == 1
        ? docs.keys.single
        : docs.containsKey(_chosen)
        ? _chosen
        : null;
    final split = _split = docs.isNotEmpty;
    final resultSources = {
      ...sources,
      for (final d in _results?.docs ?? const <TaskResult>[])
        if (d.path == showing) ...d.sources,
      ...?running?.reply?.items,
    };
    final handed = [
      for (final (i, run) in runs.indexed)
        for (final path in run.entry.files)
          // 改过的文件只留最后交来的那一次。
          if (!runs.skip(i + 1).any((r) => r.entry.files.contains(path)))
            if (_fileAt(path) case final file?) (at: run.entry.at, file: file),
    ];
    final lastGroup = _said.isNotEmpty ? _Last.said : running != null ? _Last.running : _Last.run;
    Widget group(bool last) => SizedBox(key: last ? _lastGroup : null);
    // 停在半路的那一次。
    bool stoppedHere(int i) =>
        idle && i == runs.length - 1 && (stage == ChildStage.stopped || stage == ChildStage.failed);
    final talk = Column(
      key: _talk,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (split) const SizedBox(height: TalkSheet.handleHeight),
        if (_failed case final error?) RucFailure(error: error, onRetry: _load),
        for (final (i, run) in runs.indexed) ...[
          group(lastGroup == _Last.run && i == runs.length - 1),
          _Run(
            key: ValueKey(run.entry.at),
            replyKey: lastGroup == _Last.run && i == runs.length - 1 ? _lastReply : null,
            words: [?run.entry.said, ...run.entry.heard],
            given: [for (final path in run.entry.given) ?_fileAt(path)],
            steps: _linesOf(run.entry),
            work: _summary(l10n, run.entry) == null && !stoppedHere(i) ? const [] : _workOf(run.entry),
            stopped: stoppedHere(i),
            summary: _summary(l10n, run.entry),
            // 过程展开以后一截放不下，对话拉上来看。
            onOpen: () => setState(() => _rest = TalkRest.full),
            landed: run.entry.at == _landed,
            text: _textOf(run.entry),
            sources: sources,
            files: split ? const [] : [for (final h in handed) if (h.at == run.entry.at) h.file],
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
          group(lastGroup == _Last.running),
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
                replyKey: lastGroup == _Last.running ? _lastReply : null,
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
          group(lastGroup == _Last.said),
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
        SizedBox(key: _scroll.endKey, height: split ? Gap.xl : Gap.l),
      ],
    );
    final actions = [RucBarTextAction(label: l10n.assistantStop, shown: _stoppable, onPressed: _stop)];
    final files = [for (final h in handed) h.file];
    final bottom = _low + TalkSheet.liftOf(context);
    final sheet = TalkSheet(
      rest: _rest,
      onRest: (rest) => setState(() => _rest = rest),
      low: _low,
      min: _min,
      result: !split
          ? null
          : showing == null
          ? _Results(
              key: const ValueKey('all'),
              name: widget.name,
              docs: [
                for (final MapEntry(key: path, value: text) in docs.entries)
                  resultRow(text, name: widget.name, open: (_) => _view(path)),
              ],
              files: files,
              actions: actions,
              bottom: bottom,
            )
          : _Result(
              key: ValueKey(showing),
              text: docs[showing]!,
              name: widget.name,
              sources: resultSources,
              // 几份时文件列在目录里。
              files: docs.length == 1 ? files : const [],
              actions: actions,
              picked: _picked,
              onPick: _pick,
              bottom: bottom,
            ),
      talk: ChatFrame(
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
        over: _picked == null
            ? null
            : (
                icon: Icons.short_text_rounded,
                label: _picked!,
                cancel: l10n.messageQuoteCancel,
                onCancel: () => setState(() => _picked = null),
              ),
        onSend: _send,
        onStop: _stop,
        actions: actions,
        flat: split ? talk : null,
        slivers: split ? const [] : [SliverToBoxAdapter(child: talk)],
      ),
    );
    // 从目录点进去的，返回先回到目录。
    final inside = docs.length > 1 && showing != null && showing != widget.showing;
    return PopScope(
      canPop: !inside,
      onPopInvokedWithResult: (popped, _) => popped ? null : _view(null),
      child: sheet,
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

  /// 分成两层以后，全文在上面。
  String _brief(String text) => _split && longAnswer(text) != null ? briefOf(text) : text;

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

/// 内容离屏幕两边的距离，同大标题。
const _inset = pageInset + Gap.xs;

/// 对话的最后一组是哪一种。
enum _Last { run, running, said }

/// 「撤销」，或撤销以后写的「已撤销」。
class _Undo {
  const _Undo(this.onTap);
  const _Undo.done() : onTap = null;

  final VoidCallback? onTap;
}

/// 结果：标题、正文、来源、文件。点一段就是要说它。
class _Result extends StatelessWidget {
  const _Result({
    super.key,
    required this.text,
    required this.name,
    required this.sources,
    required this.files,
    required this.actions,
    required this.picked,
    required this.onPick,
    required this.bottom,
  });

  final String text;

  final String name;
  final Map<String, ViewItem> sources;
  final List<File> files;
  final List<Widget> actions;
  final String? picked;
  final ValueChanged<String> onPick;

  /// 底部被对话挡住多少。
  final double bottom;

  @override
  Widget build(BuildContext context) {
    final (:title, :body) = resultParts(text, name: name);
    final citations = Citations.of(body, (id) => sources[id]);
    return _under(
      context,
      bottom,
      RucPage(
        title: title,
        longTitle: true,
        keepBar: true,
        color: context.colors.surface,
        actions: actions,
        padding: const EdgeInsets.only(top: Gap.s),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: _inset),
            child: StreamingText(
              text: body,
              streaming: false,
              style: context.type.body.copyWith(color: context.colors.textPrimary),
              citations: citations,
              onCite: (n) => showSources(context, citations, focus: n),
              onPick: onPick,
              picked: picked,
            ),
          ),
          if (!citations.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(_inset, Gap.s, _inset, 0),
              child: SourcesRow(citations: citations),
            ),
          if (files.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
              child: MadeFiles(files, color: context.colors.background),
            ),
        ],
      ),
    );
  }
}

/// 交来几份时的目录：每份文档一行，文件跟在后面。
class _Results extends StatelessWidget {
  const _Results({super.key, required this.name, required this.docs, required this.files, required this.actions, required this.bottom});

  final String name;
  final List<MadeDoc> docs;
  final List<File> files;
  final List<Widget> actions;

  /// 底部被对话挡住多少。
  final double bottom;

  @override
  Widget build(BuildContext context) => _under(
        context,
        bottom,
        RucPage(
          title: name,
          longTitle: true,
          keepBar: true,
          color: context.colors.surface,
          actions: actions,
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0),
          children: [MadeFiles(files, docs: docs, color: context.colors.background)],
        ),
      );
}

/// 铺在对话下面的一页：滚到底时让开挡住的那一截。
Widget _under(BuildContext context, double bottom, Widget page) => MediaQuery(
      data: MediaQuery.of(context).copyWith(padding: MediaQuery.paddingOf(context).copyWith(bottom: bottom + Gap.l)),
      child: Scaffold(resizeToAvoidBottomInset: false, body: page),
    );

/// 目录里的一行：标题与正文开头。
MadeDoc resultRow(String text, {required String name, required void Function(BuildContext context) open}) {
  final (:title, :body) = resultParts(stripCites(text), name: name);
  return (title: title, preview: plainText(body).split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '').trim(), onTap: open);
}

/// 办的一次：用户的话、过程、结果、文件、办出的卡片。
class _Run extends StatelessWidget {
  const _Run({
    super.key,
    required this.words,
    required this.fileAt,
    required this.nav,
    this.replyKey,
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
    this.undo,
    this.cards,
    this.onOpen,
  });

  final List<UserWords> words;

  /// 挂在 [words] 与下面的过程、回答之间。
  final Key? replyKey;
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

  /// 这一次改了结果的。
  final _Undo? undo;
  final Widget? cards;
  final VoidCallback? onOpen;
  final File? Function(String path) fileAt;
  final TodayNav nav;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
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
        SizedBox(key: replyKey),
        if (steps.isNotEmpty || work.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(_inset, Gap.l, _inset, 0),
            child: _Landing(
              landed: landed,
              builder: (context, settled) {
                final summary = settled ? this.summary : null;
                return work.isEmpty
                    ? _Steps(steps, summary: summary, onOpen: onOpen)
                    : WorkList(work, thinking: thinking, summary: summary, stopped: stopped, onOpen: onOpen);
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
        if (undo case final undo?)
          Padding(
            padding: const EdgeInsets.fromLTRB(_inset, Gap.s, _inset, 0),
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
  const _Steps(this.steps, {this.summary, this.onOpen});

  /// 正在办时留着几步，正在做的算在内。
  static const _recent = 3;

  final List<StepLine> steps;
  final String? summary;

  /// 点开了收着的过程。
  final VoidCallback? onOpen;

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
          builder: (context) => FoldRow(label: label, open: _open, onTap: () {
            setState(() => _open = !_open);
            if (_open) widget.onOpen?.call();
          }),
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
