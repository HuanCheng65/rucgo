import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/mail_draft.dart';
import '../../agenda/agenda.dart';
import '../../agenda/repeat.dart' show daysBetween;
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../handin/handin.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../state/assistant.dart' show assistantClockProvider;
import '../../state/handin.dart';
import '../../state/identity.dart' show accountProvider;
import '../../state/mail.dart';
import '../agenda/agenda_format.dart';
import '../agenda/due_sheet.dart';
import '../failure.dart' show errorReason;
import '../format.dart';
import '../mail/mail_labels.dart';
import '../mail/mail_send.dart';
import '../mail/mail_settings.dart' show MailSettingsGroup;
import '../settings/storage_page.dart' show formatBytes;
import 'handin_widgets.dart';

part 'handin_sent.dart';

/// 左边名目那一列的宽度。
const _labelWidth = 60.0;

/// 提交一件要交的材料。
///
/// 一个页面走所有的要求：看原文、选文件、填要填的、核对邮件、发送。每一段有内容才出现，内容
/// 全部来自 [Handin.need]。交过以后显示交了什么，可以再交一次。
class HandinPage extends ConsumerStatefulWidget {
  const HandinPage({super.key, required this.id});

  /// [Handin.id]。
  final String id;

  static Future<void> open(BuildContext context, String id) => openOn(Navigator.of(context), id);

  static Future<void> openOn(NavigatorState navigator, String id) =>
      navigator.push(MaterialPageRoute<void>(builder: (_) => HandinPage(id: id)));

  @override
  ConsumerState<HandinPage> createState() => _HandinPageState();
}

class _HandinPageState extends ConsumerState<HandinPage> {
  /// 点了「重新提交」。
  bool _again = false;

  @override
  Widget build(BuildContext context) {
    final book = ref.watch(handinBookProvider);
    final handin = book.value?.handins[widget.id];
    final account = ref.watch(accountProvider);
    final Widget page;
    if (book.error case final error?) {
      page = RucPage(title: '', large: false, children: [RucMessage(text: errorReason(L10n.of(context), error))]);
    } else if (handin == null || (account.isLoading && !account.hasValue)) {
      // 读本机的一份，一两帧的事，不放转圈。删掉的正在退回去。
      page = const RucPage(title: '', large: false, children: []);
    } else if (handin.done && !_again) {
      page = _SentView(
        key: const ValueKey('sent'),
        handin: handin,
        onAgain: () => setState(() => _again = true),
      );
    } else {
      final me = account.value?.current;
      page = _HandinForm(
        key: const ValueKey('form'),
        handin: handin,
        me: me == null ? null : (code: me.code, name: me.name),
        onSent: () => setState(() => _again = false),
      );
    }
    return Scaffold(
      body: AnimatedSwitcher(
        duration: Motion.of(context, Motion.page),
        switchInCurve: Motion.enterCurve,
        switchOutCurve: Motion.exitCurve,
        child: page,
      ),
    );
  }
}

class _HandinForm extends ConsumerStatefulWidget {
  const _HandinForm({super.key, required this.handin, required this.me, required this.onSent});

  final Handin handin;
  final HandinMe? me;
  final VoidCallback onSent;

  @override
  ConsumerState<_HandinForm> createState() => _HandinFormState();
}

class _HandinFormState extends ConsumerState<_HandinForm> with WidgetsBindingObserver {
  /// 离开时还要用它存盘，那时已经不能再问 ref。
  late final HandinBookController _book;
  late final Map<String, String> _remembered =
      rememberedFor(widget.handin, ref.read(handinBookProvider).value!.handins.values);

  /// 眼下填的。离开、切到后台、选好文件时才存盘。
  late HandinFill _fill = _present(widget.handin.fill);
  late HandinDraft _draft = _make();

  late final _values = {
    for (final b in _draft.blanks) b: TextEditingController(text: _draft.value(b)),
  };
  late final _to = TextEditingController(text: _addresses(_draft.to));
  late final _cc = TextEditingController(text: _addresses(_draft.cc));
  late final _subject = TextEditingController(text: _draft.subject);
  late final _body = TextEditingController(text: _draft.body);
  bool _badTo = false, _badCc = false;

  bool _quote = false;

  /// 底部那块多高，内容要让出这么多。
  double _barHeight = 84;

  /// 按过发送、还差东西：按钮上方写差哪几项。
  bool _pressed = false;
  String? _failure;
  MailDraft? _sending;

