import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../agent/agents.dart';
import '../../../../agent/citations.dart';
import '../../../../agent/long_answer.dart';
import '../../../../agent/tasks/task_result.dart' show TaskResult, resultReport;
import '../../../../agent/quoted.dart';
import '../../../../agent/results.dart';
import '../../../../agent/speech.dart';
import '../../../../agent/views.dart';
import '../../../../design/menu.dart';
import '../../../../design/motion.dart';
import '../../../../design/motion_kit.dart';
import '../../../../design/sheet.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../../../../state/assistant.dart';
import '../../../../state/child_now.dart';
import '../../../../ui/assistant/answer_markdown.dart';
import '../../../../ui/assistant/app_links.dart' show appLinkIcon, appLinkTitle, openAppLink;
import '../../../../ui/assistant/assistant_labels.dart' show stepDone;
import '../../../../ui/assistant/chat/attachments.dart' show SentFilesView;
import '../../../../ui/assistant/chat/chat_item.dart';
import '../../../../ui/assistant/chat/chat_motion.dart' show Staggered;
import '../../../../ui/assistant/chat/chat_reply.dart';
import '../../../../ui/assistant/chat/made_file.dart';
import '../../../../ui/assistant/spawned_page.dart' show resultRow;
import '../../../../ui/assistant/child_looks.dart';
import '../../../../ui/assistant/child_views.dart';
import '../../../../ui/assistant/citation_views.dart' show showSources;
import '../../../../ui/assistant/remi.dart';
import '../../../../ui/assistant/result_cards.dart';
import '../../../../ui/assistant/step_timeline.dart';
import '../../../../ui/assistant/streaming_text.dart';
import '../../../../ui/assistant/view_components.dart';
import '../../../../ui/entries.dart' show appEntriesProvider;
import '../../../../ui/today/tiles/tile_specs.dart' show TodayNav;
import '../settings.dart';
import '../welcome.dart';
import 'ally_intro.dart';
import 'bubble.dart';
import 'long_answer.dart';

/// 同一方接着说的两条之间、换了一方之间空多少。
const _near = Gap.xs;
const _apart = Gap.l + 2;

/// 选项按钮：用满整行，尽量排在一行里。
const _optionsInset = EdgeInsets.fromLTRB(pageInset, Gap.xs, pageInset, 0);

/// 第 [i] 条上面空多少。[before] 是第一条接在谁后面；[breaks] 里的上面写着日期，不再空。
double itemGap(List<ChatTurn> turns, int i, {ChatTurn? before, required Set<int> breaks}) {
  final turn = turns[i];
  if (breaks.contains(i) || _silent(turn)) return 0;
  var above = i - 1;
  while (above >= 0 && _silent(turns[above])) {
    above--;
  }
  final last = above < 0 ? before : turns[above];
  if (last == null) return 0;
  // 上一句只得到一个表情：用户接着说。
  if (turn is UserTurn && last is UserTurn) return _near;
  if (turn is UserTurn || last is UserTurn) return _apart;
  // 换了一件事说。
  return _childOf(turn)?.subject == _childOf(last)?.subject && !_titled(turn) ? _near : _apart;
}

/// 只加了个表情、什么都没说的回答：画在用户那句话上，自己不占地方。
bool _silent(ChatTurn turn) =>
    turn is ReplyTurn &&
    turn.status == ReplyStatus.done &&
    turn.reaction != null &&
    turn.messages.isEmpty &&
    turn.cards.isEmpty &&
    !turn.items.values.any((i) => i.acts) &&
    !turn.steps.any((s) => s.failures > 0);

/// 这一条只说一件单独办的事时，是哪件。
ChildPart? _childOf(ChatTurn? turn) => switch (turn) {
      ReplyTurn(:final children) => switch ([for (final c in children) if (c.outcome != ChildOutcome.started) c]) {
          [final one] => one,
          _ => null,
        },
      _ => null,
    };

/// 主动说的几种：气泡顶上写是什么，与上一条隔开。
bool _titled(ChatTurn turn) => turn is ReplyTurn && (turn.source == briefingSource || turn.source == changesSource);

typedef OnQuote = void Function(QuotedMessage message, BuildContext bubble);

