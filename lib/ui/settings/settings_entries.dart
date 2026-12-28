/// 设置首页的各类，一类一个插件：一行入口、右边写的取值、点开的页、设置搜索里能搜到的各行。
///
/// 首页（settings_page.dart）只照名单画，搜索也只照名单找；新加一类设置在 [builtinSettings] 里加一项，插件要加
/// 自己的一类就往 [settingsCategories] 里登记。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/llm_client.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../miniapp/manage/apps_page.dart';
import '../../miniapp/manage/places.dart' show appChangesProvider;
import '../../miniapp/user_apps.dart';
import '../../plugins/builtin/item_plugin.dart';
import '../../plugins/kernel.dart';
import '../../plugins/reminder_services.dart' show reminderPluginPrefix;
import '../../plugins/switches.dart';
import '../../reminders/reminder_plan.dart';
import '../../state/assistant.dart';
import '../../state/calendar_sync.dart';
import '../../state/chat_history.dart' show chatListProvider;
import '../../state/developer_mode.dart';
import '../../state/mail.dart';
import '../../state/mailbox.dart';
import '../../state/places.dart';
import '../../state/plugins.dart';
import '../../state/python.dart';
import '../../state/reminders.dart';
import '../../state/settings.dart';
import '../../state/shell_tabs.dart';
import '../../state/storage.dart' show localDataUsageMeasureProvider;
import '../../state/today_settings.dart';
import '../../state/voice.dart';
import '../../systems/canteen/canteen.dart';
import '../../update/update_provider.dart';
import '../../voice/speech_client.dart';
import '../assistant/amap_settings_page.dart';
import '../assistant/assistant_model_page.dart';
import '../assistant/assistant_settings_page.dart';
import '../assistant/assistant_voice_page.dart';
import '../assistant/external_tools_page.dart';
import '../assistant/web_settings_page.dart';
import '../assistant/remi.dart';
import '../assistant/remi_mail_page.dart';
import '../assistant/usage_page.dart';
import '../mail/mail_account_page.dart';
import '../mail/mail_labels.dart' show mailAccountName;
import '../mail/mail_prefs_page.dart';
import 'about_page.dart';
import 'account_page.dart';
import 'appearance_page.dart';
import 'calendar_sync_page.dart';
import 'card_settings_page.dart';
import 'debug_page.dart';
import 'home_widgets_sheet.dart';
import 'language_page.dart';
import 'location_page.dart';
import 'plugin_settings.dart';
import 'reminders_page.dart';
import 'settings_widgets.dart';
import 'storage_page.dart';
import 'tab_bar_page.dart';
import 'today_settings_page.dart';

/// 设置搜索的一条：一项设置的名字、它在哪一页（「今天 › 显示内容」），以及怎么去。
class SettingsEntry {
  const SettingsEntry(this.title, this.path, {this.page, this.open});

  /// 那一行的标题，也是到了那一页以后找它用的名字（见 [SettingsFocus]）。
  final String title;

  /// 从设置首页往下的页名，不含「设置」。
  final List<String> path;

  /// 它所在的那一页。
  final Widget Function()? page;

  /// 不是一页的（小组件面板）怎么打开。
  final void Function(BuildContext context)? open;

  bool matches(String query) {
    final q = query.toLowerCase();
    return title.toLowerCase().contains(q) ||
        path.any((p) => p.toLowerCase().contains(q));
  }

  /// 推入那一页，并指出这一行。
  void go(BuildContext context) {
    if (open case final open?) return open(context);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsFocus(target: title, child: page!()),
      ),
    );
  }
}

/// 设置首页的一类。
class SettingsCategory {
  const SettingsCategory({
    required this.id,
    required this.section,
    required this.title,
    required this.icon,
    required this.open,
    this.value,
    this.warns,
    this.dot,
    this.rows,
  });

  final String id;

  /// 首页上的第几组。
  final int section;
  final String Function(L10n l10n) title;
  final Widget Function(BuildContext context) icon;
  final void Function(BuildContext context) open;

  /// 右边写的当前取值。
  final String? Function(L10n l10n, Watch watch)? value;

  /// 取值是要留意的事（邮箱掉线、应用出错），换成提醒的颜色。
  final bool Function(Watch watch)? warns;

  /// 有新的（新版本）：标一个点。
  final bool Function(Watch watch)? dot;

  /// 它那些页此刻显示的每一行，设置搜索用。
  ///
  /// 一行只在它的页面此刻会显示它时才收进来（有效期在一项验证都没开时不显示），跳过去才找得到它。改了某一页的
  /// 行，要在这里一起改；`settings_search_test` 会逐条打开核对。
  final List<SettingsEntry> Function(L10n l10n, Watch watch)? rows;
}

