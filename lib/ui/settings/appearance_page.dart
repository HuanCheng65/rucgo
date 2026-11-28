import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/settings.dart';
import 'settings_widgets.dart';

/// 外观：浅色、深色两张缩略图，下面一个「跟随系统」。
///
/// 照 iOS「显示与亮度」与微信「深色模式」：缩略图让人不用切过去就看得出两种
/// 样子；跟随系统开着时两张图只表示「现在是哪种」，点不了。点任一张图就关掉跟随
/// 系统、固定成那一种。
class AppearancePage extends ConsumerWidget {
  const AppearancePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final theme = ref.watch(settingsProvider).theme;
    final notifier = ref.read(settingsProvider.notifier);
    final following = theme == ThemeMode.system;
    final dark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            RucPageHeader(title: l10n.settingsAppearance),
            SettingsGroup(
              footer: l10n.settingsFollowSystemFooter,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, Gap.m),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _ThemeChoice(
                        label: l10n.settingsThemeLight,
                        colors: RucColors.light,
                        selected: !dark,
                        onTap: following
                            ? null
                            : () => notifier.setTheme(ThemeMode.light),
                      ),
                      const SizedBox(width: Gap.xl),
                      _ThemeChoice(
                        label: l10n.settingsThemeDark,
                        colors: RucColors.dark,
                        selected: dark,
                        onTap: following
                            ? null
                            : () => notifier.setTheme(ThemeMode.dark),
                      ),
                    ],
                  ),
                ),
                SettingsSwitchTile(
                  title: l10n.settingsFollowSystem,
                  value: following,
                  // 关掉跟随系统时固定成眼下正在用的那种，画面不跳。
                  onChanged: (on) => notifier.setTheme(on
                      ? ThemeMode.system
                      : (dark ? ThemeMode.dark : ThemeMode.light)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 一张缩略图：用那套配色画一个极简的「今天」页，下面一个单选圈。
class _ThemeChoice extends StatelessWidget {
  const _ThemeChoice({
    required this.label,
    required this.colors,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final RucColors colors;
  final bool selected;

  /// null 表示跟随系统开着，只显示、不能点。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget block(double height, Color color, {double? width}) => Container(
          height: height,
          width: width,
          margin: const EdgeInsets.only(bottom: 6),
          decoration: ShapeDecoration(
              color: color, shape: rucShape(Radii.mark + 2)),
        );

    return Semantics(
      button: onTap != null,
      selected: selected,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        child: Opacity(
          opacity: onTap == null ? 0.6 : 1,
          child: Column(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 96,
                height: 172,
                padding: const EdgeInsets.fromLTRB(9, 12, 9, 9),
                decoration: ShapeDecoration(
                  color: colors.background,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(Radii.control),
                    side: BorderSide(
                      color: selected ? c.textPrimary : c.border,
                      width: selected ? 2 : 1,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    block(9, colors.textPrimary, width: 40),
                    block(40, colors.cardSurface),
                    block(14, colors.surface),
                    block(26, colors.surface),
                    block(26, colors.surface),
                  ],
                ),
              ),
              const SizedBox(height: Gap.m),
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 22,
                color: selected ? c.textPrimary : c.textTertiary,
              ),
              const SizedBox(height: Gap.xs),
              Text(label, style: context.type.rowMeta),
            ],
          ),
        ),
      ),
    );
  }
}
