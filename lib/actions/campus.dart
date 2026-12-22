/// 校园里各种办理的规则与说法：能不能办、为什么不能办、要办的是什么。
///
/// 只看已经取到的数据，不取数：Remi 的工具与迷你应用的能力各有取数的办法，取到以后都用这里
/// 核对、都用这里写「要做什么」，两边不会一个放行一个拒绝。
library;

import '../systems/activities/activity.dart';
import '../systems/booking/booking.dart';
import '../systems/evaluation.dart';
import '../systems/reserve/reserve.dart';
import '../systems/smartcard/smartcard.dart';
import '../systems/visitor/visitor.dart';
import 'statement.dart';

enum RefusalKind {
  /// 给的参数不对，改了能再试。
  arguments,

  /// 学校此刻的情况不允许：被约走了、已经报过名。
  state,

  /// 要在 App 的页面或网页上办，见 [ActionRefused.where]。
  elsewhere,
}

/// 核对没过。
class ActionRefused implements Exception {
  const ActionRefused.arguments(this.message) : kind = RefusalKind.arguments, where = null;
  const ActionRefused.state(this.message) : kind = RefusalKind.state, where = null;
  const ActionRefused.elsewhere(this.message, {required String this.where}) : kind = RefusalKind.elsewhere;

  final RefusalKind kind;
  final String message;

  /// 能办它的地方：「活动页」。
  final String? where;

  @override
  String toString() => where == null ? message : '$message，要在 RUCGo 的$where里办理';
}

String _clock(Duration d) => '${'${d.inHours}'.padLeft(2, '0')}:${'${d.inMinutes % 60}'.padLeft(2, '0')}';

// ---------------------------------------------------------------------------
// 图书馆、教室等房间
// ---------------------------------------------------------------------------

String placeOf(Room room) => '${room.type.venue.name} · ${room.name}';

/// 这一段在 [room] 能不能约：对齐时段格、时长合规定、空着。
void checkRoomTime(Room room, Duration from, Duration to) {
  final free = room.availability, policy = room.policy;
  final slice = free.slice.inMinutes;
  if (to <= from) throw const ActionRefused.arguments('结束时间要晚于开始时间');
  if (slice > 0 && ((from - free.opensAt).inMinutes % slice != 0 || (to - free.opensAt).inMinutes % slice != 0)) {
    throw ActionRefused.arguments('起止时间要对齐到 $slice 分钟一格，从 ${_clock(free.opensAt)} 起算');
  }
  if (to - from < policy.minDuration || to - from > policy.maxDuration) {
    throw ActionRefused.arguments('这间房一次可预约 ${policy.minDuration.inMinutes}–${policy.maxDuration.inMinutes} 分钟');
  }
  if (from < free.opensAt || to > free.closesAt || !free.isFree(from, to)) {
    throw ActionRefused.state('${_clock(from)}–${_clock(to)} 不可预约，请先查询空闲时段');
  }
}

/// [people] 含本人。
void checkRoomPeople(Room room, int people) {
  final p = room.policy;
  if (people < p.minUsers || people > p.maxUsers) {
    throw ActionRefused.arguments('这间房需 ${p.minUsers}–${p.maxUsers} 人（含本人），现在是 $people 人');
  }
}

/// 预约时要另填的栏目里，有 App 填不了的。
void checkRoomForm(Iterable<ExtraField> fields) {
  final bad = [for (final f in fields) if (f.kind == ExtraFieldKind.unsupported) f.label];
  if (bad.isNotEmpty) throw ActionRefused.elsewhere('这间房要另填${bad.map((l) => '「$l」').join('、')}', where: '空间预约');
}

ActionStatement bookRoomStatement(
  Room room, {
  required DateTime date,
  required Duration from,
  required Duration to,
  required String purpose,
  required List<BookingUser> participants,
  required List<(String, String)> extras,
}) => ActionStatement(
  '预约 ${placeOf(room)}',
  details: [
    When(date, from, to),
    '共 ${participants.length + 1} 人',
    participants.isEmpty
        ? '除本人外没有参与人'
        : '参与人 ${[for (final u in participants) u.fullName.isEmpty ? u.username : '${u.fullName}（${u.username}）'].join('、')}',
    '用途：$purpose',
    for (final (label, value) in extras) '$label：${clipText(value)}',
  ],
);

