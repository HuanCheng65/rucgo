import 'dart:async';

import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../systems/graduate/course_tints.dart';
import '../../systems/graduate/graduate_repository.dart';
import '../../systems/graduate/timetable.dart';
import '../../systems/loadable.dart';
import '../../systems/portal/schedule.dart';
import '../app_context.dart';
import '../failure.dart';
import '../format.dart';
import '../web_page.dart';

/// 「课表」页。
///
/// 一屏两段：上面是选定那一周的「星期 × 节次」表，下面是本学期的课程清单——清单
/// 里包含**没有排课**的课（免修免考一类），表里没有它们的位置，但它们确实是这学期
/// 的选课记录。
///
/// 整学期的数据一次取回，翻周只在本地筛，不再打服务端。理由见
/// [GraduateRepository.timetable]。
class TimetablePage extends StatefulWidget {
  const TimetablePage({super.key, required this.app});

  final AppContext app;

  @override
  State<TimetablePage> createState() => _TimetablePageState();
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

class _TimetablePageState extends State<TimetablePage> {
  /// 屏幕上那一份。可能来自缓存，也可能是刚取回来的。
  _Shown? _shown;

  /// 最近一次**跑完**的刷新结果，还没跑完过一次时为 null。
  ///
  /// **与 [_shown] 是两件事**：缓存顶着课表画出来的同时，刷新可能已经失败——把两者
  /// 合成一个状态，就只能在「显示旧课表」与「显示错误」之间二选一，而这两件事该同时
  /// 说。**正在跑的那一次不算数**：正在刷新不代表屏幕上这份是旧的，否则每次下拉刷新
  /// 都会闪一下「更新于……」。
  Loadable<void>? _refresh;

  /// 正在联网刷新。
  bool _refreshing = false;

  /// 当前显示第几周。课表到手后落在今天所在的那一周。
  int _week = 1;

  /// 屏幕上那份校历备注，可能来自缓存。取不到就是空的——**空的意思是「这学期没有
  /// 需要标的日子」，所以取不到时必须另外说一句**，见 [_notesFailure]。
  CalendarNotes _shownNotes = const CalendarNotes.empty();

  /// 最近一次**跑完**的校历刷新结果，与 [_refresh] 是同一套写法。
  Loadable<void>? _notesRefresh;

  /// [_shownNotes] 对应的是哪一段日期。
  (DateTime, DateTime)? _notesRange;

  /// 正在取的是哪一段。课表分两步画（先缓存后联网），两步都会来要校历——没有这个
  /// 记号，第一次进页面会为同一个学期打两次服务端。
  (DateTime, DateTime)? _notesLoadingRange;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load([Term? term]) async {
    final graduate = widget.app.graduate;
    setState(() => _refreshing = true);

    // 第一步：把存着的那份先画出来。没网时这就是全部；有网时它顶到新的回来为止，
    // 省掉一次空屏。缓存本身读不出来不算「没有缓存」，那是真出了错，照常抛。
    final cachedTerms = await graduate.cachedTerms();
    final terms = cachedTerms?.value ?? _shown?.terms;
    final chosen = term ?? terms?.firstOrNull;
    if (chosen != null &&
        terms != null &&
        _shown?.timetable.term.code != chosen.code) {
      final cached = await graduate.cachedTimetable(chosen);
      if (!mounted) return;
      setState(() {
        // 换学期时，上一个学期的表必须先撤下来。留着它，万一新学期既没缓存又取不
        // 到，屏幕上就是一份挂着别的学期名字的课表——那比空白坏得多。
        _shown = cached == null
            ? null
            : _Shown(terms, cached.value, cached.fetchedAt);
        if (cached != null) {
          _week = cached.value.timetable.weekOf(DateTime.now()) ?? 1;
        }
      });
    }

    // 缓存顶上来的表也要标。等联网那一步回来再取校历的话，第一屏总是先画一张
    // 没有备注的表，一秒后再冒出来。
    final onScreen = _shown;
    if (onScreen != null) unawaited(_loadNotes(onScreen.timetable));

    // 第二步：联网要新的。
    final fresh = await loadInto(() async {
      final terms = await graduate.terms();
      if (terms.isEmpty) {
        throw StateError('研究生系统没有给出任何已开放课表的学期');
      }
      // 当前学期取清单第一条，不自己按日期推——放假与学期交界那几周，「现在是
      // 哪个学期」并没有一个算得出来的答案，学校的网页也是这么取的。
      final pick = term ?? terms.first;
      return _Shown(terms, await graduate.timetable(pick), DateTime.now());
    });

    if (!mounted) return;
    setState(() {
      _refreshing = false;
      switch (fresh) {
        case Ready(value: final shown):
          _shown = shown;
          _week = shown.timetable.weekOf(DateTime.now()) ?? 1;
          _refresh = const Ready(null);
        case Loading():
          _refresh = null;
        case NeedsLogin(system: final system):
          _refresh = NeedsLogin(system);
        case Failed(error: final error):
          _refresh = Failed(error);
      }
    });

    final loaded = _shown;
    if (loaded != null) await _loadNotes(loaded.timetable);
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

    final portal = widget.app.portal;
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

    final fresh =
        await loadInto(() => portal.calendarNotes(from: range.$1, to: range.$2));
    if (!mounted || _notesRange != range) return;
    setState(() {
      _notesLoadingRange = null;
      switch (fresh) {
        case Ready(value: final notes):
          _shownNotes = notes;
          _notesRefresh = const Ready(null);
        case Loading():
          _notesRefresh = null;
        case NeedsLogin(system: final system):
          _notesRefresh = NeedsLogin(system);
        case Failed(error: final error):
          _notesRefresh = Failed(error);
      }
    });
  }

