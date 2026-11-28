import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/settings.dart';
import 'settings_widgets.dart';

/// 校园卡相关的设置。
class CardSettingsPage extends ConsumerWidget {
  const CardSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final settings = ref.watch(settingsProvider);
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            RucPageHeader(title: l10n.settingsCard),
            SettingsGroup(
              footer: l10n.settingsBrightenPayCodeFooter,
              children: [
                SettingsSwitchTile(
                  title: l10n.settingsBrightenPayCode,
                  value: settings.brightenPayCode,
                  onChanged: ref.read(settingsProvider.notifier).setBrightenPayCode,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
