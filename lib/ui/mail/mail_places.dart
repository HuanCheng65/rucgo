import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../mail/mailbox.dart';
import '../../state/mail.dart';
import '../../state/mailbox.dart';
import 'mail_labels.dart';

String mailRoleName(L10n l10n, MailRole role) => switch (role) {
      MailRole.inbox => l10n.mailInbox,
      MailRole.drafts => l10n.mailDrafts,
      MailRole.sent => l10n.mailSentBox,
      MailRole.junk => l10n.mailJunk,
      MailRole.trash => l10n.mailTrash,
      MailRole.other => l10n.mailFolders,
    };

IconData _roleIcon(MailRole role) => switch (role) {
      MailRole.inbox => Icons.inbox_outlined,
      MailRole.drafts => Icons.insert_drive_file_outlined,
      MailRole.sent => Icons.send_outlined,
      MailRole.junk => Icons.report_gmailerrorred_rounded,
      MailRole.trash => Icons.delete_outline_rounded,
      MailRole.other => Icons.folder_outlined,
    };

/// 正在看的地方叫什么。
String mailPlaceName(L10n l10n, MailPlace place, MailboxState state) => place.starred
    ? l10n.mailStarred
    : place.path != null
        ? state.foldersOf(place.account!).where((f) => f.path == place.path).firstOrNull?.name ?? l10n.mailFolders
        : mailRoleName(l10n, place.role);

/// 选看哪个邮箱、哪个文件夹。选邮箱马上生效，面板留着；选了文件夹就收起。
class MailPlacesSheet extends ConsumerStatefulWidget {
  const MailPlacesSheet._({required this.place, required this.onPlace});

  final MailPlace place;
  final ValueChanged<MailPlace> onPlace;

  static Future<void> open(BuildContext context, MailPlace place, ValueChanged<MailPlace> onPlace) => showRucSheet<void>(
        context: context,
        builder: (_) => MailPlacesSheet._(place: place, onPlace: onPlace),
      );

  @override
  ConsumerState<MailPlacesSheet> createState() => _MailPlacesSheetState();
}

class _MailPlacesSheetState extends ConsumerState<MailPlacesSheet> {
  late MailPlace _place = widget.place;

  void _account(String? id) {
    if (id == _place.account) return;
    setState(() => _place = _place.on(id));
    widget.onPlace(_place);
  }

  void _pick(MailPlace place) {
    if (place != _place) widget.onPlace(place);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final accounts = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
    final state = ref.watch(mailboxProvider);
    final unread = ref.watch(mailViewProvider(MailPlace(account: _place.account))).unread;
    final here = [
      for (final a in accounts)
        if (_place.account == null || a.id == _place.account) a,
    ];
    bool has(MailRole role) => here.any((a) => state.folder(a.id, role) != null);
    RucSheetOption role(MailRole role, {String? value}) => RucSheetOption(
          icon: _roleIcon(role),
          label: mailRoleName(l10n, role),
          value: value,
          selected: _place.role == role && _place.path == null && !_place.starred,
          onTap: () => _pick(MailPlace(account: _place.account, role: role)),
        );
    return RucSheetFrame(
      title: l10n.mailGroup,
      children: [
        if (accounts.length > 1)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              children: [
                _AccountChip(label: l10n.mailAll, selected: _place.account == null, onTap: () => _account(null)),
                for (final a in accounts)
                  Padding(
                    padding: const EdgeInsets.only(left: Gap.s),
                    child: _AccountChip(
                      icon: MailKindIcon(a.kind),
                      label: mailAccountName(l10n, a),
                      selected: _place.account == a.id,
                      onTap: () => _account(a.id),
                    ),
                  ),
              ],
            ),
          ),
        if (accounts.length > 1) const SizedBox(height: Gap.m),
        RucSheetGroup(
          children: [
            role(MailRole.inbox, value: unread == 0 ? null : '$unread'),
            RucSheetOption(
              icon: Icons.star_outline_rounded,
              label: l10n.mailStarred,
              selected: _place.starred,
              onTap: () => _pick(MailPlace(account: _place.account, starred: true)),
            ),
            if (has(MailRole.drafts)) role(MailRole.drafts),
            if (has(MailRole.sent)) role(MailRole.sent),
            for (final a in here)
              for (final f in state.foldersOf(a.id))
                if (f.role == MailRole.other)
                  RucSheetOption(
                    icon: Icons.folder_outlined,
                    label: f.name,
                    // 几个邮箱里可能有同名的。
                    value: here.length > 1 ? mailAccountName(l10n, a) : null,
                    selected: _place.path == f.path && _place.account == a.id,
                    onTap: () => _pick(MailPlace(account: a.id, role: MailRole.other, path: f.path)),
                  ),
            if (has(MailRole.junk)) role(MailRole.junk),
            if (has(MailRole.trash)) role(MailRole.trash),
          ],
        ),
      ],
    );
  }
}

class _AccountChip extends StatelessWidget {
  const _AccountChip({required this.label, required this.selected, required this.onTap, this.icon});

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget? icon;

  @override
  Widget build(BuildContext context) {
    final icon = this.icon;
    if (icon == null) return RucChip(label: label, selected: selected, onPressed: onTap, muted: true);
    final c = context.colors;
    return Semantics(
      selected: selected,
      button: true,
      child: RucPressScale(
        scale: 0.96,
        // 与 [RucChip] 同一种换法：底色与字色一起过去。
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: selected ? 1 : 0),
          duration: Motion.press,
          curve: Motion.pressCurve,
          builder: (context, on, _) => Material(
            color: Color.lerp(c.surfaceMuted, c.textPrimary, on),
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.l, 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Transform.scale(scale: 0.82, child: icon),
                    const SizedBox(width: Gap.s),
                    Text(label, style: context.type.rowTitle.copyWith(color: Color.lerp(c.textPrimary, c.surface, on))),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 移到哪个文件夹。全部是同一个邮箱的才问得出来。
Future<MailFolder?> pickMailFolder(BuildContext context, List<MailFolder> folders) {
  final l10n = L10n.of(context);
  return showRucSheet<MailFolder>(
    context: context,
    builder: (context) => RucSheetFrame(
      title: l10n.mailMoveTo,
      children: [
        RucSheetGroup(
          children: [
            for (final f in folders)
              RucSheetOption(
                icon: _roleIcon(f.role),
                label: f.role == MailRole.other ? f.name : mailRoleName(l10n, f.role),
                onTap: () => Navigator.of(context).pop(f),
              ),
          ],
        ),
      ],
    ),
  );
}
