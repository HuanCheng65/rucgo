/// 会改学校系统的操作：预约、报名、访客、挂失、评教、报修、办事大厅。每一种是一个服务，
/// 页面、Remi、迷你应用发起的都从这里过（见 lib/state/campus_actions.dart）。
///
/// 与学校数据（data_services.dart）的分别：
/// - 用户看过、确认过的是这一份内容，所以用户装的插件只能在办之前拦下、在办完以后知道，
///   改不了内容和结果。App 自带的插件能改、能换办法。
/// - 出错不退回上一份实现再办一次，避免办两遍。
///
/// 付款、改密码、绑卡不在这里，插件看不到也拦不到。
library;

import 'dart:async';

import '../capabilities/campus/common.dart' show hm, local, ymd;
import '../systems/activities/activity.dart';
import '../systems/booking/booking.dart';
import '../systems/evaluation.dart';
import '../systems/hall/hall.dart';
import '../systems/hospital/hospital.dart';
import '../systems/repair/repair.dart';
import '../systems/reserve/reserve.dart';
import '../systems/smartcard/smartcard.dart';
import '../systems/visitor/visitor.dart';
import 'agent_services.dart' show ServiceType;
import 'js_plugin.dart';
import 'kernel.dart';
import 'miniapp_plugin.dart' show HookStopped;

/// 办一件事：[args] 是办什么，[school] 是交给学校系统的那一步。
class ActionRequest<A, R> {
  const ActionRequest(this.args, this.school, {this.cleared = const {}});

  final A args;
  final Future<R> Function(A args) school;

  /// 用户看过它们给的原因、决定照样办的插件，这一次不再拦。
  final Set<String> cleared;
}

typedef ActionService<A, R> = Method<ActionRequest<A, R>, R>;

/// 应用的后台那份可能要现起，办之前还可能要查课表。
const _policy = ServicePolicy(
  userIntercept: InterceptMode.restrict,
  timeout: Duration(seconds: 8),
  onProviderError: OnProviderError.stop,
);

/// 约一处空间：图书馆、教室这类房间，或成长空间的研讨室。
sealed class SpaceRequest {
  const SpaceRequest();
}

class RoomRequest extends SpaceRequest {
  const RoomRequest({
    required this.room,
    required this.date,
    required this.from,
    required this.to,
    required this.useTypeId,
    required this.participants,
    required this.extras,
  });

  final Room room;
  final DateTime date;
  final Duration from;
  final Duration to;
  final String useTypeId;
  final List<BookingUser> participants;
  final Map<String, String> extras;
}

class CommunityRequest extends SpaceRequest {
  const CommunityRequest(this.resourceId, this.slots, {required this.name});

  final int resourceId;
  final List<ReserveSlot> slots;

  /// 房间名，只给插件看；不知道时为空串。
  final String name;
}

/// 一条已有的空间预约。
sealed class SpaceReservation {
  const SpaceReservation();
}

class RoomReservation extends SpaceReservation {
  const RoomReservation(this.record);

  final Reservation record;
}

class CommunityReservation extends SpaceReservation {
  const CommunityReservation(this.order);

  final ReserveOrder order;
}

/// 报名一个活动。[detail] 只给插件看，不知道时为空。
typedef ActivityJoin = ({int id, ActivityDetail? detail});

typedef EvaluationSave = ({
  EvaluationBatch batch,
  EvaluationCourse course,
  Questionnaire form,
  EvaluationAnswers answers,
});

const spaceBook = ActionService<SpaceRequest, ReserveBooked>('action.space.book@1', policy: _policy);
const spaceCancel = ActionService<SpaceReservation, void>('action.space.cancel@1', policy: _policy);
const activityJoin = ActionService<ActivityJoin, String>('action.activity.join@1', policy: _policy);

