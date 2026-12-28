/// 对话里的一条：用户的话、Remi 的一次回答。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/agent_loop.dart' show AgentLimit;
import '../../../agent/agents.dart';
import '../../../agent/attachments.dart';
import '../../../agent/citations.dart';
import '../../../agent/followups.dart';
import '../../../agent/results.dart';
import '../../../agent/views.dart';
import '../../../design/components.dart';
import '../../../design/motion_kit.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/assistant.dart';
import '../../../state/web_access.dart' show blockedSitesProvider;
import '../../../web/search.dart' show BlockedSite, WebSearchUnavailable;
import '../../settings/settings_widgets.dart' show SettingsSpotlight;
import '../../today/tiles/tile_specs.dart';
import '../app_links.dart';
import '../assistant_labels.dart';
import '../child_views.dart';
import '../citation_views.dart';
import '../result_cards.dart';
import '../step_trace.dart';
import '../streaming_text.dart';
import '../web_settings_page.dart' show verifySite;
import '../view_components.dart';
import 'attachments.dart';
import 'chat_motion.dart';
import 'made_file.dart';

/// 哪几条是一问的开头：第几条 → 问的时刻。时刻相同的只认先出现的，[taken] 是认过的。
Map<int, DateTime> questionStarts(List<ChatTurn> turns, Set<DateTime> taken) => {
      for (final (i, turn) in turns.indexed)
        if (switch (turn) {
          UserTurn() => switch (turns.elementAtOrNull(i + 1)) { ReplyTurn(:final started) => started, _ => null },
          ReplyTurn(:final started) when i == 0 || turns[i - 1] is! UserTurn => started,
          _ => null,
        } case final at? when taken.add(at))
          i: at,
    };

/// 一问的开头，给它一个找得到的 key，搜索里点过来时亮一下。
Widget spotlit(DateTime? at, GlobalKey Function(DateTime at) keyOf, ValueNotifier<DateTime?> found, Widget child) {
  if (at == null) return child;
  final placed = KeyedSubtree(key: keyOf(at), child: child);
  return ValueListenableBuilder(
    valueListenable: found,
    builder: (context, now, _) => now == at ? SettingsSpotlight(scroll: false, bleed: Gap.s, child: placed) : placed,
  );
}

/// 用户的话：右侧一块白底。
class UserBubble extends StatelessWidget {
  const UserBubble(this.text, {super.key, this.sent, this.color, this.radius = Radii.control});

  /// 只发了文件时是空串。
  final String text;

  /// 随这句话发的照片和文件，排在话的上面。
  final Sent? sent;

