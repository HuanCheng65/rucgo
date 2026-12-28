import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/campus_actions.dart';
import '../../state/dependencies.dart';
import '../../state/hospital.dart';
import '../../state/reminders.dart';
import '../../systems/hospital/hospital.dart';
import '../async_view.dart';
import '../failure.dart';
import '../school_action.dart';
import '../format.dart';
import 'booking_sheet.dart';
import 'hospital_page.dart';

/// 一个科室：先选哪天上午或下午，再选具体时间，然后挂号。没有号时可以定放号提醒。
class DepartmentSheet extends ConsumerStatefulWidget {
  const DepartmentSheet({super.key, required this.department});

  final HospitalDepartment department;

  /// 挂上了返回 true。
  static Future<bool?> open(BuildContext context, HospitalDepartment department) => showRucSheet<bool>(
        context: context,
        builder: (_) => DepartmentSheet(department: department),
      );

  @override
  ConsumerState<DepartmentSheet> createState() => _DepartmentSheetState();
}

class _DepartmentSheetState extends ConsumerState<DepartmentSheet> {
  int _kind = 0;
  late HospitalSession? _pick = _onlyOpen(_schedule);

  /// 点过的时间，没点过就是最早的一个。
  HospitalTime? _time;
  bool _booking = false;

  /// 没选时段就按了「挂号」：按钮上方说明，选上就消失。
  bool _asked = false;

  /// 去系统设置开通知了：回来时开了就接着定提醒，不用再按一次。
  bool _awaitingSettings = false;
  late final _lifecycle = AppLifecycleListener(onResume: _onResume);

  static const _system = MethodChannel('rucgo/system');

