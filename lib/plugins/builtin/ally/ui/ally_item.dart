import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../agent/agents.dart';
import '../../../../agent/citations.dart';
import '../../../../agent/followups.dart' show visibleAnswer;
import '../../../../agent/quoted.dart';
import '../../../../agent/results.dart';
import '../../../../agent/views.dart';
import '../../../../design/menu.dart';
import '../../../../design/motion_kit.dart';
import '../../../../design/sheet.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../../../../state/assistant.dart';
import '../../../../state/child_now.dart';
import '../../../../ui/assistant/answer_markdown.dart';
import '../../../../ui/assistant/assistant_labels.dart' show stepDone;
import '../../../../ui/assistant/chat/attachments.dart' show SentFilesView;
import '../../../../ui/assistant/chat/chat_item.dart';
import '../../../../ui/assistant/chat/chat_motion.dart' show ChatAppear;
import '../../../../ui/assistant/chat/chat_reply.dart';
import '../../../../ui/assistant/chat/made_file.dart';
import '../../../../ui/assistant/child_looks.dart';
import '../../../../ui/assistant/child_views.dart';
import '../../../../ui/assistant/citation_views.dart' show showSources;
import '../../../../ui/assistant/remi.dart';
import '../../../../ui/assistant/result_cards.dart';
import '../../../../ui/assistant/step_trace.dart' show StepTimeline;
import '../../../../ui/assistant/streaming_text.dart';
import '../../../../ui/assistant/view_components.dart';
import '../settings.dart';
import '../welcome.dart';
import 'ally_intro.dart';
import 'bubble.dart';
import 'long_answer.dart';

/// 同一方接着说的两条之间、换了一方之间空多少。
const _near = Gap.xs;
const _apart = Gap.l + 2;

/// 第 [i] 条上面空多少。[before] 是第一条接在谁后面；[breaks] 里的上面写着日期，不再空。
double itemGap(List<ChatTurn> turns, int i, {ChatTurn? before, required Set<int> breaks}) {
  final last = i == 0 ? before : turns[i - 1];
  if (last == null || breaks.contains(i)) return 0;
  final turn = turns[i];
  if (turn is UserTurn || last is UserTurn) return _apart;
  // 换了一件事说。
  return _childOf(turn)?.subject == _childOf(last)?.subject && !_titled(turn) ? _near : _apart;
}

/// 这一条只说一件单独办的事时，是哪件。
ChildPart? _childOf(ChatTurn? turn) => switch (turn) { ReplyTurn(children: [final one]) => one, _ => null };

/// 主动说的几种：气泡顶上写是什么，与上一条隔开。
bool _titled(ChatTurn turn) => turn is ReplyTurn && (turn.source == briefingSource || turn.source == changesSource);

/// Remi Ally 的对话里的一条：双方都是气泡，单独办的事、文件、长内容各是一张卡。
class AllyItem extends ConsumerWidget {
  const AllyItem({
    super.key,
    required this.item,
    required this.before,
    required this.isLatest,
    required this.jobKey,
    required this.onQuote,
    this.chat,
    this.fresh = false,
  });

  final ChatItem item;

  /// 上面那一条。
  final ChatTurn? before;

  /// 只留一张的卡片、文件（见 [lastTold]），最后说到它的是不是这一条。
  final bool Function(String subject) isLatest;

  /// 单独办的那件事的卡片在哪：滑出视线时输入条上方要留一枚。
  final GlobalKey Function(String subject) jobKey;

  /// 回复这一条。
  final ValueChanged<QuotedMessage>? onQuote;

  /// 开着的那段对话；只看的为空。
  final NotifierProvider<AssistantChat, ChatState>? chat;

  /// 页面开着时新来的，出现时有动画。
  final bool fresh;

