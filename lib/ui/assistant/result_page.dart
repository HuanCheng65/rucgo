import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../agent/citations.dart';
import '../../agent/followups.dart' show visibleAnswer;
import '../../agent/long_answer.dart' show briefOf;
import '../../agent/tasks/task_log.dart';
import '../../agent/tasks/task_result.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/page_transitions.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/assistant_config.dart' show attachNoticeProvider;
import '../../state/chat_drafts.dart';
import '../../state/child_now.dart';
import '../../state/tasks.dart';
import '../../state/voice.dart';
import '../today/tiles/tile_specs.dart' show TodayNav;
import 'answer_markdown.dart' show plainText;
import 'chat/chat_frame.dart';
import 'chat/chat_input.dart';
import 'chat/chat_scroll.dart';
import 'child_looks.dart' show childStatus;
import 'citation_views.dart' show SourcesRow, showSources;
import 'spawned_page.dart';
import 'streaming_text.dart';

/// 一件事的一份结果，整页看。点一段，接着说的就是那一段；说完在这里当场改，输入条上沿写着最近的
/// 一问一答，点它看这件事的整段对话（`spawned_page.dart`）。
class ResultPage extends ConsumerStatefulWidget {
  const ResultPage({super.key, required this.id, required this.name, required this.nav, this.path, this.fromTask = false});

  /// 从 [context] 那一行展开，返回时收回去。
  static Future<void> open(
    BuildContext context, {
    required String id,
    required String name,
    required TodayNav nav,
    String? path,
    bool fromTask = false,
  }) => Navigator.of(context).push(
        RucExpandRoute<void>(
          origin: RucExpandRoute.originOf(context),
          radius: Radii.card,
          builder: (_) => ResultPage(id: id, name: name, nav: nav, path: path, fromTask: fromTask),
        ),
      );

  final String id;

  /// 这件事的名字；结果里没有写标题时也用它。
  final String name;
  final TodayNav nav;

  /// 哪一份，为空时是最近交来或改过的。
  final String? path;

  /// 从这件事的页面点进来的：看对话就是返回。
  final bool fromTask;

  @override
  ConsumerState<ResultPage> createState() => _ResultPageState();
}

/// 最近的一问一答。[reply] 在办的时候是正在做的一步。
typedef _Exchange = ({String asked, String reply, bool working, DateTime? run});

class _ResultPageState extends ConsumerState<ResultPage> with TickerProviderStateMixin {
  BuildContext? _here() => mounted ? context : null;

  late final _scroll = ChatScroll(
    vsync: this,
    context: _here,
    topLine: () => MediaQuery.paddingOf(context).top + barHeight + Gap.s,
    busy: () => false,
  );
  late final _input = ChatInput(vsync: this, voice: ref.read(voiceSessionProvider), context: _here);
  late final RunningTasks _tasks = ref.read(runningTasksProvider);
  late final ChatDrafts _drafts = ref.read(chatDraftsProvider);

  /// 在 [ChatDrafts] 里与任务页分开：这里写的是对这份结果说的。
  String get _draftKey => '${widget.id}/result';

  TaskResults? _results;

  /// 正在办的那一次，留到结果重新读出来，中间不闪回改以前的。
  RunningTask? _running;

  /// 在这一页说的，还没有办完。
  String? _asked;

  /// 页面开着时办完的那一次。
  TaskRunEntry? _told;

  /// 点中的是哪一段。
  String? _picked;

  @override
  void initState() {
    super.initState();
    _input.restore(_drafts.of(_draftKey));
    _tasks.addListener(_onRunning);
    _running = _tasks.find(widget.id);
    // 从卡片点进来的，结果已经读过：第一帧就有内容。
    _results = ref.read(taskResultsProvider(widget.id)).value;
    unawaited(_load());
  }

  @override
  void dispose() {
    _tasks.removeListener(_onRunning);
    _scroll.dispose();
    _drafts.keep(_draftKey, _input.draft);
    _input.dispose();
    super.dispose();
  }

  Future<void> _load({bool ended = false}) async {
    if (ended) ref.invalidate(taskResultsProvider(widget.id));
    final results = await ref.read(taskResultsProvider(widget.id).future);
    final last = ended ? (await ref.read(taskStoreProvider).log(widget.id)).whereType<TaskRunEntry>().lastOrNull : null;
    if (!mounted) return;
    setState(() {
      _results = results;
      if (!ended || _tasks.busy(widget.id)) return;
      _running = null;
      _asked = null;
      _told = last;
    });
  }

  void _onRunning() {
    if (!mounted) return;
    final now = _tasks.find(widget.id);
    if (now != null) {
      if (!identical(now, _running)) setState(() => _running = now);
    } else if (!_tasks.busy(widget.id) && _running != null) {
      unawaited(_load(ended: true));
    }
  }

  String? get _path => widget.path ?? _results?.current?.path;

  Future<void> _send(String text) async {
    if (!_input.sendable(text)) return;
    final files = _input.files.take();
    if (files.isNotEmpty) ref.read(attachNoticeProvider.notifier).seen();
    _input.text.clear();
    final about = _picked;
    setState(() {
      _asked = text;
      _told = null;
      _picked = null;
    });
    final last = (await ref.read(taskStoreProvider).log(widget.id)).whereType<TaskRunEntry>().lastOrNull;
    if (!mounted) return;
    await tellSpawned(
      ref,
      widget.id,
      text,
      files: [for (final f in files) f.source],
      question: last?.end == TaskRunEnd.asking ? last!.text : null,
      about: about,
      viewing: _path,
    );
  }