String _categoryId(SettingsCategory category) => category.id;

const settingsCategories = ListMethod<void, SettingsCategory>(
  'app.settings@1',
  id: _categoryId,
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

List<Plugin> settingsPlugins() => itemPlugins('settings.', settingsCategories, builtinSettings);

final settingsCategoriesProvider = Provider<List<SettingsCategory>>((ref) {
  ref.watch(serviceRevisionProvider(settingsCategories));
  return ref.watch(pluginKernelProvider).get(settingsCategories, null);
}, name: 'settingsCategories');

/// 设置搜索能搜到的全部设置项：各二级页里的每一行。
///
/// [watch] 在界面里是 `ref.watch`，取到的设置变了，结果跟着重算。
List<SettingsEntry> settingsIndex(L10n l10n, Watch watch) => [
  ..._page([l10n.settingsAccount], AccountPage.new, [l10n.meIdentities, l10n.meSignOut]),
  for (final c in watch(settingsCategoriesProvider)) ...?c.rows?.call(l10n, watch),
];

List<SettingsEntry> _page(List<String> path, Widget Function() build, List<String> titles) => [
  for (final t in titles) SettingsEntry(t, path, page: build),
];

void Function(BuildContext) _push(Widget Function() page) =>
    (context) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page()));

Widget Function(BuildContext) _icon(Color Function(RucColors c) color, IconData icon) =>
    (context) => SettingsCategoryIcon(color: color(context.colors), icon: icon);

List<MailAccount> _mailboxes(Watch watch) => watch(mailAccountsProvider).value ?? const [];

int _failedApps() => allMiniApps.where((a) => PluginSwitches.failed(a.caller)).length;

