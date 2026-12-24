/// 学校记录交给应用的样子：能力（life.dart、spaces.dart）列的每一条，和页面里开放给应用加内容的
/// 地方（plugins/details.dart）带的数据是同一份，应用拿编号对得上。
library;

import '../../systems/activities/activity.dart' show ActivitySummary, JoinedActivity;
import '../../systems/booking/booking.dart' show Reservation;
import '../../systems/course_catalog.dart' show CourseOffering;
import '../../systems/hall/hall.dart' show HallApplication;
import '../../systems/portal/notice.dart' show Notice;
import '../../systems/repair/repair.dart' show RepairTicket;
import '../../systems/reserve/reserve.dart' show ReserveOrder;
import '../../systems/visitor/visitor.dart' show VisitorBooking;
import 'common.dart';

Map<String, Object?> courseOfferingJson(CourseOffering c) => {
  'code': c.code,
  'name': c.name,
  'className': c.className,
  'department': c.department,
  'category': c.category,
  'credits': c.credits,
  'teacher': c.teacher,
  'campus': c.campus,
  'enrolled': c.enrolled,
  'capacity': c.capacity,
  'sessions': [
    for (final s in c.sessions)
      {
        'weekday': s.slot?.weekday,
        'firstPeriod': s.slot?.firstPeriod,
        'lastPeriod': s.slot?.lastPeriod,
        'weeks': s.span,
        'room': s.room,
      },
  ],
};

Map<String, Object?> reservationJson(Reservation r) => {
  'id': r.id,
  'room': r.roomName,
  'date': ymd(r.date),
  'from': hm(r.from),
  'to': hm(r.to),
  'active': r.active,
  'status': r.statusText,
  'sign': r.signText,
};

Map<String, Object?> communityOrderJson(ReserveOrder o) => {
  'id': o.id,
  'room': o.resourceId,
  'name': o.resourceName,
  'address': o.address,
  'periods': [
    for (final p in o.periods) {'date': ymd(p.date), 'start': hm(p.from), 'end': hm(p.to)},
  ],
  'text': o.periodText,
  'status': o.statusText,
  'cancellable': o.cancellable,
};

Map<String, Object?> hallApplicationJson(HallApplication x) => {
  'id': x.instId,
  'name': x.name,
  'ongoing': x.ongoing,
  'status': x.statusText,
  'node': x.node,
  'created': local(x.created),
  'finished': switch (x.finished) { final d? => local(d), null => null },
  'revocable': x.revocable,
};

Map<String, Object?> repairTicketJson(RepairTicket t) => {
  'id': t.processId,
  'kind': t.kind.name,
  'formNo': t.formNo,
  'state': t.state.name,
  'created': local(t.created),
};

/// 不含访客电话。
Map<String, Object?> visitorBookingJson(VisitorBooking v) => {
  'id': v.orderId,
  'name': v.name,
  'purpose': v.purpose,
  'start': local(v.start),
  'end': local(v.end),
  'status': v.status.name,
  'campus': v.campus,
  'gates': v.gates,
};

Map<String, Object?> noticeJson(Notice n) => {
  'id': n.id,
  'title': n.title,
  'org': n.org,
  'publishedAt': local(n.publishedAt),
  'pinned': n.pinned,
  'read': n.read,
};

Map<String, Object?> activityJson(ActivitySummary x) => {
  'id': x.id,
  'name': x.name,
  'begin': local(x.begin),
  'end': local(x.end),
  'location': x.location,
  'campus': x.campus,
  'awardsPoints': x.awardsPoints,
  'progress': x.progress,
  'registration': x.registration,
  'capacity': x.capacity,
  'registered': x.registered,
};

Map<String, Object?> joinedActivityJson(JoinedActivity x) => {
  'id': x.id,
  'name': x.name,
  'begin': local(x.begin),
  'end': local(x.end),
  'location': x.location,
};
