import '../../plugins/points.dart';
import '../../plugins/ui.dart';
import 'dart:async';
import 'dart:developer' show log;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../systems/graduate/course_tints.dart';
import '../../systems/graduate/graduate_repository.dart';
import '../../systems/graduate/timetable_source.dart';
import '../../systems/graduate/timetable.dart';
import '../../state/calendar_sync.dart';
import '../../state/dependencies.dart';
import '../../state/identity.dart';
import '../../systems/portal/identity.dart';
import '../../systems/portal/schedule.dart';
import '../async_view.dart';
import '../failure.dart';
import '../format.dart';
import '../../state/plugged.dart';
import '../../state/plugins.dart' show serviceRevisionProvider;
import '../../plugins/data_services.dart' show timetableData;

/// 「课表」页。
///
/// 一屏两段：上面是选定那一周的「星期 × 节次」表，下面是本学期的课程清单——清单
/// 里包含**没有排课**的课（免修免考一类），表里没有它们的位置，但它们确实是这学期
/// 的选课记录。
///
/// 整学期的数据一次取回，翻周只在本地筛，不再打服务端。理由见
/// [GraduateRepository.timetable]。
///
/// 课表从哪里来按当前身份的培养层次定：研究生取研究生系统，本科（含校友）取本科
/// 教务。两边交出的是同一种课表，画法一样，见 [TimetableSource]。
/// 别处要课表翻到第几周（助手生成的「课表第 5 周」入口）。课表翻过去以后清掉。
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

  /// 按天看还是按周看。默认按周：打开课表先要的是这一周的全貌。
  bool _byDay = false;

  /// 按天看时选中的星期几。默认是今天。
  int _weekday = DateTime.now().weekday;

  /// 当前显示第几周。课表到手后落在今天所在的那一周。
  int _week = 1;

  /// 屏幕上那份校历备注，可能来自缓存。取不到就是空的——**空的意思是「这学期没有
  /// 需要标的日子」，所以取不到时必须另外说一句**，见 [_notesFailure]。
  CalendarNotes _shownNotes = const CalendarNotes.empty();

  /// 最近一次**跑完**的校历刷新结果，与 [_refresh] 是同一套写法。
  AsyncValue<void>? _notesRefresh;

  /// [_shownNotes] 对应的是哪一段日期。
  (DateTime, DateTime)? _notesRange;

  /// 正在取的是哪一段。课表分两步画（先缓存后联网），两步都会来要校历——没有这个
  /// 记号，第一次进页面会为同一个学期打两次服务端。
  (DateTime, DateTime)? _notesLoadingRange;

  @override
  void initState() {
    super.initState();
    _load();
    // 在别处登录完成后，课表与校历一起重取。
    ref.listenManual(
        signInEpochProvider, (_, _) => _load(_shown?.timetable.term, true));
    // 改课表的插件装上、撤掉、改了主意：照存着的原样重画，不联网，也不翻页。
    ref.listenManual(serviceRevisionProvider(timetableData), (_, _) => unawaited(_replug()));
    // 课表已经画出来时立刻翻过去；还没有的，等课表到了由 [_weekFor] 接着办。
    ref.listenManual(timetableWeekRequestProvider, (_, week) {
      final shown = _shown;
      if (week == null || shown == null) return;
      setState(() {
        _byDay = false;
        _week = _weekFor(shown.timetable);
      });
    });
  }

  /// 课表到手后落在哪一周：别处要了某一周就去那一周（并清掉这个要求），否则是今天
  /// 所在的那一周。
  int _weekFor(Timetable timetable) {
    final requested = ref.read(timetableWeekRequestProvider);
    if (requested != null) {
      ref.read(timetableWeekRequestProvider.notifier).clear();
      _heldWeek = requested;
    }
    final held = _heldWeek;
    if (held != null) return held.clamp(1, timetable.weekCount < 1 ? 1 : timetable.weekCount);
    return timetable.weekOf(DateTime.now()) ?? 1;
  }

  /// 这一次加载里已经按要求翻到的那一周。课表分两步画（先缓存后联网），第二步不该
  /// 又把它翻回今天所在的那一周。这一次加载结束就不再作数。
  int? _heldWeek;

  /// 正在跑的那一次加载，以及它要的是哪个学期（null 是默认学期）。
  ///
  /// 加载没跑完时再要同一个学期（下拉刷新、登录完成、点重试），**接着等这一次**，
  /// 不再另起一条：两条链各发一遍请求，先回来的会被后回来的覆盖，而且两条都卡住时
  /// 屏幕上就是两个圈（2026-12-01 内测截图）。
  Future<void>? _inFlight;
  String? _inFlightTerm;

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
      await _load(term);
    } finally {
      if (mounted) setState(() => _pulling = false);
    }
  }

  /// [restart] 为 true 时不接着等正在跑的那次，另起一次：登录刚完成，正在跑的那次
  /// 多半就卡在等登录上。
  Future<void> _load([Term? term, bool restart = false]) {
    final running = _inFlight;
    if (!restart &&
        running != null &&
        (term == null || term.code == _inFlightTerm)) {
      return running;
    }
    final generation = ++_generation;
    _inFlightTerm = term?.code;
    final future = _loadOnce(term, generation).catchError((Object error, StackTrace stack) {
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

  Future<void> _loadOnce(Term? term, int generation) async {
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
        if (cached != null) {
          _week = _weekFor(cached.value.timetable);
        }
      });
    }

    // 缓存顶上来的表也要标。等联网那一步回来再取校历的话，第一屏总是先画一张
    // 没有备注的表，一秒后再冒出来。
    final onScreen = _shown;
    if (onScreen != null) unawaited(_loadNotes(onScreen.timetable));

    // 第二步：联网要新的。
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
          _shown = shown;
          _week = _weekFor(shown.timetable);
          _refresh = const AsyncData(null);
        case AsyncError(:final error, :final stackTrace):
          _refresh = AsyncError(error, stackTrace);
        case AsyncLoading():
          throw StateError('AsyncValue.guard 不会返回加载中');
      }
    });

    // 默认学期的新课表顺手写进系统日历；翻看别的学期不算。
    if (fresh case AsyncData(value: final shown)
        when shown.timetable.term.code == source.defaultTerm(shown.terms).code) {
      ref.read(calendarSyncProvider.notifier).timetableFetched(shown.timetable);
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
  /// 与课表分开取、分开失败：两边是两个系统，门户下线时课表照样该画出来。
  Future<void> _loadNotes(Timetable timetable) async {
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
        _notesRefresh = null;
        _notesRange = range;
      });
      final cached =
          await portal.cachedCalendarNotes(from: range.$1, to: range.$2);
      if (!mounted || _notesRange != range) return;
      if (cached != null) setState(() => _shownNotes = cached.value);
    }

    final fresh = await AsyncValue.guard(
        () => portal.calendarNotes(from: range.$1, to: range.$2));
    if (!mounted || _notesRange != range) return;
    setState(() {
      _notesLoadingRange = null;
      switch (fresh) {
        case AsyncData(value: final notes):
          _shownNotes = notes;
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

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final shown = _shown;

    final hasWeeks = shown != null && shown.timetable.meetings.isNotEmpty;
    return RucPage(
      controller: widget.controller,
      title: l10n.tabTimetable,
      header: _caption(l10n),
      actions: [
        // **刷新按钮只在屏幕上这份是旧的时候才出现。**一切正常时下拉即可刷新，
        // 常驻一个按钮只是多一件要看的东西。
        if (_stale)
          RucBarAction(
            icon: Icons.refresh,
            tooltip: l10n.actionRefresh,
            busy: _refreshing,
            onPressed: () => _load(shown?.timetable.term),
          ),
        if (hasWeeks)
          RucBarAction(
            icon: _byDay ? Icons.grid_view_rounded : Icons.view_agenda_outlined,
            tooltip: _byDay ? l10n.timetableShowWeek : l10n.timetableShowDay,
            onPressed: () => setState(() => _byDay = !_byDay),
          ),
      ],
      // 周次条吸顶：往下翻到课程清单时，也看得到这是第几周、能直接翻周。
      pinned: hasWeeks
          ? TimetableHeader(
              timetable: shown.timetable,
              week: _week,
              onWeek: (week) => setState(() => _week = week),
            )
          : null,
      onRefresh: () => _pull(shown?.timetable.term),
      padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.xxl),
      children: [
        RucSwitcher(
          child: KeyedSubtree(
            key: ValueKey(shown != null),
            child: shown != null ? _body(shown) : _blank(l10n),
          ),
        ),
      ],
    );
  }

  /// 屏幕上这份是不是旧的：有课表在，而最近一次跑完的刷新没成功。
  bool get _stale =>
      _shown != null && _refresh != null && _refresh is! AsyncData;

  /// 一份都没有的时候：直接把刷新的状态摆出来。
  Widget _blank(L10n l10n) {
    // 下拉刷新的圈已经在转，正文里再摆一个就是两个圈。
    if (_refreshing) return _pulling ? const SizedBox.shrink() : RucMessage.loading();
    return switch (_refresh) {
        null || AsyncLoading() => RucMessage.loading(),
        AsyncData() => RucMessage(text: l10n.timetableEmpty),
        AsyncError(error: SessionExpired(:final system)) => RucNeedsLogin(
            system: system, onSignIn: () => _signIn(system)),
        AsyncError(:final error) => RucFailure(error: error, onRetry: _load),
      };
  }

  /// 标题底下那句注脚：屏幕上这份是什么时候取的。
  ///
  /// **旧课表这件事一定要说。**调过课、换过教室的话它就是错的，而一个红点说不出
  /// 「这份是哪天的」。刷新成功时不出现——那时它就是新的，不必每次都念一遍。
  ///
  /// 用的是短一档的时间写法：这里是注脚，不是正文，「02:17 更新」够了。
  Widget? _caption(L10n l10n) {
    final shown = _shown;
    if (!_stale || shown == null) return null;
    return Padding(
      padding: const EdgeInsets.only(top: Gap.xs),
      child: Text(
        formatUpdated(l10n, shown.fetchedAt),
        style: context.type.rowMeta,
      ),
    );
  }

  /// 刷新失败时那张要人动手的提示。
  ///
  /// **没网不进这里。**没网是日常，不是故障；那四行 `Failed host lookup` 每周要看
  /// 好几次，还把课表挤下去半屏，而标题下的注脚已经把该说的说了，右上角也有按钮。
  /// 其余的失败照旧原样显示——响应体变了、服务端报错、会话失效，看不到原文就查不
  /// 出来，那才是错误详情该在的场合。
  Widget? _failureNote(L10n l10n) => switch (_refresh) {
        null || AsyncLoading() || AsyncData() => null,
        AsyncError(error: SessionExpired(:final system)) => RucNeedsLogin(
            system: system, onSignIn: () => _signIn(system)),
        // 没网不进这里：标题下的注脚已经说了这份是什么时候取的，右上角也有按钮。
        AsyncError(:final error) when isOffline(error) => null,
        AsyncError(:final error) => RucFailure(
            error: error,
            onRetry: () => _load(_shown!.timetable.term),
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
    final (label, onPressed) = switch (_notesRefresh) {
      null || AsyncLoading() || AsyncData() => (null, null),
      AsyncError(:final error) when isOffline(error) => (null, null),
      AsyncError(error: SessionExpired(:final system)) => (
          l10n.actionLogin,
          () => _signIn(system)
        ),
      AsyncError() => (l10n.actionRetry, () => _loadNotes(timetable)),
    };
    if (label == null) return null;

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
          RucTextButton(label: label, onPressed: onPressed!),
        ],
      ),
    );
  }

  Widget _body(_Shown shown) {
    final l10n = L10n.of(context);
    final timetable = shown.timetable;
    final failure = _failureNote(l10n);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?failure,
        if (timetable.meetings.isEmpty)
          RucMessage(text: l10n.timetableEmpty)
        else ...[
          ?_notesFailure(l10n, timetable),
          // 按周、按天两种看法在原地淡入淡出：同一份课表换个摆法，不是去了别处。
          RucSwitcher(
            child: _byDay
                ? TimetableDayView(
              key: const ValueKey('day'),
              timetable: timetable,
              tints: shown.tints,
              notes: _shownNotes,
              week: _week,
              weekday: _weekday,
              onWeekday: (weekday) => setState(() => _weekday = weekday),
              onTap: (meeting) =>
                  _showCourse(timetable.courseOf(meeting), meeting),
            )
                : TimetableGrid(
              key: const ValueKey('week'),
              timetable: timetable,
              tints: shown.tints,
              notes: _shownNotes,
              week: _week,
              now: DateTime.now(),
              onWeek: (week) => setState(() => _week = week),
              onTap: (meeting) =>
                  _showCourse(timetable.courseOf(meeting), meeting),
            ),
          ),
        ],
        const SizedBox(height: Gap.xl),
        // 学期一学期才换一次，不占页面顶上；但要看得见，所以放在课程清单上面，
        // 而不是收进一个没有名字的菜单。
        _TermBar(
          terms: shown.terms,
          current: timetable.term,
          onPick: _load,
        ),
        const SizedBox(height: Gap.m - 2),
        _CourseList(
          timetable: timetable,
          onTap: (course) => _showCourse(course, null),
        ),
      ],
    );
  }

  void _showCourse(CourseTask course, Meeting? meeting) {
    showRucSheet<void>(
      context: context,
      builder: (_) => _CourseSheet(
          timetable: _shown!.timetable, course: course, meeting: meeting),
    );
  }
}