/// 参数是报名记录的编号。
const activityLeave = ActionService<int, String>('action.activity.leave@1', policy: _policy);
const visitorBook = ActionService<VisitorRequest, void>('action.visitor.book@1', policy: _policy);
const visitorCancel = ActionService<VisitorBooking, void>('action.visitor.cancel@1', policy: _policy);
const hospitalBook = ActionService<HospitalOrder, void>('action.hospital.book@1', policy: _policy);
const hospitalCancel = ActionService<HospitalBooking, void>('action.hospital.cancel@1', policy: _policy);
const cardLossReport = ActionService<CardHolder, void>('action.card.loss.report@1', policy: _policy);
const cardLossCancel = ActionService<CardHolder, void>('action.card.loss.cancel@1', policy: _policy);
const evaluationSave = ActionService<EvaluationSave, void>('action.evaluation.save@1', policy: _policy);
const evaluationSubmit = ActionService<(EvaluationBatch, List<EvaluationCourse>), void>(
  'action.evaluation.submit@1',
  policy: _policy,
);
const repairSubmit = ActionService<(RepairKind, Map<String, Object>), void>('action.repair.submit@1', policy: _policy);

/// 交一张申请表的一步。退回上一步时的暂存不算办理，不经过这里。
const hallSubmit = ActionService<(HallLaunch, Map<int, Map<String, Object?>>), HallSubmitOutcome>(
  'action.hall.submit@1',
  policy: _policy,
);

/// 参数是申请的编号。
const hallRevoke = ActionService<int, void>('action.hall.revoke@1', policy: _policy);

/// App 自带的实现：交给学校系统。
class SchoolActionsPlugin extends Plugin {
  @override
  String get id => 'school.actions';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) {
    void provide<A, R>(ActionService<A, R> service) => scope.provide(service, (r) => r.school(r.args));
    provide(spaceBook);
    provide(spaceCancel);
    provide(activityJoin);
    provide(activityLeave);
    provide(visitorBook);
    provide(visitorCancel);
    provide(hospitalBook);
    provide(hospitalCancel);
    provide(cardLossReport);
    provide(cardLossCancel);
    provide(evaluationSave);
    provide(evaluationSubmit);
    provide(repairSubmit);
    provide(hallSubmit);
    provide(hallRevoke);
  }
}

// ---------------------------------------------------------------------------
// 交给迷你应用的样子
// ---------------------------------------------------------------------------

typedef _Json = Map<String, Object?>;

/// 一种操作在应用那边长什么样。应用只能看，交回的东西不用。
class ActionCodec<A, R> implements JsHookCodec {
  const ActionCodec(this.method, {required this.args, this.result});

  @override
  final ActionService<A, R> method;
  final Map<String, Object?> Function(A args) args;

  /// 办完的结果。为空时交 null。
  final Map<String, Object?>? Function(R result)? result;

  @override
  bool get kept => false;

  Object? encodeResult(R value) => result?.call(value);

  @override
  void Function() registerRemote(PluginScope scope, String kind, String app, JsRemoteCall call) {
    switch (kind) {
      case 'before':
        scope.intercept<ActionRequest<A, R>, R>(method, (r, next) async {
          if (r.cleared.contains(app)) return next(r);
          try {
            await call(args(r.args), null);
          } on HookStopped catch (e) {
            throw Blocked(e.reason, by: app, canContinue: e.canContinue);
          }
          return next(r);
        });
      case 'after':
        // 已经办成了，不让用户等应用记完；它出错照样计数。
        scope.intercept<ActionRequest<A, R>, R>(method, (r, next) async {
          final done = await next(r);
          unawaited(
            call(args(r.args), encodeResult(done)).then(
              (_) => scope.kernel.reportSuccess(scope.plugin),
              onError: (Object e) => scope.kernel.reportFailure(scope.plugin, e),
            ),
          );
          return done;
        });
      default:
        throw PolicyError('迷你应用只能用 after / before（$kind ${method.name}）');
    }
    return () {};
  }
}