  @override
  Widget build(BuildContext context, WidgetRef ref) => switch (item.turn) {
        final UserTurn user => BubbleAppear(mine: true, animate: fresh, child: _user(context, ref, user)),
        ReplyTurn(source: welcomeSource, :final text) =>
          AllyIntro(text: text, reveal: ref.read(allyWelcomeProvider).stage == WelcomeStage.looking),
        final ReplyTurn reply => BubbleAppear(
            mine: false,
            animate: fresh,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: reply.children.isEmpty ? _reply(context, reply) : _told(context, ref, reply),
            ),
          ),
        _ => const SizedBox.shrink(),
      };

  Widget _user(BuildContext context, WidgetRef ref, UserTurn turn) {
    final UserTurn(:text, :sent, :quoted) = turn;
    final part = quoted?.agent == null ? null : _agent(quoted!.agent!, ref);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: _near,
      children: [
        if (sent != null)
          Padding(
            padding: mineInset,
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: SentFilesView(sent, color: context.colors.bubble),
            ),
          ),
        if (text.isNotEmpty)
          Bubble(
            mine: true,
            name: quoted == null ? null : quoteLabel(quoted),
            onName: part == null ? null : (context) => childLookOf(ref, part.kind)?.open(context, ref, part),
            actions: BubbleActions(onReply: _quote(QuotedMessage(text)), copy: text),
            child: Text(text, style: context.type.body.copyWith(color: context.colors.textPrimary)),
          ),
      ],
    );
  }

  /// 编号为 [agent] 的那件事，从开着的这段对话里找；找不到时名字不能点。
  ChildPart? _agent(String agent, WidgetRef ref) => chat == null
      ? null
      : toldChildren(ref.read(chat!).turns).values.where((p) => p.agent == agent).firstOrNull;

  VoidCallback? _quote(QuotedMessage message) => onQuote == null ? null : () => onQuote!(message);

  /// Remi 自己答的一问。
  List<Widget> _reply(BuildContext context, ReplyTurn reply) {
    final l10n = L10n.of(context);
    final running = reply.status == ReplyStatus.running;
    final text = running ? visibleAnswer(reply.text) : reply.text;
    final own = reply.items;
    final known = mergeItems(item.earlier, own);
    AnswerLayout lay(String text) => layoutAnswer(
          text,
          lookup: (id) => known[id],
          own: own.values.toList(),
          features: item.features,
          // 答完以外（进行中、停下、出错）末尾那行半截标签都不露出来。
          streaming: reply.status != ReplyStatus.done,
        );
    final whole = lay(text);
    // 主动发来的就是给用户看的，整段显示。
    final long = reply.source == null ? longAnswer(text) : null;
    final layout = long == null ? whole : lay(long.lead);
    final joined = layout.fallback ? joinText(layout.parts) : layout.parts;
    // 主动发来的一段说一件事，各放一只气泡：像连着发来的几条，也能只回复其中一条。
    final split = _titled(reply);
    final parts = split ? [for (final p in joined) ...p is TextPart ? _paragraphs(p.text) : [p]] : joined;
    final citations = Citations.of(text, (id) => known[id], also: whole.sources);
    final started = startedIn(reply);
    final name = switch (reply.source) {
      briefingSource => l10n.proactiveBriefing,
      changesSource => l10n.proactiveChanges,
      _ => null,
    };
    final said = answerText([for (final p in whole.parts) if (p case TextPart(:final text)) text.trim()].join('\n'));
    BubbleActions actionsOf(String text) => running
        ? BubbleActions.none
        : BubbleActions(
            onReply: _quote(
              started.length == 1
                  ? QuotedMessage(text, name: started.single.name, agent: started.single.agent)
                  : QuotedMessage(text),
            ),
            copy: text,
            onTrace: reply.trace.isEmpty ? null : () => showTrace(context, reply, citations: citations, onRetry: item.onRetry),
          );
    final firstText = parts.indexWhere((p) => p is TextPart);
    final lastText = parts.lastIndexWhere((p) => p is TextPart);
    final missing = running ? 0 : reply.steps.fold(0, (n, s) => n + s.failures);
    final status = replyStatus(l10n, reply) ?? (reply.status == ReplyStatus.stopped ? l10n.assistantStopped : null);
    // 还没有字时是一只「正在做什么」的气泡，字来了就在同一只里换成字。
    final thinking = running && text.trim().isEmpty;
    return _stack([
      if (thinking)
        Bubble(key: const ValueKey('text'), child: _Thinking(reply))
      else
        for (final (i, part) in parts.indexed)
          if (part case TextPart(:final text))
            Bubble(
              key: ValueKey(i == firstText ? 'text' : 'text$i'),
              name: i == firstText ? name : null,
              actions: actionsOf(split ? answerText(text.trim()) : said),
              child: _Text(
                text.trim(),
                streaming: running && i == lastText && long == null,
                citations: i == lastText && !running && !citations.isEmpty ? citations : null,
              ),
            )
          else if (answerPart(part, fileAt: item.fileAt, nav: item.nav) case final widget?)
            _aside('part$i', widget),
      if (long != null)
        _aside(
          'long',
          Padding(padding: remiInset, child: LongAnswerCard(long: long, item: item, chat: chat)),
        ),
      if (!running) ...[
        for (final (i, item) in whole.trailing.indexed)
          _aside(
            'trailing$i',
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageInset),
              child: ViewComponent(part: ComponentPart(layout: ViewLayout.group, title: null, items: [item])),
            ),
          ),
        for (final (i, card) in looseCards(reply.cards, own: own).where((c) => c is! ChildCard).indexed)
          _aside(
            'card$i',
            Padding(padding: const EdgeInsets.symmetric(horizontal: pageInset), child: ResultCard(card: card)),
          ),
      ],
      for (final part in started) _Job(part: part, isLatest: isLatest, jobKey: jobKey, key: ValueKey(part.subject)),
      if (reply.ask case final AskView ask when item.onAnswer != null)
        RucExpand(
          key: const ValueKey('ask'),
          open: !ask.answered,
          builder: (context) => _options(ask, item.onAnswer!),
        ),
      if (status != null || missing > 0)
        _Status(
          key: const ValueKey('status'),
          status ?? l10n.assistantStepsMissing(missing),
          onTap: reply.trace.isEmpty ? null : () => showTrace(context, reply, citations: citations, onRetry: item.onRetry),
        ),
    ]);
  }

  /// 单独办的事有了结果，由 Remi 告诉用户的一条。
  List<Widget> _told(BuildContext context, WidgetRef ref, ReplyTurn reply) {
    final one = _childOf(reply);
    final look = one == null ? null : childLookOf(ref, one.kind);
    final text = answerText(reply.text);
    final long = longAnswer(reply.text);
    final bubble = long == null ? reply.text : long.lead;
    void open(BuildContext context) => look!.open(context, ref, one!);
    return _stack([
      if (bubble.trim().isNotEmpty)
        Bubble(
          key: const ValueKey('text'),
          // 接着说同一件事的不再写名字。
          name: one == null || _childOf(before)?.subject == one.subject ? null : one.name,
          onName: look == null ? null : open,
          actions: BubbleActions(
            onReply: _quote(QuotedMessage(text, name: one?.name, agent: one?.agent)),
            copy: text,
            onTrace: look == null ? null : () => open(context),
          ),
          child: _Text(bubble.trim(), streaming: false),
        ),
      if (long != null)
        _aside('long', Padding(padding: remiInset, child: LongAnswerCard(long: long, item: item, chat: chat))),
      for (final part in reply.children) ...[
        if (_files(ref, part) case final files when files.isNotEmpty)
          _aside('files ${part.subject}', Padding(padding: remiInset, child: MadeFiles(files))),
        _Job(key: ValueKey(part.subject), part: part, isLatest: isLatest, jobKey: jobKey, told: true),
      ],
      if (item.onAnswer case final answer? when reply.options.isNotEmpty)
        ChildAsk(
          key: const ValueKey('ask'),
          parts: reply.children,
          answerable: item.answerable,
          shown: true,
          builder: (context) => _options(AskView(callId: '', question: reply.text, options: reply.options), answer),
        ),
      if (item.onAnswer != null && one != null && look?.resume != null && isLatest(one.subject))
        _Resume(part: one, look: look!),
    ]);
  }

  /// 这一条交来的文件，后来又改过的只留在最后那一条。
  List<File> _files(WidgetRef ref, ChildPart part) => [
        for (final path in part.files)
          if (isLatest(fileSubject(part, path)))
            ?childLookOf(ref, part.kind)?.fileAt?.call(ref, part.id, path),
      ];

  Widget _options(AskView ask, ValueChanged<String> onAnswer) => Padding(
        padding: remiInset.add(const EdgeInsets.only(top: Gap.xs)),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: AskOptions(ask: ask, onAnswer: onAnswer, onOther: item.onOther ?? () {}, height: 44),
        ),
      );

  /// 气泡以外的一样：答完才来的淡入；长按别的气泡时跟着变淡。
  static Widget _aside(String id, Widget child) =>
      ChatAppear(key: ValueKey(id), child: RucMenuBystander(child: child));

  /// 空行隔开的各是一段；列表的各项之间有空行时仍算一段。
  static List<TextPart> _paragraphs(String text) => [
        for (final p in text.trim().split(RegExp(r'\n\s*\n(?!\s*(?:[-*+]|\d+\.)\s)'))) TextPart(p.trim()),
      ];

  static List<Widget> _stack(List<Widget> children) => [
        for (final (i, child) in children.indexed)
          Padding(key: child.key, padding: EdgeInsets.only(top: i == 0 ? 0 : _near), child: child),
      ];
}