/// 学期选择。只有一行，点开是一张清单。
class _TermBar extends StatelessWidget {
  const _TermBar({
    required this.terms,
    required this.current,
    required this.onPick,
  });

  final List<Term> terms;
  final Term current;
  final void Function(Term) onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    return Material(
      color: c.surface,
      shape: rucShape(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: RucFieldRow(
        label: l10n.timetableTerm,
        value: current.name,
        onTap: () => showRucSheet<void>(
          context: context,
          builder: (sheet) => RucSheetFrame(
            title: l10n.timetableTerm,
            children: [
              RucSheetGroup(children: [
                for (final term in terms)
                  RucSheetOption(
                    label: term.name,
                    selected: term.code == current.code,
                    onTap: () {
                      Navigator.of(sheet).pop();
                      if (term.code != current.code) onPick(term);
                    },
                  ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}

/// 周次条：第几周与那一周的日期，右边是上一周、下一周。吸顶挂在顶栏下面，翻到课程
/// 清单时也在。
///
/// **翻周有看得见的按钮，不只靠手势。**表上能左右滑着翻，但按天看的时候没有那张
/// 表，只靠手势的话那一页就换不了周；而且一个看不见的手势本来就没人知道。
class TimetableHeader extends StatelessWidget {
  const TimetableHeader({
    super.key,
    required this.timetable,
    required this.week,
    required this.onWeek,
    this.now,
  });

  final Timetable timetable;
  final int week;

  /// 「现在」，用来判断是不是本周。测试里钉死，平时不传就是此刻。
  final DateTime? now;

  final void Function(int) onWeek;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final monday = timetable.dayOf(week: week, weekday: 1);
    final sunday = timetable.dayOf(week: week, weekday: 7);
    final thisWeek = timetable.weekOf(now ?? DateTime.now());

    return Padding(
      padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, Gap.l, Gap.m),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 「回到本周」挂在周次旁边，而且比周次那一行矮：它出现、消失都不改
                // 变这一条的高度，否则一出现下面整张表就往下跳一截。
                SizedBox(
                  // 行高定死为周次那一行的高度：周次为了让出位置缩小时，这一行
                  // 也不能跟着矮下去，否则布局照样会跳。
                  height: MediaQuery.textScalerOf(context)
                          .scale(t.heading.fontSize!) *
                      t.heading.height!,
                  child: Row(
                    children: [
                      // 调大了系统字号时两样并排放不下：周次缩一点，胶囊不动——它
                      // 要点得到。
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child:
                              Text(l10n.timetableWeek(week), style: t.heading),
                        ),
                      ),
                      if (thisWeek != null && thisWeek != week) ...[
                        const SizedBox(width: Gap.s),
                        _ThisWeekPill(
                          label: l10n.timetableToThisWeek,
                          onPressed: () => onWeek(thisWeek),
                        ),
                      ],
                    ],
                  ),
                ),
                if (monday != null && sunday != null)
                  Text(l10n.timetableWeekDates(monday, sunday), style: t.label),
              ],
            ),
          ),
          _RoundButton(
            icon: Icons.chevron_left_rounded,
            tooltip: l10n.timetablePreviousWeek,
            onPressed: week > 1 ? () => onWeek(week - 1) : null,
          ),
          const SizedBox(width: Gap.s - 2),
          _RoundButton(
            icon: Icons.chevron_right_rounded,
            tooltip: l10n.timetableNextWeek,
            onPressed:
                week < timetable.weekCount ? () => onWeek(week + 1) : null,
          ),
        ],
      ),
    );
  }
}

