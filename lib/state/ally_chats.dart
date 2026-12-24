/// 哪些对话算 Remi Ally 自己的：从启用那刻起重新开始，以前的、停用期间的都不接进来。
///
/// 那些对话照常存着，搜索和 conversation_search 仍找得到，停用后也还在列表里。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/chat_store.dart';
import 'assistant.dart';
import 'dependencies.dart';
import 'proactive.dart';

/// 启用的一段时间，还开着的没有 [until]。
typedef AllySpan = ({DateTime from, DateTime? until});

final allyChatsProvider = NotifierProvider<AllyChats, List<AllySpan>>(AllyChats.new, name: 'allyChats');

class AllyChats extends Notifier<List<AllySpan>> {
  @override
  List<AllySpan> build() => [
    for (final s in ref.watch(preferencesProvider).getStringList(ProactiveKeys.spans) ?? const <String>[])
      switch (s.split('|')) {
        [final from, final until] => (from: DateTime.parse(from), until: DateTime.tryParse(until)),
        _ => throw FormatException('启用 Remi Ally 的时间认不出来', s),
      },
  ];

  /// 刚启用：开着的那段先放下。
  Future<void> begin() {
    ref.read(assistantChatProvider.notifier).reset();
    final now = ref.read(assistantClockProvider)();
    return _save([..._closed(now), (from: now, until: null)]);
  }

  /// 停用：开着的那段先放下，以后聊的不算进来。
  Future<void> end() {
    ref.read(assistantChatProvider.notifier).reset();
    return _save(_closed(ref.read(assistantClockProvider)()));
  }

  List<AllySpan> _closed(DateTime now) => [for (final s in state) (from: s.from, until: s.until ?? now)];

  Future<void> _save(List<AllySpan> next) async {
    state = next;
    await ref.read(preferencesProvider).setStringList(ProactiveKeys.spans, [
      for (final s in next) '${s.from.toIso8601String()}|${s.until?.toIso8601String() ?? ''}',
    ]);
  }

  /// 开始于 [started] 的那段算不算。没有记过启用时间的（早先的试用版）都算。
  bool owns(DateTime started) =>
      state.isEmpty ||
      state.any((s) => !started.isBefore(s.from) && (s.until == null || started.isBefore(s.until!)));

  List<ChatSummary> of(List<ChatSummary> all) => [for (final c in all) if (owns(c.started)) c];
}