/// Remi Ally 的对话里的一条：双方都是气泡，单独办的事、文件、长内容各是一张卡。
class AllyItem extends ConsumerWidget {
  const AllyItem({
    super.key,
    required this.item,
    required this.before,
    required this.isLatest,
    required this.jobKey,
    required this.onQuote,
    this.after,
    this.onPick,
    this.onReact,
    this.onEdit,
    this.chat,
    this.fresh = false,
  });

  final ChatItem item;

  /// 上面那一条。
  final ChatTurn? before;

  /// 下面那一条：Remi 给用户这句话加的表情在里面。
  final ChatTurn? after;

  /// 只留一张的卡片、文件（见 [lastTold]），最后说到它的是不是这一条。
  final bool Function(String subject) isLatest;

  /// 单独办的那件事的卡片在哪：滑出视线时输入条上方要留一枚。
  final GlobalKey Function(String subject) jobKey;

  /// 回复这一条，给的是它的气泡的 context。
  final OnQuote? onQuote;

  /// 点了一条消息下面的按钮；[quoted] 不为空时是回答其中这一条。只看的为空。
  final void Function(String option, QuotedMessage? quoted)? onPick;

  /// 给那一问的第几条点表情。
  final void Function(ReplyTurn reply, int index, String emoji)? onReact;

  /// 改用户这一句：只有最后一句能改。
  final VoidCallback? onEdit;

  /// 开着的那段对话；只看的为空。
  final NotifierProvider<AssistantChat, ChatState>? chat;

  /// 页面开着时新来的，出现时有动画。
  final bool fresh;