class _ThisWeekPill extends StatelessWidget {
  const _ThisWeekPill({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.surface,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: 5),
          child: Text(label, style: context.type.button),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return IconButton.filled(
      onPressed: onPressed,
      tooltip: tooltip,
      style: IconButton.styleFrom(
        backgroundColor: c.surface,
        foregroundColor: c.textPrimary,
        disabledBackgroundColor: c.surface.withValues(alpha: 0.5),
        fixedSize: const Size(44, 44),
      ),
      icon: Icon(icon, size: 22),
    );
  }
}

/// 一周一页，手指划到哪画到哪，松手吸附。
///
/// **一个手势管两件事，先滚后翻。**周一到周五正好铺满一屏，多出来的日子挂在右边；
/// 手指先把它们拉进来，到头之后继续拉，下一周就跟着手指推进来。没有多余列的那些
/// 周一开始就在头上，于是一划就翻——手感一致。
///
/// **横向位置与翻页进度是自己算的，不套 [PageView]，也不套横向的 [ScrollView]。**
/// 同轴嵌套时手势归内层，内层到头也不会把这一次拖动交出去；而外层若是 [PageView]，
/// 每一页还得先有个定死的高度，可这张表的表头会因为校历备注忽高忽低。两条路都堵死，
/// 索性把这一个自由度自己管起来：一次拖动落在 [_offset] 与 [_page] 两段上，先填满
/// 前一段，余量才进后一段。
class _WeekPager extends StatefulWidget {
  const _WeekPager({
    required this.week,
    required this.weekCount,
    required this.viewport,
    required this.stripWidth,
    required this.onWeek,
    required this.pageBuilder,
  });

