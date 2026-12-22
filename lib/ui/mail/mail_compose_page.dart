import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../agent/llm_client.dart' show ChatCancelled;
import '../../agent/mail_draft.dart';
import '../../agent/mail_writer.dart';
import '../../design/components.dart';
import '../../design/floating.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../state/assistant.dart' show assistantClockProvider;
import '../../state/assistant_config.dart';
import '../../state/mail.dart';
import '../../state/voice.dart';
import '../../voice/voice_session.dart';
import '../assistant/assistant_settings_page.dart';
import '../assistant/composer.dart';
import '../assistant/fade_in_text.dart';
import '../assistant/remi.dart';
import '../assistant/voice_widgets.dart';
import '../failure.dart' show errorReason;
import 'mail_marks.dart';
import 'mail_send.dart';

/// 光标右边 [EditableText] 自己留的 1 像素，加上光标的 2 像素。
const _caret = 3.0;

/// 小块与「已修改」那一条的高度。
const _pillHeight = 44.0;

/// 收件人、主题这几行左边那一列的宽度。
const _labelWidth = 52.0;

/// 写信页：和 Remi 改同一份草稿。
///
/// 正文随时可以直接改；底部那条跟 Remi 说怎么改，选中一段再说就只改那一段。Remi 改过的几处标
/// 出来，可以撤销那一次。发送只在右上角。
class MailComposePage extends ConsumerStatefulWidget {
  const MailComposePage({super.key, required this.draft});

  final MailDraft draft;

  /// 打开写信页。按了发送、开始倒数后自己退回来，结果为真。
  static Future<bool> open(BuildContext context, MailDraft draft) => openOn(Navigator.of(context), draft);

  static Future<bool> openOn(NavigatorState navigator, MailDraft draft) async =>
      await navigator.push(MaterialPageRoute<bool>(builder: (_) => MailComposePage(draft: draft))) ?? false;

  @override
  ConsumerState<MailComposePage> createState() => _MailComposePageState();
}

class _MailComposePageState extends ConsumerState<MailComposePage> with TickerProviderStateMixin, WidgetsBindingObserver {
  MailDraft get _draft => widget.draft;

  late final _body = TextEditingController(text: _draft.body);
  late final _subject = TextEditingController(text: _draft.subject);
  late final _to = TextEditingController(text: _write(_draft.to));
  late final _cc = TextEditingController(text: _write(_draft.cc));
  final _bodyFocus = FocusNode();
  final _toFocus = FocusNode();
  final _ccFocus = FocusNode();

  final _ask = FadeInTextController();
  final _askFocus = FocusNode();

  late final VoiceSession _voice = ref.read(voiceSessionProvider);
  late final _meter = VoiceMeter(this, _voice);
  late final Ticker _fade = createTicker(_onFade);

  /// 选中的那一段。点到底部的输入框去说话时它还在，按颜色标着。
  MailMark? _picked;

  /// Remi 在写：完成它就停。
  Completer<void>? _cancel;
  bool _writing = false;
  bool _original = false;
  double _overlay = 120;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _draft.addListener(_onDraft);
    _body.addListener(_onBody);
    _voice.addListener(_onVoice);
    for (final f in [_bodyFocus, _askFocus, _toFocus, _ccFocus]) {
      f.addListener(_refresh);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancel?.complete();
    _draft.removeListener(_onDraft);
    _voice.removeListener(_onVoice);
    if (_voice.active && _voice.origin == VoiceOrigin.composer) _voice.cancel();
    _meter.dispose();
    _fade.dispose();
    for (final c in [_body, _subject, _to, _cc, _ask]) {
      c.dispose();
    }
    for (final f in [_bodyFocus, _askFocus, _toFocus, _ccFocus]) {
      f.dispose();
    }
    // 存草稿会改到对话的状态，等这一帧拆完再做。
    scheduleMicrotask(_draft.settle);
    super.dispose();
  }