  @override
  Widget build(BuildContext context, WidgetRef ref) => switch (item.turn) {
        final UserTurn user => BubbleRise(animate: fresh, child: _user(context, ref, user)),
        ReplyTurn(source: welcomeSource, :final text) =>
          AllyIntro(text: text, reveal: ref.read(allyWelcomeProvider).stage == WelcomeStage.looking),
        final ReplyTurn reply => Arrivals(
            animate: fresh,
            wait: before is UserTurn && !Motion.reduced(context) ? Motion.page : Duration.zero,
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
            actions: BubbleActions(onReply: _quote(QuotedMessage(text)), onEdit: onEdit, copy: text),
            reaction: switch (after) { final ReplyTurn reply => reply.reaction, _ => null },
            edited: turn.edited,
            child: Text(text, style: context.type.body.copyWith(color: context.colors.textPrimary)),
          ),
      ],
    );
  }

  /// 编号为 [agent] 的那件事，从开着的这段对话里找；找不到时名字不能点。
  ChildPart? _agent(String agent, WidgetRef ref) => chat == null
      ? null
      : toldChildren(ref.read(chat!).turns).values.where((p) => p.agent == agent).firstOrNull;

  ValueChanged<BuildContext>? _quote(QuotedMessage message) =>
      onQuote == null ? null : (bubble) => onQuote!(message, bubble);

  /// Remi 自己答的一问，主动发来的简报与变化提醒。
  List<Widget> _reply(BuildContext context, ReplyTurn reply) {
    final l10n = L10n.of(context);
    final running = reply.status == ReplyStatus.running;
    // 用户只看得到用工具发出的。直接写的字要等这一问结束，才知道是不是唯一的回答。
    final messages = running ? reply.said : reply.messages;
    final own = reply.items;
    final known = mergeItems(item.earlier, own);
    final whole = layoutAnswer(
      joinSaid(messages),
      lookup: (id) => known[id],
      own: own.values.toList(),
      features: item.features,
      streaming: reply.status != ReplyStatus.done,
    );
    final started = startedIn(reply);
    final about = started.length == 1 ? started.single : null;
    final title = switch (reply.source) {
      briefingSource => l10n.proactiveBriefing,
      changesSource => l10n.proactiveChanges,
      _ => null,
    };
    void trace(Citations citations) => showTrace(context, reply, citations: citations, said: joinSaid(messages));
    final sources = Citations.of(joinSaid(messages), (id) => known[id], also: whole.sources);
    final missing = running ? 0 : reply.steps.fold(0, (n, s) => n + s.failures);
    final status = replyStatus(l10n, reply) ?? (reply.status == ReplyStatus.stopped ? l10n.assistantStopped : null);
    return _stack([
      for (final (i, message) in messages.indexed)
        ..._message(
          context,
          reply,
          i,
          message,
          // 问的问题带着自己的选项。
          options: reply.ask != null && i == messages.length - 1 ? const [] : message.options,
          quoted: (text) => QuotedMessage(text, name: about?.name, agent: about?.agent),
          name: i == 0 ? title : null,
          onTrace: reply.process.isEmpty ? null : () => trace(sources),
          // 主动发来的就是给用户看的，整段显示。
          card: reply.source == null,
        ),
      // 与它写出来的下一条是同一只气泡：字来了就在里面换成字。
      if (running && _working(reply)) Bubble(key: ValueKey('text${messages.length}'), child: _Thinking(reply)),
      if (!running) ...[
        for (final (i, item) in whole.trailing.indexed)
          _aside(
            'trailing$i',
            Padding(
              padding: remiInset,
              child: ViewComponent(part: ComponentPart(layout: ViewLayout.group, title: null, items: [item])),
            ),
          ),
        for (final (i, card) in looseCards(reply.cards, own: own).where((c) => c is! ChildCard).indexed)
          _aside(
            'card$i',
            Padding(padding: remiInset, child: ResultCard(card: card)),
          ),
      ],
      for (final part in started) _Job(part: part, isLatest: isLatest, jobKey: jobKey, key: ValueKey(part.subject)),
      // 搜索引擎要求验证，这一问没搜成：由用户去验证，回来接着问。
      if (item.onAnswer case final answer? when !running && item.answerable)
        if (blockedSite(reply) case final site?)
          _aside('verify', _Verify(site: site, onDone: () => answer(l10n.webContinue))),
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
          onTap: reply.process.isEmpty ? null : () => trace(sources),
        ),
    ]);
  }

  /// 正在做的事要不要单独写一只气泡：还什么都没说，或说完一条又接着查了。
  static bool _working(ReplyTurn reply) {
    if (reply.said.isEmpty) return true;
    final last = reply.trace.lastIndexWhere((t) => t is StepView && t.call.name == tellUserName);
    final StepView(:call, :run) = reply.trace[last] as StepView;
    // 下一条刚开始写，还没有字。
    if (run == null && SaidMessage.read(call.arguments, open: true) == null) return true;
    return reply.trace.skip(last + 1).any((t) => t is StepView && !t.speech);
  }

  /// 说的一条：文字在气泡里；夹着的入口、组件、文件照先后排，长内容收成卡片，选项
  /// 按钮跟在下面。
  List<Widget> _message(
    BuildContext context,
    ReplyTurn reply,
    int index,
    SaidMessage message, {
    required List<String> options,
    required QuotedMessage Function(String text) quoted,
    String? name,
    void Function(BuildContext context)? onName,
    VoidCallback? onTrace,
    required bool card,
  }) {
    final known = mergeItems(item.earlier, reply.items);
    final long = card ? longAnswer(message.text) : null;
    final layout = layoutAnswer(
      long?.lead ?? message.text,
      lookup: (id) => known[id],
      own: reply.items.values.toList(),
      features: item.features,
      // 没写完的（停下、出错）末尾那行半截标签都不露出来。
      streaming: message.open || reply.status != ReplyStatus.done,
    );
    final parts = [
      for (final p in layout.fallback ? joinText(layout.parts) : layout.parts)
        if (p is! TextPart || p.text.trim().isNotEmpty) p,
    ];
    final citations = Citations.of(message.text, (id) => known[id], also: layout.sources);
    final text = switch (answerText([for (final p in parts) if (p case TextPart(:final text)) text.trim()].join('\n'))) {
      '' => long?.title ?? '',
      final text => text,
    };
    final quote = quoted(text);
    final emoji = reply.reactions[index];
    BubbleActions actions(String copy, QuotedMessage quote) => message.open || reply.status == ReplyStatus.running
        ? BubbleActions.none
        : BubbleActions(
            onReply: _quote(quote),
            copy: copy,
            onTrace: onTrace,
            onReact: onReact == null || reply.started == null ? null : (emoji) => onReact!(reply, index, emoji),
            reacted: emoji,
          );
    final first = parts.indexWhere((p) => p is TextPart);
    final last = parts.lastIndexWhere((p) => p is TextPart);
    final several = (reply.status == ReplyStatus.running ? reply.said : reply.messages).length > 1;
    return [
      for (final (i, part) in parts.indexed)
        if (part case TextPart(:final text))
          Bubble(
            key: ValueKey(i == first ? 'text$index' : 'text$index.$i'),
            name: i == first ? name : null,
            onName: onName,
            actions: actions(text, quote),
            // 有卡片的贴在卡片上。
            reaction: i == last && long == null ? emoji : null,
            child: _Text(
              text.trim(),
              streaming: message.open && i == last && long == null,
              citations: i == last && !message.open && !citations.isEmpty ? citations : null,
            ),
          )
        else if (part case LinksPart(:final links))
          _aside('links$index.$i', _Links(links, nav: item.nav))
        else if (answerPart(part, fileAt: item.fileAt, nav: item.nav) case final widget?)
          _card('part$index.$i', widget),
      if (long != null)
        _long(
          'long$index',
          actions(longCopy(long), quoted(long.title)),
          reaction: emoji,
          LongAnswerCard(long: long, item: item, index: index, chat: chat),
        ),
      if (onPick case final pick? when options.isNotEmpty)
        RucExpand(
          key: ValueKey('options$index'),
          open: item.answerable && reply.status != ReplyStatus.running,
          builder: (context) => Padding(
            padding: _optionsInset,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Wrap(
                spacing: Gap.s,
                runSpacing: Gap.s,
                children: [
                  for (final (i, o) in options.indexed)
                    Staggered(
                      index: i,
                      // 说了几条时写明是在回答哪一条。
                      child: ChatOption(label: o, height: 44, onTap: () => pick(o, several ? quote : null)),
                    ),
                ],
              ),
            ),
          ),
        ),
    ];
  }

  /// 单独办的事有了结果，由 Remi 告诉用户的。
  List<Widget> _told(BuildContext context, WidgetRef ref, ReplyTurn reply) {
    final one = _childOf(reply);
    final look = one == null ? null : childLookOf(ref, one.kind);
    void open(BuildContext context) => look!.open(context, ref, one!);
    return _stack([
      for (final (i, message) in reply.messages.indexed)
        ..._message(
          context,
          reply,
          i,
          message,
          options: message.options,
          quoted: (text) => QuotedMessage(text, name: one?.name, agent: one?.agent),
          // 接着说同一件事的不再写名字。
          // 有结果卡片的，卡片上写着是什么。
          name: i > 0 || one == null || one.report.isNotEmpty || _childOf(before)?.subject == one.subject ? null : one.name,
          onName: look == null ? null : open,
          onTrace: look == null ? null : () => open(context),
          card: true,
        ),
      for (final part in reply.children) ...[
        if (_docs(ref, part) case final docs when docs.length > 1)
          _aside(
            'report ${part.subject}',
            Padding(padding: remiInset, child: MadeFiles(_files(ref, part), docs: [
              for (final d in docs)
                resultRow(d.text, name: part.name, open: (row) => childLookOf(ref, part.kind)?.openResult?.call(row, ref, part, d.path)),
            ])),
          )
        else if (_result(ref, part) case final long?)
          _long(
            'report ${part.subject}',
            BubbleActions(
              onReply: _quote(QuotedMessage(long.title, name: part.name, agent: part.agent)),
              copy: longCopy(long),
            ),
            LongCard(
              title: long.title,
              body: long.body,
              onTap: (card) => childLookOf(ref, part.kind)?.open(card, ref, part),
            ),
          ),
        if (_files(ref, part) case final files when files.isNotEmpty && _docs(ref, part).length < 2)
          _aside('files ${part.subject}', Padding(padding: remiInset, child: MadeFiles(files))),
        _Job(key: ValueKey(part.subject), part: part, isLatest: isLatest, jobKey: jobKey, told: part.outcome != ChildOutcome.started),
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

  /// 结果现在的样子。后来又改过的只留在最后那一条。
  LongAnswer? _result(WidgetRef ref, ChildPart part) {
    if (part.report.isEmpty || !isLatest(resultSubject(part))) return null;
    final now = _docs(ref, part).firstOrNull;
    return longAnswer(now == null ? part.report : resultReport(now.text, name: part.name));
  }

  /// 这件事现在一共有哪几份结果，都放在最后那一条下面。
  List<TaskResult> _docs(WidgetRef ref, ChildPart part) {
    if (part.report.isEmpty || !isLatest(resultSubject(part))) return const [];
    final results = childLookOf(ref, part.kind)?.results;
    return results == null ? const [] : ref.watch(results(part.id))?.docs ?? const [];
  }

  /// 这一条交来的文件，后来又改过的只留在最后那一条。
  List<File> _files(WidgetRef ref, ChildPart part) => [
        for (final path in part.files)
          if (isLatest(fileSubject(part, path)))
            ?childLookOf(ref, part.kind)?.fileAt?.call(ref, part.id, path),
      ];

  Widget _options(AskView ask, ValueChanged<String> onAnswer) => Padding(
        padding: _optionsInset,
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: AskOptions(ask: ask, onAnswer: onAnswer, onOther: item.onOther ?? () {}, height: 44),
        ),
      );

  /// 气泡以外的一样：长按别的气泡时跟着变淡。
  static Widget _aside(String id, Widget child) => RucMenuBystander(key: ValueKey(id), child: child);

  /// 长内容的卡片：它就是一条消息，长按、右滑与气泡一样。
  static Widget _long(String id, BubbleActions actions, Widget card, {String? reaction}) => actions.isEmpty
      ? _aside(id, MessageFrame(reaction: reaction, child: card))
      : MessageFrame(key: ValueKey(id), actions: actions, reaction: reaction, child: card);

  /// 与普通页同一种卡片，右边让到与气泡对齐。
  static Widget _card(String id, Widget child) =>
      _aside(id, Padding(padding: const EdgeInsetsDirectional.only(end: remiRoom), child: child));

  static List<Widget> _stack(List<Widget> children) => [
        for (final (i, child) in children.indexed)
          Padding(key: child.key, padding: EdgeInsets.only(top: i == 0 ? 0 : _near), child: Arrive(child: child)),
      ];
}

/// 正在回复的那一条写什么：哪件事，没有名字的写它的第一行。
String quoteLabel(QuotedMessage quoted) => quoted.name ?? quoted.text.split('\n').first;

/// 「查看过程」：想了什么、查了什么。[said] 是已经发出的几条：直接写的字与它们重复时不再列。
Future<void> showTrace(BuildContext context, ReplyTurn reply, {required Citations citations, required String said}) =>
    showRucSheet<void>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: L10n.of(sheet).messageTraceTitle,
        note: switch (reply.elapsed) {
          final Duration d => L10n.of(sheet).assistantTraceSeconds(traceSeconds(d)),
          _ => null,
        },
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
            child: StepTimeline(
              trace: [
                for (final i in reply.process)
                  if (i is! NoteItem || !said.contains(i.text.trim())) i,
              ],
              citations: citations,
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

/// 要用户自己去办的：气泡下面一颗按钮，点了打开那一页。
class _Links extends ConsumerWidget {
  const _Links(this.links, {required this.nav});

  final List<AppLink> links;
  final TodayNav nav;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref.watch(appEntriesProvider);
    return Padding(
      padding: _optionsInset,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Wrap(
          spacing: Gap.s,
          runSpacing: Gap.s,
          children: [
            for (final link in links)
              ChatOption(
                icon: appLinkIcon(entries, link),
                label: appLinkTitle(L10n.of(context), entries, link),
                height: 44,
                onTap: () => openAppLink(context, ref, link, nav: nav),
              ),
          ],
        ),
      ),
    );
  }
}

/// 搜索要用户先验证：气泡下面一颗按钮，验证过了接着问。
class _Verify extends ConsumerWidget {
  const _Verify({required this.site, required this.onDone});

  final String site;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
        padding: _optionsInset,
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: ChatOption(
            label: L10n.of(context).webVerify,
            height: 44,
            primary: true,
            onTap: () => verifySearch(context, ref, site, onDone: onDone),
          ),
        ),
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
    // 与普通页同一种卡片，右边让到与气泡对齐。
    final card = Padding(padding: const EdgeInsetsDirectional.only(end: remiRoom), child: look.card(part));
    if (look.latestOnly) {
      if (!isLatest(part.subject)) return const SizedBox.shrink();
      return RucMenuBystander(child: KeyedSubtree(key: jobKey(part.subject), child: card));
    }
    return told ? RucMenuBystander(child: card) : const SizedBox.shrink();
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
