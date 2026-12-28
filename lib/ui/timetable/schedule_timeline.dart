import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../agenda/repeat.dart';
import '../../design/motion.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'day_row.dart';
import 'schedule_plan.dart';

/// 列表里的一项。[key] 在数据更新前后不变，滚动位置靠它认。
sealed class _Item {
  const _Item(this.week);

  final int week;
  Object get key;
}

class _WeekItem extends _Item {
  const _WeekItem(super.week, {int? to}) : to = to ?? week;

  /// 连着几周都没有安排的合成一项，到第几周为止。
  final int to;

  @override
  Object get key => week;
}

class _DayItem extends _Item {
  const _DayItem(super.week, this.day);

  final DateTime day;

  @override
  Object get key => day;
}

class _NoticeItem extends _Item {
  const _NoticeItem(super.week);

  @override
  Object get key => _notice;
}

/// 排在最前面的一句话，如「本学期没有课表」。
class _IntroItem extends _Item {
  const _IntroItem() : super(1);

  @override
  Object get key => _intro;
}

const _notice = 'notice';
const _intro = 'intro';

/// 一行最矮多高，用来估前后有没有那么多可滑的。
const _leastRow = 38.0;

/// 日程页的主体：整个学期连同后面的假期，一天一行，一直往下滚。
///
/// 列表以某一项（[_anchor]，平常是今天）为零点往两头排，见 [CustomScrollView.center]。这样一
/// 打开就在今天，用不着先把前面十几周排一遍；前面的周取到新数据变高变矮时，眼前的也不动。
/// 跳到别的周、展开零点以上的某一天时换零点。
class ScheduleTimeline extends StatefulWidget {
  const ScheduleTimeline({
    super.key,
    required this.plan,
    required this.now,
    required this.controller,
    required this.notice,
    this.intro,
    required this.onAdd,
    required this.onSettled,
    required this.week,
    required this.away,
    this.initialWeek,
  });

  final SchedulePlan plan;
  final DateTime now;
  final ScrollController controller;

  /// 哪里没取到的说明，写在今天那一行里；今天不在这学期的排在最前面。没有时不占地方。
  final Widget notice;

  /// 整条时间线的说明，排在最前面，打开时从这里看起。
  final Widget? intro;

  /// null 是不能添加。
  final void Function(DateTime day, DateTime from, DateTime to)? onAdd;

  /// 停下来时看得见的是哪几周。
  final void Function(Set<int> weeks) onSettled;

  /// 最上面是第几周，与今天是不是在屏幕外。由这里写，给顶栏用。
  final ValueNotifier<int> week;
  final ValueNotifier<bool> away;

  /// 打开时停在这一周，不给就停在今天。
  final int? initialWeek;

  @override
  State<ScheduleTimeline> createState() => ScheduleTimelineState();
}

class ScheduleTimelineState extends State<ScheduleTimeline> with TickerProviderStateMixin {
  /// 零点是哪一项。
  late Object _anchor = widget.initialWeek ?? _home;

  /// 平常停在哪一项。
  Object get _home => widget.intro != null ? _intro : _thisWeek == null ? 1 : _today;

  /// 点过、与默认不同的日子：今天默认展开，别的默认收着。
  final _toggled = <DateTime>{};

  /// 正在展开或收起的。
  final _moving = <DateTime, AnimationController>{};

  /// 点开过的空周。
  final _shown = <int>{};

  /// 刚点开的那几周：列出来的日子一起淡入。再点开别的才换掉。
  var _fresh = const <int>{};
  late final _unroll = AnimationController(vsync: this, duration: Motion.enter);
  late final _unrolled = CurvedAnimation(parent: _unroll, curve: Motion.enterCurve);

  ({DateTime day, DayPart part})? _adding;

  /// 屏幕上与附近的各项。
  final _spots = <Object, (_Item, BuildContext)>{};

  var _items = const <_Item>[];

  DateTime get _today => dateOf(widget.now);
  int? get _thisWeek => widget.plan.dated ? widget.plan.weekOf(_today) : null;

  /// 零点离屏幕上沿多远：顶栏与栏头的下缘，再让出模糊渐隐的那一段，今天那一行才是清楚的。
  double get _top => MediaQuery.paddingOf(context).top + barHeight + DayPartHeads.heightOf(context) + Gap.xl + Gap.xs;