  /// 切到后台时先存一次：系统可能就此收掉应用。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _draft.settle();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _onDraft() {
    if (!mounted) return;
    // Remi 改了正文，或撤销了那一次。
    if (_body.text != _draft.body) {
      _body.value = TextEditingValue(text: _draft.body, selection: TextSelection.collapsed(offset: _draft.body.length));
      _picked = null;
    }
    setState(() {});
  }

  void _onBody() {
    final s = _body.selection;
    if (_body.text != _draft.body) {
      _picked = null;
      _draft.edit(_body.text);
      return;
    }
    if (!_bodyFocus.hasFocus || !s.isValid) return;
    final picked = s.isCollapsed || s.textInside(_body.text).trim().isEmpty ? null : (start: s.start, end: s.end);
    if (picked != _picked) setState(() => _picked = picked);
  }

  void _unpick() {
    setState(() => _picked = null);
    _body.selection = TextSelection.collapsed(offset: _body.selection.end.clamp(0, _body.text.length));
  }

  // ---------------------------------------------------------------------------
  // 让 Remi 写
  // ---------------------------------------------------------------------------

  Future<void> _revise(String instruction) async {
    final text = instruction.trim();
    if (text.isEmpty || _cancel != null) return;
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final config = ref.read(assistantConfigProvider).value;
    if (config == null) return;
    final cancel = Completer<void>();
    final base = _draft.revision;
    final body = _draft.body;
    final asked = _ask.text;
    _ask.clear();
    _askFocus.unfocus();
    _bodyFocus.unfocus();
    setState(() {
      _cancel = cancel;
      _writing = _draft.isEmpty;
    });
    try {
      String? name;
      try {
        name = await ref.read(mailDeskProvider).userName?.call();
      } on Object {
        // 名字只用来署名，取不到就不署。
        name = null;
      }
      final result = await reviseMail(
        ref.read(chatModelFactoryProvider)(config.llm),
        body: body,
        instruction: text,
        now: ref.read(assistantClockProvider)(),
        cancelled: cancel.future,
        selection: _picked,
        original: _draft.original,
        userName: name,
      );
      // 停了，或这期间草稿变了（改了主题之类不算正文，照样能用）：以用户手上的为准。
      if (cancel.isCompleted || (_draft.revision != base && _draft.body != body)) return;
      _draft.revise(result.body, changed: result.changed);
    } on ChatCancelled {
      if (mounted) _ask.text = asked;
    } on Object catch (error) {
      if (!mounted) return;
      if (cancel.isCompleted) return;
      // 说的话放回去，改改再试。
      _ask.text = asked;
      messenger.showRucSnackBar(l10n.mailReviseFailed(errorReason(l10n, error)), replace: true);
    } finally {
      if (mounted) setState(() => _cancel = null);
    }
  }

  void _stop() {
    if (_cancel case final cancel? when !cancel.isCompleted) cancel.complete();
  }

  // ---------------------------------------------------------------------------
  // 语音
  // ---------------------------------------------------------------------------

  void _onVoice() {
    if (!mounted || !_voice.hasTranscript || ModalRoute.of(context)?.isCurrent == false) return;
    final text = _voice.takeTranscript()!;
    final animate = !Motion.reduced(context);
    _ask.fadeIn(text, animate: animate);
    _fade.stop();
    if (animate) {
      _fade.start();
    } else {
      _askFocus.requestFocus();
    }
  }

  void _onFade(Duration elapsed) {
    _ask.advance(elapsed);
    if (_ask.fading) return;
    _fade.stop();
    _askFocus.requestFocus();
  }

  static const _system = MethodChannel('rucgo/system');

  void _onHintAction(VoiceHint hint) {
    switch (hint) {
      case VoiceFailedHint():
        _voice.retry();
      case VoicePermissionHint():
        _voice.dismissHint();
        _system.invokeMethod<void>('openAppSettings');
      case VoiceNotConfiguredHint():
        _voice.dismissHint();
        AssistantSettingsPage.open(context);
      case _:
        break;
    }
  }

  // ---------------------------------------------------------------------------
  // 收件人与发送
  // ---------------------------------------------------------------------------

  static String _write(List<MailPerson> people) => people.map((p) => p.address).join(', ');

  static final _address = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

  /// 把填的地址读成收件人，原来就有的保留名字。有一个不完整就为空。
  static List<MailPerson>? _read(String text, List<MailPerson> known) {
    final people = <MailPerson>[];
    for (final part in text.split(RegExp(r'[\s,，;；、]+'))) {
      if (part.isEmpty) continue;
      if (!_address.hasMatch(part)) return null;
      final person = known.where((p) => p.same(part)).firstOrNull ?? MailPerson(part);
      if (!people.contains(person)) people.add(person);
    }
    return people;
  }

  Future<void> _send() async {
    final l10n = L10n.of(context);
    final to = _read(_to.text, _draft.to);
    final cc = _read(_cc.text, _draft.cc);
    if (to == null || cc == null) {
      ScaffoldMessenger.of(context).showRucSnackBar(l10n.mailBadAddress, replace: true);
      return;
    }
    if (_cancel != null) return;
    _draft.setPeople(to: to, cc: cc);
    FocusScope.of(context).unfocus();
    if (await sendMailDraft(context, _draft) && mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    final barBottom = (keyboard > 0 ? keyboard : media.padding.bottom) + floatGap;
    final ready = ref.watch(assistantConfigProvider).value?.llm.complete ?? false;
    final busy = _cancel != null;
    final reserved = ready ? barBottom + _overlay + Gap.xl : barBottom + Gap.l;
    // 输入框默认带主题的字距，垫在底下的标记按这份样式排字：写明为零，两边才对得上。
    final style = t.body.copyWith(color: c.textPrimary, height: 1.75, letterSpacing: 0);
    final original = _draft.original;
    // 正在改或撤销得了时，选中的那段颜色让给 Remi 改过的几处。
    final marks = _picked != null && !_bodyFocus.hasFocus ? [_picked!] : _draft.marks;

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          Positioned.fill(
            child: MediaQuery(
              data: media.copyWith(padding: media.padding.copyWith(bottom: reserved)),
              child: RucPage(
                title: '',
                large: false,
                actions: [
                  RucBarAction(
                    icon: Icons.attach_file_rounded,
                    tooltip: l10n.mailAttach,
                    onPressed: () => unawaited(attachMailFile(_draft)),
                  ),
                  _SendPill(label: l10n.mailSend, onTap: busy ? null : _send),
                ],
                padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.s, pageInset + Gap.xs, 0),
                children: [
                  _PeopleRow(label: l10n.mailTo, people: _draft.to, controller: _to, focus: _toFocus),
                  if (_draft.cc.isNotEmpty || _ccFocus.hasFocus)
                    _PeopleRow(label: l10n.mailCc, people: _draft.cc, controller: _cc, focus: _ccFocus),
                  _Line(
                    label: l10n.mailSubject,
                    child: TextField(
                      controller: _subject,
                      onChanged: _draft.setSubject,
                      style: t.rowTitle,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration.collapsed(hintText: null),
                    ),
                  ),
                  for (final f in _draft.files)
                    _Line(
                      label: l10n.mailFile,
                      trailing: IconButton(
                        tooltip: l10n.mailDetach,
                        icon: Icon(Icons.close_rounded, size: 20, color: c.textTertiary),
                        onPressed: () => _draft.detach(f),
                      ),
                      child: Text(f.name, style: t.rowTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  const SizedBox(height: Gap.l),
                  AnimatedOpacity(
                    opacity: busy ? 0.45 : 1,
                    duration: Motion.enter,
                    child: MailMarks(
                      text: _body.text,
                      marks: marks,
                      style: style,
                      color: c.highlight,
                      trailing: _caret,
                      child: Semantics(
                        label: l10n.mailBodyLabel,
                        child: TextField(
                          controller: _body,
                          focusNode: _bodyFocus,
                          readOnly: busy,
                          style: style,
                          minLines: 5,
                          maxLines: null,
                          keyboardType: TextInputType.multiline,
                          scrollPadding: EdgeInsets.fromLTRB(20, 80, 20, reserved),
                          decoration: InputDecoration.collapsed(
                            hintText: l10n.mailBodyHint,
                            hintStyle: style.copyWith(color: c.textTertiary),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: Gap.l),
                  if (original != null) ...[
                    Divider(height: 0.5, thickness: 0.5, color: c.border),
                    Semantics(
                      expanded: _original,
                      child: InkWell(
                        onTap: () => setState(() => _original = !_original),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: Row(
                            children: [
                              Expanded(child: Text(l10n.mailOriginal(original.summary.from.label), style: t.label)),
                              AnimatedRotation(
                                turns: _original ? 0.5 : 0,
                                duration: Motion.of(context, Motion.enter),
                                curve: Motion.enterCurve,
                                child: Icon(Icons.expand_more_rounded, size: 20, color: c.textTertiary),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    RucExpand(
                      open: _original,
                      builder: (_) => SelectableText(original.text, style: t.body.copyWith(height: 1.7)),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (ready) ...[
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: barBottom + _overlay + Gap.xl,
              child: const RucBottomFade(),
            ),
            Positioned(
              left: floatInset,
              right: floatInset,
              bottom: barBottom,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: maxContentWidth),
                  child: MeasureHeight(
                    onHeight: (h) {
                      if (mounted) setState(() => _overlay = h);
                    },
                    child: _overlayColumn(context, busy: busy),
                  ),
                ),
              ),
            ),
            Positioned(
              left: floatInset,
              right: floatInset,
              bottom: barBottom + composerMinHeight + Gap.l,
              child: Center(
                child: ListenableBuilder(
                  listenable: _voice,
                  builder: (context, _) => VoiceHintPill(
                    hint: _voice.origin == VoiceOrigin.composer ? _voice.hint : null,
                    onAction: _onHintAction,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _overlayColumn(BuildContext context, {required bool busy}) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final empty = _draft.isEmpty;
    final picked = _picked;
    final chips = busy
        ? const <String>[]
        : picked != null
            ? [l10n.mailChipSofter, l10n.mailChipDelete]
            : empty
                ? [if (_draft.original != null) l10n.mailChipWrite]
                : [l10n.mailChipShorter, l10n.mailChipThanks];
    final speaking = _voice.origin == VoiceOrigin.composer && (_voice.active || _voice.hint != null);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RucSwitcher(
          glass: true,
          alignment: Alignment.bottomLeft,
          child: busy
              ? _Note(
                  key: const ValueKey('busy'),
                  child: RucShimmerText(
                    _writing ? l10n.mailWriting : l10n.mailRevising,
                    style: t.label,
                    base: c.textTertiary,
                    highlight: c.textPrimary,
                  ),
                )
              : _draft.canUndo && picked == null
                  ? _Note(
                      key: const ValueKey('changed'),
                      action: RucTextButton(label: l10n.mailUndo, onPressed: _draft.undoRevision),
                      child: Text(l10n.mailChanged, style: t.label.copyWith(color: c.textPrimary)),
                    )
                  : const SizedBox(key: ValueKey('none'), width: double.infinity),
        ),
        ListenableBuilder(
          listenable: _voice,
          builder: (context, child) => speaking && _voice.active ? const SizedBox(width: double.infinity) : child!,
          child: chips.isEmpty
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: Gap.s),
                  child: Wrap(
                    spacing: Gap.s,
                    runSpacing: Gap.s,
                    children: [for (final s in chips) _Chip(key: ValueKey(s), label: s, onTap: () => unawaited(_revise(s)))],
                  ),
                ),
        ),
        const SizedBox(height: Gap.s),
        AssistantComposer(
          hint: picked != null
              ? l10n.mailAskSentence
              : empty
                  ? l10n.mailAskWrite
                  : l10n.mailAskChange,
          top: picked == null
              ? null
              : _Picked(text: _body.text.substring(picked.start, picked.end), onClear: busy ? null : _unpick),
          controller: _ask,
          focus: _askFocus,
          busy: busy,
          onSend: (text) => unawaited(_revise(text)),
          onStop: _stop,
          voice: _voice,
          meter: _meter,
        ),
      ],
    );
  }
}

/// 右上角的「发送」：全页唯一的深色块。
class _SendPill extends StatelessWidget {
  const _SendPill({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
      child: Center(
        widthFactor: 1,
        child: AnimatedOpacity(
        opacity: onTap == null ? 0.4 : 1,
        duration: Motion.press,
        child: RucPressScale(
          enabled: onTap != null,
          child: Material(
            color: c.textPrimary,
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox(
                height: 44,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Gap.xl),
                  child: Center(widthFactor: 1, child: Text(label, style: context.type.button.copyWith(color: c.surface))),
                ),
              ),
            ),
          ),
        ),
        ),
      ),
    );
  }
}

/// 正文上面的一行：左边名目，右边内容，底下一条细线。
class _Line extends StatelessWidget {
  const _Line({required this.label, required this.child, this.trailing});

  final String label;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.colors.border, width: 0.5))),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: _labelWidth),
                child: Text(label, style: context.type.label),
              ),
              const SizedBox(width: Gap.s),
              Expanded(child: child),
              ?trailing,
            ],
          ),
        ),
      );
}

/// 收件人、抄送：平时写名字与地址，点了直接改地址。
class _PeopleRow extends StatelessWidget {
  const _PeopleRow({required this.label, required this.people, required this.controller, required this.focus});

  final String label;
  final List<MailPerson> people;
  final TextEditingController controller;
  final FocusNode focus;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final named = people.any((p) => p.name.isNotEmpty) &&
        controller.text == people.map((p) => p.address).join(', ') &&
        !focus.hasFocus;
    return _Line(
      label: label,
      child: Stack(
        alignment: AlignmentDirectional.centerStart,
        children: [
          // 输入框一直在，只在显示名字时看不见：点下去焦点直接落进来。
          Opacity(
            opacity: named ? 0 : 1,
            child: TextField(
              controller: controller,
              focusNode: focus,
              style: t.rowTitle,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration.collapsed(hintText: null),
            ),
          ),
          if (named)
            IgnorePointer(
              child: people.length == 1
                  ? Row(
                      children: [
                        Text(people.first.name, style: t.rowTitle),
                        const SizedBox(width: Gap.s),
                        Expanded(
                          child: Text(people.first.address, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                      ],
                    )
                  : Text(
                      people.map((p) => p.label).join(l10n.listSeparator),
                      style: t.rowTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
            ),
        ],
      ),
    );
  }
}

/// 底部浮着的一条状态：Remi、一句话、可能有的一个动作。
class _Note extends StatelessWidget {
  const _Note({super.key, required this.child, this.action});

  final Widget child;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Align(
        alignment: AlignmentDirectional.centerStart,
        child: GlassContainer(
          useOwnLayer: true,
          settings: floatingGlassSettings(context),
          quality: GlassQuality.standard,
          shape: const LiquidRoundedSuperellipse(borderRadius: _pillHeight / 2),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _pillHeight),
            child: Padding(
              padding: EdgeInsets.only(left: Gap.l - 2, right: action == null ? Gap.l - 2 : Gap.xs),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Remi(size: 18),
                  const SizedBox(width: Gap.s),
                  child,
                  ?action,
                ],
              ),
            ),
          ),
        ),
      );
}

