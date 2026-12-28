import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../agent/llm_client.dart' show ChatCancelled;
import '../../agent/mail_draft.dart';
import '../../agent/mail_writer.dart';
import '../../agent/model_usage.dart';
import '../../design/components.dart';
import '../../design/floating.dart';
import '../../design/menu.dart';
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
import '../assistant/assistant_model_page.dart' show ModelSettingsPage;
import '../assistant/composer.dart';
import '../assistant/fade_in_text.dart';
import '../assistant/remi.dart';
import '../assistant/voice_widgets.dart';
import '../failure.dart' show errorReason;
import 'mail_file.dart';
import 'mail_labels.dart';
import 'mail_marks.dart';
import 'mail_people_field.dart';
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
  const MailComposePage({super.key, required this.draft, this.ask});

  final MailDraft draft;

  /// 一打开就让 Remi 照这句话写（点了一种现成的答复）。
  final String? ask;

  /// 打开写信页。按了发送、开始倒数后自己退回来，结果为真。
  static Future<bool> open(BuildContext context, MailDraft draft) => openOn(Navigator.of(context), draft);

  static Future<bool> openOn(NavigatorState navigator, MailDraft draft, {String? ask}) async =>
      await navigator.push(MaterialPageRoute<bool>(builder: (_) => MailComposePage(draft: draft, ask: ask))) ?? false;

  @override
  ConsumerState<MailComposePage> createState() => _MailComposePageState();
}

class _MailComposePageState extends ConsumerState<MailComposePage> with TickerProviderStateMixin, WidgetsBindingObserver {
  MailDraft get _draft => widget.draft;

  late final _body = TextEditingController(text: _draft.body);
  late final _subject = TextEditingController(text: _draft.subject);
  late final _signature = TextEditingController(text: _draft.signature);
  final _bodyFocus = FocusNode();
  final _to = GlobalKey<MailPeopleFieldState>();
  final _cc = GlobalKey<MailPeopleFieldState>();
  final _bcc = GlobalKey<MailPeopleFieldState>();

  /// 抄送、密送、发件人几行展开着。
  late bool _more = _draft.cc.isNotEmpty || _draft.bcc.isNotEmpty;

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
  late bool _original = _draft.forward;

  /// 打开时有签名：删空了那一栏也留着，还能再写。
  late final _signed = _draft.signature.isNotEmpty;
  double _overlay = 120;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _draft.addListener(_onDraft);
    _body.addListener(_onBody);
    _voice.addListener(_onVoice);
    for (final f in [_bodyFocus, _askFocus]) {
      f.addListener(_refresh);
    }
    if (widget.ask case final ask? when _draft.isEmpty) {
      unawaited(ref.read(assistantConfigProvider.future).then((_) {
        if (mounted) return _revise(ask);
      }));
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
    for (final c in [_body, _subject, _signature, _ask]) {
      c.dispose();
    }
    for (final f in [_bodyFocus, _askFocus]) {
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
        ref.read(singleModelProvider)(config.llm.forUse(ModelUseKind.write)),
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
        ModelSettingsPage.open(context);
      case _:
        break;
    }
  }

  // ---------------------------------------------------------------------------
  // 收件人与发送
  // ---------------------------------------------------------------------------

