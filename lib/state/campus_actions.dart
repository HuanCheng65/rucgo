/// 改学校系统的唯一入口：页面、Remi 的工具、迷你应用的能力都调 [CampusActions]，插件才能
/// 对每一处发起的都管用（服务见 lib/plugins/action_services.dart）。办完不论成败，让相关
/// 数据重取：请求可能已经改了学校那边，只是答复没回来。
///
/// 应用拦下了：
/// - 说了不能继续的，抛 [ActionStopped]，发起的一方照出错显示原因。
/// - 允许用户自己决定的，先弹框问用户；用户不办，抛 [ActionDeclined]，发起的一方不用再说。
///   Remi 替用户办的时候（[withoutActionPrompt]）不弹框，也抛 [ActionStopped]，由它做成
///   待确认卡片。
library;

import 'dart:async';

import 'package:flutter/widgets.dart' show GlobalKey, NavigatorState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderOrFamily;

import '../design/dialogs.dart' show showRucConfirm;
import '../l10n/l10n.dart';
import '../miniapp/apps.dart' show miniAppByCaller;
import '../plugins/action_services.dart';
import '../plugins/kernel.dart' show Blocked;
import '../systems/activities/activity.dart' show ActivityDetail;
import '../systems/booking/booking.dart';
import '../systems/evaluation.dart';
import '../systems/hall/hall.dart';
import '../systems/repair/repair.dart' show RepairKind;
import '../systems/reserve/reserve.dart';
import '../systems/hospital/hospital.dart';
import '../systems/smartcard/smartcard.dart' show CardHolder;
import '../systems/visitor/visitor.dart';
import 'activities.dart';
import 'booking.dart';
import 'dependencies.dart';
import 'evaluation.dart';
import 'hall.dart';
import 'plugins.dart';
import 'repair.dart';
import 'reserve.dart';
import 'hospital.dart';
import 'smartcard.dart';
import 'visitor.dart';

/// 用户装的应用拦下了这一步，没有办理。
class ActionStopped implements Exception {
  const ActionStopped({required this.by, required this.reason, this.canContinue = false});

  /// 应用的名字。
  final String by;
  final String reason;

  /// 用户可以照样办。
  final bool canContinue;

  @override
  String toString() => '「$by」：$reason';
}

/// 用户看了应用给的原因，决定不办了。
class ActionDeclined implements Exception {
  const ActionDeclined();

  @override
  String toString() => '已取消，没有办理';
}

/// 用户决定要不要继续。交回 null 是现在没法问（没有界面）。
typedef ActionPrompt = Future<bool?> Function(ActionStopped stopped);

const _quiet = #actionWithoutPrompt;

/// [body] 里办的事被应用拦下时不弹框，直接抛 [ActionStopped]。
R withoutActionPrompt<R>(R Function() body) => runZoned(body, zoneValues: {_quiet: true});

/// 最外层的导航，换身份时跟着界面一起换。
final rootNavigatorProvider = Provider<GlobalKey<NavigatorState>>((ref) => GlobalKey(), name: 'rootNavigator');

final actionPromptProvider = Provider<ActionPrompt>(
  (ref) => (stopped) async {
    final context = ref.read(rootNavigatorProvider).currentContext;
    if (context == null || !context.mounted) return null;
    final l10n = L10n.of(context);
    return showRucConfirm(
      context,
      title: stopped.by,
      body: stopped.reason,
      confirm: l10n.actionStoppedContinue,
      dismiss: l10n.actionCancel,
      scrollable: true,
    );
  },
  name: 'actionPrompt',
);

final campusActionsProvider = Provider<CampusActions>(CampusActions._, name: 'campusActions');

class CampusActions {
  CampusActions._(this._ref);

  final Ref _ref;

  Future<R> _act<A, R>(
    ActionService<A, R> service,
    A args,
    Future<R> Function(A args) school, {
    required List<ProviderOrFamily> stale,
  }) async {
    final kernel = _ref.read(pluginKernelProvider);
    await pluginsSettled(kernel);
    final cleared = <String>{};
    // 一次操作最多交一次。
    Future<R>? sent;
    try {
      while (true) {
        try {
          return await kernel.call(
            service,
            ActionRequest(args, (a) => sent ??= school(a), cleared: {...cleared}),
          );
        } on Blocked catch (e) {
          final by = e.by;
          final stopped = ActionStopped(
            by: by == null ? 'RUCGo' : miniAppByCaller(by)?.name ?? by,
            reason: e.reason,
            canContinue: by != null && e.canContinue && sent == null,
          );
          if (!stopped.canContinue || Zone.current[_quiet] == true || cleared.contains(by)) throw stopped;
          switch (await _ref.read(actionPromptProvider)(stopped)) {
            case null:
              throw stopped;
            case false:
              throw const ActionDeclined();
            case true:
              cleared.add(by!);
          }
        }
      }
    } finally {
      if (sent != null) stale.forEach(_ref.container.invalidate);
    }
  }

  List<ProviderOrFamily> get _bookings => [
    myReservationsProvider,
    roomsProvider,
    reserveOrdersProvider,
    reserveSlotsProvider,
  ];

  Future<ReserveBooked> _space(SpaceRequest request) => _act(spaceBook, request, (r) async {
    switch (r) {
      case RoomRequest():
        await _ref.read(bookingRepositoryProvider).book(
          room: r.room,
          date: r.date,
          from: r.from,
          to: r.to,
          useTypeId: r.useTypeId,
          participants: r.participants,
          extras: r.extras,
        );
        return const ReserveDone();
      case CommunityRequest():
        return _ref.read(reserveRepositoryProvider).book(r.resourceId, r.slots);
    }
  }, stale: _bookings);

