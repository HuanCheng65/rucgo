/// Remi Ally 自己的对话：只有它开的那几段。启用以前、停用期间的不接进来，搜索和 conversation_search
/// 仍找得到，停用后也还在列表里。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/chat_store.dart';
import '../../../state/chat_history.dart';
import 'settings.dart';

/// 由 Remi Ally 开的各段，最近的在前。
final allyChatsProvider = Provider((ref) => AllyChats(ref), name: 'allyChats');

class AllyChats {
  const AllyChats(this._ref);

  final Ref _ref;

  Future<List<ChatSummary>> all() async =>
      [for (final c in await _ref.read(chatStoreProvider).all()) if (c.openedBy == allyPluginId) c];
}