  final int week;
  final int weekCount;

  /// 可视区有多宽，也就是一页的宽度。
  final double viewport;

  /// 某一周整条排开有多宽。比 [viewport] 宽的部分要靠横向拖动才看得到。
  final double Function(int week) stripWidth;

  final void Function(int week) onWeek;
  final Widget Function(int week) pageBuilder;

  @override
  State<_WeekPager> createState() => _WeekPagerState();
}

class _WeekPagerState extends State<_WeekPager>
    with SingleTickerProviderStateMixin {
  /// 松手后的那一段是弹簧：接过手指松开那一刻的速度，落点前慢下来。与「今天」
  /// 磁贴松手落位同一根弹簧（[Motion.spring]）。先前是定时长的减速曲线，起步速度
  /// 与手指对不上，甩得快时松手那一下像被拽住。
  late final AnimationController _settle = AnimationController.unbounded(vsync: this)
    ..addListener(_follow)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) _land();
    });

  /// 从外面换的周（点箭头、「回到本周」）：滑走的是原来那一周。为空时，跟着滑进
  /// 来的是相邻的那一周。
  int? _leaving;

  /// 每一周画好的那张表，拖动时直接拿来挪位置。
  ///
  /// **拖动的每一帧都只是平移，不该重建任何东西。**先前每一帧都调一遍
  /// [_WeekPager.pageBuilder]，两周的几十个课程块连同文字从头建一遍，表就跟不上
  /// 手指。外面的数据一变（换周、换学期、校历到了）就整个丢掉重建，见
  /// [didUpdateWidget]。
  final _pages = <int, Widget>{};

  Widget _pageOf(int week) => _pages.putIfAbsent(
      week, () => RepaintBoundary(child: widget.pageBuilder(week)));

  /// 当前这一周横向拖到哪了，0 是周一贴着左边。
  double _offset = 0;

  /// 翻页进度，−1 到 1。负数是下一周正从右边推进来。
  double _page = 0;

  double _settleTo = 0;

  /// 松手时翻过这么多就算翻页，否则弹回去。半页太迟钝，四分之一刚好。
  static const _commit = 0.25;

  /// 甩得够快就翻页，不必划够距离。
  static const _flingSpeed = 400.0;

  double get _maxOffset =>
      (widget.stripWidth(widget.week) - widget.viewport).clamp(0, double.infinity);

  /// 翻页要去的那一周，到头了就是 null。
  int? get _target {
    if (_leaving case final week?) return week;
    if (_page < 0) {
      return widget.week < widget.weekCount ? widget.week + 1 : null;
    }
    if (_page > 0) return widget.week > 1 ? widget.week - 1 : null;
    return null;
  }

  @override
  void didUpdateWidget(_WeekPager old) {
    super.didUpdateWidget(old);
    _pages.clear();
    if (old.week == widget.week || _landing) return;
    // 周次是从外面换的（点了箭头、或者「回到本周」）：新的一周从它所在的那一侧推
    // 进来，原来那一周往另一侧让出去。跳几周也只滑一页的距离，交代方向就够了。
    _settle.stop();
    _offset = 0;
    if (Motion.reduced(context)) {
      _page = 0;
      _leaving = null;
      return;
    }
    _leaving = old.week;
    // 往后翻，新的一周在右边（_page 为正时当前周画在右边一屏）。
    _page = widget.week > old.week ? 1.0 : -1.0;
    _settleTo = 0;
    _settle.value = _page;
    _settle.animateWith(SpringSimulation(Motion.spring, _page, 0, 0));
  }

  /// 正在把自己翻到的那一周报出去，这次换周不是从外面来的。
  bool _landing = false;

  @override
  void dispose() {
    _settle.dispose();
    super.dispose();
  }

  // 弹簧落定前会越过终点一丝，不让它越过一整页：越过去就露出两页之间的空隙。
  void _follow() => setState(() => _page = _settle.value.clamp(-1.0, 1.0));

  void _land() {
    final landed = _settleTo == 0 ? null : _target;
    setState(() {
      _page = 0;
      _leaving = null;
    });
    // 弹回来的那一次不要动横向位置：人只是把右边那几列拉了进来，没打算翻页，
    // 归零会把刚拉进来的又推回去。
    if (landed == null) return;
    _offset = 0;
    _landing = true;
    widget.onWeek(landed);
    _landing = false;
  }

  /// 回弹还没走完又拖了一下：停在半路，从那里接着拖。先前这一下会被吞掉，连着翻
  /// 两周时第二下没有反应。
  void _onStart(DragStartDetails details) {
    if (_settle.isAnimating) _settle.stop();
    // 从外面换周的那一下还没滑完就被按住：就当已经到了，从新的那一周接着拖。
    if (_leaving != null) {
      setState(() {
        _leaving = null;
        _page = 0;
      });
    }
  }

  void _onUpdate(DragUpdateDetails details) {
    var delta = -details.primaryDelta!;

    setState(() {
      // 先填横向那一段：往左拖先把右边的日子拉进来，往右拖先把它们送回去。
      if (_page == 0) {
        final moved = (_offset + delta).clamp(0.0, _maxOffset);
        delta -= moved - _offset;
        _offset = moved;
      }
      if (delta == 0) return;

      // 余量进翻页那一段。到头的方向上按三分之一算，拖得动但明显拉不走。
      final next = _page - delta / widget.viewport;
      _page = next.clamp(-1.0, 1.0);
      if (_target == null) _page = next.clamp(-1.0, 1.0) / 3;
    });
  }

  void _onEnd(DragEndDetails details) {
    if (_page == 0) return;
    final speed = -(details.primaryVelocity ?? 0);
    final flung = speed.abs() > _flingSpeed && speed.sign == -_page.sign;
    final go = _target != null && (_page.abs() > _commit || flung);

    _settleTo = go ? _page.sign : 0.0;
    if (Motion.reduced(context)) {
      _page = _settleTo;
      _land();
      return;
    }
    // 速度换成「每秒几页」，与 _page 同一个单位。
    final velocity = (details.primaryVelocity ?? 0) / widget.viewport;
    _settle.value = _page;
    _settle.animateWith(
        SpringSimulation(Motion.spring, _page, _settleTo, velocity));
  }

  @override
  Widget build(BuildContext context) {
    final width = widget.viewport;
    final incoming = _page == 0 ? null : _target;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      // **从手指按下的那一点起算。**认定是横滑之前手指要先走十几像素，默认那段不
      // 计入位移，于是表总比手指慢半拍；从按下处起算，第一个像素就跟上。
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: _onStart,
      onHorizontalDragUpdate: _onUpdate,
      onHorizontalDragEnd: _onEnd,
      child: ClipRect(
        child: Stack(
          // 两页底对齐。表头会因为校历备注一周高一周矮，顶对齐的话拖动过程中格子
          // 那一片会跟着上下错开，而左边钉着的节次列是按底边对上的。
          alignment: Alignment.bottomLeft,
          children: [
            Transform.translate(
              offset: Offset(_page * width, 0),
              child: _viewport(widget.week, _offset),
            ),
            if (incoming != null)
              Transform.translate(
                // 下一周从右边进来，上一周从左边进来。
                offset: Offset(_page * width + (_page < 0 ? width : -width), 0),
                child: _viewport(incoming, 0),
              ),
          ],
        ),
      ),
    );
  }

  /// 一页：宽度就是一屏，比一屏宽的那截裁掉，横向位置由 [dx] 决定。
  ///
  /// 借 [SingleChildScrollView] 只为了它那层会裁剪的视口——手势自己管，所以不让它
  /// 滚。直接摆一条比约束还宽的内容会撞上溢出报错，而 `OverflowBox` 要求高度是定
  /// 死的，这张表的高度恰恰是算出来的。
  Widget _viewport(int week, double dx) => SizedBox(
        width: widget.viewport,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          child: Transform.translate(
            offset: Offset(-dx, 0),
            child: _pageOf(week),
          ),
        ),
      );
}