  static String _addresses(List<MailPerson> people) => people.map((p) => p.address).join('\n');

  /// 选过的文件可能已经被系统清掉，不在的要重新选。
  static HandinFill _present(HandinFill fill) => fill.copyWith(
        files: {
          for (final MapEntry(:key, :value) in fill.files.entries)
            if (File(value.path).existsSync()) key: value,
        },
        extra: [for (final f in fill.extra) if (File(f.path).existsSync()) f],
      );

  HandinDraft _make() => HandinDraft(widget.handin.copyWith(fill: _fill), me: widget.me, remembered: _remembered);

  @override
  void initState() {
    super.initState();
    _book = ref.read(handinBookProvider.notifier);
    WidgetsBinding.instance.addObserver(this);
    if (ref.read(handinSendsProvider).of(widget.handin.id) case final going?) _follow(going);
  }

  @override
  void didUpdateWidget(_HandinForm old) {
    super.didUpdateWidget(old);
    _draft = _make();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sending?.removeListener(_onSending);
    for (final c in [..._values.values, _to, _cc, _subject, _body]) {
      c.dispose();
    }
    // 存盘会改到别处在看的状态，等这一帧拆完再做。
    scheduleMicrotask(_save);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _save();
  }

  void _save() => unawaited(_book.change(widget.handin.id, (h) => h.copyWith(fill: _fill)));

  void _edit(HandinFill fill) {
    setState(() {
      _fill = fill;
      _draft = _make();
      _failure = null;
    });
    // 没有自己改过的主题与正文跟着填的变。
    if (_fill.subject == null && _subject.text != _draft.subject) _subject.text = _draft.subject;
    if (_fill.body == null && _body.text != _draft.body) _body.text = _draft.body;
  }

  void _setPeople(String text, {required bool cc}) {
    final people = parseMailPeople(text, cc ? _draft.cc : _draft.to);
    if (cc) {
      _badCc = people == null;
    } else {
      _badTo = people == null;
    }
    if (people != null) _edit(cc ? _fill.copyWith(cc: people) : _fill.copyWith(to: people));
  }

  // ---------------------------------------------------------------------------
  // 文件
  // ---------------------------------------------------------------------------

  static Future<HandinFile?> _pick() async {
    final file = await FilePicker.pickFile();
    final path = file?.path;
    if (file == null || path == null) return null;
    return HandinFile(path: path, name: file.name, size: await File(path).length());
  }

  Future<void> _pickSlot(int i) async {
    final file = await _pick();
    if (file == null || !mounted) return;
    _edit(_fill.copyWith(files: {..._fill.files, i: file}));
    _save();
  }

  Future<void> _pickExtra() async {
    final file = await _pick();
    if (file == null || !mounted) return;
    _edit(_fill.copyWith(extra: [..._fill.extra, file]));
    _save();
  }

  /// 选好的文件：改名、更换、移除。[slot] 为空是另加的。
  Future<void> _openFile(HandinFile file, {int? slot}) async {
    final shown = slot == null ? file.rename ?? file.name : _draft.nameOf(slot, file);
    final done = await showRucSheet<_FileEdit>(context: context, builder: (_) => _FileSheet(name: shown));
    if (done == null || !mounted) return;
    final HandinFile? next;
    switch (done) {
      case _Rename(:final name):
        if (name == shown) return;
        next = HandinFile(path: file.path, name: file.name, size: file.size, rename: name);
      case _Change():
        next = await _pick();
        if (next == null || !mounted) return;
      case _Remove():
        next = null;
    }
    if (slot == null) {
      _edit(_fill.copyWith(extra: [for (final f in _fill.extra) if (!identical(f, file)) f else ?next]));
    } else {
      _edit(_fill.copyWith(files: {
        for (final MapEntry(:key, :value) in _fill.files.entries)
          if (key != slot) key: value else key: ?next,
      }));
    }
    _save();
  }

  // ---------------------------------------------------------------------------
  // 截止、删除
  // ---------------------------------------------------------------------------

  Future<void> _editDue() async {
    final picked = await showDueSheet(context, due: widget.handin.due, course: widget.handin.course);
    if (picked == null) return;
    await _book.change(widget.handin.id, (h) => h.copyWith(due: () => picked.due));
  }

  Future<void> _delete() => _deleteHandin(context, _book, widget.handin.copyWith(fill: _fill));

