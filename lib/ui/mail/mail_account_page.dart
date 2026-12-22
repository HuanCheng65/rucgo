import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../state/mail.dart';
import '../assistant/assistant_model_page.dart' show SettingsInputRow;
import '../settings/settings_widgets.dart';
import 'mail_connect_page.dart';
import 'mail_labels.dart';

/// 一个邮箱的设置：名称、Remi 能看到哪些、更新授权码、移除。
class MailAccountPage extends ConsumerStatefulWidget {
  const MailAccountPage({super.key, required this.id});

  final String id;

  @override
  ConsumerState<MailAccountPage> createState() => _MailAccountPageState();
}

class _MailAccountPageState extends ConsumerState<MailAccountPage> {
  late final _notifier = ref.read(mailAccountsProvider.notifier);

  /// 移除之后、退出动画放完之前，页面照原样画着。
  late MailAccount _account =
      (ref.read(mailAccountsProvider).value ?? const []).firstWhere((a) => a.id == widget.id);
  late final _name = TextEditingController(text: _account.name);

  @override
  void initState() {
    super.initState();
    _notifier;
  }

  @override
  void dispose() {
    _saveName();
    _name.dispose();
    super.dispose();
  }

  void _saveName() {
    final name = _name.text.trim();
    if (name != _account.name) unawaited(_notifier.change(widget.id, (a) => a.copyWith(name: name)));
  }

  void _renew() => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => MailConnectPage(kind: _account.kind, account: _account)));

  Future<void> _pickFolders() => showRucSheet<void>(
        context: context,
        builder: (_) => _PickSheet<MailFolder>(
          title: L10n.of(context).mailFolders,
          chosen: _account.folders,
          // 清空了就没有可看的，至少留一个。
          atLeastOne: true,
          load: () => ref.read(mailClientProvider).folders(_account),
          label: (f) => mailFolderName(L10n.of(context), f),
          onChanged: (folders) => _notifier.change(widget.id, (a) => a.copyWith(folders: folders)),
        ),
      );

  Future<void> _pickBlocked() => showRucSheet<void>(
        context: context,
        builder: (_) => _PickSheet<MailPerson>(
          title: L10n.of(context).mailBlocked,
          chosen: _account.blocked,
          load: _senders,
          label: (p) => p.label,
          meta: (p) => p.name.isEmpty ? null : p.address,
          onChanged: (blocked) => _notifier.change(widget.id, (a) => a.copyWith(blocked: blocked)),
        ),
      );

  /// 可选的文件夹里最近来过信的人，新的在前。
  Future<List<MailPerson>> _senders() async {
    final client = ref.read(mailClientProvider);
    final mails = [for (final f in _account.folders) ...await client.list(_account, f.path, limit: 200)]
      ..sort((a, b) => b.date.compareTo(a.date));
    final senders = <MailPerson>{};
    for (final m in mails) {
      if (!m.from.same(_account.address)) senders.add(m.from);
    }
    return [...senders];
  }

  Future<void> _pickRange() async {
    final l10n = L10n.of(context);
    final range = await showRucSheet<MailRange>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: l10n.mailRange,
        children: [
          RucSheetGroup(
            children: [
              for (final r in MailRange.values)
                RucSheetOption(
                  label: mailRangeName(l10n, r),
                  selected: r == _account.range,
                  onTap: () => Navigator.of(sheet).pop(r),
                ),
            ],
          ),
        ],
      ),
    );
    if (range != null) await _notifier.change(widget.id, (a) => a.copyWith(range: range));
  }

  Future<void> _remove() async {
    final l10n = L10n.of(context);
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final yes = await showRucConfirm(
      context,
      title: l10n.mailRemove,
      body: l10n.mailRemoveBody,
      confirm: l10n.mailRemove,
      dismiss: l10n.mailCancel,
      destructive: true,
    );
    if (!yes) return;
    await _notifier.remove(widget.id);
    navigator.pop();
    messenger.showRucSnackBar(l10n.mailRemoved);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final account = _account = (ref.watch(mailAccountsProvider).value ?? const <MailAccount>[])
            .where((a) => a.id == widget.id)
            .firstOrNull ??
        _account;
    return Scaffold(
      body: RucPage(
        title: mailAccountName(l10n, account),
        header: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.l),
          child: Text(account.address, style: t.body.copyWith(color: c.textSecondary)),
        ),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          if (account.expired)
            SettingsBanner(
              icon: Icons.error_outline_rounded,
              title: l10n.mailExpired,
              body: l10n.mailExpiredBody,
              actionLabel: l10n.mailUpdateCode,
              onAction: _renew,
            ),
          SettingsGroup(
            first: true,
            children: [
              SettingsInputRow(
                label: l10n.mailNameLabel,
                controller: _name,
                freeText: true,
                maxLength: 20,
                hint: mailDefaultName(l10n, account),
                onChanged: () {},
                onDone: _saveName,
              ),
            ],
          ),
          SettingsGroup(
            label: l10n.mailScope,
            footer: l10n.mailScopeNote,
            children: [
              SettingsTile(
                title: l10n.mailFolders,
                value: account.folders.map((f) => mailFolderName(l10n, f)).join('、'),
                onTap: _pickFolders,
              ),
              SettingsTile(
                title: l10n.mailRange,
                value: mailRangeName(l10n, account.range),
                popup: true,
                onTap: _pickRange,
              ),
              SettingsTile(
                title: l10n.mailBlocked,
                value: account.blocked.isEmpty ? l10n.mailBlockedNone : l10n.mailBlockedCount(account.blocked.length),
                onTap: _pickBlocked,
              ),
            ],
          ),
          SettingsGroup(
            children: [
              SettingsTile(title: l10n.mailUpdateCode, onTap: _renew),
              SettingsTile(title: l10n.mailRemove, destructive: true, onTap: _remove),
            ],
          ),
        ],
      ),
    );
  }
}

