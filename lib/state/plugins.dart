/// 插件内核与 App 自带插件（技术验证）。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../miniapp/background.dart' show MiniAppForeground;
import '../miniapp/exports.dart' show loadMiniAppManifest;
import '../miniapp/apps.dart';
import '../miniapp/hosts.dart';
import '../miniapp/permissions.dart';
import '../miniapp/user_apps.dart';
import '../capabilities/general/files.dart';
import '../capabilities/general/store.dart';
import '../agent/tools/mini_app_tools.dart' show alwaysTools;
import '../plugins/action_services.dart';
import '../plugins/agenda_services.dart';
import '../plugins/agent_services.dart';
import '../plugins/calendar_services.dart';
import '../plugins/conversation_services.dart';
import '../plugins/data_services.dart';
import '../plugins/miniapp_plugin.dart';
import '../plugins/builtin/agents/build_agent.dart';
import '../plugins/builtin/agents/task_agent.dart';
import '../plugins/builtin/memory_plugin.dart';
import '../plugins/builtin/ally/optional.dart';
import '../plugins/hook_trial.dart' show AskedData;
import '../plugins/js_plugin.dart';
import '../plugins/kernel.dart';
import '../plugins/optional.dart';
import '../plugins/points.dart';
import '../plugins/reminder_services.dart';
import '../plugins/switches.dart';
import 'agenda.dart' show agendaSourcePlugins;
import 'capabilities.dart';
import '../background/due_jobs.dart' show duePlugins;
import '../background/refresh.dart' show refreshPlugins;
import '../ui/entries.dart';
import '../ui/today/now_sources.dart' show nowPlugins;
import '../plugins/now_services.dart' show nowServiceCodecs;
import '../plugins/theme_services.dart';
import '../ui/settings/settings_entries.dart' show settingsPlugins;
import 'agents.dart';
import 'chat_history.dart';
import 'conversations.dart';
import 'local_wipe.dart' show wipePlugins;

/// 各服务最近一次的输入，制作迷你应用时试跑用。
final askedDataProvider = Provider<AskedData>((ref) => AskedData(), name: 'askedData');

/// 全 App 一个内核。App 自带的插件（提示、记忆）在建内核时就装上：它们的 setup 是同步的，
/// 第一帧就生效。
final pluginKernelProvider = Provider<Kernel>((ref) {
  final kernel = Kernel(data: ref.read(pluginStorageProvider).data);
  for (final p in agentPlugins()) {
    unawaited(kernel.install(p));
  }
  unawaited(kernel.install(KeepConversationPlugin()));
  unawaited(kernel.install(AgentsPlugin(ref)));
  unawaited(kernel.install(ConversationsPlugin(() => ref.read(chatStoreProvider))));
  unawaited(kernel.install(ref.read(memoryPluginProvider)));
  for (final p in [...entryPlugins(), ...reminderPlugins(), ...calendarPlugins(), ...agendaSourcePlugins(), ...refreshPlugins(), ...duePlugins(), ...wipePlugins(), ...settingsPlugins(), ...nowPlugins(), AppColorsPlugin()]) {
    unawaited(kernel.install(p));
  }
  unawaited(kernel.install(SchoolDataPlugin(asked: ref.read(askedDataProvider))));
  unawaited(kernel.install(SchoolActionsPlugin()));
  unawaited(kernel.install(BuiltinAgendaPlugin(asked: ref.read(askedDataProvider))));
  // 有哪几种 Agent。加一种就在这里多装一个。
  for (final p in [TaskAgentPlugin(ref), BuildAgentPlugin(ref)]) {
    unawaited(kernel.install(p));
  }
  // 装着的迷你应用：磁贴与服务页入口当场换好，同一帧里就找得到。
  final entries = _AppEntries(kernel);
  for (final changes in [UserApps.changes, PluginSwitches.changes]) {
    changes.addListener(entries.sync);
    ref.onDispose(() => changes.removeListener(entries.sync));
  }
  entries.sync();
  // 能开关的自带插件：开着就装，关了就撤。
  void optional() {
    for (final o in ref.read(optionalPluginsProvider)) {
      final on = PluginSwitches.isOn(o.id, byDefault: o.byDefault);
      if (on != kernel.isInstalled(o.id)) unawaited(on ? kernel.install(o.create(ref)) : kernel.uninstall(o.id));
    }
  }

  PluginSwitches.changes.addListener(optional);
  ref.onDispose(() => PluginSwitches.changes.removeListener(optional));
  optional();
  // 装着的迷你应用里改了 App 的（清单里有 wraps / hooks）：装、更新、删跟着走。
  final apps = _MiniAppPlugins(kernel, ref);
  UserApps.changes.addListener(apps.sync);
  ref.onDispose(() => UserApps.changes.removeListener(apps.sync));
  PluginSwitches.changes.addListener(apps.sync);
  ref.onDispose(() => PluginSwitches.changes.removeListener(apps.sync));
  AppPermissions.changes.addListener(apps.permissionsChanged);
  ref.onDispose(() => AppPermissions.changes.removeListener(apps.permissionsChanged));
  _appsOf[kernel] = apps;
  // 换身份时能力、存储都换一套：开着的应用不能带过去。
  ref.onDispose(MiniAppHosts.stopAll);
  apps.sync();
  // 上次没送到的消息，等内核建好再送。
  scheduleMicrotask(() {
    if (ref.mounted) unawaited(ref.read(agentsProvider).resume());
  });
  return kernel;
});