  // ---------------------------------------------------------------------------
  // 发送
  // ---------------------------------------------------------------------------

  MailAccount? _accountOf(List<MailAccount> all) =>
      all.where((a) => a.id == _fill.account).firstOrNull ??
      all.where((a) => a.kind == MailKind.ruc).firstOrNull ??
      all.firstOrNull;

  List<String> _missing(L10n l10n) => [
        for (final s in _draft.missingFiles) s.name,
        ..._draft.missingValues,
        if (_draft.to.isEmpty) l10n.mailTo,
      ];

  Future<void> _send(MailAccount account) async {
    final l10n = L10n.of(context);
    FocusScope.of(context).unfocus();
    if (_badTo || _badCc) {
      setState(() => _failure = l10n.mailBadAddress);
      return;
    }
    if (_draft.missingValues.isNotEmpty || _draft.to.isEmpty || _draft.files.isEmpty && _draft.missingFiles.isNotEmpty) {
      setState(() => _pressed = true);
      return;
    }
    // 要求可能读错了、多认出一个文件，所以差文件时仍然可以发。
    if (_draft.missingFiles.isNotEmpty) {
      final anyway = await showRucConfirm(
        context,
        title: l10n.handinFewTitle,
        body: l10n.handinFewBody(_draft.missingFiles.map((s) => s.name).join(l10n.listSeparator)),
        confirm: l10n.mailSendAnyway,
        dismiss: l10n.actionCancel,
      );
      if (!anyway || !mounted) return;
    }
    _save();
    _follow(ref.read(handinSendsProvider).send(_draft, account: account.id));
    setState(() => _failure = null);
  }

  void _follow(MailDraft draft) {
    _sending?.removeListener(_onSending);
    _sending = draft..addListener(_onSending);
  }

  void _onSending() {
    if (!mounted) return;
    final draft = _sending!;
    if (draft.state == MailDraftState.sent) {
      widget.onSent();
      return;
    }
    setState(() {
      if (draft.state == MailDraftState.editing) {
        _failure = switch (draft.failure) {
          final error? => L10n.of(context).mailSendFailed(mailFailureText(L10n.of(context), error)),
          null => null,
        };
      }
    });
  }

  /// 还在倒数就离开：用提示条接着说，撤销后回到这一页。
  void _onLeave(bool popped, Object? _) {
    final draft = _sending;
    if (!popped || draft == null || draft.state == MailDraftState.editing || draft.state == MailDraftState.sent) return;
    final navigator = Navigator.of(context);
    final id = widget.handin.id;
    trackMailSending(
      ScaffoldMessenger.of(context),
      L10n.of(context),
      draft,
      onUndo: () => unawaited(HandinPage.openOn(navigator, id)),
    );
  }

  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final handin = widget.handin;
    final need = handin.need;
    final accounts = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
    final account = _accountOf(accounts);
    final state = _sending?.state ?? MailDraftState.editing;
    final busy = state != MailDraftState.editing;
    final quote = handin.origin?.quote;
    final showCc = need.cc.isNotEmpty || (_fill.cc?.isNotEmpty ?? false);