/// 「星期 × 节次」表。
class TimetableGrid extends StatelessWidget {
  const TimetableGrid({
    super.key,
    required this.timetable,
    required this.tints,
    required this.notes,
    required this.week,
    required this.onWeek,
    required this.onTap,
    this.now,
  });

  final Timetable timetable;

  /// 「现在」。画今天那一列与当前时刻线用；测试里钉死，平时不传就是此刻。
  final DateTime? now;

  /// 每门课分到色板的哪一档，见 [CourseTints]。
  final CourseTints tints;

  /// 校历上的备注，标在对应那一天的表头下面，见 [CalendarNotes]。
  final CalendarNotes notes;

  final int week;

  /// 翻到第几周。表滑到头之后再滑一下就走这里，与周次那行的左右箭头同一个出口。
  final void Function(int) onWeek;

  final void Function(Meeting) onTap;

  /// 一节课占的高度。十来节要能一屏扫完，又要放得下课名与教室两行。
  static const _rowHeight = 56.0;

  /// 左边写节次那一列的宽度。只写第几节，时刻点开课程再看：一列四十像素写不下
  /// 「14:00」还要留出边距，挤在那里只是又一行小字。
  static const _gutter = 26.0;

  /// 一屏铺满几列。
  ///
  /// **列宽按这个数定死，不按这一周实际有几列均分。**均分的话，有周末课或周末
  /// 备注的那几周一翻过去整张表就重排一次，同一学期的课表每周宽窄不同。现在
  /// 无论哪一周，打开看到的都是周一到周五铺满一屏，多出来的日子挂在右边。
  static const _visibleColumns = 5;

