import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/quick_due.dart';
import '../../agenda/repeat.dart';
import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/agenda.dart';
import '../../state/agenda_book.dart';
import '../../state/evaluation.dart';
import '../../state/obe.dart' show obeContentProvider;
import '../../state/obe_news.dart' show obeSeenProvider;
import '../../state/voice.dart';
import '../../voice/voice_session.dart';
import '../assistant/assistant_settings_page.dart';
import '../assistant/composer.dart';
import '../assistant/fade_in_text.dart';
import '../assistant/voice_widgets.dart';
import '../failure.dart';
import '../intake/intake_actions.dart';
import '../intake/intake_sheet.dart' show IntakeSource;
import 'source_notes.dart';
import 'todo_row.dart';
import 'todo_tidy.dart';

/// 待办：按截止分成今天、本周、以后、无截止，过了期的在今天里。做完的收在最后，底部直接
/// 添加。
class TodosPage extends ConsumerStatefulWidget {
  const TodosPage({super.key});

  @override
  ConsumerState<TodosPage> createState() => _TodosPageState();
}

class _TodosPageState extends ConsumerState<TodosPage> with TickerProviderStateMixin, WidgetsBindingObserver {
  final _text = FadeInTextController();
  final _focus = FocusNode();
  bool _showDone = false;

  late final VoiceSession _voice = ref.read(voiceSessionProvider);
  late final _meter = VoiceMeter(this, _voice);
  late final Ticker _fade = createTicker(_onFade);

