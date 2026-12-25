import 'package:dio/dio.dart';

import '../../agent/actions.dart';
import '../../agent/authorization.dart';
import '../../agent/campus/session.dart';
import '../../agent/llm_client.dart';
import '../../agent/places/amap_route.dart' show TravelMode;
import '../../agent/results.dart';
import '../../agent/sse.dart';
import '../../agent/tasks/task_result.dart' show isReadable;
import '../../l10n/l10n.dart';
import '../../web/search.dart' show WebSearchUnavailable;
import '../../net/http_client.dart';
import '../../state/assistant.dart';
import '../../state/reply_archive.dart' show ArchivedFailure;
import '../../systems/booking/booking.dart';
import '../../systems/finance/finance_repository.dart';
import '../../systems/reserve/reserve.dart';
import '../failure.dart';

/// 工具与模型交来的标识换成界面上的话。助手的过程行、错误提示只从这里取字。

String _when(L10n l10n, DateTime from, DateTime to) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  if (from == to) return from == today ? l10n.assistantStepToday : l10n.assistantStepDay(from);
  return l10n.assistantStepRange(from, to);
}

/// 一步那一行写什么。进行中与完成后是同一句：进行中时这一句上有扫光（见
/// [RucShimmerText]），不另写一句「正在……」。
String stepDone(L10n l10n, StepTopic topic) => switch (topic) {
      DayTopic(:final from, :final to) => l10n.assistantStepDayDone(_when(l10n, from, to)),
      TodosTopic() => l10n.assistantStepTodos,
      AgendaChangeTopic(title: final String t, :final kind) => switch (kind) {
          ActionKind.agendaAdd => l10n.assistantStepAgendaAdd(t),
          ActionKind.agendaComplete => l10n.assistantStepAgendaComplete(t),
          ActionKind.agendaRemove => l10n.assistantStepAgendaRemove(t),
          _ => l10n.assistantStepAgendaUpdate(t),
        },
      AgendaChangeTopic() => l10n.assistantStepAgendaMany,
      GradesTopic() => l10n.assistantStepGradesDone,
      CampusSearchTopic(query: final String q, site: final String s) => l10n.assistantStepCampusSiteSearchDone(s, q),
      CampusSearchTopic(query: final String q) => l10n.assistantStepCampusSearchDone(q),
      CampusSearchTopic() => l10n.assistantStepCampusSearch,
      WebSearchTopic(query: final String q, papers: true) => l10n.assistantStepPaperSearch(q),
      WebSearchTopic(query: final String q) => l10n.assistantStepCampusSearchDone(q),
      WebSearchTopic() => l10n.assistantStepWebSearch,
      CampusReadTopic(title: final String t, download: true) => l10n.assistantStepDownloadDone(t),
      CampusReadTopic(title: final String t) => l10n.assistantStepCampusReadDone(t),
      CampusReadTopic() => l10n.assistantStepCampusRead,
      CampusImageTopic(title: final String t) => l10n.assistantStepCampusImageDone(t),
      CampusImageTopic() => l10n.assistantStepCampusImage,
      ExamsTopic(from: final DateTime f, to: final DateTime t) => l10n.assistantStepExamsRangeDone(_when(l10n, f, t)),
      ExamsTopic() => l10n.assistantStepExamsDone,
      CardTopic(month: final DateTime m) => l10n.assistantStepCardMonthDone(m),
      CardTopic() => l10n.assistantStepCardDone,
      CreditProgressTopic() => l10n.assistantStepCreditDone,
      CourseWorkTopic(course: final String c) when c.isNotEmpty => l10n.assistantStepCourseWorkOfDone(c),
      CourseWorkTopic() => l10n.assistantStepCourseWorkDone,
      CourseSearchTopic(query: final String q) => l10n.assistantStepCourseSearchDone(q),
      CourseSearchTopic() => l10n.assistantStepCourseSearch,
      FinanceTopic() => l10n.assistantStepFinanceDone,
      CrowdTopic() => l10n.assistantStepCrowdDone,
      ExternalTopic(:final service, :final tool) => l10n.assistantStepExternal(service, tool),
      AppTopic(:final app, :final what) => l10n.assistantStepApp(app, what),
      CodeTopic(title: final String t) when t.trim().isNotEmpty => t.trim(),
      CodeTopic() => l10n.assistantStepCode,
      FindToolsTopic() => l10n.assistantStepLoadTools,
      PlaceSearchTopic(query: final String q) => l10n.assistantStepPlaceDone(q),
      PlaceSearchTopic() => l10n.assistantStepPlace,
      RouteTopic(to: final String t, :final mode) => l10n.assistantStepRouteDone(t, travelModeName(l10n, mode)),
      RouteTopic(:final mode) => l10n.assistantStepRoute(travelModeName(l10n, mode)),
      WeatherTopic(where: final String w) => l10n.assistantStepWeatherAt(w),
      WeatherTopic() => l10n.assistantStepWeather,
      BuildAppTopic(name: final String n, edit: true) => '修改应用「$n」',
      BuildAppTopic(edit: true) => '修改应用',
      BuildAppTopic(name: final String n) => '制作应用「$n」',
      BuildAppTopic() => '制作应用',
      SpawnTopic(:final what) => what.isEmpty ? '开始办理' : what,
      PassOnTopic() => '转达要求',
      StopTopic() => '停止办理',
      TellMainTopic() => '告诉主对话',
      StepsTopic() => '更新步骤',
      FileTopic(action: FileAction.bash, what: final String w) => w,
      FileTopic(action: FileAction.bash) => '运行命令',
      FileTopic(:final action, what: final String w) when isReadable(w) => switch (action) {
          FileAction.write => l10n.stepDocWrite(_docName(w)),
          FileAction.edit => l10n.stepDocEdit(_docName(w)),
          _ => l10n.stepDocRead(_docName(w)),
        },
      FileTopic(action: FileAction.read, what: final String w) => '读 $w',
      FileTopic(action: FileAction.read) => '读文件',
      FileTopic(:final action, what: final String w) => '${action == FileAction.write ? '写' : '改'} $w',
      FileTopic() => '改文件',
      PlaceSaveTopic(label: final String l) => l10n.assistantStepPlaceSave(l),
      PlaceSaveTopic() => l10n.assistantStepPlaceSaveAny,
      ActivitySearchTopic(scope: 'scores') => l10n.assistantStepActivityScores,
      ActivitySearchTopic(scope: 'joined') => l10n.assistantStepActivityJoined,
      ActivitySearchTopic(query: final String q) => l10n.assistantStepActivitySearch(q),
      ActivitySearchTopic() => l10n.assistantStepActivities,
      ActivityDetailTopic(name: final String n) => l10n.assistantStepActivityDetail(n),
      ActivityDetailTopic() => l10n.assistantStepActivities,
      ActivityJoinTopic(name: final String n) => l10n.assistantStepJoinActivity(n),
      ActivityJoinTopic() => l10n.assistantStepJoin,
      VisitorBookTopic(listing: true) => l10n.assistantStepVisitorInfo,
      VisitorBookTopic() => l10n.assistantStepVisitorBook,
      CardLossTopic(unloss: true) => l10n.assistantStepCardUnloss,
      CardLossTopic() => l10n.assistantStepCardLoss,
      EvaluationFillTopic(listing: true) => l10n.assistantStepEvaluationList,
      EvaluationFillTopic() => l10n.assistantStepEvaluationSave,
      EvaluationSubmitTopic() => l10n.assistantStepEvaluationSubmit,
      TaskCreateTopic(name: final String n) => l10n.assistantStepTaskCreateNamed(n),
      TaskCreateTopic() => l10n.assistantStepTaskCreate,
      TaskCancelTopic(listing: true) => l10n.assistantStepTasks,
      TaskCancelTopic() => l10n.assistantStepTaskCancel,
      TaskUpdateTopic() => l10n.assistantStepTaskUpdate,
      TaskNextTopic() => l10n.assistantStepTaskNext,
      TaskNoteTopic() => l10n.assistantStepTaskNote,
      TaskDoneTopic() => l10n.assistantStepTaskDone,
      SpacesTopic(:final date) => l10n.assistantStepSpacesDone(_day(l10n, date)),
      ClassroomsTopic(:final date, building: final String b) => l10n.assistantStepClassroomsAt(b, _day(l10n, date)),
      ClassroomsTopic(:final date) => l10n.assistantStepClassroomsDone(_day(l10n, date)),
      HallSearchTopic(:final query) => l10n.assistantStepMatterDone(query),
      HallStatusTopic() => l10n.assistantStepApplicationsDone,
      SpaceBookTopic(place: final String p) => l10n.assistantStepBookPlaceDone(p),
      SpaceBookTopic() => l10n.assistantStepBookDone,
      BookingCancelTopic(listing: true) => l10n.assistantStepBookingsDone,
      BookingCancelTopic() => l10n.assistantStepCancelDone,
      HallFillTopic(matter: final String m) => l10n.assistantStepFillMatterDone(m),
      HallFillTopic() => l10n.assistantStepFillDone,
      HallSubmitTopic() => l10n.assistantStepSubmitDone,
      AskTopic() => l10n.assistantStepAsk,
      MemorySaveTopic() => l10n.assistantStepRemember,
      MemorySearchTopic() => l10n.assistantStepRecall,
      MemoryDeleteTopic() => l10n.assistantStepForget,
      ConversationSearchTopic() => l10n.assistantStepHistory,
      MailSearchTopic(query: final String q) => l10n.assistantStepMailSearch(q),
      MailSearchTopic() => l10n.assistantStepMailRecent,
      MailReadTopic(subjects: [final String s]) => l10n.assistantStepMailRead(s),
      MailReadTopic(:final subjects) => l10n.assistantStepMailReadMany(subjects.length),
      MailDraftTopic(revise: true) => l10n.assistantStepMailRevise,
      MailDraftTopic(reply: true) => l10n.assistantStepMailReply,
      MailDraftTopic() => l10n.assistantStepMailDraft,
      ArchivedTopic(text: final String t) => t,
      ArchivedTopic() || SpeechTopic() || UnknownTopic() => l10n.assistantStepOtherDone,
    };

