import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 从别处带来问 Remi 的：一句话、几个文件。
typedef Prefill = ({String text, List<({File file, String name})> files});

/// 从别处带着一句话、几个文件去问 Remi：外壳切到 Remi 页，放进输入条，光标放在末尾。用户补完再发。
final assistantPrefillProvider = NotifierProvider<AssistantPrefill, Prefill?>(AssistantPrefill.new, name: 'assistantPrefill');

class AssistantPrefill extends Notifier<Prefill?> {
  @override
  Prefill? build() => null;

  void ask(String text, {List<({File file, String name})> files = const []}) => state = (text: text, files: files);

  /// 取走，只用一次。
  Prefill? take() {
    final prefill = state;
    state = null;
    return prefill;
  }
}

/// 从别处点开主对话里的一段（给出编号）：外壳切到 Remi 页，由那一页决定怎么给用户看。
final chatToShowProvider = NotifierProvider<ChatToShow, String?>(ChatToShow.new, name: 'chatToShow');

class ChatToShow extends Notifier<String?> {
  @override
  String? build() => null;

  void show(String id) => state = id;

  /// 取走，只用一次。
  String? take() {
    final id = state;
    state = null;
    return id;
  }
}
