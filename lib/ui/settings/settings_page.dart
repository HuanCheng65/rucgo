import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../miniapp/manage/apps_page.dart';
import '../../miniapp/user_apps.dart';
import '../../plugins/switches.dart';
import '../../state/assistant.dart';
import '../../state/calendar_sync.dart';
import '../../state/mail.dart';
import '../../state/mailbox.dart';
import '../../state/reminders.dart';
import '../../state/settings.dart';
import '../../state/storage.dart';
import '../../state/shell_tabs.dart';
import '../../update/update_provider.dart';
import '../assistant/assistant_model_page.dart' show ModelSettingsPage;
import '../assistant/assistant_settings_page.dart';
import '../assistant/remi.dart';
import '../mail/mail_prefs_page.dart';
import 'about_page.dart';
import 'account_page.dart';
import 'appearance_page.dart';
import 'calendar_sync_page.dart';
import 'card_settings_page.dart';
import 'home_widgets_sheet.dart';
import 'language_page.dart';
import 'location_page.dart';
import 'reminders_page.dart';
import 'settings_search.dart';
import 'settings_widgets.dart';
import 'storage_page.dart';
import 'tab_bar_page.dart';
import 'today_settings_page.dart';

/// 「设置」：账号与 App 怎么工作。从「今天」页右上角的头像进来。
///
/// 大标题下是搜索框，然后一张账号卡（换身份、登录状态、退出登录都在账号页里）。
/// 再往下**只放类别**，每类一行、带彩色方底的图标、右侧给出当前取值；具体的设置
/// 项都在各类的二级页里，二级页不带图标。iOS 设置、Android 设置都是这个分层：一
/// 级用来找，二级用来改。在搜索框里输入时，分组收起，直接列出各二级页里对得上的
/// 设置项。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const SettingsPage()));

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _query = TextEditingController();

  @override
  void initState() {
    super.initState();
    _query.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final query = _query.text.trim();
    return Scaffold(
      body: RucPage(
        title: l10n.settingsTitle,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset, Gap.xs, pageInset, 0),
            child: RucSearchField(
              controller: _query,
              hint: l10n.settingsSearchHint,
              onSubmitted: (_) {},
              onPage: true,
            ),
          ),
          if (query.isEmpty) const _Categories() else _Results(query: query),
        ],
      ),
    );
  }
}

/// 搜索的结果：一项一行，标题下面写它在哪一页。
class _Results extends ConsumerWidget {
  const _Results({required this.query});

  final String query;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final hits = [for (final e in settingsIndex(l10n, ref.watch)) if (e.matches(query)) e];
    if (hits.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: Gap.xxl),
        child: RucMessage(text: l10n.settingsSearchEmpty),
      );
    }
    return SettingsGroup(children: [
      for (final e in hits)
        SettingsTile(
          title: e.title,
          subtitle: e.path.isEmpty ? null : e.path.join(' › '),
          onTap: () => e.go(context),
        ),
    ]);
  }
}

class _Categories extends ConsumerWidget {
  const _Categories();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final hues = c.settings;
    final tabs = ref.watch(shellTabsProvider);
    final settings = ref.watch(settingsProvider);
    final usage = ref.watch(localDataUsageMeasureProvider).value;
    final version = ref.watch(appVersionProvider).value;
    final mailboxes = ref.watch(mailAccountsProvider).value ?? const <MailAccount>[];
    final mailPrefs = ref.watch(mailPrefsProvider);
    final reminders =
        ref.watch(reminderChoicesProvider).count(ref.watch(shownReminderKindsProvider)) +
            mailboxes.where(mailPrefs.notifies).length;
    final allowed = ref.watch(notificationsAllowedProvider).value ?? true;
    final calendarOn = ref.watch(calendarSyncProvider.select((s) => s.on));
    final assistant = ref.watch(assistantConfigProvider).value;

