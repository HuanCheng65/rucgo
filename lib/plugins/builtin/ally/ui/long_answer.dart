import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../agent/citations.dart';
import '../../../../agent/followups.dart' show visibleAnswer;
import '../../../../agent/views.dart';
import '../../../../design/motion_kit.dart';
import '../../../../design/page.dart';
import '../../../../design/page_transitions.dart';
import '../../../../design/tokens.dart';
import '../../../../state/assistant.dart';
import '../../../../ui/assistant/answer_markdown.dart';
import '../../../../ui/assistant/chat/chat_item.dart';
import '../../../../ui/assistant/chat/chat_reply.dart' show AnswerParts;
import '../../../../ui/assistant/citation_views.dart' show SourcesRow;

/// 单独一行、整行加粗的标题，或 Markdown 的标题。
final _title = RegExp(r'^\s*(?:\*\*([^*\n]+)\*\*|#{1,3}\s+(\S[^\n]*?))\s*$');

/// 气泡里至多排这么多行，再长的收成卡片。
const _maxLines = 14;

/// 一行大约排几个字，估行数用。
const _perLine = 19;

/// 一段回答分成两截：[lead] 留在气泡里，[body] 是要收成卡片的长内容，标题单独拿出来。
typedef LongAnswer = ({String lead, String title, String body});

/// [text] 里要收成卡片的长内容；没有的为空。说明要求长内容的第一行单独写标题（`chat_style`），从那一行起
/// 都是；没写标题但太长的，整段都是。
LongAnswer? longAnswer(String text) {
  final lines = text.split('\n');
  for (final (i, line) in lines.indexed) {
    final match = _title.firstMatch(line);
    if (match == null) continue;
    final body = lines.skip(i + 1).join('\n').trim();
    if (body.isEmpty) return null;
    return (lead: lines.take(i).join('\n').trim(), title: (match[1] ?? match[2]!).trim(), body: body);
  }
  final rows = lines.where((l) => l.trim().isNotEmpty).fold(0, (n, l) => n + (l.length / _perLine).ceil());
  return rows > _maxLines ? (lead: '', title: '', body: text.trim()) : null;
}

/// 长内容收成的卡片：标题与开头几行，往下渐隐。点了从这张卡展开成整页。
class LongAnswerCard extends StatelessWidget {
  const LongAnswerCard({super.key, required this.long, required this.item, required this.chat});

  static const _height = 136.0;

  final LongAnswer long;
  final ChatItem item;

  /// 开着的那段对话：还在写的，页面里跟着长。只看的为空。
  final NotifierProvider<AssistantChat, ChatState>? chat;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final preview = answerText([
      for (final part in splitAnswer(long.body))
        if (part case TextSegment(:final text)) text,
    ].join('\n'));
    return Semantics(
      button: true,
      child: RucPressScale(
        child: GestureDetector(
          onTap: () => LongAnswerPage.open(context, item: item, chat: chat),
          child: Container(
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
                      if (long.title.isNotEmpty)
                        Text(
                          long.title,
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

/// 长内容的整页。
class LongAnswerPage extends ConsumerWidget {
  const LongAnswerPage({super.key, required this.item, required this.chat});

  /// 从 [context] 那张卡展开。
  static Future<void> open(BuildContext context, {required ChatItem item, NotifierProvider<AssistantChat, ChatState>? chat}) =>
      Navigator.of(context).push(
        RucExpandRoute<void>(
          origin: RucExpandRoute.originOf(context),
          radius: Radii.card,
          builder: (_) => LongAnswerPage(item: item, chat: chat),
        ),
      );

  final ChatItem item;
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
    final running = reply.status == ReplyStatus.running;
    // 写到一半又去查东西时正文会暂时空着：留着打开时的。
    final long = longAnswer(running ? visibleAnswer(reply.text) : reply.text) ?? longAnswer(before.text);
    final known = mergeItems(item.earlier, reply.items);
    final layout = layoutAnswer(
      long?.body ?? reply.text,
      lookup: (id) => known[id],
      own: const [],
      features: item.features,
      streaming: reply.status != ReplyStatus.done,
    );
    final citations = Citations.of(long?.body ?? reply.text, (id) => known[id], also: layout.sources);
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