    return PopScope<Object?>(
      onPopInvokedWithResult: _onLeave,
      child: _withBar(
        context,
        bar: _bottom(context, account, state),
        page: RucPage(
        title: handin.title,
        longTitle: handin.title.length > 14,
        header: _DueLine(handin: handin, now: ref.watch(assistantClockProvider)(), onTap: busy ? null : _editDue),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: Gap.xl),
        actions: [
          RucBarAction(
            icon: Icons.attach_file_rounded,
            tooltip: l10n.mailAttach,
            onPressed: busy ? null : _pickExtra,
          ),
          RucBarAction(
            icon: Icons.delete_outline_rounded,
            tooltip: l10n.handinDelete,
            onPressed: busy ? null : _delete,
          ),
        ],
        children: [
          // 倒数与发出时内容已经定下，不能再改。
          AbsorbPointer(
            absorbing: busy,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (quote != null)
                  _Card(
                    padding: EdgeInsets.zero,
                    child: _Quote(text: quote, open: _quote, onTap: () => setState(() => _quote = !_quote)),
                  ),
                if (need.slots.isNotEmpty || _fill.extra.isNotEmpty) ...[
                  RucSectionLabel(text: l10n.handinFiles, first: quote == null),
                  ..._files(l10n),
                ],
                if (_values.isNotEmpty) ...[
                  RucSectionLabel(text: l10n.handinFields),
                  _Card(
                    child: Column(
                      children: [
                        for (final (i, MapEntry(:key, :value)) in _values.entries.indexed)
                          _Line(
                            label: key,
                            last: i == _values.length - 1,
                            child: RucTextField.inline(
                              controller: value,
                              style: t.rowTitle,
                              minLines: 1,
                              maxLines: 3,
                              textInputAction: TextInputAction.done,
                              onChanged: (text) => _edit(_fill.copyWith(values: {..._fill.values, key: text})),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                RucSectionLabel(text: l10n.handinMail),
                _Card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (accounts.length > 1) _from(l10n, accounts, account!),
                      _Line(label: l10n.mailTo, child: _people(_to, cc: false)),
                      if (showCc) _Line(label: l10n.mailCc, child: _people(_cc, cc: true)),
                      _Line(
                        label: l10n.mailSubject,
                        child: RucTextField.inline(
                          controller: _subject,
                          style: t.rowTitle,
                          minLines: 1,
                          maxLines: 3,
                          textInputAction: TextInputAction.done,
                          onChanged: (text) => _edit(_fill.copyWith(subject: text)),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: Gap.m),
                        child: Semantics(
                          label: l10n.mailBodyLabel,
                          child: RucTextField.inline(
                            controller: _body,
                            style: t.body.copyWith(color: c.textPrimary, height: 1.7),
                            minLines: 3,
                            maxLines: null,
                            keyboardType: TextInputType.multiline,
                            onChanged: (text) => _edit(_fill.copyWith(body: text)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                RucExpand(
                  open: _draft.complete && _checks(l10n).isNotEmpty,
                  builder: (_) => Padding(
                    padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.l, pageInset, 0),
                    child: Column(
                      spacing: Gap.s,
                      children: [
                        for (final line in _checks(l10n))
                          Row(
                            children: [
                              Icon(Icons.check_rounded, size: 18, color: c.positive),
                              const SizedBox(width: Gap.s),
                              Expanded(child: Text(line, style: t.label)),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        ),
      ),
    );
  }

  /// 内容从底部的按钮后面滚过去，渐渐淡没。
  Widget _withBar(BuildContext context, {required Widget page, required Widget bar}) {
    final media = MediaQuery.of(context);
    final background = context.colors.background;
    return Stack(
      children: [
        Positioned.fill(
          child: MediaQuery(
            data: media.copyWith(padding: media.padding.copyWith(bottom: _barHeight)),
            child: page,
          ),
        ),
        // 按钮淡着的时候透得出后面的字，所以按钮这一段底色是实的，只在上沿渐隐。
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: _barHeight + Gap.xl,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [background.withValues(alpha: 0), background],
                  stops: [0, Gap.xl / (_barHeight + Gap.xl)],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: MeasureHeight(
            onHeight: (h) {
              if (mounted) setState(() => _barHeight = h);
            },
            child: Padding(padding: EdgeInsets.only(bottom: media.padding.bottom), child: bar),
          ),
        ),
      ],
    );
  }

  String _formats(L10n l10n, HandinSlot slot) => slot.formats.join(l10n.handinOr);

  List<Widget> _files(L10n l10n) {
    Widget filled(HandinFile f, String name, {int? slot, String? warning}) => _Card(
          key: ValueKey(f),
          padding: EdgeInsets.zero,
          child: InkWell(
            onTap: () => unawaited(_openFile(f, slot: slot)),
            child: FileRow(
              name: name,
              meta: name == f.name ? formatBytes(f.size) : l10n.handinFileFrom(formatBytes(f.size), f.name),
              warning: warning,
            ),
          ),
        );
    final all = [
      for (final (i, slot) in widget.handin.need.slots.indexed)
        RucSwitcher(
          child: switch (_fill.files[i]) {
            final f? => filled(
                f,
                _draft.nameOf(i, f),
                slot: i,
                warning: slot.accepts(f) ? null : l10n.handinFormatWrong(_formats(l10n, slot)),
              ),
            null => Padding(
                key: const ValueKey('empty'),
                padding: const EdgeInsets.symmetric(horizontal: pageInset),
                child: EmptySlot(name: slot.name, formats: _formats(l10n, slot), onTap: () => unawaited(_pickSlot(i))),
              ),
          },
        ),
      for (final f in _fill.extra) filled(f, f.rename ?? f.name),
    ];
    return [
      for (final (i, w) in all.indexed) ...[if (i > 0) const SizedBox(height: Gap.s), w],
    ];
  }

  Widget _people(TextEditingController controller, {required bool cc}) => RucTextField.inline(
        controller: controller,
        style: context.type.rowTitle.copyWith(height: 1.6),
        minLines: 1,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        onChanged: (text) => _setPeople(text, cc: cc),
      );

  Widget _from(L10n l10n, List<MailAccount> accounts, MailAccount account) => RucMenu(
        semanticLabel: l10n.handinFrom,
        groups: [
          [
            for (final a in accounts)
              RucMenuItem(
                label: mailAccountName(l10n, a),
                selected: a.id == account.id,
                onTap: () => _edit(_fill.copyWith(account: a.id)),
              ),
          ],
        ],
        triggerBuilder: (context, toggle) => InkWell(
          onTap: toggle,
          child: _Line(
            label: l10n.handinFrom,
            trailing: Icon(Icons.unfold_more_rounded, size: 20, color: context.colors.textTertiary),
            child: Text(mailAccountName(l10n, account), style: context.type.rowTitle),
          ),
        ),
      );

  /// 齐了以后核对过的几项，要求里没有的不写。
  List<String> _checks(L10n l10n) {
    final slots = widget.handin.need.slots;
    final named = slots.any((s) => s.rename != null) && _fill.files.values.every((f) => f.rename == null);
    final subject = widget.handin.need.subject != null && _fill.subject == null;
    return [
      if (slots.length > 1) l10n.handinFilesReady(slots.length),
      if (slots.any((s) => s.formats.isNotEmpty) && _draft.formatsOk) l10n.handinFormatsReady,
      if (named) subject ? l10n.handinNamesReady : l10n.handinNameReady,
    ];
  }

  Widget _bottom(BuildContext context, MailAccount? account, MailDraftState state) {
    final l10n = L10n.of(context);
    final t = context.type;
    final missing = _missing(l10n);
    final note = _failure ?? (_pressed && missing.isNotEmpty ? l10n.handinMissing(missing.join(l10n.listSeparator)) : null);
    final ready = missing.isEmpty || account == null || state != MailDraftState.editing;
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RucSwitcher(
            fast: true,
            alignment: Alignment.center,
            child: note == null
                ? const SizedBox(width: double.infinity)
                : Padding(
                    key: ValueKey(note),
                    padding: const EdgeInsets.only(bottom: Gap.s + 2),
                    child: Text(
                      note,
                      style: t.rowMeta.copyWith(color: context.colors.brand),
                      textAlign: TextAlign.center,
                    ),
                  ),
          ),
          // 没齐也能按：按了才知道还差什么。
          AnimatedOpacity(
            opacity: ready ? 1 : 0.4,
            duration: Motion.press,
            curve: Motion.pressCurve,
            child: RucButton(
              label: account == null
                  ? l10n.handinAddMail
                  : state == MailDraftState.waiting
                      ? l10n.handinCountdown(_sending!.remaining)
                      : l10n.mailSend,
              primary: true,
              busy: state == MailDraftState.sending,
              onPressed: () {
                if (account == null) {
                  unawaited(MailSettingsGroup.add(context));
                } else if (state == MailDraftState.waiting) {
                  _sending!.cancelSend();
                } else {
                  unawaited(_send(account));
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// 删掉一件，退回去，提示条上可以撤销。
Future<void> _deleteHandin(BuildContext context, HandinBookController book, Handin handin) async {
  final l10n = L10n.of(context);
  final messenger = ScaffoldMessenger.of(context);
  Navigator.of(context).pop();
  await book.remove(handin.id);
  messenger.showRucSnackBar(
    l10n.handinDeleted(handin.title),
    replace: true,
    action: SnackBarAction(label: l10n.mailUndo, onPressed: () => unawaited(book.restore(handin))),
  );
}

/// 大标题下面：哪门课、什么时候截止，点了改截止。
class _DueLine extends StatelessWidget {
  const _DueLine({required this.handin, required this.now, required this.onTap});

  final Handin handin;
  final DateTime now;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final due = switch (handin.due) {
      null => l10n.todoNoDue,
      final d => l10n.handinDue(_time(l10n, d, now)),
    };
    final late = handin.due?.deadline.isBefore(now) ?? false;
    return Semantics(
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.xs),
          child: Text(
            handin.course == null ? due : l10n.handinCourseDue(handin.course!.title, due),
            style: context.type.label.copyWith(color: late ? context.colors.brand : null),
          ),
        ),
      ),
    );
  }

  /// 要照着交的时间写全日期，今天、明天除外。
  static String _time(L10n l10n, TodoDue due, DateTime now) {
    final day = daysBetween(now, due.date).abs() <= 1 ? dayText(l10n, due.date, now) : formatDate(l10n, due.date, now: now);
    return due.at == null ? day : l10n.agendaDayTime(day, clockText(due.at!));
  }
}

class _Quote extends StatelessWidget {
  const _Quote({required this.text, required this.open, required this.onTap});

  final String text;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          expanded: open,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l),
                child: Row(
                  children: [
                    Expanded(child: Text(L10n.of(context).handinQuote, style: t.rowTitle)),
                    AnimatedRotation(
                      turns: open ? 0.5 : 0,
                      duration: Motion.of(context, Motion.enter),
                      curve: Motion.enterCurve,
                      child: Icon(Icons.expand_more_rounded, size: 20, color: c.textTertiary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        RucExpand(
          open: open,
          builder: (_) => Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.l),
            child: SelectableText(text, style: t.body.copyWith(color: c.textSecondary, height: 1.7)),
          ),
        ),
      ],
    );
  }
}

/// 一块白底，左右与页面对齐。
class _Card extends StatelessWidget {
  const _Card({super.key, required this.child, this.padding = const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.xs)});

  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: pageInset),
        child: Material(
          color: context.colors.surface,
          shape: rucShape(Radii.card),
          clipBehavior: Clip.antiAlias,
          child: Padding(padding: padding, child: child),
        ),
      );
}

/// 左边名目，右边内容，底下一条细线。内容不止一行时名目对着第一行。
class _Line extends StatelessWidget {
  const _Line({required this.label, required this.child, this.trailing, this.last = false});

  final String label;
  final Widget child;
  final Widget? trailing;
  final bool last;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
          border: last ? null : Border(bottom: BorderSide(color: context.colors.border, width: 0.5)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Gap.m),
            child: Row(
              crossAxisAlignment: trailing == null ? CrossAxisAlignment.baseline : CrossAxisAlignment.center,
              textBaseline: TextBaseline.alphabetic,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: _labelWidth, maxWidth: _labelWidth * 2),
                  child: Text(label, style: context.type.label),
                ),
                const SizedBox(width: Gap.s),
                Expanded(child: child),
                ?trailing,
              ],
            ),
          ),
        ),
      );
}

/// 对选好的文件做了什么。
sealed class _FileEdit {
  const _FileEdit();
}

class _Rename extends _FileEdit {
  const _Rename(this.name);
  final String name;
}

class _Change extends _FileEdit {
  const _Change();
}

class _Remove extends _FileEdit {
  const _Remove();
}

class _FileSheet extends StatefulWidget {
  const _FileSheet({required this.name});

  final String name;

  @override
  State<_FileSheet> createState() => _FileSheetState();
}

class _FileSheetState extends State<_FileSheet> {
  late final String _ext = extensionOf(widget.name);
  late final _name = TextEditingController(
    text: _ext.isEmpty ? widget.name : widget.name.substring(0, widget.name.length - _ext.length - 1),
  );

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final name = safeFileName(_name.text);
    Navigator.of(context).pop(name.isEmpty ? null : _Rename(_ext.isEmpty ? name : '$name.$_ext'));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucSheetFrame(
      title: l10n.handinFileName,
      action: RucButton(label: l10n.actionDone, primary: true, onPressed: _done),
      children: [
        RucTextField(
          controller: _name,
          maxLines: 3,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _done(),
        ),
        const SizedBox(height: Gap.m),
        Row(
          children: [
            Expanded(
              child: RucButton(
                label: l10n.handinFileRemove,
                muted: true,
                onPressed: () => Navigator.of(context).pop(const _Remove()),
              ),
            ),
            const SizedBox(width: Gap.s),
            Expanded(
              child: RucButton(
                label: l10n.handinFileChange,
                muted: true,
                onPressed: () => Navigator.of(context).pop(const _Change()),
              ),
            ),
          ],
        ),
        const SizedBox(height: Gap.m),
      ],
    );
  }
}
