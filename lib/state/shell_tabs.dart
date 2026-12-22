/// 底栏中间那几格放什么（设置 › 底栏，2026-12-11 Echo 定）。
///
/// 今天、服务固定在两头：服务是所有功能的入口，今天是首页。中间最多两格，可以空着，
/// 也可以放常用的功能或迷你应用。不在底栏上的功能照样从服务页、磁贴进去：在底栏上就
/// 切过去，不在就压一个二级页（见外壳的 TodayNav）。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../miniapp/apps.dart';
import '../miniapp/user_apps.dart';
import 'dependencies.dart' show preferencesProvider;

const shellTabsKey = 'shell.tabs';

/// 底栏中间最多几格。
const shellMiddleMax = 2;

/// 能放到底栏中间的一项。
class ShellTabChoice {
  const ShellTabChoice(this.id, this.label, this.icon, this.activeIcon, {this.app});

  /// timetable、card、news，迷你应用是 `app:<id>`。
  final String id;
  final String label;
  final IconData icon;
  final IconData activeIcon;
  final MiniAppManifest? app;
}

/// 能放的：底栏原来的两格、资讯订阅，加上装了的迷你应用。
List<ShellTabChoice> get shellTabChoices => [
  const ShellTabChoice('timetable', '课表', Icons.calendar_view_week_outlined, Icons.calendar_view_week),
  const ShellTabChoice('card', '校园卡', Icons.credit_card_outlined, Icons.credit_card),
  const ShellTabChoice('news', '资讯订阅', Icons.newspaper_outlined, Icons.newspaper),
  for (final app in allMiniApps) ShellTabChoice(app.caller, app.name, app.icon, app.activeIcon, app: app),
];

ShellTabChoice? shellTabChoice(String id) => shellTabChoices.where((c) => c.id == id).firstOrNull;

const defaultShellTabs = ['timetable', 'card'];

class ShellTabsNotifier extends Notifier<List<String>> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  List<String> build() {
    final saved = ref.watch(preferencesProvider).getString(shellTabsKey);
    if (saved == null) return defaultShellTabs;
    final list = jsonDecode(saved);
    if (list is! List) return defaultShellTabs;
    // 卸掉的应用、以后不再能放的项去掉。
    return [
      for (final id in list.whereType<String>())
        if (shellTabChoice(id) != null) id,
    ].take(shellMiddleMax).toList();
  }

  Future<void> set(List<String> ids) async {
    state = ids.take(shellMiddleMax).toList();
    await _prefs.setString(shellTabsKey, jsonEncode(state));
  }
}

final shellTabsProvider = NotifierProvider<ShellTabsNotifier, List<String>>(ShellTabsNotifier.new);
