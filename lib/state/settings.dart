import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../calendar/calendar_sync.dart' show CalendarKeys;
import '../reminders/reminder_settings.dart' show ReminderKeys;
import '../update/update_policy.dart' show UpdateKeys;
import '../widgets/widget_snapshot.dart';
import 'activities.dart' show activityCampusKey;
import 'assistant.dart' show AssistantKeys;
import 'authorization.dart' show AuthKeys;
import 'chat_history.dart' show ChatHistoryKeys;
import 'model_usage.dart' show ModelUsageKeys;
import 'dependencies.dart';
import 'developer_mode.dart' show DeveloperKeys;
import 'grade_watch.dart' show gradeWatchKeys;
import 'booking.dart' show BookingKeys;
import 'hall.dart' show hallDraftsKey, hallWatchKeys;
import 'mailbox.dart' show MailboxKeys;
import 'location.dart' show LocationKeys;
import 'repair.dart' show RepairKeys;
import 'tasks.dart' show TaskKeys;
import 'background_access.dart' show BackgroundKeys;
import 'due.dart' show dueLedgerKey;
import 'triggers.dart' show triggersKey;
import 'news.dart' show newsKeys;
import 'onboarding.dart' show OnboardingKeys;
import 'today_settings.dart' show TodaySettingsKeys;
import 'usage_log.dart' show UsageKeys;
import 'library.dart' show LibraryKeys;
import 'hospital.dart' show HospitalKeys;
import 'visitor.dart' show visitorLastKey, visitorUsedKey;
import 'voice.dart' show VoiceKeys;
import 'web_access.dart' show WebKeys;
import 'today_tiles.dart'
    show todayStacksKey, todayTileConfigKey, todayTilesKey;
import 'app_theme.dart' show appColorsKey;
import 'shell_tabs.dart' show shellTabsKey;
import 'smartcard.dart' show LastFee;

/// 要先验证身份才能做的几件事。
enum AuthScope {
  /// 把余额卡翻到官方卡面。
  cardFace,

  /// 打开付款码。
  payCode,

  /// 扫到码之后提交（扫码付款、开水阀、签到）。
  scan,
}

/// 验证一次之后多久内不再问。几处共用这一次验证。
enum AuthGrace {
  always(Duration.zero),
  oneMinute(Duration(minutes: 1)),
  fiveMinutes(Duration(minutes: 5));

  const AuthGrace(this.duration);

  final Duration duration;
}

/// 用户在「设置」里改的几项。
///
/// 存在 [SharedPreferencesWithCache] 里：启动时读进内存，之后同步可读，所以主题
/// 与语言在第一帧就是对的，不会先按跟随系统画一下再跳。
@immutable
class AppSettings {
  const AppSettings({
    required this.theme,
    required this.locale,
    required this.brightenPayCode,
    this.guarded = const {},
    this.grace = AuthGrace.oneMinute,
  });

  /// 深色模式。[ThemeMode.system] 是跟随系统。
  final ThemeMode theme;

  /// 界面语言。null 是跟随系统。
  final Locale? locale;

  /// 出示付款码时把屏幕调到最亮。
  final bool brightenPayCode;

  /// 哪几处要先验证身份。默认都不要：由用户自己去开。
  final Set<AuthScope> guarded;

  /// 验证一次之后多久内不再问。
  final AuthGrace grace;

  AppSettings copyWith({
    ThemeMode? theme,
    Locale? Function()? locale,
    bool? brightenPayCode,
    Set<AuthScope>? guarded,
    AuthGrace? grace,
  }) =>
      AppSettings(
        theme: theme ?? this.theme,
        locale: locale == null ? this.locale : locale(),
        brightenPayCode: brightenPayCode ?? this.brightenPayCode,
        guarded: guarded ?? this.guarded,
        grace: grace ?? this.grace,
      );
}

/// 设置存的键。[SharedPreferencesWithCache] 只读写名单里的键，打开时要给全。
abstract final class SettingKeys {
  static const theme = 'theme';
  static const locale = 'locale';
  static const brightenPayCode = 'brightenPayCode';
  static const grace = 'authGrace';

