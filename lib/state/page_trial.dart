/// 制作迷你应用时在后台试画 App 页面用的一份状态（见 miniapp/studio/page_trial.dart）。
///
/// 登录、取数与 App 共用，别的都另起一份：读得到存着的，写的只留在内存里，用完就没了。打开一页会
/// 顺带记下的东西（看过了、上次取的结果）因此不影响正在用的 App。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agenda/book.dart';
import '../courses/obe_book.dart';
import '../plugins/kernel.dart';
import '../systems/cache.dart';
import '../handin/handin_book.dart';
import 'agenda_book.dart';
import 'dependencies.dart';
import 'hall_history.dart';
import 'handin.dart';
import 'mailbox.dart';
import 'obe_book.dart';
import 'plugins.dart';
import 'snapshots.dart';

ProviderContainer pageTrialContainer(ProviderContainer app, Kernel kernel) => ProviderContainer(
  overrides: [
    pluginKernelProvider.overrideWithValue(kernel),
    preferencesProvider.overrideWithValue(TrialPreferences(app.read(preferencesProvider))),
    if (app.read(snapshotStoreProvider) case final store?) snapshotStoreProvider.overrideWithValue(_Snapshots(store)),
    agendaStoreProvider.overrideWithValue(_Agenda(app.read(agendaStoreProvider))),
    handinStoreProvider.overrideWithValue(_Handins(app.read(handinStoreProvider))),
    obeStoreProvider.overrideWithValue(_Obe(app.read(obeStoreProvider))),
    // 邮件不在试画的页面里。
    mailStoreProvider.overrideWithValue(MemoryMailStore()),
    mailWatchSchedulerProvider.overrideWithValue((_, _) async {}),
    hallHistoryProvider.overrideWith((_) => app.read(hallHistoryProvider)),
    sessionStoreProvider.overrideWith((_) => app.read(sessionStoreProvider)),
    sessionManagerProvider.overrideWith((_) => app.read(sessionManagerProvider)),
    downloadsProvider.overrideWith((_) => app.read(downloadsProvider)),
    portalRepositoryProvider.overrideWith((_) => app.read(portalRepositoryProvider)),
    bookingRepositoryProvider.overrideWith((_) => app.read(bookingRepositoryProvider)),
    graduateRepositoryProvider.overrideWith((_) => app.read(graduateRepositoryProvider)),
    hallRepositoryProvider.overrideWith((_) => app.read(hallRepositoryProvider)),
    reserveRepositoryProvider.overrideWith((_) => app.read(reserveRepositoryProvider)),
    activitiesRepositoryProvider.overrideWith((_) => app.read(activitiesRepositoryProvider)),
    smartcardRepositoryProvider.overrideWith((_) => app.read(smartcardRepositoryProvider)),
    newsRepositoryProvider.overrideWith((_) => app.read(newsRepositoryProvider)),
    undergraduateRepositoryProvider.overrideWith((_) => app.read(undergraduateRepositoryProvider)),
    financeRepositoryProvider.overrideWith((_) => app.read(financeRepositoryProvider)),
    reminderSchedulerProvider.overrideWith((_) => app.read(reminderSchedulerProvider)),
    calendarEngineProvider.overrideWith((_) => app.read(calendarEngineProvider)),
    reminderTapsProvider.overrideWith((_) => app.read(reminderTapsProvider)),
  ],
);

/// 读得到 App 存着的设置，写的只留在这里。
class TrialPreferences implements SharedPreferencesWithCache {
  TrialPreferences(this._app);

  final SharedPreferencesWithCache _app;

  /// 写过的；删掉的记成 null。
  final _own = <String, Object?>{};

  T? _get<T>(String key, T? Function(String key) app) => _own.containsKey(key) ? _own[key] as T? : app(key);

  Future<void> _set(String key, Object? value) async => _own[key] = value;

  @override
  Object? get(String key) => _get(key, _app.get);
  @override
  bool? getBool(String key) => _get(key, _app.getBool);
  @override
  int? getInt(String key) => _get(key, _app.getInt);
  @override
  double? getDouble(String key) => _get(key, _app.getDouble);
  @override
  String? getString(String key) => _get(key, _app.getString);
  @override
  List<String>? getStringList(String key) => _get(key, _app.getStringList);
  @override
  bool containsKey(String key) => _own.containsKey(key) ? _own[key] != null : _app.containsKey(key);
  @override
  Set<String> get keys => {
    for (final k in _app.keys) if (!_own.containsKey(k)) k,
    for (final MapEntry(:key, :value) in _own.entries) if (value != null) key,
  };

  @override
  Future<void> setBool(String key, bool value) => _set(key, value);
  @override
  Future<void> setInt(String key, int value) => _set(key, value);
  @override
  Future<void> setDouble(String key, double value) => _set(key, value);
  @override
  Future<void> setString(String key, String value) => _set(key, value);
  @override
  Future<void> setStringList(String key, List<String> value) => _set(key, value);
  @override
  Future<void> remove(String key) => _set(key, null);
  @override
  Future<void> clear() async {
    for (final k in keys) {
      _own[k] = null;
    }
  }

  @override
  Future<void> reloadCache() async {}
}

class _Snapshots implements SnapshotStore {
  _Snapshots(this._app);

  final SnapshotStore _app;

  @override
  Future<Cached<Object?>?> read(String key) => _app.read(key);
  @override
  Future<void> write(String key, Object? body, {required DateTime at}) async {}
  @override
  Future<void> remove(String key) async {}
  @override
  Future<void> clear() async {}
}

class _Agenda implements AgendaStore {
  _Agenda(this._app);

  final AgendaStore _app;
  AgendaBook? _own;

  @override
  Future<AgendaBook> read() async => _own ?? await _app.read();
  @override
  Future<void> write(AgendaBook book) async => _own = book;
  @override
  Future<void> clear() async => _own = const AgendaBook();
}

class _Handins implements HandinStore {
  _Handins(this._app);

  final HandinStore _app;
  HandinBook? _own;

  @override
  Future<HandinBook> read() async => _own ?? await _app.read();
  @override
  Future<void> write(HandinBook book) async => _own = book;
  @override
  Future<void> clear() async => _own = const HandinBook();
}

class _Obe implements ObeStore {
  _Obe(this._app);

  final ObeStore _app;
  ObeBook? _own;

  @override
  Future<ObeBook> read() async => _own ?? await _app.read();
  @override
  Future<void> write(ObeBook book) async => _own = book;
  @override
  Future<void> clear() async => _own = const ObeBook();
}