/// 点了就让 Remi 照做的小块。
class _Chip extends StatelessWidget {
  const _Chip({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        child: RucPressScale(
          child: GestureDetector(
            onTap: onTap,
            child: GlassContainer(
              useOwnLayer: true,
              settings: floatingGlassSettings(context),
              quality: GlassQuality.standard,
              height: _pillHeight,
              shape: const LiquidRoundedSuperellipse(borderRadius: _pillHeight / 2),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l),
                child: Center(
                  widthFactor: 1,
                  child: Text(label, style: context.type.label.copyWith(color: context.colors.textPrimary), maxLines: 1),
                ),
              ),
            ),
          ),
        ),
      );
}

/// 输入条里、输入框上面：选中的那一段。
class _Picked extends StatelessWidget {
  const _Picked({required this.text, required this.onClear});

  final String text;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.s, Gap.s, Gap.s, 0),
      child: DecoratedBox(
        decoration: ShapeDecoration(color: c.highlight, shape: rucShape(Radii.control)),
        child: Row(
          children: [
            const SizedBox(width: Gap.m),
            Expanded(
              child: Text(
                text.replaceAll('\n', ' '),
                style: context.type.rowMeta.copyWith(color: c.textPrimary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              tooltip: L10n.of(context).mailUnselect,
              icon: Icon(Icons.close_rounded, size: 18, color: c.textSecondary),
              onPressed: onClear,
            ),
          ],
        ),
      ),
    );
  }
}