  @override
  void initState() {
    super.initState();
    _lifecycle;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  HospitalSchedule get _schedule => widget.department.schedules[_kind];

  static List<HospitalDay> _days(HospitalSchedule s) =>
      [for (final d in s.days) if (d.morning != null || d.afternoon != null) d];

  /// 全周只有一个半天有号时就是它，没什么可挑的。
  static HospitalSession? _onlyOpen(HospitalSchedule s) {
    final open = [
      for (final d in s.days)
        for (final h in HospitalHalf.values)
          if (d.of(h) case final session? when session.open) session,
    ];
    return open.length == 1 ? open.single : null;
  }

  static bool _isToday(DateTime day) => DateUtils.isSameDay(day, DateTime.now());

  /// 以后几天的号挂错了能取消，直接挂；当天的在线上取消不了，先问一次。
  Future<void> _confirm(HospitalForm form, HospitalTime time) async {
    if (_isToday(form.session.date)) {
      final l10n = L10n.of(context);
      final ok = await showRucConfirm(
        context,
        title: l10n.hospitalTodayTitle,
        body: l10n.hospitalTodayBody(widget.department.name, clockText(time.start)),
        confirm: l10n.hospitalBook,
        dismiss: l10n.hospitalTodayKeep,
      );
      if (!ok || !mounted) return;
    }
    await _book(form, time);
  }

  Future<void> _book(HospitalForm form, HospitalTime time) async {
    final l10n = L10n.of(context);
    setState(() => _booking = true);
    final clinic = _schedule.clinic;
    Future<void> send(HospitalForm form, HospitalTime time) async {
      await ref.read(campusActionsProvider).bookHospital(HospitalOrder(clinic: clinic, form: form, time: time));
      // 等新的记录到了再收面板，露出来的就是刚挂上的号。取不到不要紧，那一块自己会说。
      try {
        await ref.read(hospitalBookingsProvider.future);
      } on Exception {
        // 号已经挂上了。
      }
    }

    final result = await guardSignedIn(
      context,
      ref,
      () => send(form, time),
      // 登录回来接着挂。确认页的签名只认一次，要重新取；刚才选的时间没了，让人重选。
      again: () async {
        final fresh = await ref.refresh(hospitalFormProvider(form.session).future);
        final same = fresh.times.where((t) => t.value == time.value).firstOrNull;
        if (same == null) throw StateError(l10n.hospitalTimeGone);
        await send(fresh, same);
      },
    );
    if (!mounted) return;
    setState(() => _booking = false);
    switch (result) {
      case AsyncData():
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop(true);
        messenger.showRucSnackBar(_isToday(form.session.date) ? l10n.hospitalBookedToday : l10n.hospitalBooked);
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(:final error) when outcomeUnknown(error):
        ref.invalidate(hospitalFormProvider(form.session));
        await showOutcomeUnknown(
          context,
          place: l10n.hospitalTitle,
          // 校医院页就在面板底下，挂上的号在它最上面。
          onCheck: () => Navigator.of(context).pop(),
        );
      case AsyncError(:final error):
        // 选的时间可能刚被别人挂走，签名也只认一次：重新取一遍。
        ref.invalidate(hospitalFormProvider(form.session));
        setState(() => _time = null);
        await showRucNotice(context,
            title: l10n.hospitalBookFailed, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  Future<void> _remind() async {
    final l10n = L10n.of(context);
    final scheduler = ref.read(reminderSchedulerProvider);
    if (!await scheduler.port.enabled()) {
      await scheduler.settings.setPermissionAsked();
      await scheduler.port.request();
      ref.invalidate(notificationsAllowedProvider);
    }
    final done = await ref.read(hospitalAlarmProvider.notifier).toggle(widget.department.name);
    if (done || !mounted) return;
    final open = await showRucConfirm(
      context,
      title: l10n.hospitalRemindBlocked,
      body: l10n.hospitalRemindBlockedBody,
      confirm: l10n.reminderOpenSystemSettings,
      dismiss: l10n.actionCancel,
    );
    if (!open || !mounted) return;
    _awaitingSettings = true;
    await _system.invokeMethod<void>('openAppSettings');
  }

  Future<void> _onResume() async {
    if (!_awaitingSettings) return;
    _awaitingSettings = false;
    if (!await ref.read(reminderSchedulerProvider).port.enabled() || !mounted) return;
    ref.invalidate(notificationsAllowedProvider);
    await ref.read(hospitalAlarmProvider.notifier).toggle(widget.department.name);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final schedules = widget.department.schedules;
    final days = _days(_schedule);
    final open = days.any((d) => HospitalHalf.values.any((h) => d.of(h)?.open ?? false));
    // 换号别时面板不跟着一高一矮。
    final kind = _kind;
    final rows = schedules.map((s) => _days(s).length).fold(0, math.max);
    // 正在挂号时拖不走：走掉了就看不到结果。
    return PopScope(
      canPop: !_booking,
      child: RucSheetFrame(
        title: widget.department.name,
        // 时间那一排要滑到面板边缘，所以下半截自己排，不放进有边距的 action。
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(horizontal: Gap.m),
                children: [
                  if (schedules.length > 1)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
                      child: Wrap(
                        spacing: Gap.s,
                        children: [
                          for (final (i, s) in schedules.indexed)
                            RucChip(
                              label: s.clinic.rank ?? l10n.hospitalOrdinary,
                              selected: i == _kind,
                              muted: true,
                              onPressed: () => setState(() {
                                _kind = i;
                                _pick = _onlyOpen(_schedule);
                                _time = null;
                                _asked = false;
                              }),
                            ),
                        ],
                      ),
                    ),
                  // 换一种号是换了一组时段，淡入淡出，不硬切。
                  RucSwitcher(
                    child: ConstrainedBox(
                      key: ValueKey(kind),
                      constraints: BoxConstraints(minHeight: rows * (_DayRow.height + Gap.s)),
                      child: days.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 36),
                              child: Text(
                                l10n.hospitalNoSchedule,
                                textAlign: TextAlign.center,
                                style: t.body.copyWith(color: context.colors.textSecondary),
                              ),
                            )
                          : Column(
                              children: [
                                for (final d in days)
                                  _DayRow(
                                    day: d,
                                    picked: _pick,
                                    onPick: _booking
                                        ? null
                                        : (s) {
                                            // 正在淡出的那一组不再接点击。
                                            if (kind != _kind) return;
                                            HapticFeedback.selectionClick();
                                            setState(() {
                                              _pick = s;
                                              _time = null;
                                            });
                                          },
                                  ),
                              ],
                            ),
                    ),
                  ),
                ],
              ),
            ),
            RucSwitcher(
              alignment: Alignment.bottomCenter,
              child: KeyedSubtree(key: ValueKey(open), child: open ? _bookBar(l10n) : _remindBar(l10n)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bookBar(L10n l10n) {
    final pick = _pick;
    final form = pick == null ? null : ref.watch(hospitalFormProvider(pick));
    final ready = form != null && form.showsValue ? form.requireValue : null;
    final time = ready == null ? null : _time ?? ready.times.firstOrNull;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RucMaybe(child: form == null ? null : _times(l10n, form, time)),
        _Bottom(
          // 按过才说差什么；平时空着。
          problem: pick == null && _asked,
          tip: pick == null
              ? (_asked ? l10n.hospitalPickFirst : '')
              : l10n.hospitalBringId(formatDate(l10n, pick.date), clockText(pick.half.pickUpBy)),
          button: RucButton(
            label: l10n.hospitalBook,
            primary: true,
            incomplete: pick == null,
            busy: _booking,
            onPressed: pick == null
                ? () => setState(() => _asked = true)
                : time == null
                    ? null
                    : () => _confirm(ready!, time),
          ),
        ),
      ],
    );
  }

  Widget _times(L10n l10n, AsyncValue<HospitalForm> form, HospitalTime? time) {
    if (form.hasError && !form.isLoading && form.error is HospitalNoPatient) return const NoPatientMessage();
    return RucAsync(
      value: form,
      onRetry: () => ref.invalidate(hospitalFormProvider(_pick!)),
      loading: const SizedBox(height: _Times.height, child: Center(child: RucSpinner())),
      data: (f) => f.times.isEmpty
          ? SizedBox(
              height: _Times.height,
              child: Center(
                child: Text(l10n.hospitalNoTimes, style: context.type.body.copyWith(color: context.colors.textSecondary)),
              ),
            )
          // 换了半天，取过的也淡入淡出，不硬切。
          : RucSwitcher(
              child: _Times(
                key: ValueKey(f.session),
                times: f.times,
                selected: time,
                onPick: _booking ? null : (v) => setState(() => _time = v),
              ),
            ),
    );
  }

  Widget _remindBar(L10n l10n) {
    final alarm = ref.watch(hospitalAlarmProvider);
    final on = alarm != null && alarm.departments.contains(widget.department.name);
    final now = DateTime.now();
    return _Bottom(
      tip: !on
          ? l10n.hospitalReleaseDaily
          : alarm.at.day == now.day
              ? l10n.hospitalRemindToday
              : l10n.hospitalRemindTomorrow,
      // 黑键变成灰键：整个键交替，底色不会一下子跳过去。
      button: RucSwitcher(
        fast: true,
        child: RucButton(
          key: ValueKey(on),
          label: on ? l10n.hospitalRemindOff : l10n.hospitalRemind,
          primary: !on,
          muted: on,
          onPressed: _remind,
        ),
      ),
    );
  }
}

/// 面板最下面：一句话和一个键。没有话时也占着地方，选中前后键不动。
class _Bottom extends StatelessWidget {
  const _Bottom({required this.tip, required this.button, this.problem = false});

  final String tip;

  /// [tip] 说的是还差什么。
  final bool problem;
  final Widget button;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Center(
                child: RucSwitcher(
                  fast: true,
                  alignment: Alignment.center,
                  child: Text(
                    tip,
                    key: ValueKey(tip),
                    textAlign: TextAlign.center,
                    style:
                        context.type.body.copyWith(color: problem ? context.colors.brand : context.colors.textSecondary),
                  ),
                ),
              ),
            ),
            button,
          ],
        ),
      );
}

