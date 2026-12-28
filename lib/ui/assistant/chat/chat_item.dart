import 'dart:io';

import 'package:flutter/widgets.dart';

import '../../../agent/views.dart';
import '../../../state/assistant.dart';
import '../../today/tiles/tile_specs.dart' show TodayNav;

/// 对话里要画的一条，与画它要用的。普通页的画法是 `ChatReply` 与 `UserBubble`，页面也可以换成自己的
/// （[ChatItemStyle]）。
class ChatItem {
  const ChatItem({
    required this.turn,
    required this.index,
    required this.earlier,
    required this.features,
    required this.fileAt,
    required this.nav,
    this.onRetry,
    this.onAskAgain,
    this.onAnswer,
    this.onOther,
    this.answerable = false,
  });

  final ChatTurn turn;

  /// 在这段对话里是第几条。
  final int index;

  /// 前几问给了编号的数据，见 [layoutAnswer]。
  final Map<String, ViewItem> earlier;

  /// 入口能开的功能，见 [layoutAnswer]。
  final Set<String> features;

  /// 工作区路径对应的文件，不存在时为空。
  final File? Function(String path) fileAt;
  final TodayNav nav;

  /// 重新取没查到的那一步。回答进行中、只看的为空。
  final Future<void> Function(String stepId)? onRetry;

  /// 这一问没答成，再问一遍。只有最后一条、出了错的有。
  final VoidCallback? onAskAgain;

  /// 点了问题下面的一个选项、点了「其他」。只看的为空。
  final ValueChanged<String>? onAnswer;
  final VoidCallback? onOther;

  /// 这一条之后用户还没有说过话：问的问题还能点选项回答。
  final bool answerable;
}

/// 一页自己的画法：每一条怎么画，第几条上面空多少。出现时的动画也由它管。
class ChatItemStyle {
  const ChatItemStyle({required this.build, required this.gap});

  final Widget Function(ChatItem item) build;
  final double Function(int index) gap;
}
