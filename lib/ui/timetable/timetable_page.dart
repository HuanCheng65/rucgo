import 'dart:async';
import 'dart:developer' show log;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../agenda/repeat.dart';
import '../../agenda/school.dart';
import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../net/request_log.dart';
import '../../plugins/data_services.dart' show timetableData;
import '../../plugins/agenda_services.dart' show AgendaRange;
import '../../plugins/points.dart' show LessonProps;
import '../../state/academic.dart';
import '../../state/agenda.dart';
import '../../state/booking.dart';
import '../../state/calendar_sync.dart';
import '../../state/dependencies.dart';
import '../../state/identity.dart';
import '../../state/plugged.dart';
import '../../state/plugins.dart' show serviceRevisionProvider;
import '../../state/portal.dart';
import '../../systems/graduate/course_tints.dart';
import '../../systems/graduate/graduate_repository.dart';
import '../../systems/graduate/timetable.dart';
import '../../systems/graduate/timetable_source.dart';
import '../../systems/portal/identity.dart';
import '../../systems/portal/schedule.dart';
import '../agenda/agenda_actions.dart';
import '../agenda/event_editor.dart';
import '../agenda/event_sheet.dart';
import '../agenda/source_notes.dart';
import '../agenda/todo_sheet.dart';
import '../async_view.dart';
import '../entries.dart';
import '../failure.dart';
import '../format.dart';
import '../today/minute_clock.dart';
import 'course_sheet.dart';
import 'day_row.dart';
import 'schedule_plan.dart';
import 'schedule_timeline.dart';
import 'term_sheet.dart';

/// 「日程」页：课、考试、预约、自己添加的日程，与当天截止的待办。
///
/// 一天一行，上午、下午、晚上三栏，整个学期连同后面的假期一直往下滚，见 [ScheduleTimeline]。
/// 手机窄而长：按「星期 × 节次」排时一列不到七十像素，课名、教室都写不全，没课的格子却占着
/// 大半屏；转过来一栏宽出一倍，没有安排的日子只占矮矮一行。点日期在原地展开那一天，点标题看
/// 整个学期（[TermSheet]），换学期、本学期课程也在那里。
///
/// 骨架是课表：整学期的课一次取回（理由见 [GraduateRepository.timetable]），先画出来；
/// 当前学期的课以门户按周给的日程为准，调课、换教室在那里看得见，滚到哪几周取哪几周，见
/// [agendaSchoolWeekProvider]。课表推不出第一周是哪天的（[Timetable.firstMonday]），对不上
/// 日期，只画课。
///
/// 课表从哪里来按当前身份的培养层次定：研究生取研究生系统，本科（含校友）取本科
/// 教务。两边交出的是同一种课表，画法一样，见 [TimetableSource]。

/// 别处要日程去第几周（助手生成的「课表第 5 周」入口）。去了以后清掉。
final timetableWeekRequestProvider =
    NotifierProvider<TimetableWeekRequest, int?>(TimetableWeekRequest.new, name: 'timetableWeekRequest');

class TimetableWeekRequest extends Notifier<int?> {
  @override
  int? build() => null;

  void request(int week) => state = week;

  void clear() => state = null;
}

class TimetablePage extends ConsumerWidget {
  const TimetablePage({super.key, this.controller});

  /// 外壳给的滚动控制器：再点一次当前标签时由它滚回顶部。
  final ScrollController? controller;


  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(accountProvider);
    if (!account.showsValue) {
      return RucPage(
        controller: controller,
        title: L10n.of(context).tabTimetable,
        children: [
          RucAsync(
            value: account,
            onRetry: () => ref.invalidate(accountProvider),
            data: (_) => const SizedBox.shrink(),
          ),
        ],
      );
    }
    final undergraduate =
        account.requireValue.current.level == StudyLevel.undergraduate;
    return _TimetableView(
      // 换了来源就是另一张表，状态从头来。
      key: ValueKey(undergraduate),
      controller: controller,
      source: ref.watch(timetablesProvider(undergraduate)),
    );
  }
}

/// 状态留在这一页里，不进共享的 provider：先画磁盘缓存、再联网替换、失败时旧表与
/// 失败同时说，这套次序只有这一页用，拆出去只是把同一段逻辑挪个地方。
class _TimetableView extends ConsumerStatefulWidget {
  const _TimetableView({super.key, required this.source, this.controller});

  final TimetableSource source;
  final ScrollController? controller;

  @override
  ConsumerState<_TimetableView> createState() => _TimetablePageState();
}

/// 屏幕上正显示的那一份：学期清单、课表，以及它是什么时候取回来的。
class _Shown {
  const _Shown(this.terms, this.loaded, this.fetchedAt);

  final List<Term> terms;
  final TermTimetable loaded;

