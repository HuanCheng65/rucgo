/// 有新事件以后叫醒谁：声明了 on 的应用、等这类事件的自动任务。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/tasks/task.dart' show EventWake;
import '../background/due_jobs.dart' show checkDue;
import '../capabilities/registry.dart';
import '../miniapp/apps.dart';
import '../miniapp/background.dart';
import '../miniapp/user_apps.dart';
import '../state/capabilities.dart';
import '../state/tasks.dart';

/// 等着 [kinds] 里某类事件的应用。
List<MiniAppManifest> appsWaitingFor(Set<String> kinds) => [
      for (final app in allMiniApps)
        if (app.events.any(kinds.contains)) app,
    ];

/// 现在有应用或自动任务在等的事件类别。没人等的，后台刷新就不为它多取。
Future<Set<String>> eventDemand(ProviderContainer c) async => {
      for (final app in allMiniApps) ...app.events,
      for (final task in await c.read(taskStoreProvider).all())
        if (task.active)
          for (final w in task.wakes)
            if (w is EventWake) w.event,
    };

/// 界面这一侧：应用交给开着的那份，没开就不出界面跑一遍（与短信、通知按钮同一条路）；
/// 等这类事件的自动任务各跑一次。
Future<void> eventsArrivedForeground(ProviderContainer c, Set<String> kinds) async {
  for (final app in appsWaitingFor(kinds)) {
    unawaited(MiniAppForeground.deliver(app, null, () => c.read(capabilityRegistryProvider)));
  }
  final tasks = await c.read(taskStoreProvider).all();
  if (tasks.any((t) => t.active && t.wakes.any((w) => w is EventWake && kinds.contains(w.event)))) await checkDue(c);
}

/// 后台取数那一侧：取完以后，用这一遍的容器把等着的应用各跑一遍。
Future<void> runWaitingApps(Set<String> kinds, CapabilityRegistry registry) async {
  if (UserApps.installed.isEmpty) await UserApps.load();
  for (final app in appsWaitingFor(kinds)) {
    await runMiniAppWithoutUi(app, registry);
  }
}