/// 正在回复的那一条写什么：哪件事，没有名字的写它的第一行。
String quoteLabel(QuotedMessage quoted) => quoted.name ?? quoted.text.split('\n').first;

/// 「查看过程」：想了什么、查了什么。
Future<void> showTrace(
  BuildContext context,
  ReplyTurn reply, {
  required Citations citations,
  Future<void> Function(String stepId)? onRetry,
}) =>
    showRucSheet<void>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: L10n.of(sheet).messageTraceTitle,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.m),
            child: StepTimeline(
              trace: reply.trace,
              running: false,
              citations: citations,
              onRetry: onRetry == null
                  ? null
                  : (id) {
                      Navigator.of(sheet).pop();
                      onRetry(id);
                    },
            ),
          ),
        ],
      ),
    );

/// 气泡里的正文，末尾是来源。
class _Text extends StatelessWidget {
  const _Text(this.text, {required this.streaming, this.citations});

  final String text;
  final bool streaming;

  /// 引用到的来源，没有的为空。
  final Citations? citations;

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StreamingText(
            text: text,
            streaming: streaming,
            compact: true,
            style: context.type.body.copyWith(color: context.colors.textPrimary),
          ),
          if (citations case final citations?)
            BubbleLink(
              L10n.of(context).assistantSourcesCount(citations.sources.length),
              onTap: () => showSources(context, citations),
            ),
        ],
      );
}

