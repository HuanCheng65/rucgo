/// 课程平台 OBE 的几页：登录、账号、一项作业、文件行。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/homework.dart';
import '../../plugins/points.dart';
import '../../plugins/ui.dart';
import '../../state/identity.dart' show accountProvider;
import '../../net/http_client.dart' show SessionExpired, isOffline;
import '../../state/obe.dart';
import '../../systems/obe/obe.dart';
import '../../systems/open_file.dart';
import '../../systems/public_downloads.dart';
import '../../agenda/book.dart' show CompleteTodo, ReopenTodo;
import '../agenda/agenda_actions.dart';
import '../agenda/agenda_format.dart';
import '../assistant/assistant_model_page.dart' show SettingsInputRow;
import '../async_view.dart' show signIn;
import '../browser/browser.dart';
import '../failure.dart';
import '../format.dart';
import '../handin/handin_widgets.dart';
import '../settings/settings_widgets.dart';
import 'course_rows.dart';

/// 点「课程平台」里的 OBE：没登录、要重新登录的去登录，登录着的看账号。
Future<void> openObeAccount(BuildContext context, ObeAccount? account) => account == null || account.expired
    ? ObeSignInPage.open(context)
    : showRucSheet<void>(context: context, builder: (_) => _AccountSheet(account: account));

class _AccountSheet extends ConsumerWidget {
  const _AccountSheet({required this.account});

  final ObeAccount account;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    return RucSheetFrame(
      title: l10n.obeName,
      children: [
        RucSheetGroup(children: [
          RucSheetOption(label: l10n.obeNumber, value: account.number),
          RucSheetOption(
            label: l10n.obeOpenWeb,
            trailing: Icon(Icons.north_east_rounded, size: 18, color: context.colors.textTertiary),
            onTap: () {
              final navigator = Navigator.of(context)..pop();
              unawaited(openInApp(navigator.context, ObeClient.signInPage, l10n.obeName));
            },
          ),
        ]),
        RucSheetGroup(children: [
          RucSheetOption(
            label: l10n.obeSignOut,
            onTap: () => unawaited(_signOut(context, ref)),
          ),
        ]),
      ],
    );
  }
}

/// 连记住的密码一起删，要重新输才回得来：先问一句，做完说一声。
Future<void> _signOut(BuildContext context, WidgetRef ref) async {
  final l10n = L10n.of(context);
  final ok = await showRucConfirm(
    context,
    title: l10n.obeSignOutTitle,
    body: l10n.obeSignOutBody,
    confirm: l10n.obeSignOut,
    dismiss: l10n.actionCancel,
    destructive: true,
  );
  if (!ok || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  final account = ref.read(obeAccountProvider.notifier);
  Navigator.of(context).pop();
  await account.signOut();
  messenger.showRucSnackBar(l10n.obeSignOutDone);
}

/// 登录 OBE。按一次试一次，不替用户重试：连续输错会冻结账号。
class ObeSignInPage extends ConsumerStatefulWidget {
  const ObeSignInPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ObeSignInPage()));

  @override
  ConsumerState<ObeSignInPage> createState() => _ObeSignInPageState();
}

class _ObeSignInPageState extends ConsumerState<ObeSignInPage> {
  late final _number = TextEditingController(
      text: ref.read(obeAccountProvider).value?.number ?? ref.read(accountProvider).value?.currentCode ?? '');
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();
  bool _show = false;
  bool _remember = true;
  bool _busy = false;
  ({String text, bool wrong})? _problem;

