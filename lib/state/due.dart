/// 到点要做的事：谁有事、什么时候做由各个来源说（[dueSources]），这里只管挑出该做的那一件、
/// 做不成再试几次、夜里顺延、算出下一次什么时候醒。不知道做的是什么：自动任务、每日简报、变化检查
/// 都是一个来源。
///
/// 一遍（[runDue]）只做一件。后台一次最多跑十分钟，几件挤在一遍里，排在后面的会被系统掐断；
/// 做完一件，按 [nextDue] 再约下一次醒来。什么时候叫、怎么叫见 `background/due_jobs.dart`。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' show log;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../background/isolate_lock.dart';
import '../net/http_client.dart' show SessionExpired;
import '../plugins/kernel.dart';
import 'assistant.dart' show assistantClockProvider;
import 'dependencies.dart';
import 'plugins.dart' show pluginKernelProvider;

/// 到点了的一件。
class DueWork {
  const DueWork({
    required this.key,
    required this.name,
    required this.due,
    required this.run,
    required this.giveUp,
    this.exact = false,
    this.until,
  });

  /// 在自己的来源里认这一件。
  final String key;

  /// 给人看的名字，写在后台记录与通知里。
  final String name;

  /// 本该什么时候做。同一次重试时不变，换了就算新的一次，重新数试过几回。
  final DateTime due;

  /// 要准时：夜里也做，排在别的前面。
  final bool exact;

  /// 在这以前都还值得做：试满 [dueTries] 次也不放手，隔久一点接着试。
  final DateTime? until;

  /// 做完才返回，自己记下做过了：下一遍看时不再给出这一次。抛错是没做成，过一会儿再试；登录过期
  /// （[SessionExpired]）与 [WaitsForUser] 不算试过。
  final Future<void> Function() run;

  /// 试满 [dueTries] 次、也过了 [until]，还是不行：记下不再做这一次，该告诉用户的告诉用户。
  final Future<void> Function(Object error) giveUp;
}

/// 要用户先去处理才做得成，如模型服务余额不足。[DueWork.run] 抛它：不算试过，过一会儿再试也没有用，
/// 等用户打开 App 时再试。
class WaitsForUser implements Exception {
  const WaitsForUser(this.cause);

  final Object cause;

  @override
  String toString() => '$cause';
}

/// 以后的一次。
typedef DueWake = ({DateTime at, bool exact, String key, String name});

/// 一个来源此刻的样子：到点了的，与以后最早的几次。
typedef DueLook = ({List<DueWork> due, List<DueWake> later});

/// 有事要到点做的一处。
class DueSource {
  const DueSource(this.id, {required this.look});

  final String id;

  /// 看一眼。只做记账这类马上就完的事，不联网、不调模型。
  final Future<DueLook> Function(ProviderContainer c) look;
}

String _sourceId(DueSource s) => s.id;