  Future<void> _signIn(RemoteSystem system) async {
    if (await presentLogin(context, widget.app, system) && mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final shown = _shown;

    return SafeArea(
      child: RefreshIndicator(
        onRefresh: () => _load(shown?.timetable.term),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.xxl),
          // 内容不足一屏时也要能下拉，否则空课表那一页刷不了。
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.m, 0, Gap.l),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(l10n.tabTimetable, style: context.type.pageTitle),
                        // 取得时间跟着标题走。它比副标题轻——只是一句注脚，不该
                        // 占住正文开头那一行。
                        ?_caption(l10n),
                      ],
                    ),
                  ),
                  // **只在屏幕上这份是旧的时候才出现。**一切正常时下拉即可刷新，
                  // 常驻一个按钮只是多一件要看的东西。
                  if (_stale)
                    _RefreshButton(
                      spinning: _refreshing,
                      onPressed: () => _load(shown?.timetable.term),
                    ),
                ],
              ),
            ),
            if (shown != null) _body(shown) else _blank(l10n),
          ],
        ),
      ),
    );
  }

  /// 屏幕上这份是不是旧的：有课表在，而最近一次跑完的刷新没成功。
  bool get _stale => _shown != null && _refresh != null && _refresh is! Ready;

  /// 一份都没有的时候：直接把刷新的状态摆出来。
  Widget _blank(L10n l10n) {
    if (_refreshing) return RucMessage.loading();
    return switch (_refresh) {
        null => RucMessage.loading(),
        Loading() => RucMessage.loading(),
        Ready() => RucMessage(text: l10n.timetableEmpty),
        NeedsLogin(system: final system) => RucNeedsLogin(system: system, onSignIn: () => _signIn(system)),
        Failed(error: final error) => RucFailure(error: error, onRetry: _load),
      };
  }

  /// 标题底下那句注脚：屏幕上这份是什么时候取的。
  ///
  /// **旧课表这件事一定要说。**调过课、换过教室的话它就是错的，而一个红点说不出
  /// 「这份是哪天的」。刷新成功时不出现——那时它就是新的，不必每次都念一遍。
  ///
  /// 用的是短一档的时间写法：这里是注脚，不是正文，「更新于 02:17」够了。
  Widget? _caption(L10n l10n) {
    final shown = _shown;
    if (!_stale || shown == null) return null;
    return Padding(
      padding: const EdgeInsets.only(top: Gap.xs),
      child: Text(
        l10n.timetableStale(formatMomentShort(l10n, shown.fetchedAt)),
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
        null || Loading() || Ready() => null,
        NeedsLogin(system: final system) => RucNeedsLogin(system: system, onSignIn: () => _signIn(system)),
        // 没网不进这里：标题下的注脚已经说了这份是什么时候取的，右上角也有按钮。
        Failed(error: final error) when isOffline(error) => null,
        Failed(error: final error) => RucFailure(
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
      null || Loading() || Ready() => (null, null),
      Failed(error: final error) when isOffline(error) => (null, null),
      NeedsLogin(system: final system) => (
          l10n.actionLogin,
          () => _signInForNotes(system, timetable)
        ),
      Failed() => (l10n.actionRetry, () => _loadNotes(timetable)),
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

  /// 登录门户，回来只补校历——课表是另一个系统的，它没出问题。
  Future<void> _signInForNotes(RemoteSystem system, Timetable timetable) async {
    if (await presentLogin(context, widget.app, system) && mounted) {
      await _loadNotes(timetable);
    }
  }

  Widget _body(_Shown shown) {
    final timetable = shown.timetable;
    final failure = _failureNote(L10n.of(context));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _TermBar(
          terms: shown.terms,
          current: timetable.term,
          onPick: _load,
        ),
        ?failure,
        if (timetable.meetings.isEmpty)
          RucMessage(text: L10n.of(context).timetableEmpty)
        else ...[
          const SizedBox(height: Gap.m),
          _WeekBar(
            timetable: timetable,
            week: _week,
            onChange: (week) => setState(() => _week = week),
          ),
          ?_notesFailure(L10n.of(context), timetable),
          const SizedBox(height: Gap.m),
          TimetableGrid(
            timetable: timetable,
            tints: shown.tints,
            notes: _shownNotes,
            week: _week,
            onTap: (meeting) => _showCourse(timetable.courseOf(meeting), meeting),
          ),
        ],
        const SizedBox(height: Gap.xl),
        _CourseList(
          timetable: timetable,
          onTap: (course) => _showCourse(course, null),
        ),
      ],
    );
  }

  void _showCourse(CourseTask course, Meeting? meeting) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.colors.surface,
      showDragHandle: true,
      builder: (_) => _CourseSheet(course: course, meeting: meeting),
    );
  }
}

