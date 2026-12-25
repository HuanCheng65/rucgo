/// 准时的任务缺系统授权时的提示：任务卡与对话里的一行（[BackgroundNotice]）、自动任务页顶上的一条
/// （[BackgroundBanner]）。不缺时都不占地方。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../background/exact_alarm.dart';
import '../design/components.dart';
import '../design/motion_kit.dart';
import '../design/sheet.dart';
import '../design/tokens.dart';
import '../l10n/l10n.dart';
import '../state/background_access.dart';
import 'settings/settings_widgets.dart';

class BackgroundNotice extends ConsumerWidget {
  const BackgroundNotice({super.key, required this.padding, this.framed = false});

  final EdgeInsets padding;

  /// 单独放在页面上，用卡片的底色；为假时放在卡片里面。
  final bool framed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return _WhileNeeded(
      builder: (context, need) {
        final l10n = L10n.of(context);
        final c = context.colors;
        return Padding(
          padding: padding,
          child: Container(
            padding: const EdgeInsetsDirectional.fromSTEB(Gap.l, Gap.m, Gap.m, Gap.m),
            decoration: ShapeDecoration(
              color: framed ? c.surface : c.background,
              shape: rucShape(framed ? Radii.card : Radii.control),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    need == BackgroundNeed.alarms ? l10n.alarmBlocked : l10n.backgroundBlocked,
                    style: context.type.rowMeta.copyWith(color: c.textPrimary),
                  ),
                ),
                const SizedBox(width: Gap.m),
                SizedBox(
                  height: 44,
                  child: RucButton(
                    label: l10n.backgroundAllow,
                    primary: true,
                    hug: true,
                    onPressed: () => unawaited(allowBackground(context, ref)),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class BackgroundBanner extends ConsumerWidget {
  const BackgroundBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return _WhileNeeded(
      builder: (context, need) {
        final l10n = L10n.of(context);
        final alarms = need == BackgroundNeed.alarms;
        return SettingsBanner(
          icon: Icons.schedule_rounded,
          title: alarms ? l10n.alarmBannerTitle : l10n.backgroundBannerTitle,
          body: alarms ? l10n.alarmBannerBody : l10n.backgroundBannerBody,
          actionLabel: alarms ? l10n.alarmBannerAction : l10n.backgroundBannerAction,
          onAction: () => unawaited(allowBackground(context, ref)),
        );
      },
    );
  }
}

/// 缺授权时展开，不缺了收起。收起的途中照旧写着刚才缺的那一样。
class _WhileNeeded extends ConsumerStatefulWidget {
  const _WhileNeeded({required this.builder});

  final Widget Function(BuildContext context, BackgroundNeed need) builder;

  @override
  ConsumerState<_WhileNeeded> createState() => _WhileNeededState();
}

class _WhileNeededState extends ConsumerState<_WhileNeeded> {
  BackgroundNeed? _last;

  @override
  Widget build(BuildContext context) {
    final need = ref.watch(backgroundNeedProvider);
    _last = need ?? _last;
    return RucExpand(open: need != null, builder: (context) => widget.builder(context, _last!));
  }
}

/// 请用户允许缺的那一样，回来以后按这台手机的情况接着提示开启自启动。
Future<void> allowBackground(BuildContext context, WidgetRef ref) async {
  final need = ref.read(backgroundNeedProvider);
  if (need == null) return;
  final alarm = ref.read(exactAlarmProvider);
  if (need == BackgroundNeed.alarms) return alarm.openAlarmSettings();

  final l10n = L10n.of(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.of(context);
  // 提示收起后这个组件可能已经不在，状态由订阅留住。
  final access = ref.listenManual(backgroundAccessProvider, (_, _) {});
  final notifier = ref.read(backgroundAccessProvider.notifier);
  final visited = ref.read(powerVisitedProvider.notifier);
  try {
    final xiaomi = access.read().requireValue.isXiaomi;
    if (xiaomi &&
        !await _explain(navigator.context, title: l10n.xiaomiPowerTitle, body: l10n.xiaomiPowerBody, action: l10n.autostartOpen)) {
      return;
    }
    final back = _backInApp();
    await alarm.requestUnrestricted();
    await back;
    if (xiaomi) await visited.mark();
    final now = await notifier.refresh();
    if (!now.unrestricted && !xiaomi) return;
    if (await notifier.takeAutostartHint(now) && navigator.mounted) {
      final open = await _explain(
        navigator.context,
        title: l10n.autostartTitle,
        body: l10n.autostartBody,
        action: l10n.autostartOpen,
      );
      if (open) return await alarm.openAppSettings();
    }
    if (now.unrestricted && messenger.mounted) messenger.showRucSnackBar(l10n.backgroundAllowed);
  } finally {
    access.close();
  }
}

/// 离开 App 又回来。
Future<void> _backInApp() async {
  final back = Completer<void>();
  final lifecycle = AppLifecycleListener(onResume: () {
    if (!back.isCompleted) back.complete();
  });
  await back.future;
  lifecycle.dispose();
}

/// 去系统设置前说清楚要改哪一项。用户点了前往为真。
Future<bool> _explain(BuildContext context, {required String title, required String body, required String action}) async =>
    await showRucSheet<bool>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: title,
        action: RucButton(label: action, primary: true, onPressed: () => Navigator.of(sheet).pop(true)),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.l),
            child: Text(body, style: sheet.type.body),
          ),
        ],
      ),
    ) ??
    false;