  Future<void> bookRoom({
    required Room room,
    required DateTime date,
    required Duration from,
    required Duration to,
    required String useTypeId,
    required List<BookingUser> participants,
    required Map<String, String> extras,
  }) => _space(RoomRequest(
    room: room,
    date: date,
    from: from,
    to: to,
    useTypeId: useTypeId,
    participants: participants,
    extras: extras,
  ));

  /// 约成长空间。[name] 给插件看，不给时用取过的详情里的。
  Future<ReserveBooked> bookCommunity(int resourceId, List<ReserveSlot> slots, {String? name}) => _space(
    CommunityRequest(resourceId, slots, name: name ?? _cached(reserveResourceProvider(resourceId))?.name ?? ''),
  );

  Future<void> _cancelSpace(SpaceReservation reservation) => _act(
    spaceCancel,
    reservation,
    (r) => switch (r) {
      RoomReservation(:final record) => _ref.read(bookingRepositoryProvider).cancel(record),
      CommunityReservation(:final order) => _ref.read(reserveRepositoryProvider).cancel(order),
    },
    stale: _bookings,
  );

  Future<void> cancelReservation(Reservation record) => _cancelSpace(RoomReservation(record));

  Future<void> cancelCommunity(ReserveOrder order) => _cancelSpace(CommunityReservation(order));

  Future<String> joinActivity(int id, {ActivityDetail? detail}) => _act(
    activityJoin,
    (id: id, detail: detail ?? _cached(activityDetailProvider(id))),
    (a) => _ref.read(activitiesRepositoryProvider).register(a.id),
    stale: [activityRegistrationProvider, joinedActivitiesProvider, upcomingActivitiesProvider],
  );

  /// 取消报名。参数是报名记录的编号。
  Future<String> leaveActivity(int registrationId) => _act(
    activityLeave,
    registrationId,
    (id) => _ref.read(activitiesRepositoryProvider).cancel(id),
    stale: [activityRegistrationProvider, joinedActivitiesProvider, upcomingActivitiesProvider],
  );

  Future<void> bookVisitor(VisitorRequest request) => _act(
    visitorBook,
    request,
    (r) => _ref.read(visitorRepositoryProvider).submit(r),
    stale: [visitorBookingsProvider, pastVisitorsProvider],
  );

  Future<void> cancelVisitor(VisitorBooking booking) => _act(
    visitorCancel,
    booking,
    (b) => _ref.read(visitorRepositoryProvider).cancel(b),
    stale: [visitorBookingsProvider],
  );

  /// 校医院挂号。
  Future<void> bookHospital(HospitalOrder order) => _act(
    hospitalBook,
    order,
    (o) => _ref.read(hospitalRepositoryProvider).book(o),
    stale: [hospitalBookingsProvider, hospitalBoardProvider],
  );

  Future<void> cancelHospital(HospitalBooking booking) => _act(
    hospitalCancel,
    booking,
    (b) => _ref.read(hospitalRepositoryProvider).cancel(b),
    stale: [hospitalBookingsProvider, hospitalBoardProvider],
  );

  Future<void> reportCardLoss(CardHolder holder) => _act(
    cardLossReport,
    holder,
    (h) => _ref.read(smartcardRepositoryProvider).reportLoss(h),
    stale: [cardHolderProvider],
  );

  Future<void> cancelCardLoss(CardHolder holder) => _act(
    cardLossCancel,
    holder,
    (h) => _ref.read(smartcardRepositoryProvider).cancelLoss(h),
    stale: [cardHolderProvider],
  );

  /// 一次存好几门时 [refresh] 给假，存完自己重取：每存一门取一次清单会撞上限流。
  Future<void> saveEvaluation(
    EvaluationBatch batch,
    EvaluationCourse course,
    Questionnaire form,
    EvaluationAnswers answers, {
    bool refresh = true,
  }) => _act(
    evaluationSave,
    (batch: batch, course: course, form: form, answers: answers),
    (a) => _ref.read(evaluationSourceProvider(a.batch.system)).saveEvaluation(a.batch, a.course, a.form, a.answers),
    stale: [if (refresh) evaluationRoundProvider(batch)],
  );

  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses) => _act(
    evaluationSubmit,
    (batch, courses),
    (a) => _ref.read(evaluationSourceProvider(a.$1.system)).submitEvaluations(a.$1, a.$2),
    stale: [evaluationRoundProvider(batch)],
  );

  Future<void> submitRepair(RepairKind kind, Map<String, Object> body) => _act(
    repairSubmit,
    (kind, body),
    (a) => _ref.read(repairRepositoryProvider).submit(a.$1, a.$2),
    stale: [repairTicketsProvider],
  );

  Future<HallSubmitOutcome> submitHall(HallLaunch launch, Map<int, Map<String, Object?>> formData) => _act(
    hallSubmit,
    (launch, formData),
    (a) => _ref.read(hallRepositoryProvider).submit(a.$1, a.$2),
    stale: [hallApplicationsProvider, hallCountsProvider],
  );

  /// 退回上一步前先存一下这一步，不算办理。
  Future<HallSubmitOutcome> saveHallStep(HallLaunch launch, Map<int, Map<String, Object?>> formData) =>
      _ref.read(hallRepositoryProvider).submit(launch, formData, back: true);

  Future<void> revokeHall(int instId) => _act(
    hallRevoke,
    instId,
    (id) => _ref.read(hallRepositoryProvider).revoke(id),
    stale: [hallApplicationsProvider, hallCountsProvider],
  );

  /// 手上已经有的，没有就算了，不为它去取。
  // 注释里说的替代写法 provider.exist 这一版 riverpod 还没有。
  // ignore: deprecated_member_use
  T? _cached<T>(FutureProvider<T> provider) => _ref.exists(provider) ? _ref.read(provider).value : null;
}