  /// 底色，默认同卡片。
  final Color? color;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Align(
        alignment: AlignmentDirectional.centerEnd,
        child: LayoutBuilder(
          builder: (context, constraints) => ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.82),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              spacing: Gap.xs,
              children: [
                if (sent case final sent?) SentFilesView(sent),
                if (text.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: Gap.l - 2, vertical: Gap.s + 2),
                    decoration: ShapeDecoration(color: color ?? c.surface, shape: rucShape(radius)),
                    child: SelectableText(text, style: context.type.rowTitle),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 助手的一次回答：过程行、正文（直接排在页面底色上）与其中的组件和入口、结果卡、
/// 来源、结尾的状态。
class ChatReply extends StatelessWidget {
  const ChatReply({
    super.key,
    required this.reply,
    required this.earlier,
    required this.features,
    required this.fileAt,
    required this.nav,
    required this.onRetry,
    required this.onAnswer,
    required this.onOther,
    this.onAskAgain,
    this.answerable = false,
  });

  /// 这一问没答成，再问一遍。为空就不给「重试」。
  final VoidCallback? onAskAgain;

  /// 这一条之后用户还没有说过话：问的问题还能点选项回答。
  final bool answerable;

  final ReplyTurn reply;

  final TodayNav nav;

  /// 前几问给了编号的数据，见 [layoutAnswer]。
  final Map<String, ViewItem> earlier;

  /// 入口能开的功能，见 [layoutAnswer]。
  final Set<String> features;

  /// 工作区路径对应的文件，不存在时为空。回答里用 `<file>` 交给用户的从这里取。
  final File? Function(String path) fileAt;

  /// 点了问题下面的一个选项：作为回答发出。
  final ValueChanged<String> onAnswer;

  /// 点了「其他」：聚焦输入框，由用户自己写。
  final VoidCallback onOther;

  /// 重新取没查到的那一步。回答进行中为空。
  final Future<void> Function(String stepId)? onRetry;

  @override
  Widget build(BuildContext context) => reply.children.isEmpty ? _reply(context) : _child(context);

  Widget _reply(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final running = reply.status == ReplyStatus.running;
    // 还没有任何动静（模型没开口、没在想）时也给一行「正在思考」，不让人对着空白等。
    final trace = reply.process.isNotEmpty || (running && reply.answer.isEmpty) || reply.status == ReplyStatus.stopped;
    final cards = reply.cards;
    const inset = EdgeInsets.symmetric(horizontal: pageInset + Gap.xs);
    final status = replyStatus(l10n, reply);
    final text = running ? visibleAnswer(reply.answer) : reply.answer;
    final own = reply.items;
    final known = mergeItems(earlier, own);
    final layout = layoutAnswer(
      text,
      lookup: (id) => known[id],
      own: own.values.toList(),
      features: features,
      // 答完以外（进行中、停下、出错）末尾那行半截标签都不露出来。
      streaming: reply.status != ReplyStatus.done,
    );
    final citations = Citations.of(text, (id) => known[id], also: layout.sources);
    // 一个组件都没有时文字连成整段（入口仍排在写它的地方）。有组件时文字与组件按模型
    // 写的先后排，组件一写完就出来。带操作而没摆进去的都接在最后，等答完再出来。连成
    // 整段时也用拆过的文字：流式里还没写完的半截标签行不露出来。
    final parts = layout.fallback ? joinText(layout.parts) : layout.parts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (trace)
          Padding(
            padding: inset,
            child: StepTrace(
              trace: reply.process,
              status: reply.status,
              started: reply.started,
              elapsed: reply.elapsed,
              answering: text.trim().isNotEmpty,
              citations: citations,
              onRetry: onRetry,
            ),
          ),
        AnswerParts(
          parts: parts,
          top: trace ? Gap.s : 0,
          streaming: running,
          citations: citations,
          fileAt: fileAt,
          nav: nav,
        ),
        if (!running)
          for (final (i, item) in layout.trailing.indexed)
            ChatAppear(
              key: ValueKey('trailing$i'),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
                child: ViewComponent(part: ComponentPart(layout: ViewLayout.group, title: null, items: [item])),
              ),
            ),
        // 搜索引擎要求验证，这一问没搜成：由用户去验证，回来接着问。
        RucMaybe(
          child: switch (!running && answerable ? blockedSite(reply) : null) {
            final String site => Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
                child: _VerifyButton(site: site, onDone: () => onAnswer(l10n.webContinue)),
              ),
            null => null,
          },
        ),
        // 模型问的问题：下面一排选项，答了以后这一排收起。
        if (reply.ask case final AskView ask)
          RucExpand(
            open: !ask.answered,
            builder: (context) => Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
              child: AskOptions(ask: ask, onAnswer: onAnswer, onOther: onOther),
            ),
          ),
        // 只读的结果卡不再自动接在下面，放什么由模型用组件决定。没有对应组件、又带按钮的
        // 卡（位置权限，旧记录里的办理结果）照旧接在最后；等答完再出来，免得正文被顶得乱跳。
        if (!running)
          for (final (i, card) in looseCards(cards, own: own).indexed)
            ChatAppear(
              key: ValueKey('card$i'),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
                child: ResultCard(card: card),
              ),
            ),
        // 答完才出来：进行中号还在长，点开的面板会缺几条。
        if (!running && !citations.isEmpty)
          ChatAppear(
            key: const ValueKey('sources'),
            child: Padding(padding: inset.copyWith(top: Gap.xs), child: SourcesRow(citations: citations)),
          ),
        RucMaybe(
          child: status == null
              ? null
              : Container(
                  width: double.infinity,
                  padding: inset.copyWith(top: Gap.s),
                  child: Text(status, style: t.rowMeta.copyWith(color: c.textTertiary)),
                ),
        ),
        RucMaybe(child: switch (onAskAgain) { final again? => AskAgain(onTap: again), null => null }),
      ],
    );
  }

  /// 单独办的事有了结果，由 Remi 告诉用户的一条：点上面那行看原话与过程，下面是选项与卡片。
  Widget _child(BuildContext context) {
    const inset = EdgeInsets.symmetric(horizontal: pageInset + Gap.xs);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ChildHeader(parts: [for (final c in reply.children) if (c.outcome != ChildOutcome.started) c], at: reply.started),
        Padding(
          padding: inset.copyWith(top: Gap.s),
          child: ChatAnswer(text: reply.answer, streaming: false, citations: Citations.of(reply.answer, (_) => null), onCite: (_) {}),
        ),
        if (reply.children.any((c) => c.outcome == ChildOutcome.asking))
          ChildAsk(
            parts: reply.children,
            answerable: answerable,
            builder: (context) => Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
              child: AskOptions(
                ask: AskView(callId: '', question: reply.text, options: reply.options),
                onAnswer: onAnswer,
                onOther: onOther,
              ),
            ),
            shown: reply.options.isNotEmpty,
          ),
        ChildCards(parts: reply.children, isLatest: (_) => true),
      ],
    );
  }
}