/// 全部来源。用户装的插件用不了。
const dueSources = ListMethod<void, DueSource>(
  'background.due@1',
  id: _sourceId,
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

/// 一件事至多试几次，[DueWork.until] 以前不限。
const dueTries = 3;

/// 没做成的过多久再试。准时的等不起，隔得短。
Duration _retryAfter(int tries, {required bool exact}) => exact
    ? const Duration(minutes: 1)
    : switch (tries) {
        1 => const Duration(minutes: 5),
        < dueTries => const Duration(minutes: 15),
        _ => const Duration(hours: 2),
      };

/// 登录过期的，等用户重新登录：打开 App 时会再试，这里只是隔一阵看一次。
const _signInRetry = Duration(hours: 2);

/// 等用户处理的，用户一直没打开 App 时多久看一次。
const _userRetry = Duration(days: 1);

/// 手机没有网时隔多久再试。叫醒本来就要等系统说有网，真的一直没网时不会每次都醒。
const _offlineRetry = Duration(minutes: 15);

/// 夜里不做不要求准时的事，等到几点。
const quietUntil = 6;

/// 马上有准时的要做时，不开始别的：一件要几分钟，会挡住它。
const _clearBefore = Duration(minutes: 5);

/// 试过几次记在这里，各 isolate 共用。
const dueLedgerKey = 'due.ledger';

/// 同一时刻只有一处在做。
const dueLock = 'rucgo.lock.due';

typedef _Try = ({DateTime due, int tries, DateTime at, DateTime retry});

class _Ledger {
  _Ledger(this.turn, this.tries);

  factory _Ledger.read(SharedPreferencesWithCache prefs) {
    final saved = prefs.getString(dueLedgerKey);
    if (saved == null) return _Ledger(0, {});
    final json = jsonDecode(saved) as Map<String, dynamic>;
    return _Ledger(json['turn'] as int, {
      for (final MapEntry(:key, :value) in (json['tries'] as Map<String, dynamic>).entries)
        key: (
          due: DateTime.parse((value as Map)['due'] as String),
          tries: value['tries'] as int,
          at: DateTime.parse(value['at'] as String),
          retry: DateTime.parse(value['retry'] as String),
        ),
    });
  }

  /// 每做一件加一：别的 isolate 据此知道存着的东西变过。
  int turn;
  final Map<String, _Try> tries;

  _Try? of(_Item item) => switch (tries[item.id]) {
    final t? when t.due == item.work.due => t,
    _ => null,
  };

  Future<void> save(SharedPreferencesWithCache prefs) => prefs.setString(
    dueLedgerKey,
    jsonEncode({
      'turn': turn,
      'tries': {
        for (final MapEntry(:key, :value) in tries.entries)
          key: {
            'due': value.due.toIso8601String(),
            'tries': value.tries,
            'at': value.at.toIso8601String(),
            'retry': value.retry.toIso8601String(),
          },
      },
    }),
  );
}

typedef _Item = ({String id, DueWork work});

/// 别的 isolate 做过事时，把设置重新读一遍，返回读没读。各 isolate 的设置是各自打开时读进内存的一份。
/// 没变就不重读：重读会盖掉正在写的设置。
final dueReloadProvider = Provider<Future<bool> Function()>(
  (ref) => () async {
    final prefs = ref.read(preferencesProvider);
    if (await SharedPreferencesAsync().getString(dueLedgerKey) == prefs.getString(dueLedgerKey)) return false;
    await prefs.reloadCache();
    return true;
  },
  name: 'dueReload',
);

/// 这一遍做了什么。
enum DueEnd {
  /// 没有该做的。
  idle,
  done,

  /// 没做成，还会再试。
  failed,

  /// 试满了次数，不再做这一次。
  gaveUp,

  /// 登录过期了。
  signInNeeded,

  /// 要用户先去处理，见 [WaitsForUser]。
  waiting,
}

class DueRun {
  const DueRun(this.end, {this.name, this.error, this.reloaded = false});

  final DueEnd end;
  final String? name;
  final Object? error;

  /// 别的 isolate 做过事，设置重新读过。
  final bool reloaded;
}

/// 下一次什么时候醒：[at] 是最早的一次；[exact] 是最早的一次准时的。
typedef DueNext = ({DateTime? at, DueWake? exact});

/// 本 isolate 里一遍接一遍。
Future<void> _tail = Future.value();
var _running = 0;

/// 这个 isolate 里正在做，或等着做。
bool get dueRunning => _running > 0;

/// 做一件到点了的事。
///
/// [awake]：用户开着 App，夜里也做。[again]：这一刻以前没做成的不等再试的时间，用户刚打开 App 时用。
/// [onlyExact]：只做准时的。[online] 为 false：手机这时没有网，没做成的不算试过。
Future<DueRun> runDue(
  ProviderContainer c, {
  bool awake = false,
  DateTime? again,
  bool onlyExact = false,
  bool online = true,
}) {
  _running++;
  final result = _tail.then((_) async => (await _look(c)).items.isEmpty ? const DueRun(DueEnd.idle) : await withIsolateLock(dueLock, () => _run(c, awake: awake, again: again, onlyExact: onlyExact, online: online)));
  _tail = result.then((_) {}, onError: (Object _) {});
  return result.whenComplete(() => _running--);
}

Future<DueRun> _run(
  ProviderContainer c, {
  required bool awake,
  required DateTime? again,
  required bool onlyExact,
  required bool online,
}) async {
  final reloaded = await c.read(dueReloadProvider)();
  final prefs = c.read(preferencesProvider);
  final clock = c.read(assistantClockProvider);
  final (:items, :later) = await _look(c);
  final ledger = _Ledger.read(prefs);
  // 已经不在名单里的不再记着。
  final ids = {for (final i in items) i.id};
  if (ledger.tries.keys.any((id) => !ids.contains(id))) {
    ledger.tries.removeWhere((id, _) => !ids.contains(id));
    await ledger.save(prefs);
  }

  final now = clock();
  final soon = later.any((w) => w.exact && w.at.difference(now) < _clearBefore);
  final ready = [
    for (final i in items)
      if (switch (ledger.of(i)) {
            final t? => !t.retry.isAfter(now) || (again != null && t.at.isBefore(again)),
            null => true,
          } &&
          (i.work.exact || (!onlyExact && !soon && (awake || now.hour >= quietUntil))))
        i,
  ]..sort((a, b) => a.work.exact == b.work.exact ? a.work.due.compareTo(b.work.due) : (a.work.exact ? -1 : 1));
  if (ready.isEmpty) return DueRun(DueEnd.idle, reloaded: reloaded);

  final item = ready.first;
  final work = item.work;
  final before = ledger.of(item);
  final tries = (before?.tries ?? 0) + 1;
  // 先记再做：做到一半进程没了，也算试过一次，不会一直重来。
  ledger
    ..turn += 1
    ..tries[item.id] = (due: work.due, tries: tries, at: now, retry: now.add(_retryAfter(tries, exact: work.exact)));
  await ledger.save(prefs);
  Future<void> settle(_Try? state) async {
    ledger.turn += 1;
    state == null ? ledger.tries.remove(item.id) : ledger.tries[item.id] = state;
    await ledger.save(prefs);
  }

  bool lasting() => work.until?.isAfter(clock()) ?? false;
  DueRun ended(DueEnd end, [Object? error]) => DueRun(end, name: work.name, error: error, reloaded: reloaded);
  // 已经试满：上一次做到一半进程没了，或过了 [DueWork.until]。
  if (tries > dueTries && !lasting()) {
    final error = StateError('试满了次数，没有做完');
    await work.giveUp(error);
    await settle(null);
    return ended(DueEnd.gaveUp, error);
  }
  try {
    await work.run();
    await settle(null);
    return ended(DueEnd.done);
  } on SessionExpired catch (error) {
    await settle((due: work.due, tries: tries - 1, at: now, retry: clock().add(_signInRetry)));
    return ended(DueEnd.signInNeeded, error);
  } on WaitsForUser catch (error) {
    await settle((due: work.due, tries: tries - 1, at: now, retry: clock().add(_userRetry)));
    return ended(DueEnd.waiting, error);
  } on Object catch (error, stack) {
    log('${item.id} 没做成', name: 'due', error: error, stackTrace: stack);
    if (!online) {
      await settle((due: work.due, tries: tries - 1, at: now, retry: clock().add(_offlineRetry)));
      return ended(DueEnd.failed, error);
    }
    if (tries < dueTries || lasting()) {
      await settle((due: work.due, tries: tries, at: now, retry: clock().add(_retryAfter(tries, exact: work.exact))));
      return ended(DueEnd.failed, error);
    }
    await work.giveUp(error);
    await settle(null);
    return ended(DueEnd.gaveUp, error);
  }
}

/// 下一次什么时候醒。已经到点、还没做的也算：现在就该醒，或到了再试的时候。
Future<DueNext> nextDue(ProviderContainer c) async {
  final now = c.read(assistantClockProvider)();
  final (:items, :later) = await _look(c);
  final ledger = _Ledger.read(c.read(preferencesProvider));
  DateTime max(DateTime a, DateTime b) => a.isAfter(b) ? a : b;
  final wakes = <DueWake>[
    for (final i in items)
      (at: max(ledger.of(i)?.retry ?? now, now), exact: i.work.exact, key: i.id, name: i.work.name),
    ...later,
  ]..sort((a, b) => a.at.compareTo(b.at));
  final exact = [for (final w in wakes) if (w.exact) w];
  DateTime settled(DueWake w) {
    if (w.exact) return w.at;
    var at = w.at;
    // 准时的那件前后让出来。
    for (final e in exact) {
      if (!e.at.isBefore(at) && e.at.difference(at) < _clearBefore) at = e.at.add(const Duration(minutes: 1));
    }
    return at.hour < quietUntil ? DateTime(at.year, at.month, at.day, quietUntil) : at;
  }

  final times = [for (final w in wakes) settled(w)]..sort();
  return (at: times.firstOrNull, exact: exact.firstOrNull);
}

Future<({List<_Item> items, List<DueWake> later})> _look(ProviderContainer c) async {
  final items = <_Item>[];
  final later = <DueWake>[];
  for (final source in c.read(pluginKernelProvider).get(dueSources, null)) {
    final look = await source.look(c);
    items.addAll([for (final w in look.due) (id: '${source.id}/${w.key}', work: w)]);
    later.addAll([for (final w in look.later) (at: w.at, exact: w.exact, key: '${source.id}/${w.key}', name: w.name)]);
  }
  return (items: items, later: later);
}