/// 从服务器取一张清单来多选，点一下就生效。已选的排在最前，取不到清单时也能取消。
class _PickSheet<T> extends StatefulWidget {
  const _PickSheet({
    required this.title,
    required this.chosen,
    required this.load,
    required this.label,
    required this.onChanged,
    this.meta,
    this.atLeastOne = false,
  });

  final String title;
  final List<T> chosen;
  final Future<List<T>> Function() load;
  final String Function(T) label;
  final String? Function(T)? meta;
  final void Function(List<T>) onChanged;
  final bool atLeastOne;

  @override
  State<_PickSheet<T>> createState() => _PickSheetState<T>();
}

class _PickSheetState<T> extends State<_PickSheet<T>> {
  late List<T> _chosen = widget.chosen;
  late Future<List<T>> _loading = widget.load();

  void _toggle(T item) {
    if (_chosen.contains(item)) {
      if (widget.atLeastOne && _chosen.length == 1) return;
      setState(() => _chosen = [for (final c in _chosen) if (c != item) c]);
    } else {
      setState(() => _chosen = [..._chosen, item]);
    }
    widget.onChanged(_chosen);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    return RucSheetFrame(
      title: widget.title,
      action: RucButton(label: l10n.mailDone, primary: true, onPressed: () => Navigator.of(context).pop()),
      body: FutureBuilder<List<T>>(
        future: _loading,
        builder: (context, snapshot) {
          // 打开面板时已选的排最前，点选时次序不动。
          final items = {...widget.chosen, ...?snapshot.data}.toList();
          return ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.s),
            children: [
              for (final (i, item) in items.indexed)
                RucSheetGroupItem(
                  first: i == 0,
                  last: i == items.length - 1,
                  child: RucSheetOption(
                    label: widget.label(item),
                    meta: widget.meta?.call(item),
                    selected: _chosen.contains(item),
                    onTap: () => _toggle(item),
                  ),
                ),
              if (snapshot.connectionState != ConnectionState.done)
                const Padding(padding: EdgeInsets.all(Gap.xl), child: Center(child: RucDelayedSpinner()))
              else if (snapshot.error case final Object error)
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.m, Gap.m, 0, Gap.s),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(mailFailureText(l10n, error), style: t.rowMeta.copyWith(color: c.textSecondary)),
                      ),
                      RucTextButton(
                        label: l10n.mailRetry,
                        onPressed: () => setState(() => _loading = widget.load()),
                      ),
                    ],
                  ),
                )
              else if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(Gap.xl),
                  child: Text(l10n.mailNoSenders,
                      textAlign: TextAlign.center, style: t.rowMeta.copyWith(color: c.textSecondary)),
                ),
            ],
          );
        },
      ),
    );
  }
}
