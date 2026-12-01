import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/auth.dart';
import '../../state/settings.dart';
import '../auth_prompt.dart';
import 'settings_widgets.dart';

/// 设备上有没有能用的验证方式。每次进校园卡设置页现查：人可能刚去系统里设了锁屏密码。
final authAvailableProvider = FutureProvider.autoDispose<bool>(
  (ref) => ref.watch(authGateProvider).available(),
  name: 'authAvailable',
);

/// 校园卡：哪几处要先验证身份、验证一次管多久，出示校园码时调不调亮度。三处验证
/// 守的都是卡（卡面、校园码、扫码付款），所以与卡的其他设置放在一页。
///
/// 三处各一个开关，而不是一个总开关：出示卡面露的是姓名照片，付款码与扫码动的
/// 是钱，各人在意的不一样。**开、关都要先过一次验证**——否则拿到手机的人第一件
/// 事就是把它关掉（支付宝、招行都是这样）。开的这次验证同时证明了设备支持。
///
/// 设备没设锁屏密码时开关全灰，顶上一段说明，附一个去系统安全设置的入口。
class CardSettingsPage extends ConsumerWidget {
  const CardSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    // 还在查时当作可用：查完不可用再灰掉，免得一进来先闪一下灰。
    final available = ref.watch(authAvailableProvider).value ?? true;

    Future<void> toggle(AuthScope scope, bool on) async {
      final messenger = ScaffoldMessenger.of(context);
      try {
        final ok = await ref.read(authGateProvider).verify(
            on ? l10n.authReasonTurnOn : l10n.authReasonTurnOff);
        if (ok) await notifier.setGuarded(scope, on);
      } on AuthUnavailable catch (e) {
        messenger.showRucSnackBar(authFailure(l10n, e));
      }
    }

    SettingsSwitchTile guard(AuthScope scope, String title, [String? subtitle]) =>
        SettingsSwitchTile(
          title: title,
          subtitle: subtitle,
          value: settings.guarded.contains(scope),
          onChanged: available ? (on) => toggle(scope, on) : null,
        );

    SettingsChoiceTile grace(AuthGrace value, String title) => SettingsChoiceTile(
          title: title,
          selected: settings.grace == value,
          onTap: () => notifier.setGrace(value),
        );

    return Scaffold(
      body: RucPage(
        title: l10n.settingsCard,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          if (!available) const _NoLockBanner(),
          SettingsGroup(
            label: l10n.securityGuardLabel,
            footer: l10n.securityGuardFooter,
            children: [
              guard(AuthScope.cardFace, l10n.securityCardFace),
              guard(AuthScope.payCode, l10n.securityPayCode),
              guard(AuthScope.scan, l10n.securityScan, l10n.securityScanHint),
            ],
          ),
          // 一项都没开时，有效期管不着什么，不摆出来。
          RucExpand(
            open: settings.guarded.isNotEmpty,
            builder: (context) => SettingsGroup(
              label: l10n.securityGraceLabel,
              footer: l10n.securityGraceFooter,
              children: [
                grace(AuthGrace.always, l10n.securityGraceAlways),
                grace(AuthGrace.oneMinute, l10n.securityGraceMinutes(1)),
                grace(AuthGrace.fiveMinutes, l10n.securityGraceMinutes(5)),
              ],
            ),
          ),
          SettingsGroup(
            label: l10n.cardPayCode,
            footer: l10n.settingsBrightenPayCodeFooter,
            children: [
              SettingsSwitchTile(
                title: l10n.settingsBrightenPayCode,
                value: settings.brightenPayCode,
                onChanged: notifier.setBrightenPayCode,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 设备没设锁屏密码时顶上那一段。
///
/// 去系统里设好锁屏密码再回来，这一段要自己消失：回到前台时重新查一次。
class _NoLockBanner extends ConsumerStatefulWidget {
  const _NoLockBanner();

  @override
  ConsumerState<_NoLockBanner> createState() => _NoLockBannerState();
}

class _NoLockBannerState extends ConsumerState<_NoLockBanner> {
  static const _system = MethodChannel('rucgo/system');

  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
        onResume: () => ref.invalidate(authAvailableProvider));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return Container(
      margin: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0),
      padding: const EdgeInsets.all(Gap.l),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.lock_outline_rounded, color: c.textPrimary),
          const SizedBox(width: Gap.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.securityNoLockTitle, style: t.rowTitle),
                const SizedBox(height: Gap.xs),
                Text(l10n.securityNoLockBody,
                    style: t.rowMeta.copyWith(color: c.textSecondary)),
                const SizedBox(height: Gap.s),
                RucTextButton(
                  label: l10n.securityOpenSystemSettings,
                  onPressed: () =>
                      _system.invokeMethod<void>('openSecuritySettings'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
