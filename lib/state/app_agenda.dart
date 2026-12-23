/// 迷你应用列的待办与日程（provide），在本机存一份给提醒、桌面小组件、系统日历用。
///
/// 这几处随时要读得到，而应用要起引擎才算得出，有时还起不来。所以每次算好就存下来，它们读存着的；
/// 算不出来的照上一次的。待办页、日程页不读这份，它们直接问应用（见 agenda.dart）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agenda/agenda.dart';
import '../agenda/repeat.dart' show addDays, dateOf;
import '../miniapp/apps.dart';
import '../miniapp/user_apps.dart';
import '../plugins/agenda_services.dart';
import '../plugins/js_list_codec.dart';
import '../plugins/kernel.dart';
import '../plugins/switches.dart';
import 'plugins.dart' show pluginKernelProvider, pluginsSettled, serviceRevisionProvider;
import 'snapshots.dart';

/// 一个应用（`app:编号`）列的。
typedef AppAgendaItems = ({List<AgendaTodo> todos, List<AgendaEvent> events});

const _none = (todos: <AgendaTodo>[], events: <AgendaEvent>[]);

/// 按应用存。存的是应用交来的样子，编号去掉 App 加的前缀，读回来再走一遍同样的转换。
final appAgendaCodec = SnapshotCodec<Map<String, AppAgendaItems>>(
  encode: (apps) => {
    for (final MapEntry(key: app, value: items) in apps.entries)
      app: {
        'todos': [for (final t in items.todos) {...todoJson(t), 'id': t.id.substring(app.length + 1)}],
        'events': [for (final e in items.events) {...eventJson(e), 'id': e.id.substring(app.length + 1)}],
      },
  },
  decode: (json) {
    List<T> items<A, T>(JsListCodec<A, T> codec, String app, Object? list) =>
        [for (final m in list! as List) codec.decodeItem((m as Map).cast<String, Object?>(), null, app)];
    return {
      for (final MapEntry(key: app, value: m as Map) in (json! as Map).cast<String, Object?>().entries)
        app: (todos: items(agendaTodoJs, app, m['todos']), events: items(agendaEventJs, app, m['events'])),
    };
  },
);

final appAgendaProvider =
    AsyncNotifierProvider<AppAgenda, Map<String, AppAgendaItems>>(AppAgenda.new, name: 'appAgenda');

class AppAgenda extends AsyncNotifier<Map<String, AppAgendaItems>> {
  static const _key = 'appAgenda';

  /// 日程问前一个月到后三个月的，按 30 天一段问：一次能给的条数有限。
  static const _chunk = 30, _chunksBefore = 1, _chunksAfter = 3;

  Future<void>? _running;
  var _again = false;

  @override
  Future<Map<String, AppAgendaItems>> build() async {
    final store = ref.watch(snapshotStoreProvider);
    return store == null ? const {} : (await readSnapshot(store, _key, appAgendaCodec))?.value ?? const {};
  }

  /// 问一遍各个应用，有变化就存下来。正在问时再叫，问完补问一遍。
  Future<void> refresh() {
    if (_running case final running?) {
      _again = true;
      return running;
    }
    return _running = _refresh().whenComplete(() => _running = null);
  }

  Future<void> _refresh() async {
    do {
      _again = false;
      final before = await future;
      if (!ref.mounted) return;
      final kernel = ref.read(pluginKernelProvider);
      await pluginsSettled(kernel);
      if (!ref.mounted) return;
      final today = dateOf(DateTime.now());
      final todos = await _ask(agendaTodoJs, () => [kernel.given(agendaTodoList, const <AgendaTodo>[])]);
      final events = await _ask(agendaEventJs, () => [
            for (var i = -_chunksBefore; i < _chunksAfter; i++)
              kernel.given(agendaEventList, (
                range: (from: addDays(today, i * _chunk), to: addDays(today, (i + 1) * _chunk - 1)),
                events: const <AgendaEvent>[],
              )),
          ]);
      if (!ref.mounted) return;

      final now = <String, AppAgendaItems>{};
      for (final app in {...before.keys, ...todos.apps, ...events.apps}) {
        // 删了的、停用了的不留。
        if (miniAppByCaller(app) == null || !PluginSwitches.isOn(app)) continue;
        final old = before[app] ?? _none;
        // 没装上（正在装、起不来）的照旧。
        if (!kernel.isActive(app)) {
          now[app] = old;
          continue;
        }
        final items = (
          todos: todos.of(app, (t) => t.id) ?? old.todos,
          events: events.of(app, (e) => e.id) ?? old.events,
        );
        if (items.todos.isNotEmpty || items.events.isNotEmpty) now[app] = items;
      }
      if (jsonEncode(appAgendaCodec.encode(now)) == jsonEncode(appAgendaCodec.encode(before))) continue;
      state = AsyncData(now);
      if (ref.read(snapshotStoreProvider) case final store?) {
        await writeSnapshot(store, _key, appAgendaCodec, now, DateTime.now());
      }
    } while (_again && ref.mounted);
  }

  /// 读一遍让应用开始算，等算完再读。
  static Future<_Given<T>> _ask<A, T>(
      JsListCodec<A, T> codec, List<Map<String, List<List<T>>?>> Function() read) async {
    read();
    await codec.settled();
    return _Given(read(), codec.waiting);
  }
}

class _Given<T> {
  const _Given(this.parts, this.waiting);

  /// 每段日子一份：应用 → 它给的，出错的是 null。
  final List<Map<String, List<List<T>>?>> parts;

  /// 还没算完：这次不当真，算好了会通知，到时再问。
  final bool Function(List<T> given) waiting;

  Iterable<String> get apps => parts.expand((p) => p.keys);

  /// [app] 给的全部，跨两段的只留一条。不知道的是 null；不列这一类的是空的。
  List<T>? of(String app, String Function(T item) id) {
    final all = <String, T>{};
    for (final p in parts) {
      if (!p.containsKey(app)) continue;
      final given = p[app];
      if (given == null || given.any(waiting)) return null;
      for (final item in given.expand((g) => g)) {
        all[id(item)] = item;
      }
    }
    return [...all.values];
  }
}

/// 应用列的变了、装了、停用了就重新问，直到 [container] 销毁。
void keepAppAgenda(ProviderContainer container) {
  void refresh() => unawaited(container.read(appAgendaProvider.notifier).refresh());
  for (final service in <Service>[agendaTodoList, agendaEventList]) {
    container.listen(serviceRevisionProvider(service), (_, _) => refresh());
  }
  UserApps.changes.addListener(refresh);
  PluginSwitches.changes.addListener(refresh);
  // 跟着容器一起撤。
  container.listen(
    _untilDisposed(() {
      UserApps.changes.removeListener(refresh);
      PluginSwitches.changes.removeListener(refresh);
    }),
    (_, _) {},
  );
  refresh();
}

Provider<void> _untilDisposed(void Function() dispose) => Provider((ref) => ref.onDispose(dispose));