/// 改动了学校系统里的东西的那几步：标题只写一个动作时先挑它们。
bool writesTo(StepTopic topic) => switch (topic) {
      SpaceBookTopic() || HallFillTopic() || HallSubmitTopic() || ActivityJoinTopic() || CardLossTopic() ||
      EvaluationSubmitTopic() ||
      MailDraftTopic() ||
      TaskCreateTopic() ||
      TaskUpdateTopic() ||
      TaskDoneTopic() =>
        true,
      TaskCancelTopic(:final listing) => !listing,
      VisitorBookTopic(:final listing) || EvaluationFillTopic(:final listing) => !listing,
      BookingCancelTopic(:final listing) => !listing,
      _ => false,
    };

/// 这一问结束后标题上写的那一个动作：有写操作取第一个写操作，其次是记下一条记忆，
/// 否则取第一个查询。
StepView? headlineStep(List<StepView> steps) =>
    steps.where((s) => writesTo(s.topic)).firstOrNull ??
    steps.where((s) => s.topic is MemorySaveTopic).firstOrNull ??
    steps.firstOrNull;

/// 标题上那个动作的说法。记忆在时间线里写「记住」，标题里写「记住偏好」：单独一个
/// 「记住」读不出记住了什么。
String headlineLabel(L10n l10n, StepView step) =>
    step.topic is MemorySaveTopic ? l10n.assistantStepRememberHeadline : stepDone(l10n, step.topic);

