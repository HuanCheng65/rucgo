/// 「日历同步」的状态与时机：什么时候取课表与考试、写进系统日历，失败了怎么办。
///
/// 时机有四个：
/// - 打开 App、登录以后（见 [CalendarSyncObserver] 与 [signInEpochProvider]）：课表与
///   考试各看一次，存着的还新鲜就用存着的，不联网（见 [timetableMaxAge] 与 [Sources.exams]）。
///   课表页的课表不是 provider，旁观不到，所以这里自己取。
/// - 课表页、考试页取到新的数据时：直接拿那一份写，不再多打一次服务端。
/// - 自己添加的日程改了的时候。
/// - 打开开关、打开某一类时。
///
/// 失败了不打扰：记下原因给设置页显示，隔一阵自己再试（1、5、15、60 分钟）；要重新
/// 登录的不试，登录以后再同步。
library;

import 'dart:async';
import 'dart:developer' show log;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agenda/repeat.dart' show dateOf;
import '../calendar/calendar_plan.dart';
import '../calendar/calendar_port.dart';
import '../calendar/calendar_sync.dart';
import '../l10n/l10n.dart';
import '../net/http_client.dart';
import '../systems/graduate/timetable.dart';
import '../systems/portal/identity.dart';
import '../systems/portal/portal_repository.dart';
import '../systems/portal/schedule.dart' show CalendarNotes;
import '../systems/undergraduate/exams.dart';
import 'academic.dart';
import 'agenda.dart';
import 'dependencies.dart';
import 'identity.dart';
import 'sample_scope.dart';
import 'settings.dart';
import 'sources.dart';
import 'plugged.dart';
import 'plugins.dart' show pluginKernelProvider, serviceRevisionProvider;
import '../plugins/calendar_services.dart';
import '../plugins/kernel.dart';
import '../plugins/data_services.dart' show timetableData;

/// 读不懂、这次没照着写的东西，原样告诉用户。
sealed class CalendarSkipped {
  const CalendarSkipped();
}

/// 一条看着像调课、读不懂的校历。那天按原课表写了。
class SkippedMakeup extends CalendarSkipped {
  const SkippedMakeup(this.day, this.title);

  final DateTime day;
  final String title;
}

/// 一场时间读不懂的考试。日历里原有的那条没动。
class SkippedExam extends CalendarSkipped {
  const SkippedExam(this.course, this.time);

  final String course;
  final String time;
}

class CalendarSyncState {
  const CalendarSyncState({
    required this.on,
    required this.scopes,
    required this.lastSync,
    this.syncing = false,
    this.accessDenied = false,
    this.failure,
    this.skipped = const [],
  });

  final bool on;
  final Set<CalendarScope> scopes;
  final DateTime? lastSync;
  final bool syncing;

  /// 开着同步，系统里却没有日历权限（被拒，或者后来在系统设置里收回）。
  final bool accessDenied;

  /// 上一次同步失败的原因。成功一次就清掉。
  final Object? failure;

  final List<CalendarSkipped> skipped;

  CalendarSyncState copyWith({
    bool? on,
    Set<CalendarScope>? scopes,
    DateTime? lastSync,
    bool? syncing,
    bool? accessDenied,
    Object? Function()? failure,
    List<CalendarSkipped>? skipped,
  }) =>
      CalendarSyncState(
        on: on ?? this.on,
        scopes: scopes ?? this.scopes,
        lastSync: lastSync ?? this.lastSync,
        syncing: syncing ?? this.syncing,
        accessDenied: accessDenied ?? this.accessDenied,
        failure: failure == null ? this.failure : failure(),
        skipped: skipped ?? this.skipped,
      );
}

final calendarSyncProvider =
    NotifierProvider<CalendarSyncController, CalendarSyncState>(CalendarSyncController.new, name: 'calendarSync');

class CalendarSyncController extends Notifier<CalendarSyncState> {
  CalendarSync get _engine => ref.read(calendarEngineProvider);

  static const _backoff = [
    Duration(minutes: 1),
    Duration(minutes: 5),
    Duration(minutes: 15),
    Duration(hours: 1),
  ];

  Timer? _retry;
  int _failures = 0;
  bool _launched = false;

  /// 正在跑的那一次。又要同步时并进去：跑完再补一次，不并发。
  Future<void>? _running;
  bool _again = false;
  bool _againForced = false;

  /// 各类读不懂的东西，按类存，拼起来给界面。
  final _skipped = <CalendarScope, List<CalendarSkipped>>{};

  @override
  CalendarSyncState build() {
    final engine = ref.watch(calendarEngineProvider);
    ref.listen(signInEpochProvider, (_, _) => unawaited(syncAll(force: true)));
    // 改课表的插件变了，系统日历里的课跟着改。刚启动时那一次由 launched 管。
    for (final service in <Service>[timetableData, calendarScopes, calendarEventList]) {
      ref.listen(serviceRevisionProvider(service), (_, _) {
        if (_launched) unawaited(syncAll());
      });
    }
    ref.onDispose(() => _retry?.cancel());
    return CalendarSyncState(
      on: engine.on,
      scopes: {for (final s in CalendarScope.values) if (engine.scopeOn(s)) s},
      lastSync: engine.lastSync,
    );
  }

