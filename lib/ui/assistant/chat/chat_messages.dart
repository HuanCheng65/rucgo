import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/views.dart';
import '../../../design/components.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/assistant.dart';
import '../../../state/identity.dart';
import '../../entries.dart';
import '../../failure.dart';
import '../../today/tiles/tile_specs.dart';
import '../assistant_model_page.dart' show ModelSettingsPage;
import '../result_cards.dart';
import '../task_run_view.dart';
import 'chat_item.dart';
import 'chat_motion.dart';
import 'chat_reply.dart';
import 'chat_scroll.dart';

/// 开着的这段对话，从上到下排成一列。模型还没设置、设置读不出来时说明原因。
///
/// 整段一次排完，不按需懒加载：量最后一问与内容下沿的位置要它们都排过版，滚出可见区的也一样。
/// 各条自己是重绘边界，流式长字时只重画在长的那一条。
class ChatMessages extends ConsumerWidget {
  const ChatMessages({
    super.key,
    required this.chat,
    required this.scroll,
    required this.nav,
    required this.onAnswer,
    required this.onOther,
    this.anchor,
    this.style,
    this.before = const {},
    this.wrap,
    this.head = const [],
    this.tail = const [],
    this.spacer = true,
  });

  final NotifierProvider<AssistantChat, ChatState> chat;
  final ChatScroll scroll;
  final TodayNav nav;

  /// 点了问题下面的一个选项。
  final ValueChanged<String> onAnswer;

  /// 点了「其他」。
  final VoidCallback onOther;

  /// 停在顶上的是第几条，不给就是用户最近问的那一句。
  final int? anchor;

  /// 各条的画法，不给就是普通页的样子。
  final ChatItemStyle? style;

  /// 第几条的上面另有一样东西（时间）。
  final Map<int, Widget> before;

  /// 给第几条套一层。
  final Widget Function(int i, Widget message)? wrap;

  /// 接在最前、最后的。
  final List<Widget> head;
  final List<Widget> tail;

  /// 末尾补出让最后一问停在顶上的留白。
  final bool spacer;

  /// 普通页的样子。
  static Widget plain(ChatItem item) => switch (item.turn) {
        UserTurn(:final text, :final sent) => UserBubble(text, sent: sent),
        TaskHeadTurn(:final card) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: ResultCard(card: card),
          ),
        TaskRunTurn(:final task, :final entry, :final cards) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: TaskRunView(task: task, entry: entry, cards: cards, fileAt: item.fileAt, nav: item.nav),
          ),
        final ReplyTurn reply => ChatReply(
            reply: reply,
            earlier: item.earlier,
            features: item.features,
            fileAt: item.fileAt,
            nav: item.nav,
            onRetry: item.onRetry,
            onAnswer: item.onAnswer ?? (_) {},
            onOther: item.onOther ?? () {},
            answerable: item.answerable,
          ),
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final config = ref.watch(assistantConfigProvider);
    final state = ref.watch(chat);
    final turns = state.turns;
    scroll.padded = spacer;
    final lastUser = turns.lastIndexWhere((t) => t is UserTurn);
    final top = anchor ?? lastUser;
    // 回答里 `<open to="…"/>` 能开的功能：只认这位用户的服务页上有的。
    final features = featureIds(ref);
    // 每一问之前的回答里给了编号的数据：标签也能引用前几问查到的。
    var seen = <String, ViewItem>{};
    final messages = <Widget>[];
    for (final (i, turn) in turns.indexed) {
      final above = before[i];
      if (above != null) messages.add(i == top && anchor != null ? KeyedSubtree(key: scroll.anchorKey, child: above) : above);
      final item = ChatItem(
        turn: turn,
        index: i,
        earlier: seen,
        features: features,
        fileAt: ref.read(chat.notifier).fileAt,
        nav: nav,
        onRetry: state.busy ? null : (id) => ref.read(chat.notifier).retry(id),
        onAnswer: onAnswer,
        onOther: onOther,
        answerable: i >= lastUser,
      );
      final drawn = style?.build(item) ?? plain(item);
      final message = KeyedSubtree(
        key: i == top && !(anchor != null && above != null) ? scroll.anchorKey : null,
        child: wrap?.call(i, drawn) ?? drawn,
      );
      messages.add(switch (style) {
        null => ChatAppear(key: ValueKey(i), child: message),
        final style => Padding(key: ValueKey(i), padding: EdgeInsets.only(top: style.gap(i)), child: message),
      });
      if (turn is ReplyTurn) seen = mergeItems(seen, turn.items);
    }
    final unset = !config.hasValue || !config.requireValue.llm.complete;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...head,
        for (final child in switch (config) {
          AsyncError(:final error) => [RucFailure(error: error, onRetry: () => ref.invalidate(assistantConfigProvider))],
          AsyncValue(hasValue: false) => [RucMessage.loading()],
          AsyncValue(:final value) when !value!.llm.complete => [
              RucMessage(
                text: l10n.assistantNotConfigured,
                actionLabel: l10n.assistantConfigure,
                onAction: () => ModelSettingsPage.open(context),
              ),
            ],
          _ => messages,
        })
          RepaintBoundary(
            child: Padding(padding: EdgeInsets.only(bottom: style == null || unset ? Gap.l : 0), child: child),
          ),
        ...tail,
        ValueListenableBuilder(
          valueListenable: scroll.spacer,
          builder: (context, h, _) => SizedBox(key: scroll.endKey, height: turns.isEmpty || !spacer ? 0 : h),
        ),
      ],
    );
  }
}

/// 这位用户的服务页上有哪些功能。
Set<String> featureIds(WidgetRef ref) => {
      for (final f in ref.watch(appEntriesProvider).featuresFor(ref.watch(accountProvider).value?.current.level)) f.id,
    };
