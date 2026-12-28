import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show MethodChannel;

import '../../../design/motion.dart';
import '../../../state/chat_drafts.dart';
import '../../../voice/voice_session.dart';
import '../assistant_model_page.dart' show ModelSettingsPage;
import '../fade_in_text.dart';
import '../voice_widgets.dart';
import 'attachments.dart';

/// 对话页的输入：输入框里的字与光标、语音输入。语音与底栏圆钮共用一个 [VoiceSession]。
class ChatInput {
  ChatInput({required TickerProvider vsync, required this.voice, required this.context, this.listenRequests})
    : meter = VoiceMeter(vsync, voice) {
    _fade = vsync.createTicker(_onFade);
    voice.addListener(_onVoice);
    listenRequests?.addListener(listen);
  }

  final VoiceSession voice;

  /// 外壳每加一就开始轻点录音（读屏在圆钮上选了「语音提问」）。
  final ValueListenable<int>? listenRequests;

  /// 这一页，已经拆掉了为空。
  final BuildContext? Function() context;

  final VoiceMeter meter;
  final text = FadeInTextController();

  /// 选好、要跟着下一句发的照片和文件。
  final files = PendingFiles();
  final focus = FocusNode();

  /// 识别出的字淡入时逐帧推进。
  late final Ticker _fade;

  static const _system = MethodChannel('rucgo/system');

  /// 开始轻点录音。
  void listen() {
    if (context() != null) voice.press(VoiceOrigin.composer, locked: true);
  }

  /// 先写好一段，光标放在末尾交给用户接着写。
  void write(String value) {
    text.value = TextEditingValue(text: value, selection: TextSelection.collapsed(offset: value.length));
    focus.requestFocus();
  }

  /// 替用户先写好一段。已经写着别的就另起一行接在后面，不盖掉；末尾已经是这一段的不再接。
  void append(String value) {
    final written = text.text.trimRight();
    if (value.isEmpty || written.endsWith(value.trimRight())) return focus.requestFocus();
    write(written.isEmpty ? value : '$written\n$value');
  }

  /// 没发出去的字与文件，都没有时为空。
  ChatDraft? get draft =>
      text.text.trim().isEmpty && files.files.isEmpty ? null : (text: text.text, files: files.files);

  /// 接着上次离开这一页时写到一半的。
  void restore(ChatDraft? draft) {
    if (draft == null) return;
    text.text = draft.text;
    files.restore(draft.files);
  }

  /// 这一句能不能发：有字，或带着文件；文件还在读时等它读完。
  bool sendable(String value) => files.reading == 0 && (value.trim().isNotEmpty || files.isNotEmpty);

  /// 在这里说的、识别的都不要了。
  void cancelVoice() {
    if (voice.active && voice.origin == VoiceOrigin.composer) voice.cancel();
  }

  /// 识别出了字：填进输入框，按词一组淡入；淡完把光标交给输入框，接着改或直接发。
  void _onVoice() {
    final context = this.context();
    if (!voice.hasTranscript || context == null) return;
    // 上面压着写信页时，那边也有一个输入条，字归它。
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final heard = voice.takeTranscript()!;
    final animate = !Motion.reduced(context);
    text.fadeIn(heard, animate: animate);
    _fade.stop();
    animate ? _fade.start() : focus.requestFocus();
  }

  void _onFade(Duration elapsed) {
    text.advance(elapsed);
    if (text.fading) return;
    _fade.stop();
    focus.requestFocus();
  }

  void onHintAction(VoiceHint hint) {
    switch (hint) {
      case VoiceFailedHint():
        voice.retry();
      case VoicePermissionHint():
        voice.dismissHint();
        _system.invokeMethod<void>('openAppSettings');
      case VoiceNotConfiguredHint():
        voice.dismissHint();
        if (context() case final context?) ModelSettingsPage.open(context);
      case _:
        break;
    }
  }

  void dispose() {
    listenRequests?.removeListener(listen);
    voice.removeListener(_onVoice);
    // 离开这一页：在说的、在识别的都不要了。
    cancelVoice();
    meter.dispose();
    _fade.dispose();
    text.dispose();
    files.dispose();
    focus.dispose();
  }
}