  Timetable get timetable => loaded.timetable;
  CourseTints get tints => loaded.tints;

  /// 取回来的时间。缓存顶上来的那一份可能是几天前的，要如实说出来。
  final DateTime fetchedAt;
}

class _TimetablePageState extends ConsumerState<_TimetableView> {
  /// 屏幕上那一份。可能来自缓存，也可能是刚取回来的。
  _Shown? _shown;

  /// 最近一次**跑完**的刷新结果，还没跑完过一次时为 null。
  ///
  /// **与 [_shown] 是两件事**：缓存顶着课表画出来的同时，刷新可能已经失败——把两者
  /// 合成一个状态，就只能在「显示旧课表」与「显示错误」之间二选一，而这两件事该同时
  /// 说。**正在跑的那一次不算数**：正在刷新不代表屏幕上这份是旧的，否则每次下拉刷新
  /// 都会闪一下「…更新」。
  AsyncValue<void>? _refresh;

  /// 正在联网刷新。
  bool _refreshing = false;

  /// 打开时停在哪一周，null 是今天。
  int? _week;

  /// 换了学期、换了起点就是另一条时间线，滚动位置从头来。
  final _timeline = GlobalKey<ScheduleTimelineState>();

  /// 顶栏写着的第几周，与「今天」出不出来。由时间线写。
  final _topWeek = ValueNotifier(1);
  final _away = ValueNotifier(false);

  /// 滚到过的几周，写成那周的星期一。门户的日程按周取，没滚到的不取；取过的一直留着。
  final _live = <DateTime>{};

  late DateTime _now = DateTime.now();
  late final _clock = ForegroundMinuteClock(() => setState(() => _now = DateTime.now()));

  ScrollController? _ownController;
  ScrollController get _controller => widget.controller ?? (_ownController ??= ScrollController());

  /// 屏幕上那份校历备注，可能来自缓存。取不到就是空的——**空的意思是「这学期没有
  /// 需要标的日子」，所以取不到时必须另外说一句**，见 [_notesFailure]。
  CalendarNotes _shownNotes = const CalendarNotes.empty();

  /// 最近一次**跑完**的校历刷新结果，与 [_refresh] 是同一套写法。
  AsyncValue<void>? _notesRefresh;

  /// [_shownNotes] 对应的是哪一段日期。
  (DateTime, DateTime)? _notesRange;

  /// [_shownNotes] 是什么时候取的。没有是 null。
  DateTime? _notesAt;

  /// 正在取的是哪一段。课表分两步画（先缓存后联网），两步都会来要校历——没有这个
  /// 记号，第一次进页面会为同一个学期打两次服务端。
  (DateTime, DateTime)? _notesLoadingRange;

  @override
  void initState() {
    super.initState();
    _load(null);
    // 在别处登录完成后，课表与校历一起重取。
    ref.listenManual(
        signInEpochProvider, (_, _) => _load(_wanted, restart: true, force: true));
    // 课表不经 SourceLedger，网络回来、回到前台要自己接着取。
    _answers = requestLog.answers.listen(_networkBack);
    _lifecycle = AppLifecycleListener(onResume: () {
      // 要登录的，再取也是一样；登录以后上面会重取。
      if (_refresh?.error is! SessionExpired) unawaited(_load(_wanted));
    });
    // 改课表的插件装上、撤掉、改了主意：照存着的原样重画，不联网，也不翻页。
    ref.listenManual(serviceRevisionProvider(timetableData), (_, _) => unawaited(_replug()));
    if (widget.controller case final TabScrollController tab) tab.home = _goHome;
    // 课表已经画出来时立刻过去；还没有的，等课表到了由 [_weekFor] 接着办。
    ref.listenManual(timetableWeekRequestProvider, (_, week) {
      final shown = _shown;
      if (week == null || shown == null) return;
      final to = _weekFor(shown.timetable);
      if (to == null) return;
      // 刚切过来的这一帧时间线可能还没挂上。
      WidgetsBinding.instance.addPostFrameCallback((_) => _timeline.currentState?.goWeek(to));
    });
  }

  late final StreamSubscription<HostAnswer> _answers;
  late final AppLifecycleListener _lifecycle;

  /// 在别处选过的学期，没选过是 null（默认学期）。没取到时屏幕上没有课表，重试靠它才知道要
  /// 的是哪个学期。
  Term? _picked;

  /// 重取时要哪个学期：屏幕上这个，屏幕上没有就是刚才选的那个。
  Term? get _wanted => _shown?.timetable.term ?? _picked;

  /// 上一次因为没网失败时一共发出过多少个请求，以及那以后有没有因为别的主机有回应试过一次。
  /// 规则与 `SourceLedger.networkBack` 一样：学校自己坏了时，别的主机一直好好的也不反复敲它。
  int _failedAfter = 0;
  bool _nudged = false;

