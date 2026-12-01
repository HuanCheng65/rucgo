import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/dependencies.dart';
import '../../state/identity.dart';
import '../../systems/portal/identity.dart';
import '../app_restart.dart';
import '../async_view.dart';
import '../failure.dart';
import 'settings_widgets.dart';

/// 圆形头像：用户在门户里设的头像；还没取到时是姓名的第一个字，深底白字。
/// 「今天」页右上角、设置首页的账号卡与账号页顶上共用。
class ProfileAvatar extends ConsumerWidget {
  const ProfileAvatar({super.key, this.size = 44});

  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final name = ref.watch(accountProvider).value?.current.name ?? '';
    // 头像还在下、或者取不到（没网、门户报错）时显示姓名首字。这是有意的退路：
    // 头像只是「这是我」的标记，首字同样起这个作用，不值得在首页右上角摆一个
    // 错误图标。
    if (ref.watch(avatarProvider).value case final photo?) {
      return ClipOval(
        child: Image.memory(
          photo,
          width: size,
          height: size,
          fit: BoxFit.cover,
          // 原图一千多像素见方，按显示尺寸解码，不为一个小圆点占几兆内存。
          cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).round(),
        ),
      );
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: c.textPrimary, shape: BoxShape.circle),
      alignment: Alignment.center,
      child: name.isEmpty
          ? Icon(Icons.person_rounded, color: c.surface, size: size * 0.5)
          : Text(name.characters.first,
              style: context.type.button
                  .copyWith(color: c.surface, fontSize: size * 0.4)),
    );
  }
}