  Future<void> _send() async {
    final l10n = L10n.of(context);
    // 还没成块的地址先收进来。
    if ([_to, _cc, _bcc].any((f) => !(f.currentState?.commit() ?? true))) {
      ScaffoldMessenger.of(context).showRucSnackBar(l10n.mailBadAddress, replace: true);
      return;
    }
    if (_cancel != null) return;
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
    final accounts = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
    final account = accounts.where((a) => a.id == _draft.account).firstOrNull;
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
                  MailPeopleField(
                    key: _to,
                    label: l10n.mailTo,
                    people: _draft.to,
                    autofocus: _draft.to.isEmpty,
                    onChanged: (all) => _draft.setPeople(to: all),
                    trailing: RucSwitcher(
                      fast: true,
                      alignment: Alignment.centerRight,
                      child: _more
                          ? const SizedBox(key: ValueKey('more'), height: 48)
                          : SizedBox(
                              key: const ValueKey('cc'),
                              height: 48,
                              child: Center(
                                widthFactor: 1,
                                child: RucTextButton(
                                  label: l10n.mailCc,
                                  color: c.textSecondary,
                                  onPressed: () => setState(() => _more = true),
                                ),
                              ),
                            ),
                    ),
                  ),
                  RucExpand(
                    open: _more,
                    builder: (_) => Column(
                      children: [
                        MailPeopleField(key: _cc, label: l10n.mailCc, people: _draft.cc, onChanged: (all) => _draft.setPeople(cc: all)),
                        MailPeopleField(key: _bcc, label: l10n.mailBcc, people: _draft.bcc, onChanged: (all) => _draft.setPeople(bcc: all)),
                        if (accounts.length > 1 && account != null)
                          RucMenu(
                            semanticLabel: l10n.mailFrom,
                            groups: [
                              [
                                for (final a in accounts)
                                  RucMenuItem(
                                    label: mailAccountName(l10n, a),
                                    selected: a.id == account.id,
                                    onTap: () => _draft.setAccount(a.id),
                                  ),
                              ],
                            ],
                            triggerBuilder: (context, toggle) => InkWell(
                              onTap: toggle,
                              child: _Line(
                                label: l10n.mailFrom,
                                trailing: Icon(Icons.unfold_more_rounded, size: 20, color: c.textTertiary),
                                child: Text(mailAccountName(l10n, account), style: t.rowTitle),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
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
                  const SizedBox(height: Gap.l),
                  AnimatedOpacity(
                    opacity: busy ? 0.45 : 1,
                    duration: Motion.enter,
                    curve: Motion.enterCurve,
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
                          minLines: _draft.signature.isEmpty && _draft.files.isEmpty ? 5 : 3,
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
                  if (_signature.text.isNotEmpty || _signed) ...[
                    const SizedBox(height: Gap.l),
                    Semantics(
                      label: l10n.mailSignature,
                      child: TextField(
                        controller: _signature,
                        onChanged: _draft.setSignature,
                        style: style.copyWith(color: c.textSecondary, height: 1.6),
                        maxLines: null,
                        scrollPadding: EdgeInsets.fromLTRB(20, 80, 20, reserved),
                        decoration: const InputDecoration.collapsed(hintText: null),
                      ),
                    ),
                  ],
                  RucColumnChanges(
                    children: [
                      if (_draft.files.isNotEmpty) const SizedBox(key: ValueKey('gap'), height: Gap.xl),
                      for (final f in _draft.files)
                        Padding(
                          // 同一个文件能加两次，不能按路径认。
                          key: ObjectKey(f),
                          padding: const EdgeInsets.only(bottom: Gap.s),
                          child: MailFileCard(
                            name: f.name,
                            size: f.size,
                            trailing: IconButton(
                              tooltip: l10n.mailDetach,
                              icon: Icon(Icons.close_rounded, size: 20, color: c.textTertiary),
                              onPressed: () => _draft.detach(f),
                            ),
                          ),
                        ),
                    ],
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
                              Expanded(child: Text(
                                _draft.forward ? l10n.mailForwarded : l10n.mailOriginal(original.summary.from.label),
                                style: t.label,
                              )),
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
                ? [if (_draft.original != null && !_draft.forward) l10n.mailChipWrite]
                : [l10n.mailChipShorter, l10n.mailChipThanks];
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
          builder: (context, _) {
            final speaking = _voice.origin == VoiceOrigin.composer && _voice.active;
            return RucSwitcher(
              glass: true,
              alignment: Alignment.bottomLeft,
              child: chips.isEmpty || speaking
                  ? const SizedBox(key: ValueKey(''), width: double.infinity)
                  : Padding(
                      key: ValueKey(chips.join('\n')),
                      padding: const EdgeInsets.only(top: Gap.s),
                      child: Wrap(
                        spacing: Gap.s,
                        runSpacing: Gap.s,
                        children: [for (final s in chips) MailFloatChip(key: ValueKey(s), label: s, onTap: () => unawaited(_revise(s)))],
                      ),
                    ),
            );
          },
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
          curve: Motion.pressCurve,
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