  @override
  Widget build(BuildContext context) {
    final periods = _periods(timetable);
    final rows = _rowRange(timetable, periods);

    return LayoutBuilder(builder: (context, constraints) {
      final columnWidth = (constraints.maxWidth - _gutter) / _visibleColumns;

      return Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          SizedBox(
            key: const ValueKey('timetable-gutter'),
            width: _gutter,
            // **节次这一列钉在左边，不跟着横向滚。**滑去看周末时把「第 7 节
            // 14:00」也带走的话，右边那几列就成了一格格没有刻度的方块。
            //
            // 底对齐是为了不必去量表头有多高：这一列没有表头，把它压到底，正好与
            // 格子一行行对上。有校历备注的那几天会把表头顶高一截，量出来的高度每
            // 周都不同。
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final period in rows)
                  SizedBox(
                    height: _rowHeight,
                    child: Center(
                      child: Text('${period.index}',
                          style: context.type.cellMeta),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _WeekPager(
              week: week,
              weekCount: timetable.weekCount,
              viewport: constraints.maxWidth - _gutter,
              stripWidth: (week) => columnWidth * _weekdays(week).length,
              onWeek: onWeek,
              pageBuilder: (week) => _page(context, week, rows, columnWidth),
            ),
          ),
        ],
      );
    });
  }

  /// 某一周的那一整条：表头加格子。比一屏宽时右边那截要拖进来。
  Widget _page(
      BuildContext context, int week, List<Period> rows, double columnWidth) {
    final weekdays = _weekdays(week);

    return SizedBox(
      width: columnWidth * weekdays.length,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _header(context, week, weekdays, columnWidth),
          const SizedBox(height: Gap.s),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final weekday in weekdays)
                SizedBox(
                  width: columnWidth,
                  child: _column(context, week, weekday, rows),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _header(BuildContext context, int week, List<int> weekdays,
      double columnWidth) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final today = now ?? DateTime.now();

    return Row(
      // 顶对齐。有备注的那几列比别的高一截，居中会让没有备注的星期几掉下去半行，
      // 一排星期名就不在一条线上了。
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final weekday in weekdays)
          SizedBox(
            width: columnWidth,
            child: Builder(builder: (context) {
              final day = timetable.dayOf(week: week, weekday: weekday);
              final isToday = day != null &&
                  day.year == today.year &&
                  day.month == today.month &&
                  day.day == today.day;
              // 今天那一列的星期与日期压在一块实心胶囊里。只给今天：它是整张表
              // 唯一需要一眼找到的那一列。
              final fg = isToday ? c.surface : c.textSecondary;
              return Column(
                children: [
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.symmetric(horizontal: Gap.xs),
                    padding: const EdgeInsets.symmetric(
                        horizontal: Gap.xs, vertical: Gap.xs),
                    decoration: ShapeDecoration(
                      color: isToday ? c.textPrimary : null,
                      shape: rucShape(Radii.inner),
                    ),
                    child: Column(
                      children: [
                        Text(_weekdayName(l10n, weekday),
                            style: t.cellMeta.copyWith(color: fg)),
                        if (day != null)
                          Text(l10n.weekdayDate(day),
                              style: t.cellTitle.copyWith(
                                  color: isToday ? c.surface : c.textPrimary)),
                      ],
                    ),
                  ),
                  ?_note(context, week, weekday),
                ],
              );
            }),
          ),
      ],
    );
  }

  /// 表头里那一行校历备注。
  ///
  /// **不替课表下判断。**十月一日那一格照旧排着星期四的课，备注只说这天是国庆节
  /// 放假；哪几节真的停，两处数据都没有写。
  ///
  /// 样式与日期那行一致，不用警示色：校历上既有「国庆节放假」，也有「学期开始」
  /// 「校庆」，把它们一律染成橙色是在说一件数据里没有的事。
  Widget? _note(BuildContext context, int week, int weekday) {
    final note = _noteOf(week, weekday);
    if (note.isEmpty) return null;

    return Padding(
      padding: const EdgeInsets.only(top: 1),
      child: Text(
        note,
        textAlign: TextAlign.center,
        // 三行是照本学期最长的一条定的：「学位评定委员会会议 · 考试周」十三个字，
        // 一列放得下五个。截断没有退路——表上没有能点开备注的地方。
        maxLines: 3,
        style: context.type.cellMeta.copyWith(height: 1.15),
      ),
    );
  }

  Widget _column(
      BuildContext context, int week, int weekday, List<Period> rows) {
    final c = context.colors;
    final meetings = timetable.on(week: week, weekday: weekday);
    final first = rows.first.index;
    final moment = now ?? DateTime.now();
    final day = timetable.dayOf(week: week, weekday: weekday);
    final isToday = day != null &&
        day.year == moment.year &&
        day.month == moment.month &&
        day.day == moment.day;
    final nowAt = isToday
        ? nowOffset(rows, Duration(hours: moment.hour, minutes: moment.minute),
            _rowHeight)
        : null;

    // 不画格线：块与块之间留出的缝就是格子，再描一层线只会把一张本来就密的表
    // 画得更碎。今天那一列垫一层浅底，从头到尾都看得出是哪一列。
    return SizedBox(
      height: rows.length * _rowHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (isToday)
            Positioned.fill(
              left: 1,
              right: 1,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: c.surface.withValues(alpha: 0.5),
                  shape: rucShape(Radii.inner),
                ),
              ),
            ),
          for (final meeting in meetings)
            Positioned(
              top: (meeting.fromPeriod - first) * _rowHeight + 1.5,
              left: 1.5,
              right: 1.5,
              height:
                  (meeting.toPeriod - meeting.fromPeriod + 1) * _rowHeight - 3,
              child: PluginWrap(
                point: timetableBlock,
                data: lessonProps(meeting, timetable.courseOf(meeting)),
                child: _Block(
                  room: meeting.room,
                  course: timetable.courseOf(meeting),
                  tint: _tintFor(context, meeting),
                  onTap: () => onTap(meeting),
                ),
              ),
            ),
          if (nowAt != null)
            Positioned(
              key: const ValueKey('now-line'),
              top: nowAt - 1,
              left: 0,
              right: 0,
              height: 2,
              child: ColoredBox(color: c.brand),
            ),
        ],
      ),
    );
  }

  /// 表上要画哪几节。
  ///
  /// 只画真的排到课的那一段：方案有十四节，而这学期最早第 1 节、最晚第 13 节，
  /// 把十四行全画出来只是多两行空格。
  static List<Period> _rowRange(Timetable timetable, List<Period> periods) {
    var from = timetable.meetings.first.fromPeriod;
    var to = timetable.meetings.first.toPeriod;
    for (final meeting in timetable.meetings) {
      if (meeting.fromPeriod < from) from = meeting.fromPeriod;
      if (meeting.toPeriod > to) to = meeting.toPeriod;
    }
    return [
      for (final period in periods)
        if (period.index >= from && period.index <= to) period,
    ];
  }

  /// 表上要画哪几列。
  ///
  /// 周一到周五常驻，周六周日只在真有课时才出现。手机上一列不到七十像素，为两列
  /// 常年空着的格子再挤一次，每个格子都放不下课名。
  ///
  /// **这一周的校历备注也算数。**调课都落在周末——「上星期三的课」写在十月十日
  /// 那个星期六，而课表那边那一天一节课都没有。只按有没有课来决定画哪几列，这条
  /// 备注正好落在一列不存在的地方。周六周日因此按周算，不按整学期算：为一条不在
  /// 这一周的备注常年留着一列，每一格都要窄一截。
  List<int> _weekdays(int week) {
    var last = 5;
    for (final meeting in timetable.meetings) {
      if (meeting.weekday > last) last = meeting.weekday;
    }
    for (var weekday = 7; weekday > last; weekday--) {
      if (_noteOf(week, weekday).isNotEmpty) {
        last = weekday;
        break;
      }
    }
    return [for (var weekday = 1; weekday <= last; weekday++) weekday];
  }

  /// 这一周星期 [weekday] 那天的校历备注，接成一行。没有就是空串。
  String _noteOf(int week, int weekday) {
    final day = timetable.dayOf(week: week, weekday: weekday);
    if (day == null) return '';
    return notes.on(day).join(' · ');
  }

  /// 这一块该用色板里的哪一档。
  ///
  /// 档位由 [CourseTints] 给出并存在磁盘上，同一学期内固定；深浅两套主题各自从
  /// [RucColors] 里取自己那一份，这里不判断当前是哪套。
  CourseTint _tintFor(BuildContext context, Meeting meeting) {
    final palette = context.colors.courses;
    return palette[tints.of(meeting.classCode) % palette.length];
  }

  /// 整张表共用的那套节次。
  ///
  /// 「全学期只有一套方案」由 [Timetable] 在装配时查过了，这里取任意一块的即可。
  static List<Period> _periods(Timetable timetable) =>
      timetable.periodsOf(timetable.meetings.first);
}