  /// 剪贴板里有文字。只问有没有，点了「粘贴」才读。
  bool _pasteable = false;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _voice.addListener(_onVoice);
    _focus.addListener(_checkClipboard);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _voice.removeListener(_onVoice);
    if (_voice.active && _voice.origin == VoiceOrigin.composer) _voice.cancel();
    _meter.dispose();
    _fade.dispose();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 去别的应用复制了再回来。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkClipboard();
  }

  Future<void> _checkClipboard() async {
    final has = _focus.hasFocus && await Clipboard.hasStrings();
    if (mounted && has != _pasteable) setState(() => _pasteable = has);
  }

  Future<void> _paste() async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      messenger.showRucSnackBar(l10n.todoClipboardEmpty, replace: true);
      return;
    }
    _fill(text);
  }

  void _fill(String text) =>
      _text.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));

  /// 撤销了添加，把写的放回去；已经在写别的就不动。
  void _restore(String text) {
    if (mounted && _text.text.trim().isEmpty) _fill(text);
  }

  /// 像好几件的打开面板核对，一件的直接进列表再整理。没设模型的都照原样添加。
  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty || _sending) return;
    _sending = true;
    try {
      if (looksLikeSeveral(text) && await canTidy(ref)) {
        if (!mounted) return;
        final count = await intake(context, IntakeSource.text(text), onUndone: () => _restore(text));
        if (count > 0 && mounted) _text.clear();
        return;
      }
      if (!mounted) return;
      final ahead = ref.read(agendaAheadProvider).value ?? const <AgendaEvent>[];
      final done = await addTodoText(context, ref, text, ahead: ahead, onUndone: () => _restore(text));
      if (done && mounted) _text.clear();
    } finally {
      _sending = false;
    }
  }

  /// 说的话填进输入框，接着改或直接添加。
  void _onVoice() {
    if (!mounted || !_voice.hasTranscript || ModalRoute.of(context)?.isCurrent == false) return;
    final text = _voice.takeTranscript()!;
    final animate = !Motion.reduced(context);
    _text.fadeIn(text, animate: animate);
    _fade.stop();
    if (animate) {
      _fade.start();
    } else {
      _focus.requestFocus();
    }
  }

  void _onFade(Duration elapsed) {
    _text.advance(elapsed);
    if (_text.fading) return;
    _fade.stop();
    _focus.requestFocus();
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

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final todos = ref.watch(agendaTodosProvider);
    ref.watch(obeSeenProvider);
    final book = ref.watch(agendaBookProvider);
    final today = dateOf(DateTime.now());
    // 写「下次课前」要知道往后的课，先让它取着。
    ref.watch(agendaAheadProvider);
    final sunday = addDays(mondayOf(today), 6);
    final groups = <String, List<AgendaTodo>>{};
    for (final todo in todos.open) {
      final day = todo.due?.date;
      final name = todo.lapsed
          ? l10n.courseOverdue
          : day == null
          ? l10n.todoGroupNone
          : !day.isAfter(today)
              ? l10n.todoGroupToday
              : !day.isAfter(sunday)
                  ? l10n.todoGroupWeek
                  : l10n.todoGroupLater;
      (groups[name] ??= []).add(todo);
    }

    Widget grouped(List<AgendaTodo> list) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, todo) in list.indexed)
              RucGroupedItem(
                key: ValueKey(todo.id),
                first: i == 0,
                last: i == list.length - 1,
                child: TodoRow(todo: todo),
              ),
          ],
        );

    final theme = Theme.of(context);
    return Theme(
      // 提示条停在输入条上面，不挡着接着写。
      data: theme.copyWith(
        snackBarTheme: theme.snackBarTheme.copyWith(
          insetPadding: const EdgeInsets.fromLTRB(pageInset, Gap.xs, pageInset, _barGap * 2 + composerMinHeight),
        ),
      ),
      child: Scaffold(
      // 学校来源的待办长按有菜单。
      body: Stack(children: [
        RucMenuFocus(child: RucPage(
        title: l10n.todosTitle,
        onRefresh: () async {
          ref.invalidate(evaluationBatchesProvider);
          ref.invalidate(evaluationRoundProvider);
          ref.invalidate(obeContentProvider);
          await ref.read(evaluationReminderProvider.future).then<void>((_) {}, onError: (_) {});
        },
        bottomBar: IgnorePointer(
          ignoring: book.hasError,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset, vertical: _barGap),
            child: AssistantComposer(
              flat: true,
              hint: l10n.todoAdd,
              sendLabel: l10n.todoAdd,
              controller: _text,
              focus: _focus,
              busy: false,
              onSend: (_) => unawaited(_send()),
              onStop: () {},
              voice: _voice,
              meter: _meter,
              extras: [
                if (_pasteable) _BarButton(icon: Icons.content_paste_rounded, label: l10n.todoPaste, onTap: _paste),
                _BarButton(icon: Icons.image_outlined, label: l10n.intakePhoto, onTap: () => intakeImages(context)),
              ],
            ),
          ),
        ),
        children: [
          if (book.hasError)
            // 读坏了就停在这里，不当成没有待办。
            RucFailure(error: book.error!, onRetry: () => ref.invalidate(agendaBookProvider))
          else if (!todos.ready)
            RucMessage.loading()
          else ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: pageInset),
              child: AgendaSourceNotes(sources: todos.sources),
            ),
            if (todos.open.isEmpty) RucMessage(text: l10n.todosEmpty),
            for (final (i, MapEntry(:key, :value)) in groups.entries.indexed) ...[
              RucSectionLabel(text: key, first: i == 0),
              grouped(value),
            ],
            if (todos.done.isNotEmpty) ...[
              const SizedBox(height: Gap.m),
              _DoneHeader(
                count: todos.done.length,
                open: _showDone,
                onTap: () => setState(() => _showDone = !_showDone),
              ),
              RucExpand(open: _showDone, builder: (_) => grouped(todos.done)),
            ],
            const SizedBox(height: Gap.xl),
          ],
        ],
      )),
        Positioned(
          left: pageInset,
          right: pageInset,
          bottom: MediaQuery.paddingOf(context).bottom + _barGap + composerMinHeight + Gap.l,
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
      ]),
      ),
    );
  }
}

class _DoneHeader extends StatelessWidget {
  const _DoneHeader({required this.count, required this.open, required this.onTap});

  final int count;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      expanded: open,
      button: true,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 44,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
            child: Row(
              children: [
                Text(L10n.of(context).todoDoneCount('$count'), style: context.type.label),
                const SizedBox(width: Gap.xs),
                AnimatedRotation(
                  turns: open ? 0.5 : 0,
                  duration: Motion.enter,
                  curve: Motion.enterCurve,
                  child: Icon(Icons.expand_more_rounded, size: 18, color: c.textSecondary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 输入条上下留多少。
const _barGap = Gap.s;

/// 输入条空着时麦克风左边的一颗钮。
class _BarButton extends StatelessWidget {
  const _BarButton({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => IconButton(
        onPressed: onTap,
        tooltip: label,
        style: IconButton.styleFrom(fixedSize: const Size(44, 44), tapTargetSize: MaterialTapTargetSize.shrinkWrap),
        icon: Icon(icon, size: 24, color: context.colors.textPrimary),
      );
}