final builtinSettings = [
  SettingsCategory(
    id: 'reminders',
    section: 0,
    icon: _icon((c) => c.settings.reminders, Icons.notifications_rounded),
    title: (l10n) => l10n.reminderSettingsTitle,
    // 系统没给通知权限时，开着几项都不会响。
    value: (l10n, watch) {
      final prefs = watch(mailPrefsProvider);
      final replaced = watch(replacementsProvider);
      final on =
          watch(reminderChoicesProvider).count([
            for (final k in watch(shownReminderKindsProvider))
              if (!replaced.containsKey('$reminderPluginPrefix${k.name}')) k,
          ]) +
          _mailboxes(watch).where(prefs.notifies).length;
      final allowed = watch(notificationsAllowedProvider).value ?? true;
      return !allowed || on == 0 ? l10n.reminderNoneOn : l10n.reminderOnCount(on);
    },
    open: _push(RemindersPage.new),
    rows: (l10n, watch) {
      final shown = watch(shownReminderKindsProvider);
      return _page([l10n.reminderSettingsTitle], RemindersPage.new, [
        l10n.reminderQuietInClass,
        l10n.reminderClasses,
        l10n.reminderExams,
        l10n.reminderReservations,
        l10n.reminderActivities,
        l10n.reminderLibrary,
        l10n.reminderEvents,
        l10n.reminderTodos,
        l10n.reminderBalance,
        l10n.reminderPower,
        if (shown.contains(ReminderKind.grades)) l10n.reminderGrades,
        if (shown.contains(ReminderKind.homework)) ...[l10n.reminderHomework, l10n.reminderCourseware],
        l10n.reminderApplications,
        if (shown.contains(ReminderKind.remi)) l10n.assistantName,
        l10n.reminderTasks,
        for (final a in _mailboxes(watch)) mailAccountName(l10n, a),
      ]);
    },
  ),
  SettingsCategory(
    id: 'calendar',
    section: 0,
    icon: _icon((c) => c.settings.calendar, Icons.event_rounded),
    title: (l10n) => l10n.calendarSettingsTitle,
    value: (l10n, watch) => watch(calendarSyncProvider.select((s) => s.on)) ? l10n.calendarOn : l10n.calendarOff,
    open: _push(CalendarSyncPage.new),
    rows: (l10n, watch) => _page([l10n.calendarSettingsTitle], CalendarSyncPage.new, [
      l10n.calendarSyncSwitch,
      if (watch(calendarSyncProvider.select((s) => s.on))) ...[
        l10n.calendarScopeCourses,
        l10n.calendarScopeExams,
        l10n.calendarScopePersonal,
        l10n.calendarLastSync,
      ],
    ]),
  ),
  SettingsCategory(
    id: 'widgets',
    section: 0,
    icon: _icon((c) => c.settings.widgets, Icons.widgets_rounded),
    title: (l10n) => l10n.settingsWidgets,
    open: showHomeWidgetsSheet,
    rows: (l10n, _) => [SettingsEntry(l10n.settingsWidgets, const [], open: showHomeWidgetsSheet)],
  ),
  SettingsCategory(
    id: 'today',
    section: 1,
    // 与底栏「今天」同一个图标。
    icon: _icon((c) => c.settings.today, Icons.today_rounded),
    title: (l10n) => l10n.settingsToday,
    open: _push(TodaySettingsPage.new),
    rows: (l10n, watch) {
      final today = [l10n.settingsToday];
      final nowOn = watch(todaySettingsProvider.select((s) => s.nowOn));
      return [
        ..._page(today, TodaySettingsPage.new, [
          l10n.todaySetNow,
          if (nowOn) l10n.todaySetNowContent,
          l10n.todaySetSuggestContent,
          l10n.todaySetCampus,
          l10n.todaySetShowScores,
          l10n.todaySetHabit,
          l10n.todaySetClearUsage,
        ]),
        if (nowOn) ..._page([...today, l10n.todaySetNowContent], NowKindsPage.new, [
          for (final k in NowKind.values) nowKindName(l10n, k),
        ]),
        ..._page([...today, l10n.todaySetSuggestContent], SuggestionLevelsPage.new, [
          for (final k in SuggestionKind.values) suggestionKindName(l10n, k),
        ]),
        ..._page([...today, l10n.todaySetCampus], CampusPage.new, [for (final c in Campus.values) campusName(l10n, c)]),
      ];
    },
  ),
  SettingsCategory(
    id: 'tabs',
    section: 1,
    icon: _icon((c) => c.settings.widgets, Icons.space_dashboard_rounded),
    title: (l10n) => l10n.settingsTabBar,
    value: (l10n, watch) {
      final tabs = watch(shellTabsProvider);
      final choices = watch(shellTabChoicesProvider);
      return tabs.isEmpty ? l10n.settingsTabBarNone : [for (final id in tabs) choices.named(id)?.label ?? id].join('、');
    },
    open: _push(TabBarSettingsPage.new),
  ),
  SettingsCategory(
    id: 'card',
    section: 1,
    icon: _icon((c) => c.settings.card, Icons.credit_card_rounded),
    title: (l10n) => l10n.settingsCard,
    value: (l10n, watch) => switch (watch(settingsProvider).guarded.length) {
      0 => null,
      final n => l10n.cardGuardCount(n),
    },
    open: _push(CardSettingsPage.new),
    rows: (l10n, watch) => _page([l10n.settingsCard], CardSettingsPage.new, [
      l10n.securityCardFace,
      l10n.securityPayCode,
      l10n.securityScan,
      if (watch(settingsProvider).guarded.isNotEmpty) ...[
        l10n.securityGraceAlways,
        l10n.securityGraceMinutes(1),
        l10n.securityGraceMinutes(5),
      ],
      l10n.settingsBrightenPayCode,
    ]),
  ),
  SettingsCategory(
    id: 'mail',
    section: 1,
    icon: _icon((c) => c.settings.mail, Icons.mail_rounded),
    title: (l10n) => l10n.mailGroup,
    value: (l10n, watch) {
      final mailboxes = _mailboxes(watch);
      if (mailboxes.any((a) => a.expired)) return l10n.mailExpired;
      return mailboxes.isEmpty ? null : l10n.mailAccounts(mailboxes.length);
    },
    warns: (watch) => _mailboxes(watch).any((a) => a.expired),
    open: _push(MailPrefsPage.new),
    rows: (l10n, watch) {
      final mailboxes = _mailboxes(watch);
      return [
        ..._page([l10n.mailGroup], MailPrefsPage.new, [
          l10n.mailAdd,
          if (mailboxes.isNotEmpty) ...[
            if (mailboxes.length > 1) l10n.mailDefaultSender,
            l10n.mailListTasks,
            l10n.mailFold,
            l10n.mailShowWaiting,
          ],
        ]),
        for (final account in mailboxes)
          ..._page([l10n.mailGroup, mailAccountName(l10n, account)], () => MailAccountPage(id: account.id), [
            l10n.mailNameLabel,
            l10n.mailUpdateCode,
            l10n.mailRemove,
          ]),
      ];
    },
  ),
  SettingsCategory(
    id: 'location',
    section: 1,
    icon: _icon((c) => c.settings.location, Icons.near_me_rounded),
    title: (l10n) => l10n.locationTitle,
    open: _push(LocationPage.new),
    rows: (l10n, watch) => [
      ..._page([l10n.locationTitle], LocationPage.new, [
        l10n.locationPermission,
        l10n.savedPlaceAdd,
        l10n.amapTitle,
        l10n.locationRank,
        l10n.locationWalkInNow,
      ]),
      ..._page([l10n.locationTitle, l10n.amapTitle], () => AmapSettingsPage(initial: watch(amapKeyProvider).value), [
        l10n.amapKeyLabel,
        l10n.amapOpenConsole,
      ]),
    ],
  ),
  SettingsCategory(
    id: 'remi',
    section: 2,
    // 助手的形象本身就是它的图标：深色方底上反色画。
    icon: (context) {
      final c = context.colors;
      return SettingsCategoryIcon(color: c.textPrimary, child: Remi(size: 24, face: c.surface, eyes: c.textPrimary));
    },
    title: (l10n) => l10n.assistantName,
    open: AssistantSettingsPage.open,
    // 这几页要等设置读出来才进得去。
    rows: (l10n, watch) {
      final remi = [l10n.assistantName];
      final optional = [
        for (final o in watch(enabledOptionalProvider))
          if (o.settings case final s?) ..._page([...remi, s.title(l10n)], s.page, s.rows(l10n)),
      ];
      if (watch(assistantConfigProvider).value == null || watch(voiceConfigProvider).value == null) return optional;
      final mailboxes = _mailboxes(watch);
      final authPages = watch(remiAuthorizationPagesProvider);
      return [
        ...optional,
        ..._page(remi, AssistantSettingsPage.new, [
          for (final o in watch(optionalPluginsProvider)) ?o.settings?.title(l10n),
          l10n.assistantSettingsThinking,
          l10n.assistantMemoryUse,
          l10n.assistantMemoryListTitle,
          l10n.chatSettingsSave,
          l10n.chatSettingsKeep,
          l10n.tasksBudget,
          if (mailboxes.isNotEmpty) l10n.remiMail,
          l10n.webTitle,
          l10n.externalToolsGroup,
          if (watch(pythonSupportedProvider).value ?? false) l10n.pythonTitle,
          for (final p in authPages) p.title(l10n),
        ]),
        ..._page([...remi, l10n.webTitle], WebSettingsPage.new, [
          l10n.webAllow,
          l10n.webWay,
          l10n.webEngines,
          l10n.webPapers,
          l10n.webOpenAlexKey,
        ]),
        ..._page([...remi, l10n.externalToolsGroup], ExternalToolsPage.new, [l10n.mcpAdd]),
        if (mailboxes.isNotEmpty)
          ..._page([...remi, l10n.remiMail], RemiMailPage.new, [
            if (mailboxes.where((a) => a.remi).length == 1) ...[l10n.mailFolders, l10n.mailRange, l10n.mailBlocked],
          ]),
        ..._page([...remi, l10n.assistantSettingsThinking], ThinkingPage.new, [
          for (final e in ThinkingEffort.values) thinkingName(l10n, e),
        ]),
        for (final p in authPages) ..._page([...remi, p.title(l10n)], p.page, p.rows(l10n, watch)),
      ];
    },
  ),
  SettingsCategory(
    id: 'miniApps',
    section: 2,
    icon: _icon((c) => c.settings.miniApps, Icons.extension_rounded),
    title: (l10n) => l10n.settingsMiniApps,
    value: (l10n, _) => switch (_failedApps()) {
      0 => allMiniApps.isEmpty ? null : l10n.settingsMiniAppsCount(allMiniApps.length),
      final failed => l10n.settingsMiniAppsFailed(failed),
    },
    warns: (_) => _failedApps() > 0,
    open: _push(MiniAppsPage.new),
    rows: (l10n, watch) => _page([l10n.settingsMiniApps], MiniAppsPage.new, [
      '权限管理',
      '使用记录',
      if (watch(appChangesProvider).isNotEmpty) '应用的改动',
    ]),
  ),
  SettingsCategory(
    id: 'model',
    section: 2,
    icon: _icon((c) => c.settings.model, Icons.memory_rounded),
    title: (l10n) => l10n.assistantSettingsModel,
    value: (l10n, watch) => switch (watch(assistantConfigProvider).value) {
      null => null,
      // 没填 Key 时用不了，不能写着一个模型名。
      final config when !config.llm.complete => l10n.assistantModelNotSet,
      final config => assistantModelSummary(l10n, config),
    },
    open: ModelSettingsPage.open,
    rows: (l10n, watch) {
      final chat = watch(assistantConfigProvider).value;
      final voice = watch(voiceConfigProvider).value;
      if (chat == null || voice == null) return const [];
      return [
        ..._page([l10n.assistantSettingsModel], ModelSettingsPage.new, [
          l10n.usageTitle,
          l10n.assistantSettingsProvider,
          l10n.assistantSettingsBaseUrl,
          l10n.assistantSettingsApiKey,
          l10n.assistantSettingsModel,
          l10n.assistantSettingsImageInput,
          l10n.voiceSettingsService,
        ]),
        ..._page([l10n.assistantSettingsModel, l10n.usageTitle], UsagePage.new, [l10n.usageCap]),
        ..._page([l10n.assistantSettingsModel, l10n.voiceSettingsGroup], () => AssistantVoicePage(initial: voice), [
          for (final v in VoiceService.values) voiceServiceName(l10n, v),
          if (voice.service != VoiceService.same) ...[l10n.assistantSettingsBaseUrl, l10n.assistantSettingsApiKey],
          if (voice.resolve(chat).api != SpeechApi.deepseek) l10n.voiceSettingsModel,
        ]),
      ];
    },
  ),
  SettingsCategory(
    id: 'appearance',
    section: 3,
    icon: _icon((c) => c.settings.appearance, Icons.contrast_rounded),
    title: (l10n) => l10n.settingsAppearance,
    value: (l10n, watch) => themeLabel(l10n, watch(settingsProvider).theme),
    open: _push(AppearancePage.new),
    rows: (l10n, _) =>
        _page([l10n.settingsAppearance], AppearancePage.new, [for (final m in ThemeMode.values) themeLabel(l10n, m)]),
  ),
  SettingsCategory(
    id: 'language',
    section: 3,
    icon: _icon((c) => c.settings.language, Icons.translate_rounded),
    title: (l10n) => l10n.settingsLanguage,
    value: (l10n, watch) => localeLabel(l10n, watch(settingsProvider).locale),
    open: _push(LanguagePage.new),
    rows: (l10n, _) =>
        _page([l10n.settingsLanguage], LanguagePage.new, [l10n.settingsFollowSystem, '简体中文', 'English']),
  ),
  SettingsCategory(
    id: 'storage',
    section: 3,
    icon: _icon((c) => c.settings.storage, Icons.storage_rounded),
    title: (l10n) => l10n.settingsStorage,
    value: (l10n, watch) => switch (watch(storagePartsProvider).value) {
      null => null,
      final sizes => formatBytes(sizes.values.fold(0, (a, b) => a + b)),
    },
    open: _push(StoragePage.new),
    rows: (l10n, watch) => [
      ..._page([l10n.settingsStorage], StoragePage.new, [l10n.storageClear]),
      ..._page([l10n.settingsStorage, l10n.storageCache], CachePage.new, [
        for (final MapEntry(:key, :value) in (watch(localDataUsageMeasureProvider).value ?? const {}).entries)
          if (value > 0) storageKindLabel(l10n, key),
      ]),
      // 没有对话时这两行不在。
      if (watch(chatListProvider).value?.isNotEmpty ?? false) ...[
        ..._page([l10n.settingsStorage], StoragePage.new, [l10n.storageChats]),
        ..._page([l10n.settingsStorage, l10n.storageChats], ChatStoragePage.new, [l10n.storageChatsDelete]),
      ],
    ],
  ),
  SettingsCategory(
    id: 'about',
    section: 4,
    icon: _icon((c) => c.settings.about, Icons.info_rounded),
    title: (l10n) => l10n.settingsAbout(l10n.appTitle),
    value: (_, watch) => watch(appVersionProvider).value?.version,
    dot: (watch) => watch(updateProvider.select((s) => s.newer != null)),
    open: _push(AboutPage.new),
    rows: (l10n, watch) {
      final about = [l10n.settingsAbout(l10n.appTitle)];
      final developer = watch(developerModeProvider);
      return [
        ..._page(about, AboutPage.new, [
          l10n.updateCheck,
          l10n.updateBeta,
          l10n.aboutDataNotes,
          l10n.aboutLicenses,
          if (developer) l10n.settingsDebug,
        ]),
        if (developer)
          ..._page([...about, l10n.settingsDebug], DebugPage.new, [
            l10n.developerMode,
            l10n.actionSessionDebug,
            l10n.exchangesTitle,
            l10n.debugAuthLogExport,
            l10n.debugReplayOpening,
            l10n.debugBackgroundTitle,
          ]),
      ];
    },
  ),
];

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