/// 交给插件的一节课。
LessonProps lessonProps(Meeting m, CourseTask course) => LessonProps(
      name: course.courseName,
      room: m.room,
      teachers: course.teachers,
      weekday: m.weekday,
      fromPeriod: m.fromPeriod,
      toPeriod: m.toPeriod,
    );

/// 表上的一块课。
class _Block extends StatelessWidget {
  const _Block({
    required this.room,
    required this.course,
    required this.tint,
    required this.onTap,
  });

  final String room;
  final CourseTask course;

  /// 这门课的颜色。同一门课在整张表上是同一个，见 [Timetable.tintOf]。
  final CourseTint tint;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Material(
      color: tint.surface,
      shape: rucShape(Radii.inner),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(5, 5, 4, 5),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 课名能占几行就占几行，放不下用省略号收住。先前是渐隐，一列只有六十
              // 几像素，渐隐的那截常常正好是区分两门课的那几个字。
              Flexible(
                child: Text(
                  course.courseName,
                  style: t.cellTitle.copyWith(color: tint.text),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 4,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                room,
                // 教室也走这门课的字色，只是淡一档：底色有二十种，一律用中性灰会
                // 在有的块上偏亮、有的块上偏暗。
                style: t.cellMeta
                    .copyWith(color: tint.text.withValues(alpha: 0.75)),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 按天看：一排星期，下面是选中那天的课，一节一块。
///
/// 周网格答「这一周长什么样」，这里答「星期三有什么课」：手机上一列只有六十几
/// 像素，网格里读不全的课名、教室、老师，在这里一行就读完了。
///
/// **每节课整块用这门课的颜色，不在白卡片左边挂一条色条。**后者是用户明确否掉的
/// 那种一眼就像模板的画法；整块底色与周网格上的课程块是同一种语言，两种视图切来
/// 切去，同一门课是同一块颜色。
///
/// 星期条七天常驻：周末只有校历备注的那天（调课都落在周末）也得点得到，网格那边
/// 为它多留一列，这里不必。
class TimetableDayView extends StatelessWidget {
  const TimetableDayView({
    super.key,
    required this.timetable,
    required this.tints,
    required this.notes,
    required this.week,
    required this.weekday,
    required this.onWeekday,
    required this.onTap,
  });

  final Timetable timetable;
  final CourseTints tints;
  final CalendarNotes notes;
  final int week;
  final int weekday;
  final void Function(int) onWeekday;
  final void Function(Meeting) onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final today = DateTime.now();
    final day = timetable.dayOf(week: week, weekday: weekday);
    final note = day == null ? '' : notes.on(day).join(' · ');
    final meetings = [...timetable.on(week: week, weekday: weekday)]
      ..sort((a, b) => a.fromPeriod.compareTo(b.fromPeriod));

    bool isToday(DateTime? d) =>
        d != null &&
        d.year == today.year &&
        d.month == today.month &&
        d.day == today.day;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            for (var w = 1; w <= 7; w++)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: _DayChip(
                    name: _weekdayName(l10n, w),
                    date: timetable.dayOf(week: week, weekday: w),
                    selected: w == weekday,
                    today: isToday(timetable.dayOf(week: week, weekday: w)),
                    busy: timetable.on(week: week, weekday: w).isNotEmpty,
                    onTap: () => onWeekday(w),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: Gap.l),
        // 校历备注照原样写出来，不替课表下判断：哪几节真的停，两处数据都没有写。
        if (note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xs, 0, Gap.xs, Gap.m),
            child: Text(note, style: t.label),
          ),
        if (meetings.isEmpty)
          Container(
            padding: const EdgeInsets.all(Gap.xl + 2),
            decoration: ShapeDecoration(
              color: c.surface,
              shape: rucShape(Radii.card),
            ),
            child: Text(l10n.timetableNoClassesThatDay, style: t.heading),
          )
        else
          for (final meeting in meetings) ...[
            PluginWrap(
              point: timetableLesson,
              data: lessonProps(meeting, timetable.courseOf(meeting)),
              child: _Lesson(
                meeting: meeting,
                course: timetable.courseOf(meeting),
                periods: timetable.periodsOf(meeting),
                tint: c.courses[tints.of(meeting.classCode) % c.courses.length],
                onTap: () => onTap(meeting),
              ),
            ),
            const SizedBox(height: Gap.m - 2),
          ],
      ],
    );
  }
}

class _DayChip extends StatelessWidget {
  const _DayChip({
    required this.name,
    required this.date,
    required this.selected,
    required this.today,
    required this.busy,
    required this.onTap,
  });

  final String name;
  final DateTime? date;
  final bool selected;

  /// 今天没被选中时垫一层白底，选中了就是实心的。
  final bool today;