void checkCancelRoom(Reservation r) {
  if (!r.active) throw ActionRefused.state('这条预约不能取消（${r.statusText}）');
}

const _released = '取消后该时段释放，不能恢复';

ActionStatement cancelRoomStatement(Reservation r) =>
    ActionStatement('取消 ${r.roomName} 的预约', details: [When(r.date, r.from, r.to)], effect: _released);

// ---------------------------------------------------------------------------
// 成长空间
// ---------------------------------------------------------------------------

/// 有 App 填不了的内容。
void checkCommunityRoom(ReserveResourceDetail room) {
  if (room.webOnlyReasons.isNotEmpty) {
    throw ActionRefused.elsewhere('${room.name} 预约时${room.webOnlyReasons.join('、')}', where: '预约页');
  }
}

/// 选的这几格能不能一起约。
void checkCommunitySlots(ReserveResourceDetail room, List<ReserveSlot> picked) {
  if (picked.isEmpty) throw const ActionRefused.arguments('没有选时段');
  final closed = [for (final s in picked) if (!s.bookable) s.label];
  if (closed.isNotEmpty) throw ActionRefused.state('${closed.join('、')} 不可预约，请先查询空闲时段');
  if (room.slotLimit case final limit? when picked.length > limit) {
    throw ActionRefused.arguments('${room.name} 一次最多约 $limit 个时段');
  }
}

/// [application] 是约下以后还要交的申请表。
ActionStatement bookCommunityStatement(String name, List<ReserveSlot> picked, {String? application}) {
  // 挨着的并成一段，隔开的各写各的。
  final spans = <(DateTime, Duration, Duration)>[];
  for (final s in [...picked]..sort((a, b) => a.from.compareTo(b.from))) {
    if (spans.lastOrNull case (final d, final from, final to) when d == s.date && to == s.from) {
      spans.last = (d, from, s.to);
    } else {
      spans.add((s.date, s.from, s.to));
    }
  }
  return ActionStatement(
    '预约 $name',
    details: [for (final (d, from, to) in spans) When(d, from, to)],
    effect: application == null ? null : '约下后还要填写并提交「$application」才算约成，填写与提交另行确认',
  );
}

void checkCancelCommunity(ReserveOrder o) {
  if (!o.cancellable) throw ActionRefused.state('这条预约不能取消（${o.statusText}）');
}

ActionStatement cancelCommunityStatement(ReserveOrder o) => ActionStatement(
  '取消 ${o.resourceName} 的预约',
  details: o.periods.isEmpty ? [o.periodText] : [for (final p in o.periods) When(p.date, p.from, p.to)],
  effect: _released,
);

// ---------------------------------------------------------------------------
// 活动
// ---------------------------------------------------------------------------

/// 学校按钮下的说明，去掉标签。
String registrationNote(RegistrationState s) => s.note.replaceAll(RegExp(r'<[^>]*>'), '').trim();

/// 能不能报名。登记的手机号另取，没有的用 [noContactPhone]。
void checkJoinActivity(ActivityDetail detail, RegistrationState state) {
  switch (state.action) {
    case RegistrationAction.register:
      break;
    case RegistrationAction.cancel:
      throw const ActionRefused.state('已报名这个活动');
    case RegistrationAction.none:
      throw ActionRefused.state(
        '这个活动现在不能报名：${[state.label, registrationNote(state)].where((t) => t.isNotEmpty).join('，')}',
      );
    case RegistrationAction.upload || RegistrationAction.evaluate || RegistrationAction.team:
      throw ActionRefused.elsewhere('这个活动要先办「${state.label}」', where: '活动页');
  }
  if (detail.teamOnly) throw const ActionRefused.elsewhere('这个活动只能团队报名', where: '活动页');
}

const noContactPhone = ActionRefused.elsewhere('学务中心没有登记联系手机号，要先在网页上填写并验证', where: '活动页');

