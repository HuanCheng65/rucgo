import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 从别处带着一句话去问 Remi：外壳切到 Remi 页，输入框里写好开头，光标放在末尾。用户补完再发。
final assistantPrefillProvider = NotifierProvider<AssistantPrefill, String?>(AssistantPrefill.new, name: 'assistantPrefill');

class AssistantPrefill extends Notifier<String?> {
  @override
  String? build() => null;

  void ask(String text) => state = text;

  /// 取走，只用一次。
  String? take() {
    final text = state;
    state = null;
    return text;
  }
}
