import 'package:flutter/material.dart';

import '../../state/developer_mode.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../agent/llm_client.dart';
import '../../l10n/l10n.dart';
import '../../miniapp/manage/apps_page.dart';
import '../../reminders/reminder_plan.dart';
import '../../state/assistant.dart';
import '../../state/calendar_sync.dart';
import '../../state/mail.dart';
import '../../state/places.dart';
import '../../state/proactive.dart' show allyOnProvider;
import '../../state/reminders.dart';
import '../../state/settings.dart';
import '../../state/today_settings.dart';
import '../../state/voice.dart';
import '../../systems/canteen/canteen.dart';
import '../../systems/local_data.dart';
import '../../voice/speech_client.dart';
import '../assistant/ally/ally_page.dart';
import '../assistant/amap_settings_page.dart';
import '../assistant/external_tools_page.dart';
import '../assistant/assistant_model_page.dart';
import '../assistant/assistant_settings_page.dart';
import '../assistant/assistant_voice_page.dart';
import '../mail/mail_account_page.dart';
import '../mail/mail_labels.dart' show mailAccountName;
import '../assistant/remi_mail_page.dart';
import '../assistant/usage_page.dart';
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
import 'settings_page.dart';
import 'settings_widgets.dart';
import 'storage_page.dart';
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