  /// WebView 的 User-Agent，前台每次启动时存一份，后台取数照用。
  static const userAgent = 'device.userAgent';

  /// 每处验证开关一个键。
  static String guard(AuthScope scope) => 'guard.${scope.name}';

  static final all = {
    theme,
    locale,
    brightenPayCode,
    grace,
    userAgent,
    for (final scope in AuthScope.values) guard(scope),
    todayTilesKey,
    todayStacksKey,
    todayTileConfigKey,
    ...gradeWatchKeys,
    ...hallWatchKeys,
    ...BookingKeys.all,
    hallDraftsKey,
    ...newsKeys,
    ...ReminderKeys.all,
    ...CalendarKeys.all,
    activityCampusKey,
    ...LastFee.keys,
    ...AssistantKeys.all,
    ...ChatHistoryKeys.all,
    ...AuthKeys.all,
    ...VoiceKeys.all,
    ...WebKeys.all,
    ...RepairKeys.all,
    ...TaskKeys.all,
    triggersKey,
    dueLedgerKey,
    ...BackgroundKeys.all,
    ...ModelUsageKeys.all,
    visitorUsedKey,
    visitorLastKey,
    ...LibraryKeys.all,
    ...HospitalKeys.all,
    ...UsageKeys.all,
    ...TodaySettingsKeys.all,
    ...UpdateKeys.all,
    ...OnboardingKeys.all,
    ...LocationKeys.all,
    ...DeveloperKeys.all,
    shellTabsKey,
    appColorsKey,
    ...MailboxKeys.all,
  };
}

class SettingsNotifier extends Notifier<AppSettings> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  AppSettings build() {
    final prefs = ref.watch(preferencesProvider);
    final theme = prefs.getString(SettingKeys.theme);
    final locale = prefs.getString(SettingKeys.locale);
    return AppSettings(
      theme: theme == null
          ? ThemeMode.system
          : ThemeMode.values.firstWhere((m) => m.name == theme,
              orElse: () => throw StateError('存的深色模式是「$theme」，不认得')),
      locale: locale == null ? null : Locale(locale),
      brightenPayCode: prefs.getBool(SettingKeys.brightenPayCode) ?? true,
      guarded: {
        for (final scope in AuthScope.values)
          if (prefs.getBool(SettingKeys.guard(scope)) ?? false) scope,
      },
      grace: switch (prefs.getString(SettingKeys.grace)) {
        null => AuthGrace.oneMinute,
        final name => AuthGrace.values.firstWhere((g) => g.name == name,
            orElse: () => throw StateError('存的验证有效期是「$name」，不认得')),
      },
    );
  }

  Future<void> setTheme(ThemeMode theme) async {
    await _prefs.setString(SettingKeys.theme, theme.name);
    state = state.copyWith(theme: theme);
  }

  /// null 是跟随系统。
  Future<void> setLocale(Locale? locale) async {
    if (locale == null) {
      await _prefs.remove(SettingKeys.locale);
    } else {
      await _prefs.setString(SettingKeys.locale, locale.languageCode);
    }
    state = state.copyWith(locale: () => locale);
    // 桌面小组件上的字跟着换。
    await WidgetSnapshot.setLocale(locale?.languageCode);
  }

  Future<void> setBrightenPayCode(bool value) async {
    await _prefs.setBool(SettingKeys.brightenPayCode, value);
    state = state.copyWith(brightenPayCode: value);
  }

  /// 只改开关本身。开、关之前的那次验证由调用方（校园卡设置页）负责。
  Future<void> setGuarded(AuthScope scope, bool on) async {
    await _prefs.setBool(SettingKeys.guard(scope), on);
    state = state.copyWith(
        guarded: on ? {...state.guarded, scope} : ({...state.guarded}..remove(scope)));
  }

  Future<void> setGrace(AuthGrace grace) async {
    await _prefs.setString(SettingKeys.grace, grace.name);
    state = state.copyWith(grace: grace);
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(
  SettingsNotifier.new,
  name: 'settings',
);

/// 安装包里写的版本号。「关于」页与设置首页显示。
final appVersionProvider = FutureProvider<PackageInfo>(
  (ref) => PackageInfo.fromPlatform(),
  name: 'appVersion',
);