/// 设置首页的账号卡：头像、姓名、身份类别 · 学院，点进账号页。
class AccountCard extends ConsumerWidget {
  const AccountCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.type;
    final current = ref.watch(accountProvider).value?.current;
    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
      child: Material(
        color: c.surface,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => AccountPage.open(context),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m + 2),
            child: Row(
              children: [
                const ProfileAvatar(size: 56),
                const SizedBox(width: Gap.m + 2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(current?.name ?? '', style: t.barTitle),
                      if (current != null)
                        Text([current.category, current.orgName].join(' · '),
                            style: t.rowMeta.copyWith(color: c.textSecondary)),
                    ],
                  ),
                ),
                const SizedBox(width: Gap.s),
                Icon(Icons.chevron_right_rounded, size: 22, color: c.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 账号：当前身份、换身份、两套账号的登录状态，最下面退出登录。
///
/// 从设置首页顶上的账号卡进来。换身份是整个应用的事，换完整个界面从头来过，见
/// [IdentitySwitch]。
class AccountPage extends ConsumerStatefulWidget {
  const AccountPage({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const AccountPage()));

  @override
  ConsumerState<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends ConsumerState<AccountPage> {
  /// 正在切过去的那个身份。切换期间整组不能再点。
  String? _switching;

  Future<void> _switchTo(Identity identity) async {
    setState(() => _switching = identity.code);
    final switcher = ref.read(identitySwitchProvider);
    final result = await AsyncValue.guard(() => switcher.switchTo(identity));
    if (!mounted) return;
    switch (result) {
      case AsyncData():
        AppRestart.restart(context);
      case AsyncError(error: SessionExpired(:final system)):
        setState(() => _switching = null);
        await signIn(context, ref, system);
      case AsyncError(:final error):
        // 中途失败时，旧身份的东西可能已经清掉了一部分。说清楚，然后照样从头来过：
        // 留着界面上的旧数据，比空着更容易误导人。
        await showRucNotice(
          context,
          title: L10n.of(context).meSwitchFailed,
          body: errorReason(L10n.of(context), error),
          close: L10n.of(context).actionClose,
        );
        if (mounted) AppRestart.restart(context);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _signOut() async {
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      title: l10n.meSignOutTitle,
      body: l10n.meSignOutBody,
      confirm: l10n.meSignOut,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!ok || !mounted) return;
    await ref.read(identitySwitchProvider).signOut();
    if (mounted) AppRestart.restart(context);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final account = ref.watch(accountProvider);
    final current = account.value?.current;

    Widget grouped(List<Widget> rows) => Column(children: [
          for (final (i, row) in rows.indexed)
            RucGroupedItem(first: i == 0, last: i == rows.length - 1, child: row),
        ]);

    return Scaffold(
      body: RucPage(
        title: current?.name ?? '',
        largeTitle: Row(
          children: [
            const ProfileAvatar(size: 64),
            const SizedBox(width: Gap.l),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(current?.name ?? '', style: t.pageTitle),
                  if (current != null)
                    Text(
                        [current.category, ?current.levelText, current.orgName]
                            .join(' · '),
                        style: t.label),
                ],
              ),
            ),
          ],
        ),
        // 账号记录平时只读本机；下拉才向门户重取一次身份列表与层次。
        onRefresh: () async {
          final portal = ref.read(portalRepositoryProvider);
          final account = await portal.refreshAccount();
          await portal.avatar(account.currentCode, refresh: true);
          ref.invalidate(accountProvider);
        },
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsHighlight(
            searchKey: l10n.meIdentities,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                  pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
              child: Text(l10n.meIdentities, style: t.label),
            ),
          ),
          RucAsync(
            value: account,
            onRetry: () => ref.invalidate(accountProvider),
            data: (account) => grouped([
              for (final identity in account.identities)
                SettingsChoiceTile(
                  title: identity.category,
                  // 层次只有当过当前身份的才知道，不知道就不写。
                  subtitle: [?identity.levelText, identity.code, identity.orgName]
                      .join(' · '),
                  selected: identity.code == account.currentCode,
                  busy: _switching == identity.code,
                  // 当前那个点了没用；切换期间整组不能再点，但不灰掉。
                  onTap: () {
                    if (identity.code != account.currentCode && _switching == null) {
                      _switchTo(identity);
                    }
                  },
                ),
            ]),
          ),
          SettingsGroup(
            label: l10n.meSignIn,
            children: [
              _LoginRow(
                title: casProvider.label(l10n),
                state: account.whenData((_) => true),
                system: portalSystem,
              ),
              _LoginRow(
                title: tiupProvider.label(l10n),
                state: ref.watch(campusSignedInProvider),
                system: campusSystem,
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset, Gap.xxl, pageInset, 0),
            // 整行宽的白底按钮，与各组同宽。不用人大红：红色留给钱。
            child: SettingsHighlight(
              searchKey: l10n.meSignOut,
              child: RucButton(label: l10n.meSignOut, onPressed: _signOut),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一套账号的登录状态：登着就写「已登录」，没登就给一个登录按钮。
class _LoginRow extends ConsumerWidget {
  const _LoginRow({
    required this.title,
    required this.state,
    required this.system,
  });

  final String title;
  final AsyncValue<bool> state;

  /// 登录时用哪个系统的探针确认。
  final RemoteSystem system;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final signedIn = state.value == true;
    final expired = state.error is SessionExpired || state.value == false;

    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.s, Gap.s),
      child: SizedBox(
        height: 36,
        child: Row(
          children: [
            Expanded(child: Text(title, style: t.rowTitle)),
            if (signedIn)
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration:
                        BoxDecoration(color: c.positive, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: Gap.xs + 2),
                  Text(l10n.meSignedIn,
                      style: t.rowMeta.copyWith(color: c.textSecondary)),
                  const SizedBox(width: Gap.m),
                ],
              )
            else if (expired)
              RucTextButton(
                label: l10n.actionLogin,
                onPressed: () => signIn(context, ref, system),
              )
            else if (state.hasError)
              Padding(
                padding: const EdgeInsets.only(right: Gap.m),
                child: Icon(Icons.error_outline_rounded,
                    size: 20, color: c.textSecondary),
              )
            else
              const Padding(
                padding: EdgeInsets.only(right: Gap.m),
                child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2)),
              ),
          ],
        ),
      ),
    );
  }
}
