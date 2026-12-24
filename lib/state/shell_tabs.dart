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
import '../plugins/kernel.dart';
import 'dependencies.dart' show preferencesProvider;
import 'plugins.dart' show pluginKernelProvider, serviceRevisionProvider;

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

String _tabId(ShellTabChoice tab) => tab.id;

/// 能放到底栏中间的，App 自带的与装了的迷你应用（lib/ui/entries.dart）。
const shellTabItems = ListMethod<void, ShellTabChoice>(
  'shell.tabs@1',
  id: _tabId,
  policy: ServicePolicy(provide: Trust.user, userIntercept: InterceptMode.none),
);

const builtinShellTabs = [
  ShellTabChoice('timetable', '日程', Icons.calendar_view_week_outlined, Icons.calendar_view_week),
  ShellTabChoice('card', '校园卡', Icons.credit_card_outlined, Icons.credit_card),
  ShellTabChoice('news', '资讯订阅', Icons.newspaper_outlined, Icons.newspaper),
];

/// 应用自己的一格。[id] 是代替自带的哪一格时那一格的名字。
ShellTabChoice appShellTab(MiniAppManifest app, {String? id}) =>
    ShellTabChoice(id ?? app.caller, app.name, app.icon, app.activeIcon, app: app);

/// 此刻能放的几格，跟着装、删、停用的应用变。
final shellTabChoicesProvider = Provider<List<ShellTabChoice>>((ref) {
  ref.watch(serviceRevisionProvider(shellTabItems));
  return ref.watch(pluginKernelProvider).get(shellTabItems, null);
}, name: 'shellTabChoices');

extension ShellTabLookup on List<ShellTabChoice> {
  ShellTabChoice? named(String id) => where((c) => c.id == id).firstOrNull;
}

const defaultShellTabs = ['timetable', 'card'];

class ShellTabsNotifier extends Notifier<List<String>> {
  SharedPreferencesWithCache get _prefs => ref.read(preferencesProvider);

  @override
  List<String> build() {
    final saved = ref.watch(preferencesProvider).getString(shellTabsKey);
    final choices = ref.watch(shellTabChoicesProvider);
    if (saved == null) return defaultShellTabs;
    final list = jsonDecode(saved);
    if (list is! List) return defaultShellTabs;
    // 卸掉的应用、以后不再能放的项去掉。
    return [
      for (final id in list.whereType<String>())
        if (choices.named(id) != null) id,
    ].take(shellMiddleMax).toList();
  }

  Future<void> set(List<String> ids) async {
    state = ids.take(shellMiddleMax).toList();
    await _prefs.setString(shellTabsKey, jsonEncode(state));
  }
}

final shellTabsProvider = NotifierProvider<ShellTabsNotifier, List<String>>(ShellTabsNotifier.new);