/// 一步没查到的原因，写在时间线里这一步下面。
String stepFailure(L10n l10n, StepView step) {
  final run = step.run!;
  if (run.output case final ToolOutput output) {
    return l10n.assistantStepMissing(output.missing.map((k) => kindName(l10n, k)).join('、'));
  }
  return switch (run.error) {
    null => l10n.assistantStepFailed,
    // 从对话记录重开的：当时写的那句话。
    ArchivedFailure(:final text) => text,
    SessionExpired() || SecondFactorRequired() => l10n.assistantStepNeedsLogin,
    CampusNetworkOnly() => l10n.financeCampusOnly,
    // 连不上的是那一个网站，手机本身未必断网：写站点，不写「网络不可用」。后面带上
    // 底层给的原因（域名解析失败、连接超时……），分得清是哪一种连不上。
    SiteUnreachable(:final host, :final reason) => '${l10n.assistantStepUnreachable(host)} · $reason',
    final Object e when isOffline(e) => '${l10n.assistantStepConnectFailed} · ${connectFailure(e)}',
    WebSearchUnavailable(:final reason) => reason,
    final BookingRejected e => errorReason(l10n, e),
    final ReserveRejected e => errorReason(l10n, e),
    _ => l10n.stateFailed,
  };
}

/// 用户在卡片上做成的那一步，过程里写什么。
String actionDone(L10n l10n, CardActionKind kind) => switch (kind) {
      CardActionKind.undoBooking => l10n.assistantActionUndo,
      CardActionKind.cancelBooking => l10n.assistantActionCancel,
      CardActionKind.submitApplication => l10n.assistantActionSubmit,
      CardActionKind.changePurpose => l10n.assistantActionPurpose,
      CardActionKind.swapRoom => l10n.assistantActionSwap,
      CardActionKind.confirmBooking => l10n.assistantActionBook,
      CardActionKind.declined => l10n.assistantActionDeclined,
      CardActionKind.declare => l10n.assistantActionDeclare,
      CardActionKind.revokeApplication => l10n.assistantActionRevoke,
      CardActionKind.confirmAction => l10n.assistantActionConfirmed,
      CardActionKind.undoAction => l10n.assistantActionUndone,
      CardActionKind.deleteTask => l10n.assistantActionDeleteTask,
      CardActionKind.sendMail => l10n.assistantActionSendMail,
    };

