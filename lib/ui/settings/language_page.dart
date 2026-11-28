import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/settings.dart';
import 'settings_page.dart';
import 'settings_widgets.dart';

/// 语言：跟随系统、简体中文、English，选中的打勾，选了立即生效。
///
/// 每种语言用它自己的写法作名称，下面一行附上它在当前界面语言里的叫法（如
/// 「English／英语」），与 iOS、微信的语言列表一致。
class LanguagePage extends ConsumerWidget {
  const LanguagePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final chosen = ref.watch(settingsProvider).locale?.languageCode;
    final notifier = ref.read(settingsProvider.notifier);
    // 跟随系统时，下面一行写出系统眼下落到了哪种语言。
    final current = Localizations.localeOf(context);

    String? translated(String native, String inCurrent) =>
        native == inCurrent ? null : inCurrent;

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: Gap.xxl),
          children: [
            RucPageHeader(title: l10n.settingsLanguage),
            SettingsGroup(
              footer: l10n.settingsLanguageFooter,
              children: [
                SettingsChoiceTile(
                  title: l10n.settingsFollowSystem,
                  subtitle: chosen == null ? localeLabel(l10n, current) : null,
                  selected: chosen == null,
                  onTap: () => notifier.setLocale(null),
                ),
                SettingsChoiceTile(
                  title: '简体中文',
                  subtitle: translated('简体中文', l10n.languageChinese),
                  selected: chosen == 'zh',
                  onTap: () => notifier.setLocale(const Locale('zh')),
                ),
                SettingsChoiceTile(
                  title: 'English',
                  subtitle: translated('English', l10n.languageEnglish),
                  selected: chosen == 'en',
                  onTap: () => notifier.setLocale(const Locale('en')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
