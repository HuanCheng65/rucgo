import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../agent/chat_store.dart';
import '../../../../agent/memory.dart' show matchesAll;
import '../../../../design/components.dart';
import '../../../../design/page.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../../../../state/assistant.dart';
import '../../../../state/chat_history.dart';
import '../../../../ui/format.dart';
import 'day_break.dart';

/// 一段式对话里找以前说过的：一问一答是一条，点了回到对话里那一句。
class ChatSearchPage extends ConsumerStatefulWidget {
  const ChatSearchPage({super.key});

  static Future<Exchange?> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<Exchange>(builder: (_) => const ChatSearchPage()));

  @override
  ConsumerState<ChatSearchPage> createState() => _ChatSearchPageState();
}

class _ChatSearchPageState extends ConsumerState<ChatSearchPage> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final now = ref.read(assistantClockProvider)();
    final query = _text.text.trim();
    final all = ref.watch(exchangesProvider);
    final found = [
      if (query.isNotEmpty)
        for (final e in all.value ?? const <Exchange>[])
          // 日期也搜得到：「12月3日」。
          if (matchesAll('${formatDate(l10n, e.at, now: now)}\n${e.user ?? ''}\n${e.answer}', query)) e,
    ];
    return Scaffold(
      body: RucPage(
        title: l10n.chatHistorySearch,
        large: false,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        barChild: RucSearchField(
          controller: _text,
          hint: l10n.chatHistorySearch,
          onPage: true,
          autofocus: true,
          busy: query.isNotEmpty && all.isLoading,
          onChanged: (_) => setState(() {}),
        ),
        slivers: [
          const SliverToBoxAdapter(child: SizedBox(height: Gap.s)),
          if (all case AsyncError() when query.isNotEmpty)
            SliverToBoxAdapter(
              child: RucMessage(
                text: l10n.stateFailed,
                actionLabel: l10n.actionRetry,
                onAction: () => ref.invalidate(exchangesProvider),
              ),
            )
          else if (query.isNotEmpty && all.hasValue && found.isEmpty)
            SliverToBoxAdapter(child: RucMessage(text: l10n.chatHistoryNoMatch)),
          SliverList.builder(
            itemCount: found.length,
            itemBuilder: (context, i) => RucGroupedItem(
              first: i == 0,
              last: i == found.length - 1,
              child: _Row(exchange: found[i], query: query, now: now),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: Gap.xxl)),
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.exchange, required this.query, required this.now});

  final Exchange exchange;
  final String query;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final (:user, :answer, :at, chat: _) = exchange;
    final reply = Text.rich(
      excerpt(answer, query, hit: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w600)),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: t.rowMeta.copyWith(color: c.textSecondary),
    );
    return InkWell(
      onTap: () {
        FocusScope.of(context).unfocus();
        Navigator.of(context).pop(exchange);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: user == null
                      ? reply
                      : Text.rich(
                          excerpt(user, query, hit: const TextStyle(fontWeight: FontWeight.w700)),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.rowTitle,
                        ),
                ),
                const SizedBox(width: Gap.m),
                Text(
                  chatDayName(L10n.of(context), at, now: now),
                  style: t.rowMeta.copyWith(color: c.textTertiary),
                ),
              ],
            ),
            if (user != null && answer.trim().isNotEmpty) ...[const SizedBox(height: Gap.xs), reply],
          ],
        ),
      ),
    );
  }
}

/// [text] 里从第一处搜到的附近开始的一段，搜到的字用 [hit]。没有搜到的从头给。
TextSpan excerpt(String text, String query, {required TextStyle hit}) {
  // 回答是 Markdown：列表、标题、加粗的记号不给人看。
  var plain = text.replaceAll(RegExp(r'\*\*|`|^\s*(#+|[-*>])\s', multiLine: true), '').replaceAll(RegExp(r'\s+'), ' ').trim();
  final words = {
    for (final w in query.split(RegExp(r'\s+')))
      if (w.isNotEmpty) RegExp.escape(w),
  }.toList()
    ..sort((a, b) => b.length - a.length);
  final pattern = RegExp(words.join('|'), caseSensitive: false);
  const lead = 12;
  final first = words.isEmpty ? -1 : plain.indexOf(pattern);
  if (first > lead + 4) plain = '…${plain.characters.getRange(plain.substring(0, first).characters.length - lead)}';
  if (words.isEmpty) return TextSpan(text: plain);
  final spans = <TextSpan>[];
  var end = 0;
  for (final m in pattern.allMatches(plain)) {
    if (m.start > end) spans.add(TextSpan(text: plain.substring(end, m.start)));
    spans.add(TextSpan(text: m[0], style: hit));
    end = m.end;
  }
  spans.add(TextSpan(text: plain.substring(end)));
  return TextSpan(children: spans);
}