/// 还没有字：Remi 在做事，后面一句是正在做的那一步。
class _Thinking extends StatelessWidget {
  const _Thinking(this.reply);

  final ReplyTurn reply;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final step = reply.steps.where((s) => s.run == null).lastOrNull;
    final label = step == null ? l10n.assistantThinking : stepDone(l10n, step.topic);
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: Gap.s + 2,
      children: [
        Remi(size: 22, mood: step == null ? RemiMood.thinking : RemiMood.working),
        Flexible(
          child: RucSwitcher(
            fast: true,
            alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
            child: RucShimmerText(
              label,
              key: ValueKey(label),
              style: context.type.body,
              base: c.textTertiary,
              highlight: c.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}

/// 单独办的那件事在这一条里的卡片。
class _Job extends ConsumerWidget {
  const _Job({super.key, required this.part, required this.isLatest, required this.jobKey, this.told = false});

  final ChildPart part;
  final bool Function(String subject) isLatest;
  final GlobalKey Function(String subject) jobKey;

  /// 是它有了结果的那一条；为假是交办的那一条。
  final bool told;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final look = childLookOf(ref, part.kind);
    if (look == null) return const SizedBox.shrink();
    if (!told && look.progress) {
      return RucMenuBystander(
        child: Padding(
          key: jobKey(part.subject),
          padding: remiInset,
          child: ChildProgress(part),
        ),
      );
    }
    if (look.latestOnly) {
      if (!isLatest(part.subject)) return const SizedBox.shrink();
      return RucMenuBystander(child: KeyedSubtree(key: jobKey(part.subject), child: look.card(part)));
    }
    return told ? RucMenuBystander(child: look.card(part)) : const SizedBox.shrink();
  }
}

/// 停下了、没有办成的：点「继续」从停下的地方接着办。
class _Resume extends ConsumerWidget {
  const _Resume({required this.part, required this.look});

  final ChildPart part;
  final ChildLook look;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stage = look.now == null ? null : ref.watch(look.now!(part.id))?.stage;
    return RucExpand(
      open: stage == ChildStage.failed || stage == ChildStage.stopped,
      builder: (context) => Padding(
        padding: remiInset.add(const EdgeInsets.only(top: Gap.xs)),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: ChatOption(
            label: L10n.of(context).jobContinue,
            height: 44,
            primary: true,
            onTap: () => look.resume!(ref, part),
          ),
        ),
      ),
    );
  }
}

/// 末尾的一行状态：停下了、出错的原因、有几项没查到。点了看过程。
class _Status extends StatelessWidget {
  const _Status(this.text, {super.key, this.onTap});

  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: remiInset.add(const EdgeInsets.symmetric(horizontal: Gap.l)),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: BubbleLink(text, onTap: onTap),
        ),
      );
}