/// 授权关拦下一步时，时间线里这一步下面那一行（警示色）。
String authNote(L10n l10n, AuthNote note) => switch (note) {
      AuthNote(kind: AuthNoteKind.denied, detail: final String d) => l10n.assistantAuthDenied(d),
      AuthNote(kind: AuthNoteKind.denied) => l10n.assistantAuthDeniedPlain,
      AuthNote(kind: AuthNoteKind.checkFailed, detail: final String d) => l10n.assistantAuthCheckFailed(d),
      AuthNote(kind: AuthNoteKind.checkFailed) => l10n.assistantAuthCheckFailedPlain,
      AuthNote(kind: AuthNoteKind.limit) => l10n.assistantAuthLimit,
      AuthNote(kind: AuthNoteKind.refused) => l10n.assistantAuthRefused,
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
  // 被授权关拦下的一步另有警示色的一行（[authNote]），这里不再写「未完成」。
  if (run.auth != null && run.output == null) return null;
  final output = run.output;
  if (output == null) return l10n.assistantStepFailed;
  // 记住的那一步，下面一行就是记住的内容。
  if (step.topic case MemorySaveTopic(text: final String text)) return text;
  final parts = [
    for (final MapEntry(key: kind, value: n) in output.counts.entries) ?_count(l10n, kind, n),
    if (output.missing.isNotEmpty) l10n.assistantStepMissing(output.missing.map((k) => kindName(l10n, k)).join('、')),
    ?locationNote(l10n, output.location),
  ];
  return parts.isEmpty ? null : parts.join('，');
}

/// 用了用户的位置时写的那一句。
String? locationNote(L10n l10n, LocationUse? use) => switch (use) {
      LocationUse.here => l10n.assistantStepNearHere,
      LocationUse.guessed => l10n.assistantStepNearGuessed,
      LocationUse.from => l10n.assistantStepFromHere,
      null => null,
    };

/// 一行结果右边写的几个。
String? findingValue(L10n l10n, Finding finding) => switch (finding) {
      Finding(count: null) => null,
      Finding(count: 0) => l10n.assistantFoundNone,
      Finding(kind: DataKind.classrooms, :final int count) => l10n.assistantFoundRooms(count),
      Finding(kind: DataKind.spaces, :final int count) => l10n.assistantFoundSpaces(count),
      Finding(:final int count) => '$count',
    };

/// 第几大节。没查到时拿不到教务的叫法，照同样的写法写。
String roomPeriodName(L10n l10n, int n) => l10n
    .assistantRoomPeriod(l10n.localeName.startsWith('zh') && n >= 1 && n <= 10 ? '一二三四五六七八九十'[n - 1] : '$n');

