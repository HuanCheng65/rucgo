import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/calendar_sync.dart';
import '../../state/identity.dart';
import '../../state/reminders.dart';
import '../../state/settings.dart';
import '../../state/storage.dart';
import '../../update/update_provider.dart';
import '../app_restart.dart';
import 'about_page.dart';
import 'appearance_page.dart';
import 'calendar_sync_page.dart';
import 'card_settings_page.dart';
import 'debug_page.dart';
import 'language_page.dart';
import 'reminders_page.dart';
import 'security_page.dart';
import 'settings_widgets.dart';
import 'storage_page.dart';
import 'today_settings_page.dart';

/// 「设置」：App 怎么工作。从「我」页底部进来。
///
/// 这一层**只放类别**，每类一行、带图标、右侧给出当前取值；具体的设置项都在各
/// 类的二级页里，二级页不带图标。iOS 设置、微信「设置」、Android 设置都是这个
/// 分层：一级用来找，二级用来改。退出登录放在最底下，与微信、支付宝一致。
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final settings = ref.watch(settingsProvider);
    final usage = ref.watch(localDataUsageMeasureProvider).value;
    final version = ref.watch(appVersionProvider).value;
    final reminders =
        ref.watch(reminderChoicesProvider).count(ref.watch(shownReminderKindsProvider));
    final calendarOn = ref.watch(calendarSyncProvider.select((s) => s.on));

    void push(Widget page) => Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));

    return Scaffold(
      body: RucPage(
        title: l10n.settingsTitle,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(children: [
            SettingsCategoryRow(
              icon: Icons.lock_outline_rounded,
              title: l10n.settingsSecurity,
              value: settings.guarded.isEmpty
                  ? l10n.securityOff
                  : l10n.securityOnCount(settings.guarded.length),
              onTap: () => push(const SecurityPage()),
            ),
            SettingsCategoryRow(
              // 与底栏「今天」同一个图标。
              icon: Icons.today_outlined,
              title: l10n.settingsToday,
              onTap: () => push(const TodaySettingsPage()),
            ),
            SettingsCategoryRow(
              icon: Icons.notifications_none_rounded,
              title: l10n.reminderSettingsTitle,
              value: reminders == 0 ? l10n.reminderNoneOn : l10n.reminderOnCount(reminders),
              onTap: () => push(const RemindersPage()),
            ),
            SettingsCategoryRow(
              icon: Icons.event_outlined,
              title: l10n.calendarSettingsTitle,
              value: calendarOn ? l10n.calendarOn : l10n.calendarOff,
              onTap: () => push(const CalendarSyncPage()),
            ),
          ]),
          SettingsGroup(children: [
            SettingsCategoryRow(
              icon: Icons.contrast_rounded,
              title: l10n.settingsAppearance,
              value: themeLabel(l10n, settings.theme),
              onTap: () => push(const AppearancePage()),
            ),
            SettingsCategoryRow(
              icon: Icons.translate_rounded,
              title: l10n.settingsLanguage,
              value: localeLabel(l10n, settings.locale),
              onTap: () => push(const LanguagePage()),
            ),
            SettingsCategoryRow(
              icon: Icons.storage_rounded,
              title: l10n.settingsStorage,
              value: usage == null
                  ? null
                  : formatBytes(usage.values.fold(0, (a, b) => a + b)),
              onTap: () => push(const StoragePage()),
            ),
          ]),
          SettingsGroup(children: [
            SettingsCategoryRow(
              icon: Icons.credit_card_rounded,
              title: l10n.settingsCard,
              onTap: () => push(const CardSettingsPage()),
            ),
            SettingsCategoryRow(
              icon: Icons.bug_report_outlined,
              title: l10n.settingsDebug,
              onTap: () => push(const DebugPage()),
            ),
          ]),
          SettingsGroup(children: [
            SettingsCategoryRow(
              icon: Icons.info_outline_rounded,
              title: l10n.settingsAbout(l10n.appTitle),
              value: version?.version,
              dot: ref.watch(updateProvider.select((s) => s.newer != null)),
              onTap: () => push(const AboutPage()),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset, Gap.xxl, pageInset, 0),
            // 整行宽的白底按钮，与各组同宽。不用人大红：红色留给钱。
            child: RucButton(
              label: l10n.meSignOut,
              onPressed: () => _signOut(context, ref),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _signOut(BuildContext context, WidgetRef ref) async {
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      title: l10n.meSignOutTitle,
      body: l10n.meSignOutBody,
      confirm: l10n.meSignOut,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    await ref.read(identitySwitchProvider).signOut();
    if (context.mounted) AppRestart.restart(context);
  }
}

/// 深色模式的显示名。
String themeLabel(L10n l10n, ThemeMode theme) => switch (theme) {
      ThemeMode.system => l10n.settingsFollowSystem,
      ThemeMode.light => l10n.settingsThemeLight,
      ThemeMode.dark => l10n.settingsThemeDark,
    };

/// 语言的显示名。语言名本身用它自己的写法（「English」不译成「英语」），这是各
/// 系统语言列表的通例：不认识当前界面语言的人也找得到自己的语言。
String localeLabel(L10n l10n, Locale? locale) => switch (locale?.languageCode) {
      null => l10n.settingsFollowSystem,
      'zh' => '简体中文',
      'en' => 'English',
      final other => throw StateError('不支持的语言 $other'),
    };