  @override
  void initState() {
    super.initState();
    _unrolled;
    _afterFrame(_settled);
  }

  @override
  void didUpdateWidget(ScheduleTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.plan, widget.plan) || oldWidget.now != widget.now) _afterFrame(_sync);
  }

  @override
  void dispose() {
    _unrolled.dispose();
    _unroll.dispose();
    for (final c in _moving.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _afterFrame(VoidCallback run) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) run();
  });

  bool _isOpen(DateTime day) => (widget.plan.dated && day == _today) != _toggled.contains(day);

  List<_Item> _layOut() {
    final plan = widget.plan;
    final thisWeek = _thisWeek;
    final l10n = L10n.of(context);
    bool blank(int week) => week != thisWeek && !_shown.contains(week) && plan.blankWeek(week);
    final items = <_Item>[
      if (widget.intro != null) const _IntroItem(),
      if (thisWeek == null) const _NoticeItem(1),
    ];
    for (var week = 1; week <= plan.weeks; week++) {
      if (blank(week)) {
        var to = week;
        while (to < plan.weeks &&
            blank(to + 1) &&
            (plan.weekName(l10n, to + 1) == plan.weekName(l10n, week) || to < plan.teachingWeeks)) {
          to++;
        }
        items.add(_WeekItem(week, to: to));
        week = to;
        continue;
      }
      items.add(_WeekItem(week));
      for (var i = 0; i < 7; i++) {
        final day = addDays(plan.mondayOfWeek(week), i);
        items.add(_DayItem(week, day));
      }
    }
    return items;
  }

  /// [key] 排在第几项。合进「无安排」里的周算那一项。
  int _indexOf(Object key) {
    final at = _items.indexWhere((i) => i.key == key);
    if (at >= 0) return at;
    final week = switch (key) {
      final int week => week,
      final DateTime day => widget.plan.weekOf(day) ?? 1,
      _ => 1,
    };
    final near = _items.indexWhere((i) => i is _WeekItem && i.to >= week);
    return near < 0 ? 0 : near;
  }

  // ---- 位置 ----

  ScrollPosition? get _position => widget.controller.hasClients ? widget.controller.positions.last : null;

  double? _yOf(Object key) {
    final box = _spots[key]?.$2.findRenderObject() as RenderBox?;
    final view = context.findRenderObject() as RenderBox?;
    if (box == null || view == null || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero, ancestor: view).dy;
  }

  /// 把零点换成 [key]，屏幕上什么都不动。以后它变高时往下长：排在零点上面的是往上长的，点一
  /// 下，点的那一行自己先跑了。
  void _hold(Object key) {
    if (_indexOf(key) >= _indexOf(_anchor)) return;
    final position = _position, y = _yOf(key);
    if (position == null || y == null) return;
    if (position is ScrollPositionWithSingleContext) position.goIdle();
    position.correctPixels(_top - y);
    _anchor = key;
  }

  void goToday() => _go(_home);

  void goWeek(int week) => week == _thisWeek ? goToday() : _go(week.clamp(1, widget.plan.weeks));

  /// 离得远的先跳到附近再滑一段，看得出是往前还是往后。
  static const _approach = 900.0;

  void _go(Object wanted) {
    final position = _position;
    if (position == null) {
      setState(() => _anchor = wanted);
      return;
    }
    final index = _indexOf(wanted);
    final key = _items[index].key;
    final y = _yOf(key);
    if (position is ScrollPositionWithSingleContext) position.goIdle();
    if (_items[_indexOf(_anchor)].key == key) {
      if (position.pixels.abs() > _approach) position.jumpTo(position.pixels.sign * _approach);
    } else {
      final double from;
      if (y != null) {
        from = _top - y;
      } else {
        final onTop = _items.indexWhere((i) => i.week >= widget.week.value);
        from = index > onTop
            // 前面没有那么多可滑的，就从头滑起。
            ? -math.min(_approach, index * _leastRow)
            : math.min(_approach, (_items.length - index) * _leastRow);
      }
      setState(() {
        _anchor = key;
        position.correctPixels(from);
      });
    }
    _afterFrame(() {
      _sync();
      if (Motion.reduced(context)) {
        position.jumpTo(0);
      } else {
        unawaited(position.animateTo(0, duration: Motion.reveal, curve: Motion.pageCurve));
      }
    });
  }

  void _sync() {
    final position = _position;
    final view = context.findRenderObject() as RenderBox?;
    if (position == null || view == null || _spots.isEmpty) return;
    // 栏头往下一小截：下一周的标题碰到顶时才换。
    final line = _top + 1;
    _Item? on;
    double? best;
    for (final MapEntry(:key, value: (item, _)) in _spots.entries) {
      final y = _yOf(key);
      if (y == null || y > line) continue;
      if (best == null || y >= best) {
        best = y;
        on = item;
      }
    }
    if (on != null) widget.week.value = on.week;
    if (_thisWeek == null) {
      widget.away.value = false;
      return;
    }
    final y = _yOf(_today);
    final height = (_spots[_today]?.$2.findRenderObject() as RenderBox?)?.size.height ?? 0;
    final bottom = view.size.height - MediaQuery.paddingOf(context).bottom;
    widget.away.value = y == null || y + height < _top + Gap.l || y > bottom - Gap.xxl;
  }

  void _settled() {
    _sync();
    final view = context.findRenderObject() as RenderBox?;
    if (view == null) return;
    final weeks = <int>{};
    for (final MapEntry(:key, value: (item, _)) in _spots.entries) {
      final y = _yOf(key);
      if (y != null && y < view.size.height && y > 0) weeks.add(item.week);
    }
    if (weeks.isNotEmpty) widget.onSettled(weeks);
  }

  bool _onScroll(Notification n) {
    final depth = switch (n) {
      ScrollNotification(:final depth) || ScrollMetricsNotification(:final depth) => depth,
      _ => 1,
    };
    if (depth != 0) return false;
    // 排版途中发来的，等排完再量。
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      _afterFrame(_sync);
    } else {
      _sync();
    }
    if (n is ScrollEndNotification) _afterFrame(_settled);
    return false;
  }

  // ---- 点 ----

  void _toggle(DateTime day) {
    setState(() {
      _adding = null;
      _hold(day);
      final opening = !_isOpen(day);
      _toggled.contains(day) ? _toggled.remove(day) : _toggled.add(day);
      if (Motion.reduced(context)) return;
      final running = _moving[day] ??= AnimationController(vsync: this, value: opening ? 0 : 1);
      unawaited(
        running
            .animateTo(
              opening ? 1 : 0,
              duration: opening ? Motion.enter : Motion.exit,
              curve: opening ? Motion.enterCurve : Motion.exitCurve,
            )
            .then((_) {
          // 途中又点了一下的，由后一次收尾。
          if (!mounted || running.isAnimating || _moving[day] != running) return;
          setState(() => _moving.remove(day));
          running.dispose();
          _settled();
        }),
      );
    });
  }

  void _pick(DateTime day, DayPart? part) => setState(() {
    if (part != null && _adding == null) {
      _hold(day);
      _adding = (day: day, part: part);
    } else {
      _adding = null;
    }
  });

  // ---- 画 ----

  @override
  Widget build(BuildContext context) {
    _items = _layOut();
    final center = _indexOf(_anchor);
    final anchor = _items[center].key;
    final centerKey = ValueKey(('after', anchor));
    final top = _top;
    Widget item(int i) {
      final item = _items[i];
      return _Spot(key: ValueKey(item.key), item: item, spots: _spots, child: _build(item));
    }

    return NotificationListener<Notification>(
      onNotification: _onScroll,
      child: Material(
        type: MaterialType.transparency,
        child: LayoutBuilder(
          builder: (context, box) => CustomScrollView(
            controller: widget.controller,
            physics: const AlwaysScrollableScrollPhysics(),
            center: centerKey,
            anchor: (top / box.maxHeight).clamp(0, 1),
            slivers: [
              SliverToBoxAdapter(child: SizedBox(height: top)),
              SliverList.builder(
                key: ValueKey(('before', anchor)),
                itemCount: center,
                itemBuilder: (context, i) => item(center - 1 - i),
              ),
              SliverList.builder(
                key: centerKey,
                itemCount: _items.length - center,
                itemBuilder: (context, i) => item(center + i),
              ),
              SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom + Gap.xxl)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _build(_Item item) => switch (item) {
    _IntroItem() => Padding(padding: const EdgeInsets.symmetric(horizontal: Gap.l), child: widget.intro),
    _NoticeItem() => Padding(padding: const EdgeInsets.symmetric(horizontal: Gap.l), child: widget.notice),
    _WeekItem() => _WeekHead(
      plan: widget.plan,
      week: item.week,
      to: item.to,
      blank:
          item.to > item.week ||
          (widget.plan.blankWeek(item.week) && !_shown.contains(item.week) && item.week != _thisWeek),
      onOpen: () => setState(() {
        _hold(item.key);
        _fresh = {for (var w = item.week; w <= item.to; w++) w};
        _shown.addAll(_fresh);
        unawaited(_unroll.forward(from: 0));
      }),
    ),
    _DayItem(:final week, :final day) => _unrolling(week, DayRow(
      day: day,
      plan: widget.plan,
      now: widget.now,
      open: _moving[day] ?? (_isOpen(day) ? kAlwaysCompleteAnimation : kAlwaysDismissedAnimation),
      onToggle: () => _toggle(day),
      notice: _thisWeek != null && day == _today ? widget.notice : null,
      adding: _adding?.day == day ? _adding!.part : null,
      onPick: (part) => _pick(day, part),
      onAdd: switch (widget.onAdd) {
        final add? => (from, to) {
          setState(() => _adding = null);
          add(day, from, to);
        },
        null => null,
      },
    )),
  };

  /// 展开过的周一直套着这一层：再展开别的周时拆掉它，行里的状态会丢。
  Widget _unrolling(int week, Widget row) => _shown.contains(week)
      ? FadeTransition(opacity: _fresh.contains(week) ? _unrolled : kAlwaysCompleteAnimation, child: row)
      : row;
}

/// 登记自己在哪，滚动时量得到。
class _Spot extends StatefulWidget {
  const _Spot({super.key, required this.item, required this.spots, required this.child});

  final _Item item;
  final Map<Object, (_Item, BuildContext)> spots;
  final Widget child;

  @override
  State<_Spot> createState() => _SpotState();
}

class _SpotState extends State<_Spot> {
  @override
  void didUpdateWidget(_Spot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.key != widget.item.key) _leave(oldWidget);
  }

  void _leave(_Spot spot) {
    // 换零点时新的一份先建好，别把它的登记删了。
    if (identical(spot.spots[spot.item.key]?.$2, context)) spot.spots.remove(spot.item.key);
  }

  // 一离开树就量不得了，不能等到 dispose。
  @override
  void deactivate() {
    _leave(widget);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    widget.spots[widget.item.key] = (widget.item, context);
  }

  @override
  Widget build(BuildContext context) {
    widget.spots[widget.item.key] = (widget.item, context);
    return widget.child;
  }
}

/// 一周的标题：第几周，从哪天到哪天，整周的备注（考试周）靠右。
class _WeekHead extends StatelessWidget {
  const _WeekHead({
    required this.plan,
    required this.week,
    required this.to,
    required this.blank,
    required this.onOpen,
  });

  final SchedulePlan plan;
  final int week;
  final int to;

  /// 没有安排，下面不列日子，点开才列。
  final bool blank;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final dates = plan.dated
        ? l10n.timetableWeekDates(plan.mondayOfWeek(week), addDays(plan.mondayOfWeek(to), 6))
        : null;
    final name = plan.weekName(l10n, week, to: to);
    final notes = plan.weekNotes(week);
    final title = t.heading.copyWith(fontSize: 17);
    final meta = t.rowMeta;
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.xl, Gap.l, Gap.s),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Flexible(
            child: Text.rich(
              TextSpan(
                children: [
                  if (name != null) TextSpan(text: name) else TextSpan(text: dates),
                  if (name != null && dates != null) TextSpan(text: '  $dates', style: meta),
                ],
              ),
              style: title,
            ),
          ),
          if (notes.isNotEmpty && !blank)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(left: Gap.m),
                child: Text(notes.join('，'), textAlign: TextAlign.end, style: meta),
              ),
            ),
        ],
      ),
    );
    if (!blank) return head;
    return InkWell(
      onTap: onOpen,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          head,
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
            child: Text(l10n.scheduleNothing, style: t.rowMeta.copyWith(color: c.textTertiary)),
          ),
        ],
      ),
    );
  }
}