_Json _period(DateTime date, Duration from, Duration to) => {'date': ymd(date), 'start': hm(from), 'end': hm(to)};

_Json _spaceRequest(SpaceRequest r) => switch (r) {
  RoomRequest() => {
    'kind': 'room',
    'place': r.room.name,
    'periods': [_period(r.date, r.from, r.to)],
    'people': r.participants.length + 1,
  },
  CommunityRequest() => {
    'kind': 'community',
    'place': r.name,
    'periods': [for (final s in r.slots) _period(s.date, s.from, s.to)],
  },
};

_Json _spaceReservation(SpaceReservation r) => switch (r) {
  RoomReservation(:final record) => {
    'kind': 'room',
    'place': record.roomName,
    'periods': [_period(record.date, record.from, record.to)],
  },
  CommunityReservation(:final order) => {
    'kind': 'community',
    'place': order.resourceName,
    'periods': [for (final p in order.periods) _period(p.date, p.from, p.to)],
  },
};

_Json _message(String m) => {'message': m.trim()};

final spaceBookJs = ActionCodec(spaceBook, args: _spaceRequest, result: (r) => {
  'next': switch (r) {
    ReserveDone() => 'done',
    ReserveNeedsApplication() => 'application',
    ReservePendingApplication() => 'unfinished',
  },
});
final spaceCancelJs = ActionCodec(spaceCancel, args: _spaceReservation);
final activityJoinJs = ActionCodec(activityJoin, args: (a) => {
  'id': a.id,
  if (a.detail case final d?) ...{'name': d.name, 'start': local(d.begin), 'end': local(d.end), 'location': d.location},
}, result: _message);
final activityLeaveJs = ActionCodec(activityLeave, args: (id) => {'registration': id}, result: _message);
final visitorBookJs = ActionCodec(visitorBook, args: (r) => {
  'campus': r.campus.name,
  'dates': [for (final d in r.days) ymd(d)],
  'visitors': [for (final v in r.visitors) v.name],
});
final visitorCancelJs = ActionCodec(visitorCancel, args: (b) => {
  'campus': b.campus,
  'date': ymd(b.start),
  'visitor': b.name,
});
final hospitalBookJs = ActionCodec(hospitalBook, args: (o) => {
  'department': o.clinic.department,
  'start': local(o.start),
});
final hospitalCancelJs = ActionCodec(hospitalCancel, args: (b) => {
  'department': b.department,
  'start': local(b.start),
});
final cardLossReportJs = ActionCodec(cardLossReport, args: (_) => const {});
final cardLossCancelJs = ActionCodec(cardLossCancel, args: (_) => const {});
final evaluationSaveJs = ActionCodec(evaluationSave, args: (a) => {
  'batch': a.batch.name,
  'course': a.course.name,
  'teacher': a.course.teacher,
});
final evaluationSubmitJs = ActionCodec(evaluationSubmit, args: (a) => {
  'batch': a.$1.name,
  'courses': [for (final c in a.$2) c.name],
});
final repairSubmitJs = ActionCodec(repairSubmit, args: (a) => {'kind': a.$1.name});
final hallSubmitJs = ActionCodec(hallSubmit, args: (a) => {
  'matter': a.$1.name,
  'lastStep': a.$1.lastStep,
}, result: (r) => {'done': r == HallSubmitOutcome.done});
final hallRevokeJs = ActionCodec(hallRevoke, args: (id) => {'id': id});

final actionServiceCodecs = <String, JsHookCodec>{
  for (final JsHookCodec c in [
    spaceBookJs, spaceCancelJs, activityJoinJs, activityLeaveJs, visitorBookJs, visitorCancelJs, hospitalBookJs,
    hospitalCancelJs, cardLossReportJs, cardLossCancelJs, evaluationSaveJs, evaluationSubmitJs, repairSubmitJs, hallSubmitJs, hallRevokeJs,
  ])
    c.method.name: c,
};