  @override
  void dispose() {
    _number.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  void _edited() => setState(() => _problem = null);

  void _say(String text, {bool wrong = true}) => setState(() {
        _busy = false;
        _problem = (text: text, wrong: wrong);
      });

  /// [verified] 是刚过了学校网关的验证，再被拦就不再唤起一次。
  Future<void> _signIn({bool verified = false}) async {
    final l10n = L10n.of(context);
    final number = _number.text.trim();
    if (number.isEmpty) return _say(l10n.obeNoNumber, wrong: false);
    if (_password.text.isEmpty) return _say(l10n.obeNoPassword, wrong: false);
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final result =
          await ref.read(obeAccountProvider.notifier).signIn(number, _password.text, remember: _remember);
      if (!mounted) return;
      switch (result) {
        case ObeSignIn.done:
          Navigator.of(context).pop();
        case ObeSignIn.rejected:
          _say(l10n.obeRejected);
        case ObeSignIn.initialPassword:
          _say(l10n.obeInitial);
        case ObeSignIn.teacher:
          _say(l10n.obeTeacher);
      }
    } on SessionExpired catch (expired) {
      // 校外要先过学校的 WebVPN 网关，网关要统一身份认证（常带二次验证）。这时密码还没有
      // 交给 OBE，验证完再登录不算多试一次。
      if (!mounted) return;
      if (!verified && await signIn(context, ref, expired.system)) {
        if (mounted) await _signIn(verified: true);
      } else if (mounted) {
        _say(l10n.obeGateway);
      }
    } on Object catch (error) {
      if (mounted) _say(l10n.obeSignInFailed(errorReason(l10n, error)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final problem = _problem;
    const label = 64.0;
    return Scaffold(
      body: RucPage(
        title: l10n.obeSignInTitle,
        header: Padding(
          padding: const EdgeInsets.only(top: Gap.xs),
          child: Text(l10n.obeAbout, style: t.label.copyWith(height: 1.5)),
        ),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: Gap.xl),
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              RucMaybe(
                child: problem == null
                    ? null
                    : Padding(
                        padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.m),
                        child:
                            Text(problem.text, style: t.rowMeta.copyWith(color: problem.wrong ? c.brand : c.warning)),
                      ),
              ),
              RucButton(
                label: _busy ? l10n.obeSigningIn : l10n.obeSignInAction,
                primary: true,
                busy: _busy,
                onPressed: _signIn,
              ),
            ],
          ),
        ),
        children: [
          SettingsGroup(
            first: true,
            children: [
              SettingsInputRow(
                label: l10n.obeNumber,
                labelWidth: label,
                controller: _number,
                keyboard: TextInputType.number,
                action: TextInputAction.next,
                onChanged: _edited,
                onDone: () {},
                onSubmitted: _passwordFocus.requestFocus,
              ),
              SettingsInputRow(
                label: l10n.obePassword,
                labelWidth: label,
                controller: _password,
                obscure: !_show,
                // 密码里可以有空格。
                freeText: true,
                focusNode: _passwordFocus,
                action: TextInputAction.done,
                onChanged: _edited,
                // 离开输入框不算：连续输错会冻结账号，只有按了完成才登录。
                onDone: () {},
                onSubmitted: () {
                  if (!_busy) unawaited(_signIn());
                },
                trailing: IconButton(
                  tooltip: _show ? l10n.obeHidePassword : l10n.obeShowPassword,
                  onPressed: () => setState(() => _show = !_show),
                  icon: RucSwitcher(
                    fast: true,
                    alignment: Alignment.center,
                    child: Icon(_show ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                        key: ValueKey(_show), size: 20, color: c.textTertiary),
                  ),
                ),
              ),
            ],
          ),
          SettingsGroup(
            footer: _remember ? l10n.obeRememberOn : l10n.obeRememberOff,
            children: [
              SettingsSwitchTile(
                title: l10n.obeRemember,
                value: _remember,
                onChanged: (on) => setState(() => _remember = on),
              ),
            ],
          ),
          SettingsGroup(
            children: [
              SettingsTile(
                title: l10n.obeWeb,
                external: true,
                onTap: () => unawaited(openInApp(context, ObeClient.signInPage, l10n.obeName)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 把 [work] 标为已交，[done] 为假是撤销。标上时说一句，带「撤销」。
Future<void> markObeWork(BuildContext context, WidgetRef ref, ObeWork work, {bool done = true}) {
  final id = obeTodoId(work.id);
  return changeAgenda(context, ref, [done ? CompleteTodo(id) : ReopenTodo(id)],
      said: done ? L10n.of(context).obeMarkSaid : null);
}

/// 截止了、不知道交没交的一项，行尾可以标为已交。
class ObeLateRow extends ConsumerWidget {
  const ObeLateRow({super.key, required this.work, this.course});

  final ObeWork work;

  /// 哪门课的。已经在那门课里时不写。
  final String? course;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final due = work.homework.due!;
    final at = l10n.agendaDayTime(formatDate(l10n, due, now: DateTime.now()), clockText(due));
    void open() => unawaited(ObeHomeworkPage.open(context, work.id));
    return HomeworkRow(
      data: HomeworkProps.obe(work),
      onOpen: open,
      builder: (item) => CourseRow(
        item: item,
        title: item.text('title', work.homework.title),
        // 列在「已截止」下面的不再写一遍已截止。
        meta: switch (course) {
          null => l10n.obeLapsed(at),
          final course => l10n.obeLateIn(course, at),
        },
        action: (label: l10n.obeMark, onTap: () => unawaited(markObeWork(context, ref, work))),
        onTap: open,
      ),
    );
  }
}

/// 平台上的一项作业：要求、附件、提交状态。交要去平台上交。
class ObeHomeworkPage extends ConsumerStatefulWidget {
  const ObeHomeworkPage({super.key, required this.id});

  /// [ObeWork.id]。
  final String id;

  static Future<void> open(BuildContext context, String id) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ObeHomeworkPage(id: id)));

  @override
  ConsumerState<ObeHomeworkPage> createState() => _ObeHomeworkPageState();
}

class _ObeHomeworkPageState extends ConsumerState<ObeHomeworkPage> {
  bool _open = true;

  /// 作业读出来以后外面才包得上一层，用它把页面原样挪进去。
  final _page = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final works = ref.watch(obeWorksProvider);
    final work = works.value?.where((w) => w.id == widget.id).firstOrNull;
    if (work == null) {
      return Scaffold(
        key: _page,
        body: RucPage(title: '', large: false, children: [
          if (works.hasError && !works.isLoading)
            ObeProblem(error: works.error!)
          else if (works.hasValue)
            RucMessage(text: l10n.obeGone),
        ]),
      );
    }
    final h = work.homework;
    final now = DateTime.now();
    final due = h.due;
    // 已经交了、过了截止的没有可交的，只能去看。
    final open = work.open(now);
    final data = HomeworkProps.obe(work);
    return AppPages.homework.of(data: data, Scaffold(
      key: _page,
      body: RucPage(
        title: h.title,
        header: Padding(
          padding: const EdgeInsets.only(top: Gap.xs),
          child: Text(
            due == null
                ? work.course.name
                : l10n.obeDue(work.course.name, l10n.agendaDayTime(formatDate(l10n, due, now: now), clockText(due))),
            style: context.type.label.copyWith(height: 1.5),
          ),
        ),
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
          child: RucButton(
            label: open ? l10n.obeSubmit : l10n.obeOpenHomework,
            primary: open,
            onPressed: () => unawaited(openInApp(context, ObeClient.homeworkPage(work.obeCourse), l10n.obeName,
                refresh: [obeContentProvider])),
          ),
        ),
        children: [
          const SizedBox(height: Gap.s),
          if (h.text.isNotEmpty)
            HandinCard(
              padding: EdgeInsets.zero,
              child: QuoteRow(text: h.text, open: _open, onTap: () => setState(() => _open = !_open)),
            ),
          if (h.files.isNotEmpty) ...[
            RucSectionLabel(text: l10n.obeAttachments),
            CourseGroup(children: [
              for (final f in h.files) ObeFileRow(key: ValueKey(f.id), file: f),
            ]),
          ],
          RucSectionLabel(text: l10n.obeStatus),
          SettingsGroup(
            first: true,
            footer: work.finished ? null : l10n.obeGroupNote,
            children: [
              SettingsTile(
                title: work.finished ? l10n.obeFinished : work.marked ? l10n.obeMarked : l10n.obeUnfinished,
                trailing: work.finished
                    ? const SizedBox.shrink()
                    : RucSwitcher(
                        fast: true,
                        alignment: Alignment.centerRight,
                        child: RucTextButton(
                          key: ValueKey(work.marked),
                          label: work.marked ? l10n.obeUnmark : l10n.obeMark,
                          onPressed: () => unawaited(markObeWork(context, ref, work, done: !work.marked)),
                        ),
                      ),
              ),
            ],
          ),
          PluginSlot(point: homeworkDetail, data: data),
          const SizedBox(height: Gap.xl),
        ],
      ),
    ));
  }
}

/// OBE 没取到：一行一句，带能做的事。
class ObeProblem extends ConsumerWidget {
  const ObeProblem({super.key, required this.error});

  final Object error;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final (text, actions) = switch (error) {
      ObeSignInRequired() => (
          l10n.obeNeedsSignIn,
          [RucTextButton(label: l10n.actionLogin, onPressed: () => unawaited(ObeSignInPage.open(context)))],
        ),
      SessionExpired(:final system) => (
          l10n.obeGateway,
          [RucTextButton(label: l10n.actionVerify, onPressed: () => unawaited(signIn(context, ref, system)))],
        ),
      _ => (
          isOffline(error) ? l10n.stateOffline : l10n.obeFailed,
          [
            if (!isOffline(error))
              RucTextButton(
                label: l10n.actionCopyError,
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  await Clipboard.setData(ClipboardData(text: '$error'));
                  messenger.showRucSnackBar(l10n.errorCopied);
                },
              ),
            RucTextButton(label: l10n.actionRetry, onPressed: () => ref.invalidate(obeContentProvider)),
          ],
        ),
    };
    return Padding(
      padding: const EdgeInsets.only(left: pageInset + Gap.xs, right: pageInset - Gap.s),
      child: Row(children: [Expanded(child: Text(text, style: context.type.rowMeta)), ...actions]),
    );
  }
}

