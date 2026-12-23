import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart';
import '../../mail/mail_text.dart';
import '../../state/mail.dart';
import '../../state/mail_tasks.dart';
import '../../systems/public_downloads.dart';
import '../browser/browser.dart';
import '../browser/web_scroller.dart';
import '../format.dart';
import '../settings/storage_page.dart' show formatBytes;
import 'mail_file.dart';
import 'mail_html.dart';
import 'mail_labels.dart';
import 'mail_page_script.dart';
import 'mail_task_kinds.dart';
import 'mail_tile.dart';

/// 往来里的一封，读到哪一步了。
class MailEntry {
  const MailEntry({required this.mail, this.message, this.error, this.open = false, this.quotes = const []});

  final MailSummary mail;
  final MailMessage? message;
  final Object? error;
  final bool open;

  /// 回答里引用这封邮件的那几句，标出说的是哪几段。
  final List<String> quotes;
}

/// 一段往来：标题、要办的事、一封封邮件与附件，整个是一个网页，由它自己滚，见 [WebScroller]。
///
/// 样子照原生组件排，颜色与字号用同一套令牌。每封有版式的信放在自己的 iframe 里：样式互不影响，
/// 也不许它运行脚本。
///
/// 界面的状态都在 Dart 这边。每次重建把各块重新写成 HTML，只把变了的几块交给网页换掉。
class MailWeb extends ConsumerStatefulWidget {
  const MailWeb({
    super.key,
    required this.subject,
    required this.entries,
    required this.tasks,
    required this.accounts,
    required this.gone,
    required this.titleHeight,
    required this.onToggle,
    required this.onRetry,
  });

  final String subject;

  /// 旧的在前。有几封、什么顺序，页面开着时不变。
  final List<MailEntry> entries;
  final List<MailTaskView> tasks;
  final List<MailAccount> accounts;

  /// 邮箱已经移除，打不开的不给重试。
  final bool gone;

  /// 标题占多高，量好了写在这里。
  final ValueNotifier<double> titleHeight;
  final ValueChanged<MailSummary> onToggle;
  final ValueChanged<MailSummary> onRetry;

  @override
  ConsumerState<MailWeb> createState() => _MailWebState();
}

/// 附件下到哪一步了。
class _FileState {
  bool busy = false;
  bool saved = false;
  File? file;
}

class _MailWebState extends ConsumerState<MailWeb> {
  final _web = WebScrollerController();
  final _files = <(int, int), _FileState>{};
  final _busyTasks = <String>{};

  /// 网页上现在是什么样。
  late Map<String, String> _slots;
  late Map<String, String> _tasks;
  late List<bool> _open;

  _FileState _file(int mail, int index) => _files[(mail, index)] ??= _FileState();

  // ---------------------------------------------------------------------------
  // 点了什么
  // ---------------------------------------------------------------------------