  void _networkBack(HostAnswer answer) {
    final error = _refresh?.error;
    if (_refreshing || error == null || !isOffline(error) || answer.sent <= _failedAfter) return;
    if (!answer.recovered) {
      if (_nudged) return;
      _nudged = true;
    }
    // 回应是同步报来的，可能正在画这一帧。
    scheduleMicrotask(() {
      if (mounted) unawaited(_load(_wanted));
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _clock.syncVisibility(context);
  }

  @override
  void dispose() {
    if (widget.controller case final TabScrollController tab when tab.home == _goHome) tab.home = null;
    unawaited(_answers.cancel());
    _lifecycle.dispose();
    _clock.dispose();
    _ownController?.dispose();
    _topWeek.dispose();
    _away.dispose();
    super.dispose();
  }

  /// 再点一次「日程」标签。
  void _goHome() => _timeline.currentState?.goToday();

  /// 课表到手后落在哪一周：别处要了某一周就去那一周（并清掉这个要求），否则是今天（null）。
  int? _weekFor(Timetable timetable) {
    final requested = ref.read(timetableWeekRequestProvider);
    if (requested != null) {
      ref.read(timetableWeekRequestProvider.notifier).clear();
      _heldWeek = requested;
    }
    return _heldWeek?.clamp(1, math.max(1, _weeks(timetable)));
  }

  /// 当前学期结束以后再往后排几周：假期里也有考试、预约与自己的安排。
  static const _afterTerm = 12;

  /// 看的是当前学期。门户的日程、学期后面的几周只对它有意义。
  bool _isCurrent(Timetable timetable) {
    final terms = _shown?.terms;
    return terms == null || widget.source.defaultTerm(terms).code == timetable.term.code;
  }

  /// 一共排几周。
  int _weeks(Timetable timetable) =>
      teachingWeeksOf(timetable, _shownNotes) + (timetable.firstMonday != null && _isCurrent(timetable) ? _afterTerm : 0);

  /// 没有课的学期没有第一周可言：从本周起按日期看。有课而推不出第一周的，随便给一个星期一
  /// （[_nowhere]），只用来排版，不写出来。
  static Timetable _dated(Timetable timetable) => timetable.firstMonday != null
      ? timetable
      : Timetable(
          term: timetable.term,
          courses: timetable.courses,
          meetings: timetable.meetings,
          periodPlans: timetable.periodPlans,
          firstMonday: timetable.meetings.isEmpty ? mondayOf(DateTime.now()) : _nowhere,
        );

  static final _nowhere = DateTime(2001);

  /// 这一次加载里已经按要求去了的那一周。课表分两步画（先缓存后联网），第二步不该
  /// 又把它带回今天。这一次加载结束就不再作数。
  int? _heldWeek;

  /// 正在跑的那一次加载，以及它要的是哪个学期（null 是默认学期）。
  ///
  /// 加载没跑完时再要同一个学期（下拉刷新、登录完成、点重试），**接着等这一次**，
  /// 不再另起一条：两条链各发一遍请求，先回来的会被后回来的覆盖，而且两条都卡住时
  /// 屏幕上就是两个圈（2026-12-01 内测截图）。
  Future<void>? _inFlight;
  String? _inFlightTerm;

  /// 正在跑的那一次已经在联网了。
  bool _online = false;

  /// 第几次加载。换学期会另起一次，旧的那次回来时已经不是最新的，结果不能再上屏。
  int _generation = 0;

  /// 联网那一步最多等多久。
  ///
  /// 正常要七八个请求（学期清单两个、课表四个，凭据过期时还要无头 WebView 去教务
  /// 重新领一次），慢网下二三十秒是有的；再久就是卡住了。等不到时如实说，屏幕上有
  /// 缓存的继续显示缓存。
  static const _deadline = Duration(seconds: 45);

  /// 下拉刷新正转着圈。这时正文里不再另摆一个加载圈。
  bool _pulling = false;

  Future<void> _pull(Term? term) async {
    setState(() => _pulling = true);
    try {
      await _load(term, force: true);
    } finally {
      if (mounted) setState(() => _pulling = false);
    }
  }

  /// [restart] 为 true 时不接着等正在跑的那次，另起一次：登录刚完成，正在跑的那次
  /// 多半就卡在等登录上。
  ///
  /// 存着的还新鲜（[timetableMaxAge]）就不联网。[force] 时一定联网：下拉刷新、点刷新、
  /// 点重试。
  Future<void> _load(Term? term, {bool restart = false, bool force = false}) {
    final running = _inFlight;
    if (!restart &&
        running != null &&
        (!force || _online) &&
        (term == null || term.code == _inFlightTerm)) {
      return running;
    }
    final generation = ++_generation;
    if (term != null) _picked = term;
    _inFlightTerm = term?.code;
    _online = false;
    final future = _loadOnce(term, generation, force).catchError((Object error, StackTrace stack) {
      // 哪一步意外抛了都要把圈收起来、把错摆出来；漏掉一处，页面就永远转圈。
      if (mounted && _generation == generation) {
        setState(() {
          _refreshing = false;
          _refresh = AsyncError(error, stack);
        });
      }
    }).whenComplete(() {
      if (_generation == generation) _inFlight = null;
    });
    _inFlight = future;
    return future;
  }

  Future<void> _loadOnce(Term? term, int generation, bool force) async {
    final source = widget.source;
    setState(() => _refreshing = true);
    bool current() => mounted && _generation == generation;

    // 第一步：把存着的那份先画出来。没网时这就是全部；有网时它顶到新的回来为止，
    // 省掉一次空屏。
    //
    // 缓存读不出来（存的那份按现在的解析读不懂了）就当没有缓存，接着联网。先前是
    // 照常抛出，可抛出去就没人把 [_refreshing] 放下，页面永远转圈，联网那一步也
    // 根本没发。
    Future<T?> stored<T>(Future<T?> read) async {
      try {
        return await read;
      } on Object catch (error, stack) {
        log('读不出存着的课表，当作没有', name: 'timetable', error: error, stackTrace: stack);
        return null;
      }
    }

    final cachedTerms = await stored(source.cachedTerms());
    if (!current()) return;
    final terms = cachedTerms?.value ?? _shown?.terms;
    final chosen = term ??
        (terms == null || terms.isEmpty ? null : source.defaultTerm(terms));
    if (chosen != null &&
        terms != null &&
        _shown?.timetable.term.code != chosen.code) {
      final cached = await stored(source.cachedTimetable(chosen));
      if (!current()) return;
      setState(() {
        // 换学期时，上一个学期的表必须先撤下来。留着它，万一新学期既没缓存又取不
        // 到，屏幕上就是一份挂着别的学期名字的课表——那比空白坏得多。
        _shown = cached == null
            ? null
            : _Shown(terms, cached.value, cached.fetchedAt);
        _live.clear();
        if (cached != null) _week = _weekFor(cached.value.timetable);
      });
    }

    // 缓存顶上来的表也要标。等联网那一步回来再取校历的话，第一屏总是先画一张
    // 没有备注的表，一秒后再冒出来。
    final onScreen = _shown;
    if (onScreen != null) unawaited(_loadNotes(onScreen.timetable, force: force));

    final now = DateTime.now();
    if (!force &&
        onScreen != null &&
        onScreen.timetable.term.code == chosen?.code &&
        cachedTerms != null &&
        timetableFresh(cachedTerms.fetchedAt, now) &&
        timetableFresh(onScreen.fetchedAt, now)) {
      setState(() {
        _refreshing = false;
        _refresh = const AsyncData(null);
      });
      _heldWeek = null;
      return;
    }

    // 第二步：联网要新的。
    _online = true;
    final fresh = await AsyncValue.guard(() => () async {
      final terms = await source.terms();
      if (terms.isEmpty) {
        throw StateError('课表来源没有给出任何学期');
      }
      // 默认学期由来源决定，不自己按日期推——放假与学期交界那几周，「现在是哪个
      // 学期」并没有一个算得出来的答案，两个系统的网页也都是取服务端说的当前学期。
      final pick = term ?? source.defaultTerm(terms);
      return _Shown(terms, await source.timetable(pick), DateTime.now());
    }().timeout(_deadline));

    if (!current()) return;
    setState(() {
      _refreshing = false;
      switch (fresh) {
        case AsyncData(value: final shown):
          // 屏幕上没有、或换了一段日子时才重新落位；只是换成新的，停在哪还在哪。
          _week = _weekFor(shown.timetable);
          _shown = shown;
          _refresh = const AsyncData(null);
          _nudged = false;
        case AsyncError(:final error, :final stackTrace):
          _refresh = AsyncError(error, stackTrace);
          _failedAfter = requestLog.sent;
        case AsyncLoading():
          throw StateError('AsyncValue.guard 不会返回加载中');
      }
    });

    // 默认学期的新课表顺手写进系统日历；翻看别的学期不算。
    if (fresh case AsyncData(value: final shown)
        when shown.timetable.term.code == source.defaultTerm(shown.terms).code) {
      ref.read(calendarSyncProvider.notifier).timetableFetched(shown.timetable);
      // 别处从存着的课表算（「下次课前」、补课）的，换成新的这一份。
      ref.invalidate(storedTermProvider);
    }

    _heldWeek = null;
    final loaded = _shown;
    if (loaded != null) await _loadNotes(loaded.timetable);
  }

  Future<void> _replug() async {
    final shown = _shown;
    if (shown == null) return;
    final cached = await widget.source.cachedTimetable(shown.timetable.term);
    // 这期间换了学期、取到了新的，就不用管了：那一份已经照新的插件改过。
    if (!mounted || cached == null || !identical(_shown, shown)) return;
    setState(() => _shown = _Shown(shown.terms, cached.value, shown.fetchedAt));
  }

  /// 取这学期的校历备注。
  ///
  /// 与课表分开取、分开失败：两边是两个系统，门户下线时课表照样该画出来。手上的还新鲜
  /// 就不联网，除非 [force]。
  Future<void> _loadNotes(Timetable timetable, {bool force = false}) async {
    final monday = timetable.firstMonday;
    // 推不出第一周的日期就无从对应哪一天，那时表头上本来也不写日期。
    if (monday == null) {
      setState(() {
        _shownNotes = const CalendarNotes.empty();
        _notesRefresh = null;
        _notesRange = null;
        _notesLoadingRange = null;
      });
      return;
    }

    final range = (monday, monday.add(Duration(days: timetable.weekCount * 7 - 1)));
    if (_notesLoadingRange == range) return;
    _notesLoadingRange = range;

    final portal = ref.read(portalRepositoryProvider);
    if (_notesRange != range) {
      setState(() {
        // 换了学期，上学期的假期不能留在新学期的表上。
        _shownNotes = const CalendarNotes.empty();
        _notesAt = null;
        _notesRefresh = null;
        _notesRange = range;
      });
      final cached =
          await portal.cachedCalendarNotes(from: range.$1, to: range.$2);
      if (!mounted || _notesRange != range) return;
      if (cached != null) {
        setState(() {
          _shownNotes = cached.value;
          _notesAt = cached.fetchedAt;
        });
      }
    }
    if (_notesAt case final at? when !force && timetableFresh(at, DateTime.now())) {
      _notesLoadingRange = null;
      return;
    }

    final fresh = await AsyncValue.guard(
        () => portal.calendarNotes(from: range.$1, to: range.$2));
    if (!mounted || _notesRange != range) return;
    setState(() {
      _notesLoadingRange = null;
      switch (fresh) {
        case AsyncData(value: final notes):
          _shownNotes = notes;
          _notesAt = DateTime.now();
          _notesRefresh = const AsyncData(null);
        case AsyncError(:final error, :final stackTrace):
          _notesRefresh = AsyncError(error, stackTrace);
        case AsyncLoading():
          throw StateError('AsyncValue.guard 不会返回加载中');
      }
    });
  }

  /// 登录完成后的重取由 [initState] 里那个监听做，这里只管唤起登录。
  void _signIn(RemoteSystem system) => signIn(context, ref, system);

  Future<void> _refreshAll() async {
    ref.invalidate(weekScheduleProvider);
    for (final monday in _live) {
      ref.invalidate(scheduleWeekProvider(monday));
    }
    ref.invalidate(examsProvider);
    ref.invalidate(myReservationsProvider);
    await _pull(_wanted);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final shown = _shown;
    if (shown == null) {
      return RucPage(
        controller: _controller,
        title: l10n.tabTimetable,
        large: false,
        barChild: _BarTitle(title: l10n.tabTimetable),
        onRefresh: _refreshAll,
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, Gap.xxl),
        children: [RucSwitcher(child: KeyedSubtree(key: ValueKey(_blankState), child: _blank(l10n)))],
      );
    }

    final timetable = _dated(shown.timetable);
    final plan = _plan(shown, timetable);
    return RucPage(
      title: l10n.tabTimetable,
      large: false,
      // 标题写着滚到了第几周，一直在。
      keepBar: true,
      barChild: ValueListenableBuilder(
        valueListenable: _topWeek,
        builder: (context, week, _) {
          final monday = plan.mondayOfWeek(week), sunday = addDays(monday, 6);
          final month = !plan.dated
              ? null
              : monday.month == sunday.month
              ? l10n.scheduleMonth(monday)
              : l10n.scheduleMonths(monday, sunday);
          final name = plan.weekName(l10n, week);
          return _BarTitle(title: name ?? month!, meta: name == null ? null : month, onTap: () => _openTerm(plan));
        },
      ),
      actions: [
        // **刷新按钮只在屏幕上这份是旧的时候才出现。**一切正常时在学期概览里，常驻一个按钮只是
        // 多一件要看的东西。
        if (_stale)
          RucBarAction(
            icon: Icons.refresh,
            tooltip: l10n.actionRefresh,
            busy: _refreshing,
            onPressed: () => _load(shown.timetable.term, force: true),
          ),
        if (plan.dated) ...[
          RucBarTextAction(label: l10n.agendaToday, shown: _away, onPressed: _goHome),
          RucBarAction(
            icon: Icons.add_rounded,
            tooltip: l10n.agendaAdd,
            onPressed: () => EventEditor.add(context, _addDay(plan)),
          ),
        ],
      ],
      pinned: const DayPartHeads(),
      onRefresh: _refreshAll,
      scroller: TweenAnimationBuilder<double>(
        key: ValueKey((timetable.term.code, timetable.firstMonday)),
        tween: Tween(begin: 0, end: 1),
        duration: Motion.enter,
        curve: Motion.enterCurve,
        builder: (context, t, child) => Opacity(opacity: t, child: child),
        child: ScheduleTimeline(
          key: _timeline,
          plan: plan,
          now: _now,
          controller: _controller,
          notice: _notice(shown, timetable),
          intro: shown.timetable.courses.isEmpty ? Text(l10n.timetableEmpty, style: context.type.rowMeta) : null,
          onAdd: plan.dated ? (day, from, to) => EventEditor.add(context, day, from: from, to: to) : null,
          onSettled: _settled,
          week: _topWeek,
          away: _away,
          initialWeek: _week,
        ),
      ),
    );
  }

  /// 右上角添加时默认哪一天：正看着今天这一周就是今天，别的周是那一周的星期一。
  DateTime _addDay(SchedulePlan plan) {
    final today = dateOf(_now);
    return !_away.value || plan.weekOf(today) == _topWeek.value ? today : plan.mondayOfWeek(_topWeek.value);
  }

  void _settled(Set<int> weeks) {
    final shown = _shown;
    if (shown == null || !_isCurrent(shown.timetable)) return;
    final timetable = _dated(shown.timetable);
    if (timetable.firstMonday == _nowhere) return;
    final fresh = {for (final w in weeks) timetable.dayOf(week: w, weekday: 1)!}.difference(_live);
    if (fresh.isNotEmpty) setState(() => _live.addAll(fresh));
  }

  void _openTerm(SchedulePlan plan) {
    final shown = _shown!;
    showRucSheet<void>(
      context: context,
      builder: (_) => TermSheet(
        plan: plan,
        now: _now,
        week: _topWeek.value,
        terms: shown.terms,
        term: shown.timetable.term,
        courses: shown.timetable.courses.length,
        updated: formatUpdated(L10n.of(context), shown.fetchedAt),
        onWeek: (week) => _timeline.currentState?.goWeek(week),
        onTerm: (term) => unawaited(_load(term)),
        onCourses: _openCourses,
        onRefresh: () => unawaited(_refreshAll()),
      ),
    );
  }

  /// 本学期的课去「我的课程」，别的学期那里没有，列一张清单。
  void _openCourses() {
    final timetable = _shown!.timetable;
    if (_isCurrent(timetable)) {
      if (ref.read(appEntriesProvider).feature('myCourses') case final page?) return unawaited(page.open(context));
    }
    showRucSheet<void>(
      context: context,
      builder: (_) => CourseListSheet(timetable: timetable, onTap: (course) => _showCourse(timetable, course, null, 1)),
    );
  }

  /// 屏幕上这份是不是旧的：有课表在，而最近一次跑完的刷新没成功。
  bool get _stale =>
      _shown != null && _refresh != null && _refresh is! AsyncData;

  /// [_blank] 摆的是哪一种，换了一种才交替。
  Object? get _blankState => _refreshing || _refresh is! AsyncError && _refresh is! AsyncData
      ? (_refreshing && _pulling)
      : (_refresh.runtimeType, _refresh?.error);

  /// 一份都没有的时候：直接把刷新的状态摆出来。
  Widget _blank(L10n l10n) {
    // 下拉刷新的圈已经在转，正文里再摆一个就是两个圈。
    if (_refreshing) return _pulling ? const SizedBox.shrink() : RucMessage.loading();
    return switch (_refresh) {
        null || AsyncLoading() => RucMessage.loading(),
        AsyncData() => RucMessage(text: l10n.timetableEmpty),
        AsyncError(error: SessionExpired(:final system)) => RucNeedsLogin(
            system: system, onSignIn: () => _signIn(system)),
        AsyncError(:final error) => RucFailure(error: error, onRetry: () => _load(_wanted, force: true)),
      };
  }

  /// 屏幕上这份是什么时候取的。
  ///
  /// **旧课表这件事一定要说。**调过课、换过教室的话它就是错的，而一个红点说不出
  /// 「这份是哪天的」。刷新成功时不出现——那时它就是新的，不必每次都念一遍。
  Widget? _caption(L10n l10n) {
    final shown = _shown;
    if (!_stale || shown == null) return null;
    return Text(formatUpdated(l10n, shown.fetchedAt), style: context.type.rowMeta);
  }

  /// 刷新失败时那张要人动手的提示。
  ///
  /// **没网不进这里。**没网是日常，不是故障；那四行 `Failed host lookup` 每周要看
  /// 好几次，还把课表挤下去半屏，而今天上面那一行已经把该说的说了，右上角也有按钮。
  /// 其余的失败照旧原样显示——响应体变了、服务端报错、会话失效，看不到原文就查不
  /// 出来，那才是错误详情该在的场合。
  Widget? _failureNote(L10n l10n) => switch (_refresh) {
        null || AsyncLoading() || AsyncData() => null,
        AsyncError(error: SessionExpired(:final system)) => RucNeedsLogin(
            system: system, onSignIn: () => _signIn(system)),
        // 没网不进这里：[_caption] 已经说了这份是什么时候取的，右上角也有按钮。
        AsyncError(:final error) when isOffline(error) => null,
        AsyncError(:final error) => RucFailure(
            error: error,
            onRetry: () => _load(_shown!.timetable.term, force: true),
          ),
      };

  /// 校历没取到时，表下那一句。
  ///
  /// **必须说。**表上没有备注与「这学期没有需要标的日子」看起来一模一样，而十月
  /// 一日那一格照旧排着星期四的课。
  ///
  /// 只有一行，不用整块的失败状态：旁边那张表好好地画出来了，摆一个居中的「加载
  /// 失败」会让人以为是课表没取到。原始报错不在这里给——门户断了的话「今天」页的
  /// 日程卡片会整块失败，复制报错在那里。
  ///
  /// 没网不进这里，与 [_failureNote] 同一个理由。
  Widget? _notesFailure(L10n l10n, Timetable timetable) {
    // 要登录的由 [AgendaSourceNotes] 与别的来源合成一行说。
    final failed = switch (_notesRefresh) {
      AsyncError(:final error) => !isOffline(error) && error is! SessionExpired,
      _ => false,
    };
    if (!failed) return null;

    return Padding(
      padding: const EdgeInsets.only(top: Gap.s),
      child: Row(
        children: [
          Expanded(
            child: Text(
              // 手上还有一份存着的备注时，说的是另一件事：表上标着的东西还在，
              // 只是没能更新。这时说「未取到」，旁边却明明标着「学期开始」。
              _shownNotes.isEmpty
                  ? l10n.timetableCalendarFailed
                  : l10n.timetableCalendarStale,
              style: context.type.rowMeta,
            ),
          ),
          RucTextButton(label: l10n.actionRetry, onPressed: () => _loadNotes(timetable, force: true)),
        ],
      ),
    );
  }

  /// 哪里没取到，写在今天那一行里。都好好的时候什么都没有。
  Widget _notice(_Shown shown, Timetable timetable) {
    final l10n = L10n.of(context);
    final lines = {
      'caption': ?_caption(l10n),
      'failure': ?_failureNote(l10n),
      if (shown.timetable.firstMonday != null) 'notes': ?_notesFailure(l10n, shown.timetable),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 写在今天那一行最上面：出现与取好以后撤掉都有来有去，下面的课不会被一下子顶开。
        RucColumnChanges(
          children: [
            for (final MapEntry(:key, value: line) in lines.entries)
              Padding(key: ValueKey(key), padding: const EdgeInsets.symmetric(vertical: Gap.xs), child: line),
          ],
        ),
        if (timetable.firstMonday != _nowhere)
          AgendaSourceNotes(
            sources: ref.watch(agendaOthersProvider(_range(timetable))).sources,
            // 同一个认证方只给一个「登录」：课表自己已经在要的不再写。
            asked: {if (_refresh?.error case SessionExpired(:final system)) system.provider},
            also: [
              if (_notesRefresh?.error case SessionExpired(:final system))
                (system: system, name: l10n.agendaNameCalendar),
            ],
          ),
      ],
    );
  }