/// 按钮上的字照学校给的写：「候补报名」不是「报名」。
ActionStatement joinActivityStatement(ActivityDetail detail, RegistrationState state, String phone) => ActionStatement(
  '${state.label}「${detail.name}」',
  details: [
    When.span(detail.begin, detail.end),
    if (detail.location.isNotEmpty) detail.location,
    '联系手机：${tailOf(phone)}',
  ],
  effect: '报名后可以取消',
);

/// 能取消时返回报名记录的编号。
int checkLeaveActivity(RegistrationState state) => switch (state) {
  RegistrationState(action: RegistrationAction.cancel, :final registrationId?) => registrationId,
  _ => throw const ActionRefused.state('这个活动现在不能取消报名'),
};

/// [time] 给 [When]，或已经写好的文字。
ActionStatement leaveActivityStatement(String name, Object time) =>
    ActionStatement('取消「$name」的报名', details: [time], effect: '取消后名额释放，不能恢复');

// ---------------------------------------------------------------------------
// 校园卡
// ---------------------------------------------------------------------------

/// [cancel] 为真是解挂。
void checkCardLoss(CardHolder holder, {required bool cancel}) {
  if (holder.lost != cancel) throw ActionRefused.state(cancel ? '校园卡没有挂失' : '校园卡已挂失');
}

ActionStatement cardLossStatement(CardHolder holder, {required bool cancel}) => ActionStatement(
  '${cancel ? '解挂' : '挂失'}校园卡（学工号${tailOf(holder.serial)}）',
  effect: cancel ? '解挂后恢复消费，可以再挂失' : '挂失后不能消费，可以再解挂',
);

// ---------------------------------------------------------------------------
// 访客
// ---------------------------------------------------------------------------

void checkVisitorDays(CampusRules rules, List<DateTime> days, DateTime today) {
  if (days.isEmpty) throw const ActionRefused.arguments('至少选一天');
  final last = DateTime(today.year, today.month, today.day + rules.days - 1);
  if (days.any((d) => d.isBefore(today) || d.isAfter(last))) {
    throw ActionRefused.arguments('只能预约今天起 ${rules.days} 天以内的日子');
  }
}

/// [purposes] 是学校给的几种，「其他」要另写明。
void checkVisitorPurpose(List<String> purposes, String purpose) {
  final all = [...purposes, otherPurpose];
  if (!all.contains(purpose)) throw ActionRefused.arguments('事由只能是 ${all.join('、')}');
}

/// 往期访客没有证件类型的记录时，App 替不了用户选。
IdentityType pastVisitorIdentity(PastVisitor v) =>
    v.identityType ?? (throw ActionRefused.elsewhere('${v.name} 没有证件类型的记录', where: '访客预约'));

/// [from] 说明各位访客的信息从哪来（「往期访客」「用户给出」），Remi 用。
ActionStatement bookVisitorStatement(VisitorRequest r, {List<String>? from}) => ActionStatement(
  '预约访客入校',
  details: [
    for (final (i, v) in r.visitors.indexed)
      [
        '${v.name}${from == null ? '' : '（${from[i]}）'}',
        '手机${tailOf(v.phone)}',
        '证件${tailOf(v.identityNumber)}',
        if (v.plate.isNotEmpty) '车牌 ${v.plate}',
      ].join('，'),
    When.days(r.days),
    '校门：${r.campus.name}${r.gates.isEmpty ? '' : ' ${[for (final g in r.gates) g.name].join('、')}'}',
    '事由：${r.purpose == otherPurpose ? clipText(r.purposeDetail) : r.purpose}',
    if (r.approvers.isNotEmpty) '审批人：${[for (final a in r.approvers) a.name].join('、')}',
  ],
  effect: r.approvers.isEmpty ? '预约后可以取消' : '提交后交给审批人审批',
);

/// 提交一次访客预约的结果。[added] 是预约记录里多出来的几条。
class VisitorsBooked {
  const VisitorsBooked(this.added, {this.problem, this.unread = false});

  final List<VisitorBooking> added;

  /// 有几条没约上时学校给的原因。
  final String? problem;

  /// 交上去了，但记录没读回来：不能当成失败，否则会再交一次。
  final bool unread;
}