const spaceActionShape = {
  'kind': {
    'oneOf': ['room', 'community'],
  },
  'place': {'string': '房间名，不知道时为空'},
  'periods': {
    'list': {
      'date': {'string': 'YYYY-MM-DD'},
      'start': {'string': 'HH:mm'},
      'end': 'string',
    },
  },
  'people': {
    'optional': {'number': '几人用，含本人'},
  },
};

const _answer = {
  'message': {'string': '学校的答复'},
};

/// 开放给应用 before / after 的操作。SDK 里的 Actions 由它生成（plugin_types.dart）。
const openActions = [
  ServiceType(
    'action.space.book@1',
    describe: '预约一处空间。kind 是 room 的为图书馆、教室这类房间，community 的为成长空间。'
        'next 是 application 的还要交申请表，unfinished 是因为有一条没交表而没约成。',
    args: {'ref': 'SpaceAction'},
    result: {
      'next': {
        'oneOf': ['done', 'application', 'unfinished'],
      },
    },
  ),
  ServiceType('action.space.cancel@1', describe: '取消一条空间预约。', args: {'ref': 'SpaceAction'}, result: null),
  ServiceType(
    'action.activity.join@1',
    describe: '报名活动。',
    args: {
      'id': 'number',
      'name': {'optional': 'string'},
      'start': {
        'optional': {'string': 'ISO 时间，不带时区'},
      },
      'end': {'optional': 'string'},
      'location': {'optional': 'string'},
    },
    result: _answer,
  ),
  ServiceType('action.activity.leave@1', describe: '取消活动报名。', args: {'registration': 'number'}, result: _answer),
  ServiceType(
    'action.visitor.book@1',
    describe: '预约访客入校。',
    args: {
      'campus': 'string',
      'dates': {'list': 'string'},
      'visitors': {'list': 'string'},
    },
    result: null,
  ),
  ServiceType(
    'action.visitor.cancel@1',
    describe: '取消访客预约，同一次提交的几天、几位一起取消。',
    args: {'campus': 'string', 'date': 'string', 'visitor': 'string'},
    result: null,
  ),
  ServiceType(
    'action.hospital.book@1',
    describe: '在校医院挂号。',
    args: {
      'department': {'string': '科室'},
      'start': {'string': '就诊时间，ISO 时间，不带时区'},
    },
    result: null,
  ),
  ServiceType(
    'action.hospital.cancel@1',
    describe: '取消校医院的挂号。',
    args: {'department': 'string', 'start': 'string'},
    result: null,
  ),
  ServiceType('action.card.loss.report@1', describe: '挂失校园卡。', args: <String, Object?>{}, result: null),
  ServiceType('action.card.loss.cancel@1', describe: '解挂校园卡。', args: <String, Object?>{}, result: null),
  ServiceType(
    'action.evaluation.save@1',
    describe: '保存一门课的评教，提交前可以改。',
    args: {'batch': 'string', 'course': 'string', 'teacher': 'string'},
    result: null,
  ),
  ServiceType(
    'action.evaluation.submit@1',
    describe: '提交评教。',
    args: {
      'batch': 'string',
      'courses': {'list': 'string'},
    },
    result: null,
  ),
  ServiceType(
    'action.repair.submit@1',
    describe: '提交报修。',
    args: {
      'kind': {
        'oneOf': ['network', 'card', 'billing'],
      },
    },
    result: null,
  ),
  ServiceType(
    'action.hall.submit@1',
    describe: '提交办事大厅的申请表，分几步的每一步各一次。',
    args: {'matter': 'string', 'lastStep': 'boolean'},
    result: {
      'done': {'boolean': '办完了；false 是进入下一步'},
    },
  ),
  ServiceType('action.hall.revoke@1', describe: '撤回办事大厅的申请。', args: {'id': 'number'}, result: null),
];

/// 名字。
final miniAppActionNames = {for (final a in openActions) a.name};
