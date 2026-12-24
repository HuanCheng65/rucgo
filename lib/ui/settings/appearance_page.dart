import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/settings.dart';
import 'settings_entries.dart';
import 'settings_widgets.dart';

/// 外观：跟随系统、浅色、深色，选中的打勾，选了立即生效。
class AppearancePage extends ConsumerWidget {
  const AppearancePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final theme = ref.watch(settingsProvider).theme;
    final notifier = ref.read(settingsProvider.notifier);

    return Scaffold(
      body: RucPage(
        title: l10n.settingsAppearance,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(
            first: true,
            footer: l10n.settingsFollowSystemFooter,
            children: [
              for (final mode in ThemeMode.values)
                SettingsChoiceTile(
                  title: themeLabel(l10n, mode),
                  selected: theme == mode,
                  onTap: () => notifier.setTheme(mode),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