  /// 打开 App 后第一次知道是谁登录着。每个界面只来一次。
  void launched() {
    if (_launched) return;
    _launched = true;
    unawaited(syncAll());
  }

  /// 打开时先要权限；没给就不打开，由设置页说明怎么去开。返回最后开着没有。
  Future<bool> setOn(bool on) async {
    if (!on) {
      _retry?.cancel();
      await _engine.setOn(false);
      state = CalendarSyncState(on: false, scopes: state.scopes, lastSync: null);
      _skipped.clear();
      await _engine.removeCalendar();
      return false;
    }
    final port = _engine.port;
    var access = await port.access();
    if (access == CalendarAccess.notAsked) access = await port.request();
    if (access != CalendarAccess.granted) {
      state = state.copyWith(accessDenied: true);
      return false;
    }
    await _engine.setOn(true);
    state = state.copyWith(on: true, accessDenied: false);
    unawaited(syncAll());
    return true;
  }

  Future<void> setScope(CalendarScope scope, bool on) async {
    await _engine.setScopeOn(scope, on);
    state = state.copyWith(scopes: on ? {...state.scopes, scope} : ({...state.scopes}..remove(scope)));
    unawaited(syncAll());
  }

  /// 回到设置页时再看一眼权限：去系统设置里开了，提示要自己消失。
  Future<void> recheckAccess() async {
    final granted = await _engine.port.access() == CalendarAccess.granted;
    if (granted == !state.accessDenied) return;
    state = state.copyWith(accessDenied: !granted);
    if (granted && state.on) unawaited(syncAll());
  }

  /// 课表页取到了默认学期的新课表。
  void timetableFetched(Timetable timetable) {
    if (!_writes(CalendarScope.courses)) return;
    unawaited(_run(() => _courses(timetable)));
  }

  /// 考试页、磁贴取到了新的考试安排。
  void examsFetched(List<(ExamBatch, List<Exam>)> exams) {
    if (!_writes(CalendarScope.exams)) return;
    unawaited(_run(() => _exams(exams)));
  }

  /// 自己添加的日程读出来了、改了。
  void agendaChanged(StoredAgenda agenda) {
    if (!_writes(CalendarScope.personal)) return;
    unawaited(_run(() => _personal(agenda)));
  }

  /// 开着同步、开着这一类，也没有被应用整类代替。
  bool _writes(CalendarScope scope) =>
      state.on && state.scopes.contains(scope) && _kernel.get(calendarScopes, null).contains(scope);

  Kernel get _kernel => ref.read(pluginKernelProvider);

  Future<void> _apply(CalendarScope scope, List<PlannedEvent> events, {Set<String> keep = const {}}) async =>
      _engine.apply(
        scope,
        events.isEmpty ? events : await _kernel.call(calendarEventList, (scope: scope, events: events)),
        keep: keep,
        l10n: _l10n,
      );

  /// 几类都写一遍。存着的课表、校历、考试还新鲜就用存着的，[force] 时一律重取。
  Future<void> syncAll({bool force = false}) async {
    if (!state.on) return;
    if (_running != null) _againForced |= force;
    await _run(() async {
      for (final scope in CalendarScope.values) {
        if (!_writes(scope)) {
          _skipped.remove(scope);
          await _engine.apply(scope, const [], l10n: _l10n);
          continue;
        }
        switch (scope) {
          case CalendarScope.courses:
            await _courses(await _timetable(force: force), force: force);
          case CalendarScope.exams:
            if (force) ref.invalidate(examsProvider);
            await _exams(await freshOf(ref.container, examsProvider));
          case CalendarScope.personal:
            // 还没读出来：读出来时 [agendaChanged] 会写。读坏了就不动日历里已有的。
            if (ref.read(storedAgendaProvider).value case final agenda?) await _personal(agenda);
        }
      }
    });
  }

  Future<void> _run(Future<void> Function() job) async {
    if (_running case final running?) {
      _again = true;
      return running;
    }
    _retry?.cancel();
    state = state.copyWith(syncing: true);
    final done = _attempt(job);
    _running = done;
    try {
      await done;
    } finally {
      _running = null;
    }
    if (_again) {
      _again = false;
      final force = _againForced;
      _againForced = false;
      await syncAll(force: force);
    }
  }