/// 一天：星期与日期在左，上午、下午两个键。没放号的半天空着。
class _DayRow extends StatelessWidget {
  const _DayRow({required this.day, required this.picked, required this.onPick});

  static const height = 52.0;

  final HospitalDay day;
  final HospitalSession? picked;
  final ValueChanged<HospitalSession>? onPick;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    return Padding(
      // 键的右缘与下面的挂号键对齐，日期与标题对齐。
      padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.xs, Gap.s),
      child: Row(
        children: [
          SizedBox(
            width: 70,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(DateFormat.E(l10n.localeName).format(day.date), style: t.rowTitle),
                Text(
                  '${day.date.month}/${day.date.day}',
                  style: t.figureS.copyWith(fontSize: 13, height: 1.3, color: context.colors.textSecondary),
                ),
              ],
            ),
          ),
          for (final half in HospitalHalf.values) ...[
            const SizedBox(width: Gap.s),
            Expanded(
              child: switch (day.of(half)) {
                null => const SizedBox(height: height),
                final s => _Slot(session: s, selected: identical(s, picked), onTap: onPick),
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _Slot extends StatelessWidget {
  const _Slot({required this.session, required this.selected, required this.onTap});

  final HospitalSession session;
  final bool selected;
  final ValueChanged<HospitalSession>? onTap;

  /// 剩这么多以内才写出来，多的写了也没用。
  static const _few = 5;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final open = session.open;
    final half = halfName(l10n, session.half);
    return Semantics(
      button: true,
      enabled: open,
      selected: selected,
      child: RucPressScale(
        enabled: open,
        scale: 0.97,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: open && onTap != null ? () => onTap!(session) : null,
          // 底色与字色一起变过去。
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: selected ? 1 : 0),
            duration: Motion.press,
            curve: Motion.pressCurve,
            builder: (context, on, _) {
              final ink = open ? Color.lerp(c.onAvailable, c.available, on)! : c.textTertiary;
              return Container(
                constraints: const BoxConstraints(minHeight: _DayRow.height),
                alignment: Alignment.center,
                decoration: ShapeDecoration(
                  color: open ? Color.lerp(c.available, c.onAvailable, on) : null,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(Radii.control),
                    side: open ? BorderSide.none : BorderSide(color: c.border, width: 1.5),
                  ),
                ),
                child: Text.rich(
                  TextSpan(
                    text: open ? half : l10n.hospitalFull(half),
                    children: [
                      if (open && session.left <= _few)
                        TextSpan(
                          text: '  ${l10n.hospitalLeft(session.left)}',
                          style: t.rowMeta.copyWith(color: ink),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  style: open ? t.button.copyWith(color: ink) : t.rowTitle.copyWith(color: ink),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 一排可以横滑的具体时间。
class _Times extends StatelessWidget {
  const _Times({super.key, required this.times, required this.selected, required this.onPick});

  static const height = 56.0;

  final List<HospitalTime> times;
  final HospitalTime? selected;
  final ValueChanged<HospitalTime>? onPick;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return SizedBox(
      height: height,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: 6),
        itemCount: times.length,
        separatorBuilder: (_, _) => const SizedBox(width: Gap.s),
        itemBuilder: (context, i) {
          final time = times[i];
          final on = time.value == selected?.value;
          return Semantics(
            button: true,
            selected: on,
            child: GestureDetector(
              onTap: onPick == null
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      onPick!(time);
                      unawaited(Scrollable.ensureVisible(context,
                          alignment: 0.5, duration: Motion.of(context, Motion.enter), curve: Motion.enterCurve));
                    },
              child: RucPressScale(
                enabled: onPick != null,
                scale: 0.97,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: on ? 1 : 0),
                  duration: Motion.press,
                  curve: Motion.pressCurve,
                  builder: (context, f, _) => Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(
                      color: Color.lerp(c.surfaceMuted, c.onAvailable, f),
                      shape: rucShape(Radii.control),
                    ),
                    child: Text(
                      clockText(time.start),
                      style: t.figureS.copyWith(color: Color.lerp(t.figureS.color ?? c.textPrimary, c.available, f)),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
