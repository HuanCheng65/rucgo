import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../agent/citations.dart';
import '../../../../agent/long_answer.dart';
import '../../../../agent/views.dart';
import '../../../../design/menu.dart';
import '../../../../design/motion_kit.dart';
import '../../../../design/page.dart';
import '../../../../design/page_transitions.dart';
import '../../../../design/tokens.dart';
import '../../../../state/assistant.dart';
import '../../../../ui/assistant/answer_markdown.dart';
import '../../../../ui/assistant/chat/chat_item.dart';
import '../../../../ui/assistant/chat/chat_reply.dart' show AnswerParts;
import '../../../../ui/assistant/citation_views.dart' show SourcesRow;

/// 去掉标签与标记，只留文字。
String _plain(String body) => answerText([
      for (final part in splitAnswer(body))
        if (part case TextSegment(:final text)) text,
    ].join('\n'));

/// 长按卡片选「复制」得到的：整份内容，卡片上只露出开头。
String longCopy(LongAnswer long) => '${long.title}\n\n${_plain(long.body)}';

/// 长内容收成的卡片：标题与开头几行，往下渐隐。
class LongCard extends StatelessWidget {
  const LongCard({super.key, required this.title, required this.body, required this.onTap});

  static const _height = 136.0;

  final String title;
  final String body;

  /// 给的是这张卡的 context，从它展开成整页。
  final void Function(BuildContext card) onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final preview = _plain(body);
    return Semantics(
      button: true,
      child: ValueListenableBuilder(
        valueListenable: RucMenuFocus.of(context),
        // 菜单出来了，按着的手指还没松开：不再缩着。
        builder: (context, focused, child) => RucPressScale(enabled: focused == null, child: child!),
        child: GestureDetector(
          onTap: () => onTap(context),
          child: Container(
            width: double.infinity,
            height: _height,
            decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.l + 2, Gap.m + 2, Gap.l + 2, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: Gap.xs,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.rowTitle.copyWith(fontWeight: FontWeight.w600),
                      ),
                      Expanded(
                        child: Text(
                          preview,
                          overflow: TextOverflow.clip,
                          style: t.label.copyWith(fontWeight: FontWeight.w400, height: 22 / 14),
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 64,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [c.surface.withValues(alpha: 0), c.surface],
                        stops: const [0, 0.88],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Remi 自己写的长内容，点了从卡片展开成整页。
class LongAnswerCard extends StatelessWidget {
  const LongAnswerCard({super.key, required this.long, required this.item, required this.index, required this.chat});

  final LongAnswer long;
  final ChatItem item;

  /// 是那一问的第几条（[ReplyTurn.messages]）。
  final int index;

  /// 开着的那段对话：还在写的，页面里跟着长。只看的为空。
  final NotifierProvider<AssistantChat, ChatState>? chat;

  @override
  Widget build(BuildContext context) => LongCard(
        title: long.title,
        body: long.body,
        onTap: (card) => LongAnswerPage.open(card, item: item, index: index, chat: chat),
      );
}

/// 长内容的整页。
class LongAnswerPage extends ConsumerWidget {
  const LongAnswerPage({super.key, required this.item, required this.index, required this.chat});

  /// 从 [context] 那张卡展开。
  static Future<void> open(BuildContext context, {
    required ChatItem item,
    required int index,
    NotifierProvider<AssistantChat, ChatState>? chat,
  }) =>
      Navigator.of(context).push(
        RucExpandRoute<void>(
          origin: RucExpandRoute.originOf(context),
          radius: Radii.card,
          builder: (_) => LongAnswerPage(item: item, index: index, chat: chat),
        ),
      );

  final ChatItem item;
  final int index;
  final NotifierProvider<AssistantChat, ChatState>? chat;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final before = item.turn as ReplyTurn;
    // 同一问：对话另起一段以后就找不到了，停在打开时的样子。
    final now = switch (chat) {
      final chat? when before.started != null => ref.watch(
          chat.select((s) => s.turns.whereType<ReplyTurn>().where((t) => t.started == before.started).firstOrNull),
        ),
      _ => null,
    };
    final reply = now ?? before;
    // 断线重写时这一条会暂时没有：留着打开时的。
    final message = reply.messages.elementAtOrNull(index) ?? before.messages[index];
    final running = message.open;
    final long = longAnswer(message.text) ?? longAnswer(before.messages[index].text);
    final known = mergeItems(item.earlier, reply.items);
    final layout = layoutAnswer(
      long?.body ?? message.text,
      lookup: (id) => known[id],
      own: const [],
      features: item.features,
      streaming: running || reply.status != ReplyStatus.done,
    );
    final citations = Citations.of(long?.body ?? message.text, (id) => known[id], also: layout.sources);
    return Scaffold(
      body: RucPage(
        title: long?.title ?? '',
        padding: const EdgeInsets.only(top: Gap.s, bottom: Gap.xxl),
        children: [
          AnswerParts(parts: layout.parts, streaming: running, citations: citations, fileAt: item.fileAt, nav: item.nav),
          if (!running && !citations.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset + Gap.xs, 0),
              child: SourcesRow(citations: citations),
            ),
        ],
      ),
    );
  }
}
