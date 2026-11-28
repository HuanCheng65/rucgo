import 'package:flutter/material.dart';
import 'package:rucgo/state/settings.dart';

/// 不落盘的设置：测试里没有平台那一半的 shared_preferences，改了只改内存。
class MemorySettings extends SettingsNotifier {
  MemorySettings([this.initial = defaultSettings]);

  final AppSettings initial;

  static const defaultSettings = AppSettings(
    theme: ThemeMode.system,
    locale: null,
    brightenPayCode: true,
  );

  @override
  AppSettings build() => initial;

  @override
  Future<void> setTheme(ThemeMode theme) async =>
      state = state.copyWith(theme: theme);

  @override
  Future<void> setLocale(Locale? locale) async =>
      state = state.copyWith(locale: () => locale);

  @override
  Future<void> setBrightenPayCode(bool value) async =>
      state = state.copyWith(brightenPayCode: value);

  @override
  Future<void> setGuarded(AuthScope scope, bool on) async => state = state
      .copyWith(guarded: on ? {...state.guarded, scope} : ({...state.guarded}..remove(scope)));

  @override
  Future<void> setGrace(AuthGrace grace) async =>
      state = state.copyWith(grace: grace);
}