/// 提交，并从预约记录里认出新的那几条。[before] 是提交之前的记录。
Future<VisitorsBooked> submitVisitors({
  required List<VisitorBooking> before,
  required Future<List<VisitorBooking>> Function() bookings,
  required Future<void> Function() submit,
}) async {
  final known = {for (final b in before) b.orderId};
  String? problem;
  try {
    await submit();
  } on VisitorFailure catch (e) {
    // 有几条没约上时学校照样约下其余的，另附原因。
    if (e.code != 'partial') rethrow;
    problem = e.message;
  }
  try {
    return VisitorsBooked([for (final b in await bookings()) if (!known.contains(b.orderId)) b], problem: problem);
  } on Object {
    return VisitorsBooked(const [], problem: problem, unread: true);
  }
}

ActionStatement cancelVisitorStatement(List<String> visitors, List<DateTime> days) => ActionStatement(
  '取消 ${visitors.join('、')} 的入校预约',
  details: [When.days(days)],
  effect: '同一次提交的几天、几位一起取消，不能恢复',
);

// ---------------------------------------------------------------------------
// 评教
// ---------------------------------------------------------------------------

String evaluationLabel(EvaluationCourse c) => c.teacher.isEmpty ? c.name : '${c.name}（${c.teacher}）';

/// 这一批 App 能不能填。
void checkEvaluationBatch(EvaluationBatch batch, DateTime now) {
  if (!batch.byIndicator) throw const ActionRefused.elsewhere('这一批评教不按指标打分', where: '评教页');
  if (!batch.isOpen(now)) throw const ActionRefused.state('这一批评教不在开放时间内');
}

/// 提交之前：都保存过、没交过。
void checkSubmitEvaluations(List<EvaluationCourse> picked) {
  if (picked.where((c) => c.submitted).firstOrNull case final c?) {
    throw ActionRefused.state('「${c.name}」已提交，不能再改');
  }
  if (picked.where((c) => !c.saved).firstOrNull case final c?) {
    throw ActionRefused.state('「${c.name}」还没有保存评价');
  }
}

/// 一门课的评价写成一句：得分、各档选了几题、写了什么评语。
String evaluationText(Questionnaire form, EvaluationAnswers answers) {
  final levels = <String, int>{};
  final written = <String>[];
  for (final q in form.questions) {
    if (!q.answerable || !questionActive(form, answers, q)) continue;
    final picked = [?answers.single[q.key], ...?answers.multiple[q.key]];
    for (final o in q.options.where((o) => picked.contains(o.key))) {
      levels[o.level] = (levels[o.level] ?? 0) + 1;
      if (answers.optionText[(q.key, o.key)] case final t? when t.trim().isNotEmpty) written.add(t);
    }
    for (final t in [answers.text[q.key], answers.second[q.key]]) {
      if (t != null && t.trim().isNotEmpty) written.add(t);
    }
  }
  return [
    '总分 ${totalScore(form, answers)}/${form.fullScore}',
    if (levels.length == 1)
      '各项都选「${levels.keys.single}」'
    else
      for (final MapEntry(:key, :value) in levels.entries) '「$key」$value 项',
    if (written.isNotEmpty) '评语：${[for (final t in written) clipText(t, 500)].join('；')}',
  ].join('，');
}

typedef EvaluatedCourse = (EvaluationCourse, Questionnaire, EvaluationAnswers);

List<Object> evaluationLines(List<EvaluatedCourse> items) => [
  for (final (c, form, answers) in items) '${evaluationLabel(c)}：${evaluationText(form, answers)}',
];

ActionStatement saveEvaluationStatement(EvaluationBatch batch, List<EvaluatedCourse> items) => ActionStatement(
  '保存「${batch.name}」${items.length} 门课的评价',
  details: evaluationLines(items),
  effect: '提交前可以修改',
);

ActionStatement submitEvaluationStatement(EvaluationBatch batch, List<EvaluatedCourse> items) => ActionStatement(
  '提交「${batch.name}」${items.length} 门课的评教',
  details: evaluationLines(items),
  effect: '提交后不能修改',
);