    void push(Widget page) => Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    Widget icon(Color color, IconData icon) => SettingsCategoryIcon(color: color, icon: icon);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AccountCard(),
        SettingsGroup(children: [
          SettingsCategoryRow(
            icon: icon(hues.reminders, Icons.notifications_rounded),
            title: l10n.reminderSettingsTitle,
            // 系统没给通知权限时，开着几项都不会响。
            value: !allowed || reminders == 0 ? l10n.reminderNoneOn : l10n.reminderOnCount(reminders),
            onTap: () => push(const RemindersPage()),
          ),
          SettingsCategoryRow(
            icon: icon(hues.calendar, Icons.event_rounded),
            title: l10n.calendarSettingsTitle,
            value: calendarOn ? l10n.calendarOn : l10n.calendarOff,
            onTap: () => push(const CalendarSyncPage()),
          ),
          SettingsCategoryRow(
            icon: icon(hues.widgets, Icons.widgets_rounded),
            title: l10n.settingsWidgets,
            onTap: () => showHomeWidgetsSheet(context),
          ),
        ]),
        SettingsGroup(children: [
          SettingsCategoryRow(
            // 与底栏「今天」同一个图标。
            icon: icon(hues.today, Icons.today_rounded),
            title: l10n.settingsToday,
            onTap: () => push(const TodaySettingsPage()),
          ),
          SettingsCategoryRow(
            icon: icon(hues.widgets, Icons.space_dashboard_rounded),
            title: l10n.settingsTabBar,
            value: tabs.isEmpty
                ? l10n.settingsTabBarNone
                : [for (final id in tabs) shellTabChoice(id)?.label ?? id].join('、'),
            onTap: () => push(const TabBarSettingsPage()),
          ),
          SettingsCategoryRow(
            icon: icon(hues.card, Icons.credit_card_rounded),
            title: l10n.settingsCard,
            value: settings.guarded.isEmpty ? null : l10n.cardGuardCount(settings.guarded.length),
            onTap: () => push(const CardSettingsPage()),
          ),
          SettingsCategoryRow(
            icon: icon(hues.mail, Icons.mail_rounded),
            title: l10n.mailGroup,
            value: mailboxes.any((a) => a.expired)
                ? l10n.mailExpired
                : mailboxes.isEmpty
                ? null
                : l10n.mailAccounts(mailboxes.length),
            valueColor: mailboxes.any((a) => a.expired) ? c.warning : null,
            onTap: () => push(const MailPrefsPage()),
          ),
          SettingsCategoryRow(
            icon: icon(hues.location, Icons.near_me_rounded),
            title: l10n.locationTitle,
            onTap: () => push(const LocationPage()),
          ),
        ]),
        SettingsGroup(children: [
          SettingsCategoryRow(
            // 助手的形象本身就是它的图标：深色方底上反色画。
            icon: SettingsCategoryIcon(
              color: c.textPrimary,
              child: Remi(size: 24, face: c.surface, eyes: c.textPrimary),
            ),
            title: l10n.assistantName,
            onTap: () => AssistantSettingsPage.open(context),
          ),
          ListenableBuilder(
            listenable: Listenable.merge([UserApps.changes, PluginSwitches.changes]),
            builder: (context, _) {
              final failed = allMiniApps.where((a) => PluginSwitches.failed(a.caller)).length;
              return SettingsCategoryRow(
                icon: icon(hues.miniApps, Icons.extension_rounded),
                title: l10n.settingsMiniApps,
                value: failed > 0
                    ? l10n.settingsMiniAppsFailed(failed)
                    : allMiniApps.isEmpty
                    ? null
                    : l10n.settingsMiniAppsCount(allMiniApps.length),
                valueColor: failed > 0 ? c.warning : null,
                onTap: () => push(const MiniAppsPage()),
              );
            },
          ),
          SettingsCategoryRow(
            icon: icon(hues.model, Icons.memory_rounded),
            title: l10n.assistantSettingsModel,
            value: assistant == null ? null : assistantModelSummary(l10n, assistant),
            onTap: () => ModelSettingsPage.open(context),
          ),
        ]),
        SettingsGroup(children: [
          SettingsCategoryRow(
            icon: icon(hues.appearance, Icons.contrast_rounded),
            title: l10n.settingsAppearance,
            value: themeLabel(l10n, settings.theme),
            onTap: () => push(const AppearancePage()),
          ),
          SettingsCategoryRow(
            icon: icon(hues.language, Icons.translate_rounded),
            title: l10n.settingsLanguage,
            value: localeLabel(l10n, settings.locale),
            onTap: () => push(const LanguagePage()),
          ),
          SettingsCategoryRow(
            icon: icon(hues.storage, Icons.storage_rounded),
            title: l10n.settingsStorage,
            value: usage == null
                ? null
                : formatBytes(usage.values.fold(0, (a, b) => a + b)),
            onTap: () => push(const StoragePage()),
          ),
        ]),
        SettingsGroup(children: [
          SettingsCategoryRow(
            icon: icon(hues.about, Icons.info_rounded),
            title: l10n.settingsAbout(l10n.appTitle),
            value: version?.version,
            dot: ref.watch(updateProvider.select((s) => s.newer != null)),
            onTap: () => push(const AboutPage()),
          ),
        ]),
      ],
    );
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