/// 答完以后写在末尾的状态：出错的原因、碰到了哪种上限。没有的为空。
String? replyStatus(L10n l10n, ReplyTurn reply) => switch (reply.status) {
      ReplyStatus.failed => chatFailure(l10n, reply.error!),
      ReplyStatus.done => switch (reply.limit) {
          AgentLimit.rounds => l10n.assistantRoundLimit,
          AgentLimit.repeated => l10n.assistantRepeatLimit,
          AgentLimit.checks => l10n.assistantCheckLimit,
          null => null,
        },
      ReplyStatus.running || ReplyStatus.stopped => null,
    };

/// 正文的各部分，照模型写的先后排：文字、入口、文件、组件。
class AnswerParts extends StatelessWidget {
  const AnswerParts({
    super.key,
    required this.parts,
    required this.streaming,
    required this.citations,
    required this.fileAt,
    required this.nav,
    this.top = 0,
  });

  final List<AnswerPart> parts;
  final bool streaming;
  final Citations citations;
  final File? Function(String path) fileAt;
  final TodayNav nav;

  /// 与上面隔多远。0 是上面没有东西。
  final double top;

  @override
  Widget build(BuildContext context) {
    final lastText = parts.lastIndexWhere((p) => p is TextPart);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, part) in parts.indexed)
          if (part case TextPart(:final text))
            // 与上面的过程行隔开一点：过程是小字，正文紧贴着它就分不出层次。
            Padding(
              key: ValueKey('text$i'),
              padding: EdgeInsets.fromLTRB(pageInset + Gap.xs, i == 0 ? top : Gap.m, pageInset + Gap.xs, 0),
              child: ChatAnswer(
                text: text.trim(),
                streaming: streaming && i == lastText,
                citations: citations,
                onCite: (n) => showSources(context, citations, focus: n),
              ),
            )
          else if (answerPart(part, fileAt: fileAt, nav: nav) case final widget?)
            ChatAppear(
              key: ValueKey('part$i'),
              child: Padding(padding: EdgeInsets.only(top: i == 0 && top == 0 ? 0 : Gap.m), child: widget),
            ),
      ],
    );
  }
}

/// 文字以外的一部分，左右的边已经留好。文件不在了、文字为空。
Widget? answerPart(AnswerPart part, {required File? Function(String path) fileAt, required TodayNav nav}) {
  Widget inset(Widget child) => Padding(padding: const EdgeInsets.symmetric(horizontal: pageInset), child: child);
  return switch (part) {
    TextPart() => null,
    LinksPart(:final links) => AppLinks(links: links, nav: nav),
    FilePart(:final path) => switch (fileAt(path)) { final file? => inset(MadeFile(file)), null => null },
    final ComponentPart component => inset(ViewComponent(part: component, openTimetable: nav.openTimetable)),
  };
}

/// 最后一次搜索因为要求验证没做成时的那家的名称。后来又搜到了的不算。
String? blockedSite(ReplyTurn reply) =>
    switch (reply.steps.where((s) => s.topic is WebSearchTopic).lastOrNull?.run?.error) {
      WebSearchUnavailable(:final blocked) => blocked,
      _ => null,
    };

/// 让用户去 [site] 验证。验证过了、搜索已经恢复时调 [onDone]。
Future<void> verifySearch(BuildContext context, WidgetRef ref, String site, {required VoidCallback onDone}) async {
  final BlockedSite? blocked = ref.read(blockedSitesProvider).where((s) => s.name == site).firstOrNull;
  // 已经在设置里验证过的，直接接着问。
  if (blocked == null || await verifySite(context, blocked) && context.mounted) onDone();
}

/// 没答成的那一问下面的「重试」。
class AskAgain extends StatelessWidget {
  const AskAgain({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(pageInset, Gap.m, pageInset, 0),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: ChatOption(label: L10n.of(context).actionRetry, height: 44, onTap: onTap),
        ),
      );
}

class _VerifyButton extends ConsumerWidget {
  const _VerifyButton({required this.site, required this.onDone});

  final String site;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Align(
        alignment: AlignmentDirectional.centerStart,
        child: RucButton(
          label: L10n.of(context).webVerify,
          onPressed: () => verifySearch(context, ref, site, onDone: onDone),
        ),
      );
}

