import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../state/mail.dart';
import '../mail/mail_labels.dart';
import '../settings/settings_widgets.dart';

/// Remi › 邮件：Remi 能查看哪几个邮箱，各看哪些文件夹、多久以内、不看谁的。
class RemiMailPage extends ConsumerWidget {
  const RemiMailPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final accounts = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
    return Scaffold(
      body: RucPage(
        title: l10n.remiMail,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          for (final (i, account) in accounts.indexed)
            _Scope(
              key: ValueKey(account.id),
              account: account,
              first: i == 0,
              footer: i == accounts.length - 1 ? l10n.mailScopeNote : null,
            ),
        ],
      ),
    );
  }
}

/// Remi 设置里「邮件」一行右边的取值：能查看的邮箱。
String remiMailValue(L10n l10n, List<MailAccount> accounts) {
  final names = [for (final a in accounts) if (a.remi) mailAccountName(l10n, a)];
  return names.isEmpty ? l10n.remiMailNone : names.join('、');
}

/// 一个邮箱的开关，开着时下面是它的范围。
class _Scope extends ConsumerStatefulWidget {
  const _Scope({super.key, required this.account, required this.first, this.footer});

  final MailAccount account;
  final bool first;
  final String? footer;

  @override
  ConsumerState<_Scope> createState() => _ScopeState();
}

class _ScopeState extends ConsumerState<_Scope> {
  late final _notifier = ref.read(mailAccountsProvider.notifier);

  MailAccount get _account => widget.account;

  Future<void> _pickFolders() => showRucSheet<void>(
        context: context,
        builder: (_) => _PickSheet<MailFolder>(
          title: L10n.of(context).mailFolders,
          chosen: _account.folders,
          // 清空了就没有可看的，至少留一个。
          atLeastOne: true,
          load: () => ref.read(mailClientProvider).folders(_account),
          label: (f) => mailFolderName(L10n.of(context), f),
          onChanged: (folders) => _notifier.change(_account.id, (a) => a.copyWith(folders: folders)),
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
          onChanged: (blocked) => _notifier.change(_account.id, (a) => a.copyWith(blocked: blocked)),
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
    if (range != null) await _notifier.change(_account.id, (a) => a.copyWith(range: range));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final account = _account;
    return SettingsGroup(
      first: widget.first,
      footer: widget.footer,
      children: [
        // 放在一块里：关掉以后范围那几行收起，分组末尾的圆角还在。
        Column(
          children: [
            SettingsSwitchTile(
              title: mailAccountName(l10n, account),
              value: account.remi,
              onChanged: (on) => _notifier.change(account.id, (a) => a.copyWith(remi: on)),
            ),
            RucExpand(
              open: account.remi,
              builder: (_) => Column(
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
            ),
          ],
        ),
      ],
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
                    meta: widget.atLeastOne && _chosen.length == 1 && _chosen.contains(item)
                        ? l10n.settingsKeepOne
                        : widget.meta?.call(item),
                    selected: _chosen.contains(item),
                    onTap: () => _toggle(item),
                  ),
                ),
              // 清单底下的一句：在取、没取到、没有人。取到了就收掉。
              RucSwitcher(
                resize: true,
                child: switch ((snapshot.connectionState, snapshot.error)) {
                  (!= ConnectionState.done, _) => const Padding(
                      key: ValueKey('loading'),
                      padding: EdgeInsets.all(Gap.xl),
                      child: Center(child: RucDelayedSpinner()),
                    ),
                  (_, final Object error) => Padding(
                      key: const ValueKey('failed'),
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
                    ),
                  _ when items.isEmpty => Container(
                      key: const ValueKey('empty'),
                      width: double.infinity,
                      padding: const EdgeInsets.all(Gap.xl),
                      child: Text(
                        l10n.mailNoSenders,
                        textAlign: TextAlign.center,
                        style: t.rowMeta.copyWith(color: c.textSecondary),
                      ),
                    ),
                  _ => const SizedBox(width: double.infinity),
                },
              ),
            ],
          );
        },
      ),
    );
  }
}