  void _act(List<dynamic> args) {
    final [String name, String target, ...] = args;
    final at = [for (final n in target.split('/')) int.tryParse(n) ?? -1];
    final entry = name == 'task' ? null : widget.entries.elementAtOrNull(at.first);
    switch (name) {
      case 'task':
        if (widget.tasks.where((v) => v.task.id == target).firstOrNull case final view?) unawaited(_runTask(view));
      case 'toggle' when entry != null && widget.entries.length > 1:
        widget.onToggle(entry.mail);
      case 'retry' when entry != null:
        widget.onRetry(entry.mail);
      case 'full' when entry?.message?.html != null:
        unawaited(Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => MailHtmlPage(page: cleanHtml(entry!.message!.html!), subject: widget.subject),
        )));
      case 'file' || 'save' when entry?.message != null && at.length == 2:
        if (entry!.message!.attachments.elementAtOrNull(at.last) case final a?) {
          unawaited(_runFile(entry.mail, a, _file(at.first, at.last), save: name == 'save'));
        }
    }
  }

  Future<void> _runTask(MailTaskView view) async {
    final id = view.task.id;
    if (!_busyTasks.add(id)) return;
    setState(() {});
    final message = widget.entries.where((e) => e.mail.key == view.task.mail.key).firstOrNull?.message;
    try {
      final done = await runMailTask(context, view, message: message);
      if (done && mounted) await settleMailTask(ref.read(mailTasksProvider.notifier), id);
    } finally {
      _busyTasks.remove(id);
      if (mounted) setState(() {});
    }
  }

  /// 点整块是打开，点「保存」是存进系统「下载」。已经下载过的不再下。
  Future<void> _runFile(MailSummary mail, MailAttachment attachment, _FileState state, {required bool save}) async {
    if (state.busy || (save && state.saved)) return;
    setState(() => state.busy = true);
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final name = attachment.name;
    try {
      final file = state.file ??= await saveMailFile(mail, attachment, await ref.read(mailDeskProvider).download(mail, attachment));
      if (save) {
        final saved = await PublicDownloads.save(file, name: PublicDownloads.safeName(name));
        if (saved != null) {
          state.saved = true;
          messenger.showRucSnackBar(l10n.webSavedToDownloads(saved.name), replace: true);
        }
      } else {
        final result = await OpenFilex.open(file.path);
        if (result.type != ResultType.done) messenger.showRucSnackBar(l10n.attachmentCannotOpen(name));
      }
    } on MailFailure catch (failure) {
      messenger.showRucSnackBar(l10n.attachmentFailed(mailFailureText(l10n, failure)));
    } on Object catch (error) {
      messenger.showRucSnackBar(l10n.attachmentFailed('$error'));
    } finally {
      state.busy = false;
      if (mounted) setState(() {});
    }
  }

  void _link(Uri uri) {
    if (uri.scheme == 'http' || uri.scheme == 'https') unawaited(openInApp(context, uri, uri.host));
  }

  // ---------------------------------------------------------------------------
  // 写成 HTML
  // ---------------------------------------------------------------------------

  Map<String, String> _buildTasks(L10n l10n) => {
        for (final v in widget.tasks) v.task.id: _task(l10n, v),
      };

  /// 信里要办的事：一句话和一个动作。
  String _task(L10n l10n, MailTaskView view) {
    final conflict = view.start == null ? null : ref.watch(mailTaskConflictProvider(view.start!));
    final place = view.event ? view.task.found.values.text('place') : null;
    final before = view.before?.call(l10n);
    final sub = [
      if (view.when?.call(l10n) case final time?) '${before == null ? '' : '<s>${_t(before)}</s> '}${_t(time)}',
      if (conflict != null) _t(l10n.mailConflict(conflict)) else if (place != null) _t(place),
    ].join('，');
    final strong = view.urgent || conflict != null ? ' strong' : '';
    return '<div class="task"><div class="grow"><div class="button">${_t(view.task.found.title)}</div>'
        '${sub.isEmpty ? '' : '<div class="meta$strong">$sub</div>'}</div>'
        '${_pill(view.action(l10n), 'task', view.task.id, busy: _busyTasks.contains(view.task.id))}</div>';
  }

  Map<String, String> _buildSlots(L10n l10n) => {
        for (final (i, e) in widget.entries.indexed) ...{
          'head$i': _head(l10n, i, e),
          'body$i': _body(l10n, i, e),
          'files$i': _attachments(l10n, i, e),
        },
      };

  bool _mine(MailPerson p) => widget.accounts.any((a) => p.same(a.address));

  String _to(L10n l10n, MailSummary mail) {
    final all = [...mail.to, ...mail.cc];
    final others = [for (final p in all) if (!_mine(p)) p.label];
    if (others.isEmpty) return l10n.mailToMe;
    final names = others.join(l10n.listSeparator);
    return others.length == all.length ? l10n.mailSentTo(names) : l10n.mailToMeAnd(names);
  }

  String _head(L10n l10n, int i, MailEntry e) {
    final mail = e.mail;
    final d = mail.date;
    String people(List<MailPerson> all) => all.map((p) => p.name.isEmpty ? p.address : '${p.name} ${p.address}').join('\n');
    final rows = [
      for (final (label, value) in [
        (l10n.mailFrom, people([mail.from])),
        (l10n.mailTo, people(mail.to)),
        (l10n.mailCc, people(mail.cc)),
        (l10n.mailTime, l10n.agendaDayTime(l10n.momentEarlier(d), '${'${d.hour}'.padLeft(2, '0')}:${'${d.minute}'.padLeft(2, '0')}')),
      ])
        if (value.isNotEmpty) '<dt>${_t(label)}</dt><dd>${_t(value)}</dd>',
    ];
    final one = widget.entries.length == 1;
    final initial = mail.from.label.characters.firstOrNull?.toUpperCase() ?? '';
    return '<div class="head" ${one ? '' : 'role="button" data-do="toggle" data-at="$i"'}>'
        '<div class="avatar" aria-hidden="true" style="background:${cssColor(MailAvatar.tint(mail.from))}">${_t(initial)}</div>'
        '<div class="grow"><div class="line"><div class="name">${_t(_mine(mail.from) ? l10n.mailMe : mail.from.label)}</div>'
        '<div class="meta">${_t(formatMoment(l10n, d))}</div></div>'
        '<div class="under"><div class="meta preview">${_t(mail.preview)}</div>'
        '<div class="meta to" role="button" data-do="details"><span>${_t(_to(l10n, mail))}</span>$_more</div></div></div></div>'
        '<div class="fold details" hidden><dl>${rows.join()}</dl></div>';
  }

  String _body(L10n l10n, int i, MailEntry e) {
    final message = e.message;
    if (message == null) {
      if (e.error case final error?) {
        final retry = widget.gone ? '' : '<button class="link" data-do="retry" data-at="$i">${_t(l10n.mailRetry)}</button>';
        return '<div class="failed"><div>${_t(widget.gone ? l10n.mailGone : mailFailureText(l10n, error))}</div>$retry</div>';
      }
      return '<div class="wait"><i class="spin"></i></div>';
    }
    // 要标出引用的那一段时用文字的，原来的版式里标不了。
    if (message.html case final html? when e.quotes.isEmpty && isStyledHtml(html)) {
      return '<div class="mail" data-html="${_t(_cleaned[message] ??= cleanHtml(html))}"></div>'
          '<div class="full" hidden>${_pill(l10n.mailFullView, 'full', '$i')}</div>';
    }
    final (:text, :quoted) = e.quotes.isEmpty ? splitQuoted(message.text) : (text: message.text, quoted: '');
    return '<div class="text">${_paragraphs(text, e.quotes)}</div>'
        '${quoted.isEmpty ? '' : '<button class="link quiet" data-do="quoted" data-hide="${_t(l10n.mailQuotedHide)}">${_t(l10n.mailQuoted)}</button>'
            '<div class="fold" hidden><div class="text quiet">${_paragraphs(quoted, const [])}</div></div>'}';
  }

  /// 收拾过的正文。每次重建都要写一遍，大的信收拾起来不便宜。
  final _cleaned = Expando<String>();

  String _paragraphs(String text, List<String> quotes) {
    final all = [for (final p in text.split('\n')) if (p.trim().isNotEmpty) p.trimRight()];
    final cited = citedParagraphs(all, quotes);
    return [
      for (final (i, p) in all.indexed)
        if (cited.contains(i)) '<p><mark>${linkedText(p)}</mark></p>' else '<p>${linkedText(p)}</p>',
    ].join();
  }

  String _attachments(L10n l10n, int i, MailEntry e) => [
        for (final a in e.message?.attachments ?? const <MailAttachment>[]) _attachment(l10n, i, e.message!.attachments.indexOf(a), a),
      ].join();

  String _attachment(L10n l10n, int i, int at, MailAttachment a) {
    final state = _files[(i, at)];
    final look = MailFileCard.look(a.name);
    final end = state?.busy ?? false
        ? '<div class="end"><i class="spin"></i></div>'
        : state?.saved ?? false
            ? '<div class="end">$_check</div>'
            : _pill(l10n.mailSave, 'save', '$i/$at');
    return '<div class="file" role="button" data-do="file" data-at="$i/$at">'
        '<div class="type" aria-hidden="true" style="background:${cssColor(look.color)}">${look.text.isEmpty ? _paper : _t(look.text)}</div>'
        '<div class="grow"><div class="title">${_t(a.name)}</div>'
        '${a.size == null ? '' : '<div class="meta">${formatBytes(a.size!)}</div>'}</div>$end</div>';
  }

  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final slots = _buildSlots(l10n);
    final tasks = _buildTasks(l10n);
    final open = [for (final e in widget.entries) e.open];
    if (_built) {
      final change = {
        'slots': {for (final MapEntry(:key, :value) in slots.entries) if (_slots[key] != value) key: value},
        if (!mapEquals(tasks, _tasks)) 'tasks': [for (final MapEntry(:key, :value) in tasks.entries) [key, value]],
        'open': {for (final (i, o) in open.indexed) if (_open[i] != o) '$i': o},
      };
      if (change.values.any((v) => v is Map ? v.isNotEmpty : true)) _web.run('update(${jsonEncode(change)})');
    }
    _slots = slots;
    _tasks = tasks;
    _open = open;
    return WebScroller(
      controller: _web,
      document: (insets) {
        _built = true;
        return _document(context, insets);
      },
      // 信里的相对地址指不到任何地方。用 http：有的信里图片还是 http 的，在 https 页面里不给加载。
      baseUrl: 'http://mail.invalid/',
      settings: InAppWebViewSettings(
        thirdPartyCookiesEnabled: false,
        allowFileAccess: false,
        allowContentAccess: false,
      ),
      handlers: {
        'act': _act,
        'link': (args) {
          if (Uri.tryParse('${args.firstOrNull}') case final uri?) _link(uri);
        },
        'title': (args) => widget.titleHeight.value = (args.first as num).toDouble(),
      },
      onLink: _link,
      cover: Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
              pageInset + Gap.xs, MediaQuery.paddingOf(context).top + barHeight + Gap.xs, pageInset, Gap.l),
          child: Text(widget.subject, style: context.type.heading),
        ),
      ),
    );
  }

  /// 网页建好以后才有「变了哪几块」可言。
  bool _built = false;

  String _document(BuildContext context, String insets) {
    final nonce = base64Url.encode([for (var i = 0; i < 18; i++) Random.secure().nextInt(256)]);
    final cards = [
      for (final (i, open) in _open.indexed)
        [
          '<section class="card${open ? ' open' : ''}" id="card$i"><div id="head$i">${_slots['head$i']}</div>',
          '<div class="fold" ${open ? '' : 'hidden'}><div class="content"><div id="body$i">${_slots['body$i']}</div>',
          '<div class="files" id="files$i">${_slots['files$i']}</div></div></div></section>',
        ].join(),
    ];
    final tasks = [
      for (final MapEntry(:key, :value) in _tasks.entries) '<div data-task="${_t(key)}">$value</div>',
    ];
    return '<!doctype html><html style="$insets"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width,initial-scale=1">'
        '<meta name="referrer" content="no-referrer">'
        // 只有这里带着 nonce 的那一段脚本能运行，信里带的一律不行。
        '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; img-src https: http: data:; '
        'style-src \'unsafe-inline\'; script-src \'nonce-$nonce\'; form-action \'none\'">'
        '<style>${_style(context)}</style></head><body>'
        '<h1>${_t(widget.subject)}</h1><div id="tasks">${tasks.join()}</div>${cards.join()}'
        '<script nonce="$nonce">const DURATION = ${Motion.of(context, Motion.enter).inMilliseconds};$mailPageScript</script>'
        '</body></html>';
  }

  String _style(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    String px(double v) => '${v}px';
    return '''
* { box-sizing: border-box; }
[hidden] { display: none !important; }
html { -webkit-text-size-adjust: 100%; }
body {
  margin: 0; padding: var(--top) 0 var(--bottom); overflow-x: hidden;
  font-family: system-ui, -apple-system, "Noto Sans CJK SC", sans-serif;
  overflow-wrap: anywhere; -webkit-tap-highlight-color: transparent;
}
h1 { margin: 0; padding: ${px(Gap.xs)} ${px(pageInset)} ${px(Gap.l)} ${px(pageInset + Gap.xs)}; ${cssText(t.heading)} }
button { border: 0; margin: 0; background: transparent; font-family: inherit; }
.grow { flex: 1; min-width: 0; }
.meta { ${cssText(t.rowMeta)} }
.button { ${cssText(t.button)} }
.pill {
  flex: none; position: relative; min-width: 60px; min-height: 36px; padding: 0 ${px(Gap.l)}; border-radius: 18px;
  background: ${cssColor(c.surfaceMuted)}; ${cssText(t.button)}
  transition: transform ${Motion.press.inMilliseconds}ms ease-out; user-select: none;
}
.pill::before { content: ""; position: absolute; inset: -4px 0; }
.pill:active { transform: scale(0.96); }
.pill .spin { position: absolute; left: calc(50% - 8px); top: calc(50% - 8px); width: 16px; height: 16px; }
.pill.busy span { opacity: 0; }
.link {
  min-height: 44px; padding: 0 ${px(Gap.m)}; margin-left: -${px(Gap.m)}; border-radius: ${px(Radii.inner)};
  ${cssText(t.action)}
}
.link.quiet { color: ${cssColor(c.textSecondary)}; }
.link:active { background: ${cssColor(c.surfaceMuted)}; }
.spin {
  display: block; width: 20px; height: 20px; border: 2px solid ${cssColor(c.textTertiary)}; border-top-color: transparent;
  border-radius: 50%; opacity: 0; animation: spin 0.8s linear infinite, late 0s ${RucDelayedSpinner.defaultDelay.inMilliseconds}ms forwards;
}
@keyframes spin { to { transform: rotate(1turn); } }
@keyframes late { to { opacity: 1; } }
svg { display: block; flex: none; }

.task, .card { margin: 0 ${px(pageInset)} ${px(Gap.s)}; border-radius: ${px(Radii.card)}; }
.task {
  display: flex; align-items: center; gap: ${px(Gap.s)}; min-height: 60px;
  padding: ${px(Gap.m)} ${px(Gap.m)} ${px(Gap.m)} ${px(Gap.l)}; background: ${cssColor(c.surfaceMuted)};
}
.task .meta { margin-top: 2px; }
.task .strong { color: ${cssColor(c.brand)}; }
.task .pill, .file .pill { background: ${cssColor(c.surface)}; }

.card { overflow: hidden; background: ${cssColor(c.surface)}; }
.head { display: flex; align-items: center; gap: ${px(Gap.m)}; padding: 14px ${px(Gap.l)} ${px(Gap.m)}; user-select: none; }
.head[role]:active { background: ${cssColor(c.surfaceMuted)}; }
.head:has(.to:active) { background: transparent; }
.avatar {
  flex: none; width: 40px; height: 40px; border-radius: 50%; display: grid; place-items: center;
  color: #fff; font-size: 16px; font-weight: 600; line-height: 1.2;
}
.line { display: flex; align-items: center; gap: ${px(Gap.s)}; }
.line .meta { flex: none; }
.name { flex: 1; min-width: 0; ${cssText(t.rowTitle)} }
.open .name { ${cssText(t.button)} line-height: ${t.rowTitle.height}; }
.name, .preview, .to span, .title { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.under { display: grid; }
.under > * { grid-area: 1 / 1; min-width: 0; padding: 3px 0; transition: opacity ${Motion.press.inMilliseconds}ms; }
.to { display: flex; align-items: center; gap: 2px; justify-self: start; max-width: 100%; }
.to svg { width: 16px; height: 16px; margin: -1px 0; fill: ${cssColor(c.textTertiary)}; transition: transform ${Motion.enter.inMilliseconds}ms; }
.detailed .to svg { transform: rotate(180deg); }
.open .preview, .card:not(.open) .to { opacity: 0; pointer-events: none; }
dl {
  display: grid; grid-template-columns: 48px 1fr; gap: 6px ${px(Gap.s)}; margin: 0 ${px(Gap.l)} ${px(Gap.m)};
  padding: 11px ${px(Gap.m)}; border-radius: ${px(Radii.control)}; background: ${cssColor(c.surfaceMuted)};
}
dt, dd { margin: 0; ${cssText(t.rowMeta)} }
dd { white-space: pre-line; color: ${cssColor(c.textPrimary)}; }

.content { padding: ${px(Gap.xs)} ${px(Gap.l)} ${px(Gap.l)}; }
.wait { display: grid; place-items: center; height: 120px; }
.failed { padding: ${px(Gap.l)} 0; text-align: center; ${cssText(t.body)} }
.failed .link { margin: 0; }
.text { ${cssText(t.body, color: c.textPrimary, height: 1.7)} }
.text.quiet { color: ${cssColor(c.textSecondary)}; }
.text p { margin: 0; white-space: pre-wrap; }
.text p + p { margin-top: ${px(Gap.s)}; }
.text a { color: inherit; }
.text mark {
  color: inherit; background: ${cssColor(c.textPrimary.withValues(alpha: 0.1))}; border-radius: ${px(Radii.mark)};
  padding: 2px 3px; margin: 0 -3px; -webkit-box-decoration-break: clone; box-decoration-break: clone;
}
.mail { position: relative; overflow: hidden; border-radius: ${px(Radii.inner)}; background: #fff; }
.mail iframe { display: block; border: 0; width: 100%; transform-origin: 0 0; }
.full { margin-top: ${px(Gap.m)}; }
.files:not(:empty) { margin-top: ${px(Gap.l)}; }
.file {
  display: flex; align-items: center; gap: ${px(Gap.m)}; min-height: 60px; padding: ${px(Gap.s)};
  border-radius: ${px(Radii.control)}; background: ${cssColor(c.surfaceMuted)}; user-select: none;
}
.file + .file { margin-top: ${px(Gap.s)}; }
.file:active:not(:has(.pill:active)) { opacity: 0.7; }
.title { ${cssText(t.rowTitle)} }
.type {
  flex: none; width: 36px; height: 44px; border-radius: ${px(Radii.inner)}; display: grid; place-items: center;
  color: #fff; font-size: 10.5px; font-weight: 500; line-height: 1;
}
.type svg { width: 18px; height: 18px; fill: #fff; }
.end { flex: none; width: 60px; display: grid; place-items: center; }
.end svg { width: 20px; height: 20px; fill: ${cssColor(c.textTertiary)}; }
''';
  }
}