final optionalPluginsProvider = Provider<List<OptionalPlugin>>(
  (ref) => const [allyOptional],
  name: 'optionalPlugins',
);

/// 哪几个能开关的自带插件开着。
final enabledOptionalProvider = Provider<List<OptionalPlugin>>((ref) {
  PluginSwitches.changes.addListener(ref.invalidateSelf);
  ref.onDispose(() => PluginSwitches.changes.removeListener(ref.invalidateSelf));
  return [
    for (final o in ref.watch(optionalPluginsProvider))
      if (PluginSwitches.isOn(o.id, byDefault: o.byDefault)) o,
  ];
}, name: 'enabledOptional');

final _appsOf = Expando<_MiniAppPlugins>();

/// 等 [kernel] 里正在装的迷你应用装完。取学校数据前等一下，免得先显示一遍没改过的。
Future<void> pluginsSettled(Kernel kernel) => _appsOf[kernel]?.settled() ?? Future.value();

/// 先把改 [service] 的应用起好。后台用到才起应用，有时限短的服务（系统提示）等不及冷启动。
Future<void> warmHooks(Kernel kernel, Service service) async {
  await pluginsSettled(kernel);
  await _appsOf[kernel]?.warm(service.name);
}

/// 一个服务的插件（提供、拦截）每变一次加一。用它的结果的地方 watch 它重算，别的服务变了
/// 不受牵连。
final serviceRevisionProvider = NotifierProvider.family<_ServiceRevision, int, Service>(
  _ServiceRevision.new,
  name: 'serviceRevision',
);

class _ServiceRevision extends Notifier<int> {
  _ServiceRevision(this.service);

  final Service service;

  @override
  int build() {
    final kernel = ref.watch(pluginKernelProvider);
    // 同 [pluginGenerationProvider]：内核可能在 build 里被改，通知放到之后。
    void changed() => scheduleMicrotask(() {
      if (ref.mounted) state = kernel.revision(service);
    });
    kernel.addChangeListener(changed);
    ref.onDispose(() => kernel.removeChangeListener(changed));
    return kernel.revision(service);
  }
}

/// after / before 用到的应用要不要先起好放着。后台取一遍数就走，用到才起。
final warmHooksProvider = Provider<bool>((ref) => true, name: 'warmHooks');

/// 开放给迷你应用 after / before 的服务。
final miniAppHookCodecs = <String, JsHookCodec>{
  // 与 points.dart 的 miniAppHookServices 一致。
  agentPromptSession.name: agentPromptSessionJs,
  agentPromptOpening.name: agentPromptOpeningJs,
  agentPromptTurn.name: agentPromptTurnJs,
  ...dataServiceCodecs,
  ...actionServiceCodecs,
  ...agendaServiceCodecs,
  ...reminderServiceCodecs,
  ...nowServiceCodecs,
  ...themeServiceCodecs,
  ...calendarServiceCodecs,
};

/// 每个迷你应用往入口列表里加自己的一份。先后照 [allMiniApps]，有一个变了就全部重装。
class _AppEntries {
  _AppEntries(this.kernel);

  final Kernel kernel;
  var _shown = const <(MiniAppManifest, {bool on})>[];
  var _installed = const <Plugin>[];

  void sync() {
    final want = [for (final app in allMiniApps) (app, on: PluginSwitches.isOn(app.caller))];
    if (listEquals(want, _shown)) return;
    _shown = want;
    for (final p in _installed) {
      unawaited(kernel.uninstall(p.id));
    }
    _installed = [
      for (final (app, :on) in want) ...[
        AppEntryPlugin(app, on: on),
        // 代替了自带的图标、磁贴、底栏的一格：占它的位置。停用了的让回去。
        if (on)
          for (final target in app.replaces)
            if (AppPlacePlugin.takes(target)) AppPlacePlugin(app, target),
      ],
    ];
    for (final p in _installed) {
      unawaited(kernel.install(p));
    }
  }
}

