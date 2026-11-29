import 'package:dio/dio.dart';

import '../../agent/actions.dart';
import '../../agent/llm_client.dart';
import '../../agent/results.dart';
import '../../agent/sse.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/assistant.dart';

/// 工具与模型交来的标识换成界面上的话。助手的过程行、错误提示只从这里取字。

String _when(L10n l10n, DateTime from, DateTime to) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  if (from == to) return from == today ? l10n.assistantStepToday : l10n.assistantStepDay(from);
  return l10n.assistantStepRange(from, to);
}

/// 一步进行中时那一行写什么。
String stepRunning(L10n l10n, StepTopic topic) => switch (topic) {
      DayTopic(:final from, :final to) => l10n.assistantStepDayRunning(_when(l10n, from, to)),
      GradesTopic() => l10n.assistantStepGradesRunning,
      NoticesTopic(query: final String q) => l10n.assistantStepNoticeQueryRunning(q),
      NoticesTopic() => l10n.assistantStepNoticesRunning,
      CardTopic() => l10n.assistantStepCardRunning,
      SpacesTopic(:final date) => l10n.assistantStepSpacesRunning(_day(l10n, date)),
      ClassroomsTopic(:final date) => l10n.assistantStepClassroomsRunning(_day(l10n, date)),
      HallSearchTopic(:final query) => l10n.assistantStepMatterRunning(query),
      HallStatusTopic() => l10n.assistantStepApplicationsRunning,
      OpenTopic() => l10n.assistantStepOpenRunning,
      SpaceBookTopic(place: final String p) => l10n.assistantStepBookPlaceRunning(p),
      SpaceBookTopic() => l10n.assistantStepBookRunning,
      BookingCancelTopic(listing: true) => l10n.assistantStepBookingsRunning,
      BookingCancelTopic() => l10n.assistantStepCancelRunning,
      HallFillTopic(matter: final String m) => l10n.assistantStepFillMatterRunning(m),
      HallFillTopic() => l10n.assistantStepFillRunning,
      HallSubmitTopic() => l10n.assistantStepSubmitRunning,
      UnknownTopic() => l10n.assistantStepOtherRunning,
    };

/// 一步完成后那一行写什么。
String stepDone(L10n l10n, StepTopic topic) => switch (topic) {
      DayTopic(:final from, :final to) => l10n.assistantStepDayDone(_when(l10n, from, to)),
      GradesTopic() => l10n.assistantStepGradesDone,
      NoticesTopic(query: final String q) => l10n.assistantStepNoticeQueryDone(q),
      NoticesTopic() => l10n.assistantStepNoticesDone,
      CardTopic() => l10n.assistantStepCardDone,
      SpacesTopic(:final date) => l10n.assistantStepSpacesDone(_day(l10n, date)),
      ClassroomsTopic(:final date) => l10n.assistantStepClassroomsDone(_day(l10n, date)),
      HallSearchTopic(:final query) => l10n.assistantStepMatterDone(query),
      HallStatusTopic() => l10n.assistantStepApplicationsDone,
      OpenTopic() => l10n.assistantStepOpenDone,
      SpaceBookTopic(place: final String p) => l10n.assistantStepBookPlaceDone(p),
      SpaceBookTopic() => l10n.assistantStepBookDone,
      BookingCancelTopic(listing: true) => l10n.assistantStepBookingsDone,
      BookingCancelTopic() => l10n.assistantStepCancelDone,
      HallFillTopic(matter: final String m) => l10n.assistantStepFillMatterDone(m),
      HallFillTopic() => l10n.assistantStepFillDone,
      HallSubmitTopic() => l10n.assistantStepSubmitDone,
      UnknownTopic() => l10n.assistantStepOtherDone,
    };

/// 用户在卡片上做成的那一步，过程里写什么。
String actionDone(L10n l10n, CardActionKind kind) => switch (kind) {
      CardActionKind.undoBooking => l10n.assistantActionUndo,
      CardActionKind.cancelBooking => l10n.assistantActionCancel,
      CardActionKind.submitApplication => l10n.assistantActionSubmit,
    };

String _day(L10n l10n, DateTime? date) {
  final now = DateTime.now();
  final d = date ?? DateTime(now.year, now.month, now.day);
  return _when(l10n, d, d);
}

/// 一步完成后展开看到的那句摘要：查到了几条，缺了哪几类；没做成就是「未完成」。
String? stepSummary(L10n l10n, StepView step) {
  final run = step.run;
  if (run == null) return null;
  final output = run.output;
  if (output == null) return l10n.assistantStepFailed;
  final parts = [
    for (final MapEntry(key: kind, value: n) in output.counts.entries) ?_count(l10n, kind, n),
    if (output.missing.isNotEmpty) l10n.assistantStepMissing(output.missing.map((k) => kindName(l10n, k)).join('、')),
  ];
  return parts.isEmpty ? null : parts.join('，');
}

String? _count(L10n l10n, DataKind kind, int n) => switch (kind) {
      DataKind.courses => l10n.assistantCountCourses(n),
      DataKind.calendar => l10n.assistantCountCalendar(n),
      DataKind.events => l10n.assistantCountEvents(n),
      DataKind.exams => l10n.assistantCountExams(n),
      DataKind.reservations => l10n.assistantCountReservations(n),
      DataKind.communityReservations => l10n.assistantCountCommunityReservations(n),
      DataKind.grades => l10n.assistantCountGrades(n),
      DataKind.notices => l10n.assistantCountNotices(n),
      DataKind.trades => l10n.assistantCountTrades(n),
      DataKind.spaces || DataKind.communitySpaces => l10n.assistantCountSpaces(n),
      DataKind.classrooms => l10n.assistantCountClassrooms(n),
      DataKind.matters => l10n.assistantCountMatters(n),
      DataKind.applications => l10n.assistantCountApplications(n),
      DataKind.messages => l10n.assistantCountMessages(n),
      // 余额与电量只有一个数，数本身在结果卡上，摘要里写名字就够了。
      DataKind.balance || DataKind.power => kindName(l10n, kind),
    };

String kindName(L10n l10n, DataKind kind) => switch (kind) {
      DataKind.courses => l10n.assistantKindCourses,
      DataKind.calendar => l10n.assistantKindCalendar,
      DataKind.events => l10n.assistantKindEvents,
      DataKind.exams => l10n.assistantKindExams,
      DataKind.reservations => l10n.assistantKindReservations,
      DataKind.communityReservations => l10n.assistantKindCommunityReservations,
      DataKind.grades => l10n.assistantKindGrades,
      DataKind.notices => l10n.assistantKindNotices,
      DataKind.balance => l10n.assistantKindBalance,
      DataKind.trades => l10n.assistantKindTrades,
      DataKind.power => l10n.assistantKindPower,
      DataKind.spaces => l10n.assistantKindSpaces,
      DataKind.communitySpaces => l10n.assistantKindCommunitySpaces,
      DataKind.classrooms => l10n.assistantKindClassrooms,
      DataKind.matters => l10n.assistantKindMatters,
      DataKind.applications => l10n.assistantKindApplications,
      DataKind.messages => l10n.assistantKindMessages,
    };

/// 一问没答完时写什么：模型服务的原话照样带上。
String replyFailure(L10n l10n, Object error) => switch (error) {
      LlmError(:final message) => l10n.assistantFailedService(message),
      _ when isOffline(error) => l10n.assistantFailedOffline,
      DioException(:final message?) => l10n.assistantFailedOther(message),
      ChatCancelled() => l10n.assistantStopped,
      _ => l10n.assistantFailedOther('$error'),
    };