  /// 失败就在这里接住：同步在背后跑，没有页面可以把错显示出来，所以记进状态给
  /// 设置页，过一阵再试。只有这一层接。
  Future<void> _attempt(Future<void> Function() job) async {
    try {
      await job();
      _failures = 0;
      // 跑到一半关掉了开关：日历已经删了，不记这一次。
      if (!_engine.on) {
        state = state.copyWith(syncing: false);
        return;
      }
      final now = DateTime.now();
      await _engine.markSynced(now);
      state = state.copyWith(
        syncing: false,
        lastSync: now,
        accessDenied: false,
        failure: () => null,
        skipped: [for (final s in CalendarScope.values) ...?_skipped[s]],
      );
    } on CalendarAccessDenied {
      // 没权限时再试也没用，等用户在系统设置里打开、回到设置页时再试。
      state = state.copyWith(syncing: false, accessDenied: true);
    } on SessionExpired catch (error) {
      // 要重新登录：再试也是去敲认证方，等登录以后（signInEpochProvider 一变）再同步。
      state = state.copyWith(syncing: false, failure: () => error);
    } catch (error, stack) {
      state = state.copyWith(syncing: false, failure: () => error);
      final delay = _backoff[_failures.clamp(0, _backoff.length - 1)];
      _failures++;
      _retry = Timer(delay, () => unawaited(syncAll()));
      // 断网是日常，记下就够；别的是真出了错，照常报出去，别处的未捕获错误怎么报
      // 它就怎么报。
      if (!isOffline(error)) {
        Zone.current.handleUncaughtError(error, stack);
      }
    }
  }

  L10n get _l10n => CalendarSync.l10nFor(ref.read(settingsProvider).locale);

  Future<Timetable> _timetable({required bool force}) async {
    final level = (await ref.read(accountProvider.future)).current.level;
    final source = ref.read(timetablesProvider(level == StudyLevel.undergraduate));
    if (!force) {
      if (await source.storedCurrent(DateTime.now()) case final stored?) return stored.timetable;
    }
    final terms = await source.terms();
    if (terms.isEmpty) throw StateError('课表来源没有给出任何学期');
    return (await source.timetable(source.defaultTerm(terms))).timetable;
  }

  Future<void> _courses(Timetable timetable, {bool force = false}) async {
    final monday = timetable.firstMonday;
    if (monday == null) {
      throw StateError('${timetable.term.code} 学期的课表推不出第一周的日期，展开不成日程');
    }
    // 校历与课表页取的是同一段：第一周的星期一到最后一周的星期日。
    final to = DateTime(monday.year, monday.month, monday.day + timetable.weekCount * 7 - 1);
    final portal = ref.read(portalRepositoryProvider);
    final stored = force ? null : await _storedNotes(portal, monday, to);
    final notes = stored ?? await portal.calendarNotes(from: monday, to: to);
    final adjustments = readAdjustments(notes, from: monday, to: to);
    await _apply(CalendarScope.courses, planCourses(timetable, adjustments, _l10n));
    _skipped[CalendarScope.courses] = [for (final u in adjustments.unreadable) SkippedMakeup(u.day, u.title)];
  }

  /// 存着的校历备注。没有、旧了、读不懂都是 null。
  Future<CalendarNotes?> _storedNotes(PortalRepository portal, DateTime from, DateTime to) async {
    try {
      final cached = await portal.cachedCalendarNotes(from: from, to: to);
      return cached != null && timetableFresh(cached.fetchedAt, DateTime.now()) ? cached.value : null;
    } on Object catch (error, stack) {
      log('读不出存着的校历，当作没有', name: 'calendar', error: error, stackTrace: stack);
      return null;
    }
  }

  Future<void> _personal(StoredAgenda agenda) =>
      _apply(CalendarScope.personal, planPersonal(agenda.events, dateOf(DateTime.now())));

  Future<void> _exams(List<(ExamBatch, List<Exam>)> exams) async {
    final plan = planExams(exams, _l10n);
    await _apply(CalendarScope.exams, plan.events, keep: {for (final u in plan.unreadable) u.key});
    _skipped[CalendarScope.exams] = [for (final u in plan.unreadable) SkippedExam(u.course, u.time)];
  }
}

/// 打开 App、取到考试安排时叫同步一声。旁观而不是自己 watch，理由同
/// `ReminderObserver`：不改变那些 provider 取数的时机。
final class CalendarSyncObserver extends ProviderObserver {
  const CalendarSyncObserver();

  @override
  void didAddProvider(ProviderObserverContext context, Object? value) => _seen(context, value);

  @override
  void didUpdateProvider(ProviderObserverContext context, Object? previousValue, Object? newValue) =>
      _seen(context, newValue);

  void _seen(ProviderObserverContext context, Object? value) {
    if (value is! AsyncData) return;
    final provider = context.provider;
    final container = context.container;
    // 不在通知回调里同步地读别的 provider：此刻容器正在更新这一个。
    void later(void Function(CalendarSyncController sync) job) => scheduleMicrotask(() {
          if (container.read(sampleDataProvider)) return;
          job(container.read(calendarSyncProvider.notifier));
        });

    if (provider == accountProvider) {
      later((sync) => sync.launched());
    } else if (provider == examsProvider) {
      final exams = value.value as List<(ExamBatch, List<Exam>)>;
      later((sync) => sync.examsFetched(exams));
    } else if (provider == storedAgendaProvider) {
      final agenda = value.value as StoredAgenda;
      later((sync) => sync.agendaChanged(agenda));
    }
  }
}