String _t(String value) => const HtmlEscape().convert(value);

String _pill(String label, String action, String at, {bool busy = false}) =>
    '<button class="pill${busy ? ' busy' : ''}" data-do="$action" data-at="${_t(at)}"><span>${_t(label)}</span>'
    '${busy ? '<i class="spin"></i>' : ''}</button>';

/// Icons.expand_more_rounded、check_rounded、insert_drive_file_outlined。
const _more =
    '<svg viewBox="0 0 24 24"><path d="M15.88 9.29 12 13.17 8.12 9.29a1 1 0 0 0-1.41 1.41l4.59 4.59a1 1 0 0 0 1.41 0l4.59-4.59a1 1 0 0 0-1.42-1.41z"/></svg>';
const _check =
    '<svg viewBox="0 0 24 24"><path d="M9 16.17 5.53 12.7a1 1 0 0 0-1.41 1.41l4.18 4.18a1 1 0 0 0 1.41 0L20.29 7.71a1 1 0 0 0-1.41-1.41z"/></svg>';
const _paper =
    '<svg viewBox="0 0 24 24"><path d="M14 2H6a2 2 0 0 0-2 2v16c0 1.1.89 2 1.99 2H18a2 2 0 0 0 2-2V8zM6 20V4h7v5h5v11z"/></svg>';