  Future<void> _undo() async {
    final results = await undoSpawned(ref, widget.id, name: widget.name);
    if (!mounted) return;
    setState(() {
      _results = results;
      _told = null;
    });
  }

  void _openTask() => widget.fromTask
      ? Navigator.of(context).pop()
      : unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => SpawnedPage(id: widget.id, name: widget.name, nav: widget.nav)),
          ),
        );

  /// 分享成一份文件，来源编号只在 App 里有用，去掉。
  Future<void> _share(String title, String text) {
    final name = '${title.replaceAll(RegExp(r'[/\\:*?"<>|\n]'), ' ')}.md';
    return SharePlus.instance.share(
      ShareParams(
        files: [XFile.fromData(utf8.encode(resultReport(text, name: widget.name)), mimeType: 'text/markdown', name: name)],
        fileNameOverrides: [name],
      ),
    );
  }

  _Exchange? _exchange(L10n l10n) {
    if (_running ?? _asked case final now?) {
      final running = now is RunningTask ? now : null;
      final step = ref.watch(spawnedNowProvider(widget.id));
      return (
        asked: _asked ?? running?.words.lastOrNull?.text ?? '',
        reply: step?.stage == ChildStage.working ? childStatus(l10n, step!) : l10n.jobWorking,
        working: true,
        run: null,
      );
    }
    if (_told case final told?) {
      return (
        asked: [?told.said, ...told.heard].lastOrNull?.text ?? '',
        reply: plainText(briefOf(stripCites(visibleAnswer(told.text)))).trim(),
        working: false,
        run: told.at,
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final running = _running;
    if (running == null) return _page(context);
    return ListenableBuilder(listenable: running, builder: (context, _) => _page(context));
  }

  Widget _page(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final path = _path;
    final saved = _results?.docs.where((d) => d.path == path).firstOrNull;
    final text = _running?.results[path] ?? saved?.text ?? '';
    final (:title, :body) = resultParts(text, name: widget.name);
    final sources = {...?saved?.sources, ...?_running?.reply?.items};
    final citations = Citations.of(body, (id) => sources[id]);
    final exchange = _exchange(l10n);
    return ChatFrame(
      scroll: _scroll,
      input: _input,
      title: title,
      color: c.surface,
      keepBar: true,
      latestAside: true,
      ready: true,
      empty: false,
      busy: false,
      intro: false,
      hint: l10n.messageReply,
      onSend: _send,
      onStop: () => stopSpawned(ref, widget.id, name: widget.name),
      above: exchange == null
          ? null
          : _ExchangeBar(
              exchange,
              onTap: _openTask,
              onUndo: exchange.run != null && _results?.undoable == exchange.run && saved?.run == exchange.run ? _undo : null,
            ),
      over: switch (_picked) {
        null => null,
        final picked => (
            icon: Icons.short_text_rounded,
            label: picked,
            cancel: l10n.messageQuoteCancel,
            onCancel: () => setState(() => _picked = null),
          ),
      },
      actions: [
        if (text.isNotEmpty) RucBarAction(icon: Icons.share_outlined, tooltip: l10n.webShare, onPressed: () => _share(title, text)),
      ],
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                StreamingText(
                  text: body,
                  streaming: false,
                  style: context.type.body.copyWith(color: c.textPrimary),
                  citations: citations,
                  onCite: (n) => showSources(context, citations, focus: n),
                  onPick: (text) => setState(() => _picked = _picked == text ? null : text),
                  picked: _picked,
                ),
                RucMaybe(
                  child: citations.isEmpty
                      ? null
                      : Padding(padding: const EdgeInsets.only(top: Gap.s), child: SourcesRow(citations: citations)),
                ),
                SizedBox(key: _scroll.endKey, height: Gap.l),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 输入条上沿的一问一答：上面一行是说的话，下面是正在做的一步或它的回答，右边「撤销」。
class _ExchangeBar extends StatelessWidget {
  const _ExchangeBar(this.exchange, {required this.onTap, this.onUndo});

  final _Exchange exchange;
  final VoidCallback onTap;
  final VoidCallback? onUndo;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final style = t.body.copyWith(height: 22 / 15, color: c.textPrimary);
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border, width: 0.5))),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              hint: l10n.jobOpen,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(Gap.l + 2, Gap.m, Gap.m, Gap.m),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (exchange.asked.isNotEmpty)
                        Text(exchange.asked, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                      RucSwitcher(
                        fast: true,
                        alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
                        child: exchange.working
                            ? RucShimmerText(
                                exchange.reply,
                                key: ValueKey(exchange.reply),
                                style: style,
                                base: c.textTertiary,
                                highlight: c.textPrimary,
                              )
                            : Text(
                                exchange.reply,
                                key: ValueKey(exchange.reply),
                                style: style,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // 撤销以后让出地方，左边的字跟着补上。淡出的途中再点不算。
          IgnorePointer(
            ignoring: onUndo == null,
            child: RucSwitcher(
              resize: true,
              alignment: Alignment.centerRight,
              child: switch (onUndo) {
                null => const SizedBox.shrink(),
                final undo =>
                  Semantics(
                    button: true,
                    child: RucPressScale(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: undo,
                        child: SizedBox(
                          height: 44,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: Gap.m),
                            child: Center(widthFactor: 1, child: Text(l10n.assistantUndo, style: t.button.copyWith(fontSize: 15))),
                          ),
                        ),
                      ),
                    ),
                  ),
              },
            ),
          ),
          const SizedBox(width: Gap.xs),
        ],
      ),
    );
  }
}