/// 平台上的一个文件，点了下载并打开，另存一份进系统「下载」。
class ObeFileRow extends ConsumerStatefulWidget {
  const ObeFileRow({super.key, required this.file, this.courseware});

  final ObeFile file;

  /// 是一门课的课件时才有；作业的附件没有。
  final CoursewareProps? courseware;

  @override
  ConsumerState<ObeFileRow> createState() => _ObeFileRowState();
}

class _ObeFileRowState extends ConsumerState<ObeFileRow> {
  bool _busy = false;

  Future<void> _open() async {
    if (_busy) return;
    setState(() => _busy = true);
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ObeFile(:id, :name, :path) = widget.file;
    final safe = PublicDownloads.safeName(name);
    try {
      // 附件与课件各编各的号。
      final dir = Directory('${(await getTemporaryDirectory()).path}/obe/${path.hashCode.toUnsigned(32)}-$id');
      final file = File('${dir.path}/$safe');
      if (!await file.exists()) {
        await dir.create(recursive: true);
        // 下完才改成正式的名字：中途退出留下的半个文件不会被当成下好的。
        final part = '${file.path}.part';
        await ref.read(obeClientProvider).download(widget.file, part);
        await File(part).rename(file.path);
        try {
          final saved = await PublicDownloads.save(file, name: safe);
          if (saved != null) messenger.showRucSnackBar(l10n.webSavedToDownloads(saved.name));
        } on PlatformException {
          // 没能存进「下载」，留在应用目录里照样能打开。
        }
      }
      if (!await openFile(file)) messenger.showRucSnackBar(l10n.attachmentCannotOpen(name));
    } on Object catch (error) {
      messenger.showRucSnackBar(l10n.attachmentFailed(errorReason(l10n, error)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.courseware case final courseware?) {
      return PluginWrap.item(
        point: coursewareItem,
        rowInset: CourseFileRow.inset,
        data: courseware,
        onOpen: _open,
        builder: (context, item) => _row(context, item),
      );
    }
    return _row(context, null);
  }

  Widget _row(BuildContext context, PluginItem<CoursewareProps>? item) {
    final ObeFile(:name, :at) = widget.file;
    return CourseFileRow(
      item: item,
      file: name,
      title: item?.text('name', name) ?? name,
      meta: at == null ? '' : formatDate(L10n.of(context), at, now: DateTime.now()),
      busy: _busy,
      onTap: _open,
    );
  }
}