class _MiniAppPlugins {
  _MiniAppPlugins(this.kernel, this.ref);

  final Kernel kernel;
  final Ref ref;

  /// 装进内核的：应用编号 → 装的是哪一版（代码文件 + 版本号）。
  final _installed = <String, String>{};

  /// 装着的各应用改了哪些服务。
  final _hooks = <String, (MiniAppManifest, Set<String>)>{};
  Future<void>? _running;
  var _again = false;
  var _denied = '';

  /// 用户不允许了哪些：改动里带着这些数据的那几处不装，允许后再装上。
  void permissionsChanged() {
    final denied = _allDenied();
    if (denied == _denied) return;
    _denied = denied;
    sync();
  }

  static String _allDenied() => [for (final app in allMiniApps) if (app.changesApp) ...[app.id, ..._deniedOf(app)]].join(' ');

  static List<String> _deniedOf(MiniAppManifest app) => [
    for (final MapEntry(:key, :value) in AppPermissions.grantsOf(app.caller).entries)
      if (value.level == PermissionLevel.denied) key,
  ]..sort();

  /// 清单里去掉带着不允许的数据的改动。
  static Map<String, Object?> _permitted(MiniAppManifest app, Map<String, Object?> manifest) {
    final denied = _deniedOf(app).toSet();
    bool ok(Object? name) => !denied.contains(changeReadOf(name)?.$1.id);
    return {
      ...manifest,
      'wraps': [...(manifest['wraps'] as List<Object?>? ?? const []).where(ok)],
      // 编译出的代码按次序认处理函数，去掉的留着位置。
      'hooks': [
        for (final h in manifest['hooks'] as List<Object?>? ?? const [])
          if (h is Map && ok(h['name'])) h else null,
      ],
    };
  }

  void sync() {
    if (_running != null) {
      _again = true;
      return;
    }
    _running = _sync().whenComplete(() {
      _running = null;
      if (_again) {
        _again = false;
        sync();
      }
    });
  }

  /// 等到没有在装的。装得慢的（引擎起不来）不一直等，装好以后会重算。
  Future<void> settled() async {
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (true) {
      final running = _running;
      if (running == null) return;
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) return;
      await running.timeout(left, onTimeout: () {});
    }
  }

  Future<void> warm(String service) => Future.wait([
    for (final (app, names) in _hooks.values)
      if (names.contains(service))
        MiniAppHosts.start(app, ref.read(capabilityRegistryProvider))
            .timeout(const Duration(seconds: 5))
            .then((_) {}, onError: (Object _) {}),
  ]);

  Future<void> _sync() async {
    _denied = _allDenied();
    final want = <String, (MiniAppManifest, Map<String, Object?>)>{};
    for (final app in allMiniApps) {
      // 用户停用了它；装的时候没声明改动的（名册里没记）也不用读清单。
      if (!PluginSwitches.isOn(app.caller) || (app.userMade && !app.changesApp)) continue;
      final read = await loadMiniAppManifest(app);
      if (read == null) continue;
      final manifest = _permitted(app, read);
      if (manifestChangesApp(manifest)) want[app.id] = (app, manifest);
    }
    for (final id in [..._installed.keys]) {
      final app = want[id]?.$1;
      if (app == null || _installed[id] != _versionOf(app)) {
        _installed.remove(id);
        _hooks.remove(id);
        MiniAppHosts.stop(id);
        await kernel.uninstall('app:$id');
      }
    }
    for (final (app, manifest) in want.values) {
      if (_installed.containsKey(app.id)) continue;
      _installed[app.id] = _versionOf(app);
      try {
        await kernel.install(plugin(app, manifest));
        // 有 after / before 的先起好后台那份：Remi 第一问就要用，冷启动来不及。
        // 接管了整页的也是：点开就要看见。
        final hooks = (manifest['hooks'] as List<Object?>? ?? const []).whereType<Map<String, Object?>>();
        _hooks[app.id] = (app, {for (final h in hooks) h['name']! as String});
        final pages = (manifest['wraps'] as List<Object?>? ?? const []).whereType<String>().any(isPagePoint);
        if ((hooks.isNotEmpty || pages) && ref.read(warmHooksProvider)) {
          unawaited(MiniAppHosts.start(app, ref.read(capabilityRegistryProvider)).then((_) {}, onError: (_) {}));
        }
      } on Object catch (e) {
        debugPrint('${app.id} 改 App 的部分没装上：$e');
        kernel.onAutoDisabled?.call(app.caller, e);
      }
    }
  }

  String _versionOf(MiniAppManifest app) => '${app.bundlePath ?? app.bundleAsset}#${app.version}#${_deniedOf(app).join(',')}';

  MiniAppPlugin plugin(MiniAppManifest app, Map<String, Object?> manifest) => MiniAppPlugin(
    app: app,
    manifest: manifest,
    code: () => loadMiniAppCode(app),
    snapshot: () async {
      final root = Directory('${(await getApplicationSupportDirectory()).path}/capabilities');
      return CallerStores(() async => root).read(app.caller);
    },
    open: (app, context) => MiniAppHosts.open(app, ref.read(capabilityRegistryProvider), context),
    host: ref.read(jsHostProvider),
    points: miniAppWrapPoints,
    tools: alwaysTools(miniAppSource(() => ref.read(capabilityRegistryProvider)), app, manifest),
    codecs: miniAppHookCodecs,
    // after / before 交给一直开着的那份；wrap 的按钮照通知按钮那样交（开着交界面那份，否则不出界面跑一遍）。
    send: (action) => action.startsWith('hook:')
        ? MiniAppHosts.send(app, action, () => ref.read(capabilityRegistryProvider))
        : MiniAppForeground.deliver(app, action, () => ref.read(capabilityRegistryProvider)),
  );
}

