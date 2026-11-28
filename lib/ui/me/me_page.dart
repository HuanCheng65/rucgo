import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/dependencies.dart';
import '../../state/identity.dart';
import '../../systems/portal/identity.dart';
import '../app_restart.dart';
import '../async_view.dart';
import '../session_page.dart';

/// 圆形头像：用户在门户里设的头像；还没取到时是姓名的第一个字，深底白字。
/// 「今天」页右上角与「我」页顶上共用。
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

/// 「我」：当前身份、换身份、两套账号的登录状态、会话调试、退出。
///
/// 从「今天」页右上角的头像进来。换身份是整个应用的事，换完整个界面从头来过，
/// 见 [IdentitySwitch]。
class MePage extends ConsumerStatefulWidget {
  const MePage({super.key});

  @override
  ConsumerState<MePage> createState() => _MePageState();
}

class _MePageState extends ConsumerState<MePage> {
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
        await showDialog<void>(
          context: context,
          builder: (dialog) => AlertDialog(
            backgroundColor: context.colors.surface,
            title: Text(L10n.of(context).meSwitchFailed,
                style: context.type.heading),
            content: Text('$error', style: context.type.body),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialog).pop(),
                child: Text(L10n.of(context).actionClose),
              ),
            ],
          ),
        );
        if (mounted) AppRestart.restart(context);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _signOut() async {
    final l10n = L10n.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: context.colors.surface,
        title: Text(l10n.meSignOutTitle, style: context.type.heading),
        content: Text(l10n.meSignOutBody, style: context.type.body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.actionCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l10n.meSignOut),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await ref.read(identitySwitchProvider).signOut();
    if (mounted) AppRestart.restart(context);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final account = ref.watch(accountProvider);
    final current = account.value?.current;

    Widget label(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(
              pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
          child: Text(text, style: t.label),
        );

    Widget grouped(List<Widget> rows) => Column(children: [
          for (final (i, row) in rows.indexed)
            RucGroupedItem(first: i == 0, last: i == rows.length - 1, child: row),
        ]);

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          // 账号记录平时只读本机；下拉才向门户重取一次身份列表与层次。
          onRefresh: () async {
            final portal = ref.read(portalRepositoryProvider);
            final account = await portal.refreshAccount();
            await portal.avatar(account.currentCode, refresh: true);
            ref.invalidate(accountProvider);
          },
          child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.s, Gap.s, 0, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: BackButton(color: c.textPrimary),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  pageInset + Gap.xs, Gap.s, pageInset, 0),
              child: Row(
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
            ),
            label(l10n.meIdentities),
            RucAsync(
              value: account,
              onRetry: () => ref.invalidate(accountProvider),
              data: (account) => grouped([
                for (final identity in account.identities)
                  _IdentityRow(
                    identity: identity,
                    current: identity.code == account.currentCode,
                    busy: _switching == identity.code,
                    onTap: identity.code == account.currentCode ||
                            _switching != null
                        ? null
                        : () => _switchTo(identity),
                  ),
              ]),
            ),
            label(l10n.meSignIn),
            grouped([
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
            ]),
            label(l10n.meOther),
            grouped([
              RucListRow(
                title: l10n.actionSessionDebug,
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => SessionPage(
                    store: ref.read(sessionStoreProvider),
                    manager: ref.read(sessionManagerProvider),
                  ),
                )),
              ),
            ]),
            Padding(
              padding: const EdgeInsets.fromLTRB(pageInset, Gap.xl, pageInset, 0),
              child: RucButton(label: l10n.meSignOut, onPressed: _signOut),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

class _IdentityRow extends StatelessWidget {
  const _IdentityRow({
    required this.identity,
    required this.current,
    required this.busy,
    required this.onTap,
  });

  final Identity identity;
  final bool current;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding:
            const EdgeInsets.symmetric(horizontal: Gap.l + 2, vertical: Gap.m),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(identity.category, style: t.rowTitle),
                  const SizedBox(height: 2),
                  // 层次只有当过当前身份的才知道，不知道就不写。
                  Text(
                      [?identity.levelText, identity.code, identity.orgName]
                          .join(' · '),
                      style: t.rowMeta.copyWith(color: c.textSecondary)),
                ],
              ),
            ),
            SizedBox(
              width: 22,
              height: 22,
              child: busy
                  ? const CircularProgressIndicator(strokeWidth: 2)
                  : current
                      ? Icon(Icons.check_circle_rounded, color: c.textPrimary)
                      : Icon(Icons.radio_button_unchecked_rounded,
                          color: c.textTertiary),
            ),
          ],
        ),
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
      padding: const EdgeInsets.fromLTRB(Gap.l + 2, Gap.s, Gap.s, Gap.s),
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
