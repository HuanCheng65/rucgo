import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/quoted.dart';
import '../../../design/page.dart';
import '../../../design/tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../state/assistant.dart';
import '../../../state/assistant_prefill.dart';
import '../../../state/identity.dart';
import '../../../state/voice.dart';
import '../../entries.dart';
import 'chat_input.dart';
import 'chat_remi.dart';
import 'chat_scroll.dart';

/// 一个对话页的几件零件与它们的开关：滚动、输入、Remi。画面用 `ChatFrame` 拼，消息用
/// `ChatMessages` 排；页面自己决定显示哪些对话、标题栏放什么。
mixin ChatPageParts<T extends ConsumerStatefulWidget> on ConsumerState<T>, TickerProviderStateMixin<T> {
  /// 这一页的对话。
  NotifierProvider<AssistantChat, ChatState> get chat;

  /// 正显示着。主对话是外壳的一页，一直建着，切走时为假。
  bool get active;

  /// 一句话都没说过。
  bool get empty;

  /// 打招呼的是大 Remi。
  bool get largeRemi => empty;

  /// 要不要接别处带过来的一句话（[assistantPrefillProvider]）。
  bool get takesPrefill => true;

  ValueListenable<int>? get listenRequests => null;

  /// 停在顶上的那一条的上沿。
  double get topLine => MediaQuery.paddingOf(context).top + barHeight + Gap.s;

  /// 量过一遍、没有要跳的地方。
  void onScrollMeasured(ScrollPosition position) {}

  BuildContext? _here() => mounted ? context : null;

  late final scroll = ChatScroll(
    vsync: this,
    context: _here,
    topLine: () => topLine,
    busy: () => ref.read(chat).busy,
    onMeasured: onScrollMeasured,
  );
  late final input = ChatInput(
    vsync: this,
    voice: ref.read(voiceSessionProvider),
    context: _here,
    listenRequests: listenRequests,
  );
  late final remi = ChatRemi(vsync: this, context: () => active ? _here() : null, large: () => largeRemi)
    ..addListener(() => setState(() {}));

  @override
  void initState() {
    super.initState();
    // 用到之前就要在：外壳要录音、换了识别出的字都直接找它。
    input;
    scroll;
    takePrefill();
    if (ref.read(chat).turns.isNotEmpty) scroll.toEnd();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    remi.enter(ModalRoute.of(context)?.animation);
  }

  /// [active] 变了。切回来滚到最新、打个招呼；切走时在说的不要了，收起键盘。
  void activeChanged() {
    if (active) {
      SchedulerBinding.instance.addPostFrameCallback((_) => remi.greet());
      if (!empty) scroll.toEnd();
    } else {
      input
        ..cancelVoice()
        ..focus.unfocus();
    }
  }

  /// 从别处带着一句话过来问、几个文件过来问（如邮件页的「问 Remi」、别的应用的分享）。
  void takePrefill() {
    if (!takesPrefill || ref.read(assistantPrefillProvider) == null) return;
    // 取走要改提供者，不能在建页面的途中做；也等外壳先切到这一页再要焦点。
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final prefill = ref.read(assistantPrefillProvider.notifier).take();
      if (prefill == null) return;
      // 写到一半的话留着，带来的接在后面。
      append(prefill.text);
      input.files.add(prefill.files, l10n: L10n.of(context), messenger: ScaffoldMessenger.of(context));
    });
  }

  /// 替用户先写好一段，接在写到一半的后面。
  void append(String text) => input.append(text);

  Map<String, String> _features(L10n l10n) => {
        for (final f in ref.read(appEntriesProvider).featuresFor(ref.read(accountProvider).value?.current.level))
          f.id: f.label(l10n),
      };

  /// 最后一问没答成，再问一遍。
  void askAgain() {
    final l10n = L10n.of(context);
    scroll.follow();
    ref.read(chat.notifier).askAgain(features: _features(l10n), mainCampus: l10n.campusMain, l10n: l10n);
  }

  /// 把 [text] 连同选好的照片和文件发给这一页的对话。[quoted] 是它回复的那一条。
  /// [edits] 是改刚才那一句。
  void ask(String text, {QuotedMessage? quoted, bool edits = false}) {
    final l10n = L10n.of(context);
    final files = input.files.take();
    if (files.isNotEmpty) ref.read(attachNoticeProvider.notifier).seen();
    final features = _features(l10n);
    final notifier = ref.read(chat.notifier);
    if (edits) {
      unawaited(notifier.edit(text, files: files, features: features, mainCampus: l10n.campusMain, l10n: l10n));
    } else {
      notifier.send(text, files: files, quoted: quoted, features: features, mainCampus: l10n.campusMain, l10n: l10n);
    }
  }

  @override
  void dispose() {
    input.dispose();
    remi.dispose();
    scroll.dispose();
    super.dispose();
  }
}