/// 设置搜索能搜到的全部设置项：各二级页里的每一行。
///
/// 一行只在它的页面此刻会显示它时才收进来（有效期在一项验证都没开时不显示），
/// 跳过去才找得到它。改了某一页的行，要在这里一起改；`settings_search_test` 会逐条
/// 打开核对。
///
/// [watch] 在界面里是 `ref.watch`，取到的设置变了，结果跟着重算。
List<SettingsEntry> settingsIndex(
  L10n l10n,
  T Function<T>(ProviderListenable<T> provider) watch,
) {
  final settings = watch(settingsProvider);
  final graduate = watch(shownReminderKindsProvider)
      .contains(ReminderKind.grades);
  final obe = watch(shownReminderKindsProvider).contains(ReminderKind.homework);
  final ally = watch(shownReminderKindsProvider).contains(ReminderKind.remi);
  final allyOn = watch(allyOnProvider);
  final calendarOn = watch(calendarSyncProvider.select((s) => s.on));
  final chat = watch(assistantConfigProvider).value;
  final voice = watch(voiceConfigProvider).value;
  final authPages = watch(remiAuthorizationPagesProvider);
  final amapKey = watch(amapKeyProvider).value;
  final mailboxes = watch(mailAccountsProvider).value ?? const [];
  final developer = watch(developerModeProvider);

  List<SettingsEntry> page(
    List<String> path,
    Widget Function() build,
    List<String> titles,
  ) => [for (final t in titles) SettingsEntry(t, path, page: build)];

  final reminders = [l10n.reminderSettingsTitle];
  final today = [l10n.settingsToday];
  final remi = [l10n.assistantName];
  final about = [l10n.settingsAbout(l10n.appTitle)];
  return [
    SettingsEntry(l10n.meIdentities, [
      l10n.settingsAccount,
    ], page: AccountPage.new),
    SettingsEntry(l10n.meSignOut, [
      l10n.settingsAccount,
    ], page: AccountPage.new),
    ...page(reminders, RemindersPage.new, [
      l10n.reminderQuietInClass,
      l10n.reminderClasses,
      l10n.reminderExams,
      l10n.reminderReservations,
      l10n.reminderActivities,
      l10n.reminderEvents,
      l10n.reminderTodos,
      l10n.reminderBalance,
      l10n.reminderPower,
      if (graduate) l10n.reminderGrades,
      if (obe) ...[l10n.reminderHomework, l10n.reminderCourseware],
      l10n.reminderApplications,
      if (ally) l10n.assistantName,
      l10n.reminderTasks,
      for (final a in mailboxes) mailAccountName(l10n, a),
    ]),
    ...page([l10n.mailGroup], MailPrefsPage.new, [
      l10n.mailAdd,
      if (mailboxes.isNotEmpty) ...[
        if (mailboxes.length > 1) l10n.mailDefaultSender,
        l10n.mailListTasks,
        l10n.mailFold,
        l10n.mailShowWaiting,
      ],
    ]),
    for (final account in mailboxes)
      ...page(
        [l10n.mailGroup, mailAccountName(l10n, account)],
        () => MailAccountPage(id: account.id),
        [l10n.mailNameLabel, l10n.mailUpdateCode, l10n.mailRemove],
      ),
    ...page([l10n.settingsMiniApps], MiniAppsPage.new, ['权限管理', '使用记录']),
    ...page(
      [l10n.calendarSettingsTitle],
      CalendarSyncPage.new,
      [
        l10n.calendarSyncSwitch,
        if (calendarOn) ...[
          l10n.calendarScopeCourses,
          l10n.calendarScopeExams,
          l10n.calendarScopePersonal,
          l10n.calendarLastSync,
        ],
      ],
    ),
    SettingsEntry(l10n.settingsWidgets, const [], open: showHomeWidgetsSheet),
    ...page(today, TodaySettingsPage.new, [
      l10n.todaySetNow,
      l10n.todaySetNowContent,
      l10n.todaySetSuggestContent,
      l10n.todaySetCampus,
      l10n.todaySetShowScores,
      l10n.todaySetHabit,
      l10n.todaySetClearUsage,
    ]),
    ...page(
      [...today, l10n.todaySetNowContent],
      NowKindsPage.new,
      [for (final k in NowKind.values) nowKindName(l10n, k)],
    ),
    ...page(
      [...today, l10n.todaySetSuggestContent],
      SuggestionLevelsPage.new,
      [for (final k in SuggestionKind.values) suggestionKindName(l10n, k)],
    ),
    ...page(
      [...today, l10n.todaySetCampus],
      CampusPage.new,
      [for (final c in Campus.values) campusName(l10n, c)],
    ),
    if (allyOn)
      ...page([...remi, l10n.oneChatTitle], AllyPage.new, [
        l10n.allyLevel,
        l10n.allyNotices,
        l10n.allyInterests,
        l10n.allyQuiet,
        l10n.allyOff,
      ]),
    // Remi 的几页要等设置读出来才进得去。
    if (chat != null && voice != null) ...[
      ...page(remi, AssistantSettingsPage.new, [
        l10n.oneChatTitle,
        l10n.assistantSettingsThinking,
        l10n.assistantMemoryUse,
        l10n.assistantMemoryListTitle,
        l10n.chatSettingsSave,
        l10n.chatSettingsKeep,
        if (mailboxes.isNotEmpty) l10n.remiMail,
        l10n.externalToolsGroup,
        for (final p in authPages) p.title(l10n),
      ]),
      ...page(
        [...remi, l10n.externalToolsGroup],
        ExternalToolsPage.new,
        [l10n.mcpAdd],
      ),
      if (mailboxes.isNotEmpty)
        ...page(
          [...remi, l10n.remiMail],
          RemiMailPage.new,
          [if (mailboxes.where((a) => a.remi).length == 1) ...[l10n.mailFolders, l10n.mailRange, l10n.mailBlocked]],
        ),
      ...page(
        [l10n.locationTitle, l10n.amapTitle],
        () => AmapSettingsPage(initial: amapKey),
        [l10n.amapKeyLabel, l10n.amapOpenConsole],
      ),
      ...page(
        [l10n.assistantSettingsModel],
        ModelSettingsPage.new,
        [
          l10n.usageTitle,
          l10n.assistantSettingsProvider,
          l10n.assistantSettingsBaseUrl,
          l10n.assistantSettingsApiKey,
          l10n.assistantSettingsModel,
          l10n.assistantSettingsImageInput,
          l10n.voiceSettingsService,
        ],
      ),
      ...page([l10n.assistantSettingsModel, l10n.usageTitle], UsagePage.new, [l10n.usageCap]),
      ...page(
        [...remi, l10n.assistantSettingsThinking],
        ThinkingPage.new,
        [for (final e in ThinkingEffort.values) thinkingName(l10n, e)],
      ),
      ...page(
        [l10n.assistantSettingsModel, l10n.voiceSettingsGroup],
        () => AssistantVoicePage(initial: voice),
        [
          for (final v in VoiceService.values) voiceServiceName(l10n, v),
          if (voice.service != VoiceService.same) ...[
            l10n.assistantSettingsBaseUrl,
            l10n.assistantSettingsApiKey,
          ],
          if (voice.resolve(chat).api != SpeechApi.deepseek)
            l10n.voiceSettingsModel,
        ],
      ),
      for (final p in authPages) ...page([...remi, p.title(l10n)], p.page, p.rows(l10n, watch)),
    ],
    ...page(
      [l10n.settingsCard],
      CardSettingsPage.new,
      [
        l10n.securityCardFace,
        l10n.securityPayCode,
        l10n.securityScan,
        if (settings.guarded.isNotEmpty) ...[
          l10n.securityGraceAlways,
          l10n.securityGraceMinutes(1),
          l10n.securityGraceMinutes(5),
        ],
        l10n.settingsBrightenPayCode,
      ],
    ),
    ...page(
      [l10n.locationTitle],
      LocationPage.new,
      [
        l10n.locationPermission,
        l10n.savedPlaceAdd,
        l10n.amapTitle,
        l10n.locationRank,
        l10n.locationWalkInNow,
      ],
    ),
    ...page(
      [l10n.settingsAppearance],
      AppearancePage.new,
      [for (final m in ThemeMode.values) themeLabel(l10n, m)],
    ),
    ...page(
      [l10n.settingsLanguage],
      LanguagePage.new,
      [l10n.settingsFollowSystem, '简体中文', 'English'],
    ),
    ...page(
      [l10n.settingsStorage],
      StoragePage.new,
      [
        for (final k in LocalDataKind.values) storageKindLabel(l10n, k),
        l10n.storageClear,
        l10n.storageChats,
        l10n.storageChatsDelete,
      ],
    ),
    ...page(about, AboutPage.new, [
      l10n.updateCheck,
      l10n.updateBeta,
      l10n.aboutDataNotes,
      l10n.aboutLicenses,
      if (developer) l10n.settingsDebug,
    ]),
    if (developer)
      ...page(
        [...about, l10n.settingsDebug],
        DebugPage.new,
        [
          l10n.developerMode,
          l10n.actionSessionDebug,
          l10n.exchangesTitle,
          l10n.debugAuthLogExport,
          l10n.debugReplayOpening,
          l10n.debugBackgroundTitle,
        ],
      ),
  ];
}