/// 标题右边的刷新按钮。
///
/// **只在屏幕上这份是旧的时候出现**，所以它本身就是那个提示；再挂一个红点是把同一
/// 件事说两遍。一切正常时它不在，刷新靠下拉。
class _RefreshButton extends StatelessWidget {
  const _RefreshButton({required this.spinning, required this.onPressed});

  /// 正在刷新。
  final bool spinning;

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return IconButton(
      onPressed: spinning ? null : onPressed,
      color: c.textSecondary,
      // 转圈与图标同宽同高，否则按钮会在两种状态之间跳一下。
      icon: spinning
          ? SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: c.textTertiary),
            )
          : const Icon(Icons.refresh, size: 22),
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
      borderRadius: BorderRadius.circular(Radii.card),
      clipBehavior: Clip.antiAlias,
      child: RucFieldRow(
        label: l10n.timetableTerm,
        value: current.name,
        onTap: () => showModalBottomSheet<void>(
          context: context,
          backgroundColor: c.surface,
          showDragHandle: true,
          builder: (sheet) => ListView(
            shrinkWrap: true,
            children: [
              for (final term in terms)
                RucListRow(
                  title: term.name,
                  marked: term.code == current.code,
                  onTap: () {
                    Navigator.of(sheet).pop();
                    if (term.code != current.code) onPick(term);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 周次导航：左右各一步，中间写着第几周与那一周的日期。
class _WeekBar extends StatelessWidget {
  const _WeekBar({
    required this.timetable,
    required this.week,
    required this.onChange,
  });

  final Timetable timetable;
  final int week;
  final void Function(int) onChange;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;

    final monday = timetable.dayOf(week: week, weekday: 1);
    final sunday = timetable.dayOf(week: week, weekday: 7);
    final thisWeek = timetable.weekOf(DateTime.now());

    return Row(
      children: [
        IconButton(
          onPressed: week > 1 ? () => onChange(week - 1) : null,
          icon: const Icon(Icons.chevron_left),
          color: c.textSecondary,
        ),
        Expanded(
          child: Column(
            children: [
              Text(l10n.timetableWeek(week), style: t.cardTitle),
              if (monday != null && sunday != null)
                Text(l10n.timetableWeekDates(monday, sunday), style: t.rowMeta),
            ],
          ),
        ),
        IconButton(
          onPressed:
              week < timetable.weekCount ? () => onChange(week + 1) : null,
          icon: const Icon(Icons.chevron_right),
          color: c.textSecondary,
        ),
        if (thisWeek != null && thisWeek != week)
          RucTextButton(
            label: l10n.timetableToThisWeek,
            onPressed: () => onChange(thisWeek),
          ),
      ],
    );
  }
}

/// 「星期 × 节次」表。
class TimetableGrid extends StatelessWidget {
  const TimetableGrid({
    super.key,
    required this.timetable,
    required this.tints,
    required this.notes,
    required this.week,
    required this.onTap,
  });

  final Timetable timetable;

  /// 每门课分到色板的哪一档，见 [CourseTints]。
  final CourseTints tints;

  /// 校历上的备注，标在对应那一天的表头下面，见 [CalendarNotes]。
  final CalendarNotes notes;

  final int week;
  final void Function(Meeting) onTap;

  /// 一节课占的高度。十来节要能一屏扫完，又要放得下课名与教室两行。
  static const _rowHeight = 56.0;

  /// 左边写节次与时刻那一列的宽度。
  static const _gutter = 40.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;

    final periods = _periods(timetable);
    final rows = _rowRange(timetable, periods);
    final weekdays = _weekdays();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(context, weekdays),
        const SizedBox(height: Gap.s),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: _gutter,
              child: Column(
                children: [
                  for (final period in rows)
                    SizedBox(
                      height: _rowHeight,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text('${period.index}',
                              style: context.type.rowMeta
                                  .copyWith(color: c.textSecondary)),
                          Text(_clock(period.from),
                              style: context.type.rowMeta
                                  .copyWith(fontSize: 10)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            for (final weekday in weekdays)
              Expanded(
                child: _column(context, weekday, rows),
              ),
          ],
        ),
      ],
    );
  }

  Widget _header(BuildContext context, List<int> weekdays) {
    final l10n = L10n.of(context);
    final t = context.type;
    final today = DateTime.now();

    return Row(
      // 顶对齐。有备注的那几列比别的高一截，居中会让没有备注的星期几掉下去半行，
      // 一排星期名就不在一条线上了。
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(width: _gutter),
        for (final weekday in weekdays)
          Expanded(
            child: Builder(builder: (context) {
              final day = timetable.dayOf(week: week, weekday: weekday);
              final isToday = day != null &&
                  day.year == today.year &&
                  day.month == today.month &&
                  day.day == today.day;
              return Column(
                children: [
                  Text(
                    _weekdayName(l10n, weekday),
                    style: t.rowMeta.copyWith(
                      color: isToday
                          ? context.colors.brandOnMuted
                          : context.colors.textSecondary,
                      fontWeight: isToday ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  if (day != null)
                    Text(l10n.weekdayDate(day),
                        style: t.rowMeta.copyWith(fontSize: 10)),
                  ?_note(context, weekday),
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
  Widget? _note(BuildContext context, int weekday) {
    final note = _noteOf(weekday);
    if (note.isEmpty) return null;

    return Padding(
      padding: const EdgeInsets.only(top: 1),
      child: Text(
        note,
        textAlign: TextAlign.center,
        // 三行是照本学期最长的一条定的：「学位评定委员会会议 · 考试周」十三个字，
        // 一列放得下五个。截断没有退路——表上没有能点开备注的地方。
        maxLines: 3,
        style: context.type.rowMeta.copyWith(
          fontSize: 10,
          height: 1.15,
          color: context.colors.textSecondary,
        ),
      ),
    );
  }

  Widget _column(BuildContext context, int weekday, List<Period> rows) {
    final c = context.colors;
    final meetings = timetable.on(week: week, weekday: weekday);
    final first = rows.first.index;

    return SizedBox(
      height: rows.length * _rowHeight,
      child: Stack(
        children: [
          Column(
            children: [
              for (var i = 0; i < rows.length; i++)
                Container(
                  height: _rowHeight,
                  margin: const EdgeInsets.symmetric(horizontal: 1),
                  decoration: BoxDecoration(
                    border: Border(
                      top: BorderSide(color: c.border, width: 0.5),
                      bottom: i == rows.length - 1
                          ? BorderSide(color: c.border, width: 0.5)
                          : BorderSide.none,
                    ),
                  ),
                ),
            ],
          ),
          for (final meeting in meetings)
            Positioned(
              top: (meeting.fromPeriod - first) * _rowHeight + 1,
              left: 1,
              right: 1,
              height:
                  (meeting.toPeriod - meeting.fromPeriod + 1) * _rowHeight - 2,
              child: _Block(
                room: meeting.room,
                course: timetable.courseOf(meeting),
                tint: _tintFor(context, meeting),
                onTap: () => onTap(meeting),
              ),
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
  List<int> _weekdays() {
    var last = 5;
    for (final meeting in timetable.meetings) {
      if (meeting.weekday > last) last = meeting.weekday;
    }
    for (var weekday = 7; weekday > last; weekday--) {
      if (_noteOf(weekday).isNotEmpty) {
        last = weekday;
        break;
      }
    }
    return [for (var weekday = 1; weekday <= last; weekday++) weekday];
  }

  /// 这一周星期 [weekday] 那天的校历备注，接成一行。没有就是空串。
  String _noteOf(int weekday) {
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
    return Material(
      color: tint.surface,
      borderRadius: BorderRadius.circular(Gap.s),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Flexible(
                child: Text(
                  course.courseName,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.2,
                    color: tint.text,
                    fontWeight: FontWeight.w500,
                  ),
                  overflow: TextOverflow.fade,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                room,
                // 教室也走这门课的字色，只是淡一档：底色有八种，一律用中性灰会
                // 在有的块上偏亮、有的块上偏暗。
                style: TextStyle(
                    fontSize: 10,
                    height: 1.2,
                    color: tint.text.withValues(alpha: 0.72)),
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
              meta: course.scheduled
                  ? [course.teachers, course.placement]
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
  const _CourseSheet({required this.course, required this.meeting});

  final CourseTask course;

  /// 从表上点进来时带着那一块，从清单点进来时没有。带着的时候多说一句这一块是
  /// 星期几第几节——同一门课一周可能不止一块。
  final Meeting? meeting;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final block = meeting;

    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.xl),
        children: [
          Text(course.courseName, style: t.pageTitle),
          const SizedBox(height: Gap.l),
          if (block != null) ...[
            _field(context, l10n.timetableFieldTime,
                '${_weekdayName(l10n, block.weekday)} '
                '${l10n.timetablePeriods(block.fromPeriod, block.toPeriod)}'),
            _field(context, l10n.timetableFieldRoom, block.room),
            _field(context, l10n.timetableFieldWeeks, block.weeksLabel),
          ] else
            _field(context, l10n.timetableFieldTime,
                course.scheduled ? course.placement : l10n.timetableUnscheduled),
          _field(context, l10n.timetableFieldTeachers, course.teachers),
          _field(context, l10n.timetableFieldClass, course.className),
          _field(context, l10n.timetableFieldCourseCode, course.courseCode),
          _field(context, l10n.timetableFieldDepartment, course.department),
          _field(context, l10n.timetableFieldCampus, course.campus),
          _field(context, l10n.timetableFieldMode, course.mode),
          if (course.firstDay != null)
            _field(context, l10n.timetableFieldFirstDay,
                l10n.timetableFieldDay(course.firstDay!)),
          _field(context, l10n.timetableFieldRemark, course.remark),
        ],
      ),
    );
  }

  /// 空的字段整行不出现。摆一行「开课单位：」后面什么都没有，比不摆更难读。
  Widget _field(BuildContext context, String label, String value) {
    if (value.isEmpty) return const SizedBox.shrink();
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.only(bottom: Gap.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: t.rowMeta),
          const SizedBox(height: 2),
          Text(value, style: t.rowTitle),
        ],
      ),
    );
  }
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