/// 回退时的排法：相邻的几段文字连成一段，入口照旧排在写它的地方。
List<AnswerPart> joinText(List<AnswerPart> parts) {
  final out = <AnswerPart>[];
  final text = <String>[];
  void flush() {
    if (text.isNotEmpty) out.add(TextPart(text.join('\n')));
    text.clear();
  }

  for (final part in parts) {
    switch (part) {
      case TextPart(text: final t):
        text.add(t);
      case LinksPart():
        flush();
        out.add(part);
      case ComponentPart() || FilePart():
        break;
    }
  }
  flush();
  return out;
}

/// 问题下面的一排选项，最后一个是描边的「其他」。
class AskOptions extends StatelessWidget {
  const AskOptions({super.key, required this.ask, required this.onAnswer, required this.onOther, this.height = 40});

  final AskView ask;
  final ValueChanged<String> onAnswer;
  final VoidCallback onOther;

  /// 比筛选标签高一档，是这一问里要点的主角。
  final double height;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Wrap(
      spacing: Gap.s,
      runSpacing: Gap.s,
      children: [
        for (final (i, o) in ask.options.indexed)
          Staggered(index: i, child: ChatOption(label: o, height: height, onTap: () => onAnswer(o))),
        Staggered(
          index: ask.options.length,
          child: ChatOption(label: l10n.assistantAskOther, height: height, outlined: true, onTap: onOther),
        ),
      ],
    );
  }
}

/// 对话里要点的一枚：一个选项，或 [primary] 的「继续」。
class ChatOption extends StatelessWidget {
  const ChatOption({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.height = 40,
    this.outlined = false,
    this.primary = false,
  });

  final String label;
  final VoidCallback onTap;

  /// 打开一页的带图标，与选一句话的分得开。
  final IconData? icon;
  final double height;
  final bool outlined;

  /// 只有这一件要做：深底。
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return RucPressScale(
      child: Material(
        color: primary ? c.textPrimary : outlined ? Colors.transparent : c.surface,
        shape: StadiumBorder(side: outlined ? BorderSide(color: c.border) : BorderSide.none),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: height,
            child: Padding(
              padding: EdgeInsetsDirectional.only(start: icon == null ? Gap.l : Gap.m + 2, end: Gap.l),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: Gap.s,
                children: [
                  if (icon != null) Icon(icon, size: 20, color: primary ? c.background : c.textSecondary),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: icon == null ? null : 1,
                      overflow: icon == null ? null : TextOverflow.ellipsis,
                      style: primary
                          ? t.button.copyWith(color: c.background)
                          : t.rowTitle.copyWith(color: outlined ? c.textSecondary : c.textPrimary),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 回答的正文，直接排在页面底色上。
///
/// 正文被挪走（那一轮接着调了工具，见 [ReplyTurn.text]）时原地淡出、收起，不是一下子
/// 不见；收起的途中还显示挪走前的那段话。
class ChatAnswer extends StatefulWidget {
  const ChatAnswer({super.key, required this.text, required this.streaming, required this.citations, required this.onCite});

  final String text;
  final bool streaming;
  final Citations citations;
  final ValueChanged<int> onCite;

  @override
  State<ChatAnswer> createState() => _AnswerState();
}

class _AnswerState extends State<ChatAnswer> {
  late String _last = widget.text;

  @override
  void didUpdateWidget(ChatAnswer old) {
    super.didUpdateWidget(old);
    if (widget.text.isNotEmpty) _last = widget.text;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return RucExpand(
      open: widget.text.isNotEmpty,
      // 撑满整行：展开区里是放宽了约束的对齐，不撑满就缩到中间去了。
      builder: (context) => SizedBox(
        width: double.infinity,
        child: StreamingText(
          text: _last,
          streaming: widget.streaming,
          style: t.body.copyWith(color: c.textPrimary),
          citations: widget.citations,
          onCite: widget.onCite,
        ),
      ),
    );
  }
}

/// 答完接在最后的卡：没有对应组件的，与旧记录重开时（没有组件数据 [own]）带按钮的。
Iterable<AssistantCard> looseCards(List<AssistantCard> cards, {required Map<String, ViewItem> own}) =>
    cards.where((c) => _standalone(c) || (own.isEmpty && !_readOnly(c)));

/// 只读的结果卡：放不放由模型用组件决定，不再自动接在回答下面。
bool _readOnly(AssistantCard card) => card is DisplayCard && !card.standalone;

/// 没有对应组件的卡，答完接在最后。带按钮的都有对应组件，没摆进去的由 trailing 接上；只有旧记录重开时
/// （没有组件数据，见 reply_archive）才直接画卡。
bool _standalone(AssistantCard card) => card is DisplayCard && card.standalone;
