import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dependencies.dart';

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
  });

  /// 深色模式。[ThemeMode.system] 是跟随系统。
  final ThemeMode theme;

  /// 界面语言。null 是跟随系统。
  final Locale? locale;

  /// 出示付款码时把屏幕调到最亮。
  final bool brightenPayCode;

  AppSettings copyWith({
    ThemeMode? theme,
    Locale? Function()? locale,
    bool? brightenPayCode,
  }) =>
      AppSettings(
        theme: theme ?? this.theme,
        locale: locale == null ? this.locale : locale(),
        brightenPayCode: brightenPayCode ?? this.brightenPayCode,
      );
}

/// 设置存的键。[SharedPreferencesWithCache] 只读写名单里的键，打开时要给全。
abstract final class SettingKeys {
  static const theme = 'theme';
  static const locale = 'locale';
  static const brightenPayCode = 'brightenPayCode';

  static const all = {theme, locale, brightenPayCode};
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
  }

  Future<void> setBrightenPayCode(bool value) async {
    await _prefs.setBool(SettingKeys.brightenPayCode, value);
    state = state.copyWith(brightenPayCode: value);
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