final _url = RegExp(r'https?://[A-Za-z0-9\-._~:/?#\[\]@!$&()*+,;=%]+');

/// 一段文字写成 HTML，里面的网址可以点。
@visibleForTesting
String linkedText(String text) {
  final out = StringBuffer();
  var at = 0;
  for (final m in _url.allMatches(text)) {
    // 句末的标点不算网址的一部分。
    final link = m[0]!.replaceFirst(RegExp(r'[.,;:!?)\]]+$'), '');
    final uri = Uri.tryParse(link);
    if (uri == null || uri.host.isEmpty) continue;
    out.write('${_t(text.substring(at, m.start))}<a href="${_t(link)}">${_t(link)}</a>');
    at = m.start + link.length;
  }
  out.write(_t(text.substring(at)));
  return out.toString();
}

/// 回答里的 [quotes] 说的是 [paragraphs] 里的哪几段。
///
/// 回答多半换了说法，没法逐字找：按相邻两个字的重合比，每一句取重合最多的一段，太少的不标。
Set<int> citedParagraphs(List<String> paragraphs, List<String> quotes) {
  Set<String> pairs(String text) {
    final s = text.toLowerCase().replaceAll(RegExp(r'[\s\p{P}\p{S}]+', unicode: true), '');
    return {for (var i = 0; i + 1 < s.length; i++) s.substring(i, i + 2)};
  }

  final all = [for (final p in paragraphs) pairs(p)];
  final cited = <int>{};
  for (final quote in quotes) {
    final q = pairs(quote);
    if (q.isEmpty) continue;
    var best = -1;
    var score = 0.0;
    for (final (i, p) in all.indexed) {
      if (p.isEmpty) continue;
      final common = q.intersection(p).length;
      // 按短的那一边算：回答只取了长段里的一句，也算说的是这一段。
      final s = common < 3 ? 0.0 : common / (q.length < p.length ? q.length : p.length);
      if (s > score) (best, score) = (i, s);
    }
    if (score >= 0.3) cited.add(best);
  }
  return cited;
}