String? _count(L10n l10n, DataKind kind, int n) => switch (kind) {
      DataKind.courses => l10n.assistantCountCourses(n),
      DataKind.calendar => l10n.assistantCountCalendar(n),
      DataKind.events => l10n.assistantCountEvents(n),
      DataKind.exams => l10n.assistantCountExams(n),
      DataKind.reservations => l10n.assistantCountReservations(n),
      DataKind.communityReservations => l10n.assistantCountCommunityReservations(n),
      DataKind.grades => l10n.assistantCountGrades(n),
      DataKind.notices => l10n.assistantCountNotices(n),
      DataKind.pages => l10n.assistantCountPages(n),
      DataKind.trades => l10n.assistantCountTrades(n),
      DataKind.spaces || DataKind.communitySpaces => l10n.assistantCountSpaces(n),
      DataKind.classrooms => l10n.assistantCountClassrooms(n),
      DataKind.matters => l10n.assistantCountMatters(n),
      DataKind.applications => l10n.assistantCountApplications(n),
      DataKind.messages => l10n.assistantCountMessages(n),
      DataKind.creditRows => l10n.assistantCountCreditRows(n),
      DataKind.homework => l10n.assistantCountHomework(n),
      DataKind.offerings => l10n.assistantCountOfferings(n),
      DataKind.fees => l10n.assistantCountFees(n),
      DataKind.payouts => l10n.assistantCountPayouts(n),
      DataKind.crowdPlaces => l10n.assistantCountCrowdPlaces(n),
      DataKind.activities => l10n.assistantCountActivities(n),
      DataKind.visitorBookings => l10n.assistantCountVisitorBookings(n),
      DataKind.evaluationCourses => l10n.assistantCountEvaluationCourses(n),
      DataKind.places => l10n.assistantCountPlaces(n),
      DataKind.mails => l10n.assistantMailCount(n),
      DataKind.todos => l10n.assistantCountTodos(n),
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
      DataKind.pages => l10n.assistantKindPages,
      DataKind.balance => l10n.assistantKindBalance,
      DataKind.trades => l10n.assistantKindTrades,
      DataKind.power => l10n.assistantKindPower,
      DataKind.spaces => l10n.assistantKindSpaces,
      DataKind.communitySpaces => l10n.assistantKindCommunitySpaces,
      DataKind.classrooms => l10n.assistantKindClassrooms,
      DataKind.matters => l10n.assistantKindMatters,
      DataKind.applications => l10n.assistantKindApplications,
      DataKind.messages => l10n.assistantKindMessages,
      DataKind.creditRows => l10n.assistantKindCreditRows,
      DataKind.homework => l10n.assistantKindHomework,
      DataKind.offerings => l10n.assistantKindOfferings,
      DataKind.fees => l10n.assistantKindFees,
      DataKind.payouts => l10n.assistantKindPayouts,
      DataKind.crowdPlaces => l10n.assistantKindCrowdPlaces,
      DataKind.activities => l10n.assistantKindActivities,
      DataKind.visitorBookings => l10n.assistantKindVisitorBookings,
      DataKind.evaluationCourses => l10n.assistantKindEvaluationCourses,
      DataKind.places => l10n.assistantKindPlaces,
      DataKind.todos => l10n.assistantKindTodos,
      DataKind.mails => l10n.mailTitle,
    };

/// 对话里一问没答完时写什么：模型服务的原话照样带上；应用自己出的错不把异常原文
/// 摆给人看，只说回答中断、可以重试。
String chatFailure(L10n l10n, Object error) => switch (error) {
      ArchivedFailure(:final text) => text,
      LlmError(:final message) => l10n.assistantFailedService(message),
      _ when isOffline(error) => l10n.assistantFailedOffline,
      ChatCancelled() => l10n.assistantStopped,
      _ => l10n.assistantFailedUnexpected,
    };

/// 测试连接、取模型列表失败时写什么：这几处要看清哪里不通，原话都带上。
String replyFailure(L10n l10n, Object error) => switch (error) {
      LlmError(:final message) => l10n.assistantFailedService(message),
      _ when isOffline(error) => l10n.assistantFailedOffline,
      DioException(:final message?) => l10n.assistantFailedOther(message),
      ChatCancelled() => l10n.assistantStopped,
      _ => l10n.assistantFailedOther('$error'),
    };

/// 出行方式的说法：步行、骑行、公交、驾车。
String travelModeName(L10n l10n, TravelMode mode) => switch (mode) {
      TravelMode.walk => l10n.travelWalk,
      TravelMode.bike => l10n.travelBike,
      TravelMode.transit => l10n.travelTransit,
      TravelMode.drive => l10n.travelDrive,
    };

/// 文档的名字：不带文件夹和后缀。
String _docName(String path) => path.split('/').last.replaceFirst(RegExp(r'\.\w+$'), '');