  /// 这天有课，底下点一个小点。
  final bool busy;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final fg = selected ? c.surface : c.textPrimary;
    return Material(
      color: selected
          ? c.textPrimary
          : (today ? c.surface : Colors.transparent),
      shape: rucShape(Radii.control),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: 64,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(name,
                  style: t.cellMeta.copyWith(
                      color: selected ? c.surface : c.textSecondary)),
              const SizedBox(height: 2),
              if (date != null)
                Text(l10n.weekdayDate(date!),
                    style: t.figureS.copyWith(fontSize: 13, color: fg)),
              const SizedBox(height: 4),
              Container(
                width: 4,
                height: 4,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: busy
                      ? (selected ? c.surface : c.textTertiary)
                      : Colors.transparent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Lesson extends StatelessWidget {
  const _Lesson({
    required this.meeting,
    required this.course,
    required this.periods,
    required this.tint,
    required this.onTap,
  });

  final Meeting meeting;
  final CourseTask course;
  final List<Period> periods;
  final CourseTint tint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final from = periods.firstWhere((p) => p.index == meeting.fromPeriod);
    final to = periods.firstWhere((p) => p.index == meeting.toPeriod);
    final soft = tint.text.withValues(alpha: 0.78);
    final meta = [
      meeting.room,
      l10n.timetablePeriods(meeting.fromPeriod, meeting.toPeriod),
      course.teachers,
    ].where((s) => s.isNotEmpty).join(' · ');

    return Material(
      color: tint.surface,
      shape: rucShape(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(Gap.xl),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 58,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_clock(from.from),
                        style: t.figureM.copyWith(color: tint.text)),
                    const SizedBox(height: Gap.s),
                    Text(_clock(to.to), style: t.figureS.copyWith(color: soft)),
                  ],
                ),
              ),
              const SizedBox(width: Gap.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(course.courseName,
                        style: t.heading.copyWith(color: tint.text)),
                    const SizedBox(height: Gap.xs),
                    Text(meta, style: t.rowMeta.copyWith(color: soft)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 本学期课程清单。表上画不下的那些（没有排课的课）也在这里。
class _CourseList extends StatelessWidget {
  const _CourseList({required this.timetable, required this.onTap});

  final Timetable timetable;
  final void Function(CourseTask) onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucCard(
      title: l10n.timetableCourses,
      child: Column(
        children: [
          for (final course in timetable.courses)
            RucListRow(
              title: course.className,
              meta: _scheduled(timetable, course)
                  ? [course.teachers, _placement(l10n, timetable, course)]
                      .where((s) => s.isNotEmpty)
                      .join(' · ')
                  : l10n.timetableUnscheduled,
              onTap: () => onTap(course),
            ),
        ],
      ),
    );
  }
}

/// 一门课的详情。
class _CourseSheet extends StatelessWidget {
  const _CourseSheet({
    required this.timetable,
    required this.course,
    required this.meeting,
  });

  final Timetable timetable;
  final CourseTask course;

  /// 从表上点进来时带着那一块，从清单点进来时没有。带着的时候多说一句这一块是
  /// 星期几第几节——同一门课一周可能不止一块。
  final Meeting? meeting;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final block = meeting;

    // 空的字段整行不出现。摆一行「开课单位」后面什么都没有，比不摆更难读。
    List<Widget> facts(List<(String, String)> pairs) => [
          for (final (label, value) in pairs)
            if (value.isNotEmpty) RucSheetFact(label: label, value: value),
        ];

    // 先说什么时候、在哪儿上，再说这门课本身。
    final when = facts([
      if (block != null) ...[
        (
          l10n.timetableFieldTime,
          '${_weekdayName(l10n, block.weekday)} '
              '${l10n.timetablePeriods(block.fromPeriod, block.toPeriod)}'
        ),
        (l10n.timetableFieldRoom, block.room),
        (l10n.timetableFieldWeeks, formatWeeks(l10n, block.weeksLabel)),
      ] else
        (
          l10n.timetableFieldTime,
          _scheduled(timetable, course) ? _placement(l10n, timetable, course) : l10n.timetableUnscheduled
        ),
      if (course.firstDay != null) (l10n.timetableFieldFirstDay, l10n.timetableFieldDay(course.firstDay!)),
    ]);
    final about = facts([
      (l10n.timetableFieldTeachers, course.teachers),
      (l10n.timetableFieldClass, course.className),
      (l10n.timetableFieldCourseCode, course.courseCode),
      (l10n.timetableFieldDepartment, course.department),
      (l10n.timetableFieldCampus, course.campus),
      (l10n.timetableFieldMode, course.mode),
      (l10n.timetableFieldRemark, course.remark),
    ]);

    return RucSheetFrame(
      title: course.courseName,
      children: [
        if (when.isNotEmpty) RucSheetGroup(children: when),
        if (about.isNotEmpty) RucSheetGroup(children: about),
      ],
    );
  }
}

/// 此刻落在表上第几像素。不在所画的节次范围之内（早于第一节、晚于最后一节）时为
/// null，那时不画时刻线。
///
/// **按每一节的真实起止分段换算，不按整天等比。**课间长短不一（第 4 节 11:30 下课、
/// 第 5 节 12:00 才上），等比换算的话，线会在课间悄悄挪进下一节的格子里。课间那段
/// 落在下一节的顶边上。
double? nowOffset(List<Period> rows, Duration now, double rowHeight) {
  for (var i = 0; i < rows.length; i++) {
    final period = rows[i];
    if (now < period.from) return i == 0 ? null : i * rowHeight;
    if (now <= period.to) {
      final span = (period.to - period.from).inSeconds;
      final into = (now - period.from).inSeconds;
      return (i + (span == 0 ? 0 : into / span)) * rowHeight;
    }
  }
  return null;
}

/// 这门课有没有排课：研究生系统看它自己给的上课时间地点，本科教务没给那一段，
/// 看有没有排课块。
bool _scheduled(Timetable timetable, CourseTask course) =>
    course.scheduled || timetable.meetingsOf(course).isNotEmpty;

/// 上课时间地点。研究生系统给了拼好的一段就照用；没给（本科教务）就用排课块拼，
/// 每块「周次 星期 节次 教室」。
String _placement(L10n l10n, Timetable timetable, CourseTask course) {
  if (course.placement.isNotEmpty) return course.placement;
  return [
    for (final m in timetable.meetingsOf(course))
      [
        formatWeeks(l10n, m.weeksLabel),
        _weekdayName(l10n, m.weekday),
        l10n.timetablePeriods(m.fromPeriod, m.toPeriod),
        m.room,
      ].where((s) => s.isNotEmpty).join(' '),
  ].join('；');
}

String _weekdayName(L10n l10n, int weekday) => switch (weekday) {
      1 => l10n.weekdayMon,
      2 => l10n.weekdayTue,
      3 => l10n.weekdayWed,
      4 => l10n.weekdayThu,
      5 => l10n.weekdayFri,
      6 => l10n.weekdaySat,
      7 => l10n.weekdaySun,
      _ => throw ArgumentError.value(weekday, 'weekday', '星期只有 1 到 7'),
    };

String _clock(Duration at) => '${at.inHours.toString().padLeft(2, '0')}:'
    '${(at.inMinutes % 60).toString().padLeft(2, '0')}';