/// 应用改 App 的部分连续出错、被内核停用时：记进开关（重开 App 也不再装），再用 [tell] 告诉
/// 用户。只在界面这边接，后台不写开关。
void stopFailedApps(Kernel kernel, void Function(MiniAppManifest app) tell) {
  kernel.onAutoDisabled = (id, error) {
    final app = miniAppByCaller(id);
    if (app == null) return;
    // 可能正在画这一帧，开关一变界面要重建，放到之后。
    scheduleMicrotask(() => PluginSwitches.fail(id, error: error));
    tell(app);
  };
}

/// 内核每变一次（装、撤插件，插件改了自己的设置）加一。包过的界面看它重建。
final pluginGenerationProvider = NotifierProvider<_Generation, int>(_Generation.new);

class _Generation extends Notifier<int> {
  @override
  int build() {
    final kernel = ref.watch(pluginKernelProvider);
    // 内核可能在 build 里被改（插件出错停用），通知放到之后。
    void changed() => scheduleMicrotask(() {
      if (ref.mounted) state = kernel.generation;
    });
    kernel.addChangeListener(changed);
    ref.onDispose(() => kernel.removeChangeListener(changed));
    return kernel.generation;
  }
}

/// 自带的哪一项（[Plugin.id]）现在由哪个应用代替着。
final replacementsProvider = Provider<Map<String, MiniAppManifest>>((ref) {
  ref.watch(pluginGenerationProvider);
  return {
    for (final p in ref.watch(pluginKernelProvider).inspect())
      if (p.replacedBy case final by?)
        // 占位置的那个插件编号里带着应用（place:app:x:…）。
        p.plugin.id: ?miniAppByCaller(by.startsWith('place:') ? by.split(':').skip(1).take(2).join(':') : by),
  };
}, name: 'replacements');

final memoryPluginProvider = Provider<MemoryPlugin>((ref) => MemoryPlugin());

/// App 自带的插件存文件、存设置的地方，在 `AppServices` 里按应用数据目录给。没有给就放在内存里。
final pluginStorageProvider = Provider<PluginStorage>((ref) => MemoryPluginStorage(), name: 'pluginStorage');

/// 慢 JS 插件共用的后台。
final jsHostProvider = Provider<JsHost>((ref) {
  final host = JsHost();
  ref.onDispose(host.dispose);
  return host;
});

/// 调试页「插件试验」用的示例 JS 插件：课表上早八的课标出来。
const demoTimetablePluginSource = r'''
const early = (p) => p.fromPeriod <= 2;

wrap('agenda.lesson@1', (lesson, Original) =>
  h(Original, lesson, early(lesson) && h('Original.AfterTitle', null, h('Badge', { text: '早八', tone: 'warning' }))));
''';

final demoTimetablePluginProvider = Provider<JsPlugin>(
  (ref) => JsPlugin(
    id: 'demo.early-class',
    source: demoTimetablePluginSource,
    codecs: const {},
    wraps: {agendaLesson.name},
    host: ref.watch(jsHostProvider),
  ),
);