  AgendaRange _range(Timetable timetable) {
    final monday = timetable.firstMonday!;
    return (from: monday, to: addDays(monday, _weeks(timetable) * 7 - 1));
  }

  /// 课表推出来的整学期的课，记着上一次的：一分钟重画一次、展开一天都用不着重算。
  (Timetable, CalendarNotes, List<AgendaEvent>)? _derived;

  List<AgendaEvent> _fromTimetable(Timetable timetable, CalendarNotes notes, Map<String, String> names) {
    if (_derived case (final t, final n, final events) when identical(t, timetable) && identical(n, notes)) return events;
    final monday = timetable.firstMonday!;
    final events = schoolEvents(timetableDays(timetable, notes, monday, timetable.lastSunday(monday)), courseNames: names);
    _derived = (timetable, notes, events);
    return events;
  }

  /// 整个学期每一天有什么。
  SchedulePlan _plan(_Shown shown, Timetable timetable) {
    final monday = timetable.firstMonday!;
    final dated = monday != _nowhere;
    final palette = context.colors.courses;
    final classes = {for (final c in timetable.courses) c.className: c};
    CourseTask? courseOf(AgendaEvent e) =>
        e.kind == EventKind.course ? classes[e.series?.substring(courseId('').length)] : null;

    final notes = dated ? _shownNotes : const CalendarNotes.empty();
    // 门户按周给的，取到了哪几周就换掉哪几周。
    final given = {
      if (dated)
        for (final monday in _live) monday: ?ref.watch(agendaSchoolWeekProvider(monday)),
    };
    final events = [
      for (final e in _fromTimetable(shown.timetable.firstMonday == null ? timetable : shown.timetable, notes,
          {for (final c in timetable.courses) c.className: c.courseName}))
        if (!given.containsKey(mondayOf(e.start))) e,
      for (final week in given.values) ...week,
      if (dated) ...ref.watch(agendaOthersProvider(_range(timetable))).events,
    ];
    final calendar = <DateTime, List<String>>{};
    for (final e in events) {
      if (e.kind == EventKind.calendar) (calendar[dateOf(e.start)] ??= []).add(e.title);
    }

    // 用色板里的第几个；不是课的没有。
    int? tint(AgendaEvent e) => switch (courseOf(e)) {
      final course? => shown.tints.of(course.classCode) % palette.length,
      // 门户有、课表里没有的课。
      _ => e.kind == EventKind.course ? e.title.hashCode % palette.length : null,
    };
    LessonProps? lessonOf(AgendaEvent e, {bool tinted = true}) =>
        lessonOfEvent(e, timetable, courseOf(e), tint: tinted ? tint(e) : null, dated: dated);

    return SchedulePlan(
      firstMonday: monday,
      weeks: _weeks(timetable),
      teachingWeeks: teachingWeeksOf(timetable, notes),
      dated: dated,
      events: {
        for (final e in events)
          // 校历写在备注里，跨着两周的只留一份。
          if (e.kind != EventKind.calendar) e.id: e,
      }.values,
      todos: dated ? ref.watch(agendaTodosProvider).open : const [],
      notesOn: (day) => {...notes.on(day), ...?calendar[day]}.toList(),
      tintOf: (e) => switch (tint(e)) { final i? => palette[i], null => null },
      lessonOf: lessonOf,
      onEvent: (e) {
        final course = courseOf(e);
        if (!dated && course != null) {
          final week = timetable.weekOf(e.start)!;
          final at = lessonOf(e)?.fromPeriod;
          final meeting = timetable
              .on(week: week, weekday: e.start.weekday)
              .where((m) => m.classCode == course.classCode && m.fromPeriod == at)
              .firstOrNull;
          return _showCourse(timetable, course, meeting, week);
        }
        final lesson = lessonOf(e, tinted: false);
        showRucSheet<void>(
          context: context,
          builder: (_) => EventSheet(
            event: e,
            more: course == null ? const [] : courseFacts(L10n.of(context), timetable, course),
            course: course == null && lesson == null ? null : courseProps(course, lesson),
          ),
        );
      },
      onTodo: (todo) => todo.can.contains(AgendaCan.edit)
          ? unawaited(TodoSheet.open(context, todo))
          : unawaited(openAgendaItem(context, todo)),
    );
  }

  void _showCourse(Timetable timetable, CourseTask course, Meeting? meeting, int week) {
    showRucSheet<void>(
      context: context,
      builder: (_) => CourseSheet(timetable: timetable, course: course, meeting: meeting, week: week),
    );
  }
}

/// 顶栏里的标题：滚到了第几周、几月，点开是整个学期。
class _BarTitle extends StatelessWidget {
  const _BarTitle({required this.title, this.meta, this.onTap});

  final String title;
  final String? meta;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final text = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(title, style: t.pageTitle.copyWith(fontSize: 26)),
        if (meta case final meta?) ...[const SizedBox(width: Gap.s), Text(meta, style: t.label)],
        if (onTap != null) Icon(Icons.keyboard_arrow_down_rounded, size: 20, color: c.textTertiary),
      ],
    );
    final fitted = FittedBox(fit: BoxFit.scaleDown, alignment: AlignmentDirectional.centerStart, child: text);
    if (onTap == null) return Align(alignment: AlignmentDirectional.centerStart, child: fitted);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Semantics(
        button: true,
        hint: L10n.of(context).scheduleOverview,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            customBorder: rucShape(Radii.control),
            child: SizedBox(height: 44, child: fitted),
          ),
        ),
      ),
    );
  }
}
