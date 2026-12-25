import 'dart:io';

import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/book.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/assistant_data.dart';
import 'package:rucgo/agent/agent_run.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/loop_plugins.dart';
import 'package:rucgo/agent/campus/directory.dart';
import 'package:rucgo/agent/campus/session.dart';
import 'package:rucgo/web/access.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/hall_filling.dart';
import 'package:rucgo/agent/intent_check.dart';
import 'package:rucgo/agent/terms.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/workspace.dart';
import 'package:rucgo/state/activities.dart' show ScoreBreakdown;
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/evaluation.dart' show EvaluationRound;
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/systems/obe/obe.dart' show ObeFile;
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/hall/engine.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/systems/canteen/canteen.dart' as canteen;
import 'package:rucgo/systems/course_catalog.dart';
import 'package:rucgo/systems/finance/finance_repository.dart';
import 'package:rucgo/systems/graduate/study_plan.dart';
import 'package:rucgo/systems/sports/traffic.dart';
import 'package:rucgo/systems/graduate/grades.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/repair/repair.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/systems/undergraduate/free_rooms.dart';
import 'package:rucgo/systems/undergraduate/transcript.dart';
import 'package:rucgo/systems/visitor/visitor.dart';

/// 打包在应用里的那份站点目录。
final testDirectory = SiteDirectory.parse(File('assets/agent/site_directory.json').readAsStringSync());

/// 没给的那一项被取到时抛这个：测试里看得出是哪一项没准备。
class NotProvided implements Exception {
  const NotProvided(this.what);
  final String what;

  @override
  String toString() => '测试没有准备 $what';
}

/// 工具测试用的假数据：每一项给一个函数，没给的取到就抛 [NotProvided]。
class FakeData implements AssistantData {
  /// 待办与自己添加的日程。没放东西就是空的，不算没提供。
  AgendaBook agenda = const AgendaBook();
  List<AgendaTodo> schoolTodos = const [];
  List<AgendaEvent> ahead = const [];
  List<SourceState> agendaFailed = const [];
  DateTime agendaNow = DateTime(2026, 11, 30, 10);

  @override
  Future<List<AgendaEvent>> ownEvents(DateTime from, DateTime to) async =>
      [for (final e in agenda.events.values) ...e.between(from, to)];

  @override
  Future<AgendaTodoList> agendaTodos() async {
    final own = [for (final t in agenda.todos.values) ...t.items()];
    return (
      open: [...schoolTodos, for (final t in own) if (!t.done) t],
      done: [for (final t in own) if (t.done) t],
      failed: agendaFailed,
    );
  }

  /// 作业与课件。没给的取到就抛。
  CourseWork? work;

  @override
  Future<CourseWork> courseWork() async => work ?? (throw const NotProvided('作业'));

  @override
  Future<void> courseFile(ObeFile file, String path) async => File(path).writeAsStringSync('课件 ${file.id}');

  @override
  Future<List<AgendaEvent>> agendaAhead() async => ahead;

  @override
  Future<AgendaResult> changeAgenda(List<AgendaChange> changes) async {
    final result = agenda.apply(changes, now: agendaNow, starts: (to) => startsOf(to, ahead));
    agenda = result.book;
    return result;
  }

  FakeData({
    this.level,
    this.org,
    this.onSchedule,
    this.tints,
    this.examList,
    this.reservationList,
    this.orders,
    this.gradList,
    this.onTimetableTerms,
    this.onTermCourses,
    this.onCachedCurrentTerm,
    this.onSemesterEnd,
    this.transcript,
    this.onNotices,
    this.onCampusFetch,
    this.onCampusRender,
    this.onWeb,
    this.filters,
    this.onDetail,
    this.account,
    this.trades,
    this.power,
    this.catalog,
    this.onRoomTypes,
    this.onRooms,
    this.onOpenDates,
    this.resources,
    this.onSlots,
    this.onSlotsRange,
    this.term,
    this.onVacancies,
    this.onFreeRooms,
    this.matters,
    this.applications,
    this.counts,
    this.messages,
    this.onRoomForm,
    this.onExtraFields,
    this.onUseTypes,
    this.onBookingUser,
    this.onBookRoom,
    this.onCancelReservation,
    this.onCommunityDetail,
    this.onBookCommunity,
    this.onCancelCommunity,
    this.onHallLaunch,
    this.onHallDraft,
    this.onHallDataSource,
    this.onSearchPeople,
    this.regions,
    this.countries,
    this.onHallSubmit,
    this.onHallUpload,
    this.onHallBack,
    this.onTradesIn,
    this.onMonthlyBill,
    this.progress,
    this.onCourseTerms,
    this.onSearchCourses,
    this.keywordMatchesTeacher = false,
    this.onFinance,
    this.onCachedFinance,
    this.onCanteens,
    this.traffic,
  });

  final Future<List<Trade>> Function(DateTime month)? onTradesIn;
  final Future<MonthlyBill> Function(DateTime month)? onMonthlyBill;
  final Future<CreditProgress> Function()? progress;
  final Future<({List<Term> terms, Term initial})> Function()? onCourseTerms;
  final Future<CoursePage> Function(Term term, String keyword, int page)? onSearchCourses;
  final bool keywordMatchesTeacher;
  final Future<FinanceRecord> Function()? onFinance;
  final Future<FinanceRecord?> Function()? onCachedFinance;
  final Future<canteen.CanteenBoard> Function(canteen.Campus)? onCanteens;
  final Future<List<SiteTraffic>> Function()? traffic;

  @override
  Future<List<Trade>> tradesIn(DateTime month) => _need(onTradesIn, 'tradesIn')(month);
  @override
  Future<MonthlyBill> monthlyBill(DateTime month) => _need(onMonthlyBill, 'monthlyBill')(month);
  @override
  Future<CreditProgress> creditProgress() => _need(progress, 'creditProgress')();
  @override
  Future<({List<Term> terms, Term initial})> courseTerms() => _need(onCourseTerms, 'courseTerms')();
  @override
  Future<CoursePage> searchCourses(Term term, String keyword, {int page = 1}) =>
      _need(onSearchCourses, 'searchCourses')(term, keyword, page);
  @override
  Future<bool> courseKeywordMatchesTeacher() async => keywordMatchesTeacher;
  @override
  Future<FinanceRecord> finance() => _need(onFinance, 'finance')();
  @override
  Future<FinanceRecord?> cachedFinance() => onCachedFinance == null ? Future.value(null) : onCachedFinance!();
  @override
  Future<canteen.CanteenBoard> canteens(canteen.Campus campus) => _need(onCanteens, 'canteens')(campus);
  @override
  Future<List<SiteTraffic>> venueTraffic() => _need(traffic, 'venueTraffic')();

  final Future<({List<UseType> useTypes, List<ExtraField> extraFields})> Function(Room)? onRoomForm;
  final Future<List<ExtraField>> Function(Room)? onExtraFields;
  final Future<List<UseType>> Function(BookingSite)? onUseTypes;
  final Future<BookingUser> Function(BookingSite, String)? onBookingUser;
  final Future<void> Function(Room room, DateTime date, Duration from, Duration to, String useTypeId,
      List<BookingUser> participants, Map<String, String> extras)? onBookRoom;
  final Future<void> Function(Reservation)? onCancelReservation;
  final Future<ReserveResourceDetail> Function(int)? onCommunityDetail;
  final Future<ReserveBooked> Function(int, List<ReserveSlot>)? onBookCommunity;
  final Future<void> Function(ReserveOrder)? onCancelCommunity;
  final Future<HallLaunch> Function(HallFormMatter)? onHallLaunch;
  final Future<HallDraft> Function(HallLaunch)? onHallDraft;
  final Future<Map<String, Object?>> Function(DataSourceRequest, HallLaunch)? onHallDataSource;
  final Future<List<Map<String, dynamic>>> Function(String key, String keyword)? onSearchPeople;
  final Future<List<RegionNode>> Function()? regions;
  final Future<List<Map<String, dynamic>>> Function()? countries;
  final Future<HallSubmitOutcome> Function(HallLaunch, Map<int, Map<String, Object?>>)? onHallSubmit;
  final Future<Map<String, Object>> Function(String path, String name)? onHallUpload;

  /// 退回上一步：先收到带 `stop_rev` 的那次提交，再取上一步。
  final ({Future<void> Function(HallLaunch, Map<int, Map<String, Object?>>) save, Future<HallLaunch> Function(HallFormMatter) launch})?
      onHallBack;

  final Future<StudyLevel?> Function()? level;

  /// 学院。没给时当作取不到，不抛：它只是 `<context>` 里可有可无的一行。
  final String? org;
  final Future<List<ScheduleDay>> Function(DateTime, DateTime)? onSchedule;
  final Future<Map<String, ({String course, int tint})>> Function()? tints;
  final Future<List<(ExamBatch, List<Exam>)>> Function()? examList;
  final Future<List<Reservation>> Function()? reservationList;
  final Future<List<ReserveOrder>> Function()? orders;
  final Future<List<(Term, List<Grade>)>> Function()? gradList;
  final Future<({List<Term> terms, Term? current})> Function()? onTimetableTerms;
  final Future<List<String>> Function(Term)? onTermCourses;
  final Future<CurrentTerm?> Function(DateTime)? onCachedCurrentTerm;
  final Future<DateTime?> Function(DateTime)? onSemesterEnd;
  final Future<UndergradTranscript> Function()? transcript;
  final Future<NoticePage> Function(NoticeQuery, int)? onNotices;
  final Future<CampusResponse> Function(Uri)? onCampusFetch;
  final Future<CampusResponse> Function(Uri)? onCampusRender;

  /// 没给时当作用户关闭了联网。
  final WebAccess? onWeb;
  final Future<NoticeFilters> Function()? filters;
  final Future<NoticeDetail> Function(int)? onDetail;
  final Future<CardAccount> Function()? account;
  final Future<List<Trade>> Function()? trades;
  final Future<DormPower> Function()? power;
  final Future<SpaceCatalog> Function()? catalog;
  final Future<List<RoomType>> Function(Venue)? onRoomTypes;
  final Future<List<Room>> Function(RoomType, DateTime)? onRooms;
  final Future<List<DateTime>> Function(RoomType)? onOpenDates;
  final Future<List<ReserveResource>> Function()? resources;
  final Future<List<ReserveSlot>> Function(int, DateTime)? onSlots;

  /// 一段日期的时段格。不给时按天调 [onSlots] 拼出来。
  final Future<Map<DateTime, List<ReserveSlot>>> Function(int, DateTime, DateTime)? onSlotsRange;

  /// 每次 [communitySlotsRange] 问的资源与起止，按先后。
  final slotRangeRequests = <(int, DateTime, DateTime)>[];
  final Future<RoomTerm> Function()? term;
  final Future<List<BuildingVacancy>> Function(DateTime, int)? onVacancies;
  final Future<List<FreeRoom>> Function(DateTime, int, BuildingVacancy)? onFreeRooms;
  final Future<List<HallMatter>> Function()? matters;
  final Future<List<HallApplication>> Function()? applications;
  final Future<HallCounts> Function()? counts;
  final Future<HallMessagePage> Function()? messages;

  T _need<T>(T? f, String what) => f ?? (throw NotProvided(what));

  @override
  Future<StudyLevel?> studyLevel() => _need(level, 'studyLevel')();
  @override
  Future<String?> organization() async => org;
  @override
  Future<List<ScheduleDay>> schedule(DateTime from, DateTime to) => _need(onSchedule, 'schedule')(from, to);
  @override
  Future<Map<String, ({String course, int tint})>> courseTints() => _need(tints, 'courseTints')();
  @override
  Future<List<(ExamBatch, List<Exam>)>> exams() => _need(examList, 'exams')();
  @override
  Future<List<Reservation>> reservations() => _need(reservationList, 'reservations')();
  @override
  Future<List<ReserveOrder>> communityOrders() => _need(orders, 'communityOrders')();
  @override
  Future<({List<Term> terms, Term? current})> timetableTerms(DateTime today) => _need(onTimetableTerms, 'timetableTerms')();
  @override
  Future<List<String>> termCourses(Term term) => _need(onTermCourses, 'termCourses')(term);
  @override
  Future<CurrentTerm?> cachedCurrentTerm(DateTime today) => _need(onCachedCurrentTerm, 'cachedCurrentTerm')(today);
  @override
  Future<DateTime?> semesterEnd(DateTime today) => _need(onSemesterEnd, 'semesterEnd')(today);
  @override
  Future<List<(Term, List<Grade>)>> graduateGrades() => _need(gradList, 'graduateGrades')();
  @override
  Future<UndergradTranscript> undergraduateTranscript() => _need(transcript, 'transcript')();
  @override
  Future<NoticePage> notices(NoticeQuery query, {required int rows}) => _need(onNotices, 'notices')(query, rows);
  @override
  Future<CampusResponse> campusFetch(Uri url) => _need(onCampusFetch, 'campusFetch')(url);
  @override
  Future<CampusResponse> campusRender(Uri url) => _need(onCampusRender, 'campusRender')(url);
  @override
  Future<WebAccess?> web() async => onWeb;
  @override
  Future<NoticeFilters> noticeFilters() => _need(filters, 'noticeFilters')();
  @override
  Future<NoticeDetail> noticeDetail(int id) => _need(onDetail, 'noticeDetail')(id);
  @override
  Future<CardAccount> cardAccount() => _need(account, 'cardAccount')();
  @override
  Future<List<Trade>> monthTrades() => _need(trades, 'monthTrades')();
  @override
  Future<DormPower> dormPower() => _need(power, 'dormPower')();
  @override
  Future<SpaceCatalog> spaceCatalog() => _need(catalog, 'spaceCatalog')();
  @override
  Future<List<RoomType>> roomTypes(Venue venue) => _need(onRoomTypes, 'roomTypes')(venue);
  @override
  Future<List<Room>> rooms(RoomType type, DateTime date) => _need(onRooms, 'rooms')(type, date);
  @override
  Future<List<DateTime>> openDates(RoomType type) => _need(onOpenDates, 'openDates')(type);
  @override
  Future<List<ReserveResource>> communityResources() => _need(resources, 'communityResources')();
  @override
  Future<List<ReserveSlot>> communitySlots(int resourceId, DateTime date) =>
      _need(onSlots, 'communitySlots')(resourceId, date);
  @override
  Future<Map<DateTime, List<ReserveSlot>>> communitySlotsRange(int resourceId, DateTime from, DateTime to) async {
    slotRangeRequests.add((resourceId, from, to));
    if (onSlotsRange case final f?) return f(resourceId, from, to);
    final slots = _need(onSlots, 'communitySlotsRange');
    return {
      for (var d = from; !d.isAfter(to); d = DateTime(d.year, d.month, d.day + 1)) d: await slots(resourceId, d),
    };
  }
  @override
  Future<RoomTerm> roomTerm() => _need(term, 'roomTerm')();
  @override
  Future<List<BuildingVacancy>> vacancies(DateTime day, int period) => _need(onVacancies, 'vacancies')(day, period);
  @override
  Future<List<FreeRoom>> freeRooms(DateTime day, int period, BuildingVacancy building) =>
      _need(onFreeRooms, 'freeRooms')(day, period, building);
  @override
  Future<List<HallMatter>> hallMatters() => _need(matters, 'hallMatters')();
  @override
  Future<List<HallApplication>> hallApplications() => _need(applications, 'hallApplications')();
  @override
  Future<HallCounts> hallCounts() => _need(counts, 'hallCounts')();
  @override
  Future<HallMessagePage> hallMessages() => _need(messages, 'hallMessages')();

  @override
  Future<List<UseType>> useTypes(BookingSite site) => _need(onUseTypes, 'useTypes')(site);

  @override
  Future<List<ExtraField>> extraFields(Room room) => _need(onExtraFields, 'extraFields')(room);

  @override
  Future<({List<UseType> useTypes, List<ExtraField> extraFields})> roomForm(Room room) =>
      _need(onRoomForm, 'roomForm')(room);

  @override
  Future<BookingUser> bookingUser(BookingSite site, String number) => _need(onBookingUser, 'bookingUser')(site, number);

  @override
  Future<void> bookRoom({
    required Room room,
    required DateTime date,
    required Duration from,
    required Duration to,
    required String useTypeId,
    required List<BookingUser> participants,
    required Map<String, String> extras,
  }) =>
      _need(onBookRoom, 'bookRoom')(room, date, from, to, useTypeId, participants, extras);

  @override
  Future<void> cancelReservation(Reservation reservation) =>
      _need(onCancelReservation, 'cancelReservation')(reservation);

  @override
  Future<ReserveResourceDetail> communityDetail(int resourceId) => _need(onCommunityDetail, 'communityDetail')(resourceId);

  @override
  Future<ReserveBooked> bookCommunity(int resourceId, List<ReserveSlot> slots) =>
      _need(onBookCommunity, 'bookCommunity')(resourceId, slots);

  @override
  Future<void> cancelCommunity(ReserveOrder order) => _need(onCancelCommunity, 'cancelCommunity')(order);

  @override
  Future<HallLaunch> hallLaunch(HallFormMatter matter, {bool back = false, int? reserveId}) {
    launchReserveIds.add(reserveId);
    return back ? _need(onHallBack, 'hallLaunch back').launch(matter) : _need(onHallLaunch, 'hallLaunch')(matter);
  }

  /// 每次 [hallLaunch] 带的预约号，按先后。
  final launchReserveIds = <int?>[];

  @override
  Future<HallDraft> hallDraft(HallLaunch launch) => _need(onHallDraft, 'hallDraft')(launch);

  @override
  Future<Map<String, Object?>> hallDataSource(DataSourceRequest request, HallLaunch launch) =>
      _need(onHallDataSource, 'hallDataSource')(request, launch);

  @override
  Future<List<Map<String, dynamic>>> hallSearchPeople(HallLaunch launch, HallForm form, String key, String keyword) =>
      _need(onSearchPeople, 'hallSearchPeople')(key, keyword);

  @override
  Future<List<RegionNode>> hallRegions() => _need(regions, 'hallRegions')();

  @override
  Future<List<Map<String, dynamic>>> hallCountries() => _need(countries, 'hallCountries')();

  @override
  Future<Map<String, Object>> hallUploadAttachment(String path, String name) =>
      _need(onHallUpload, 'hallUploadAttachment')(path, name);

  @override
  Future<HallSubmitOutcome> hallSubmit(HallLaunch launch, Map<int, Map<String, Object?>> formData,
      {bool back = false}) async {
    if (!back) return _need(onHallSubmit, 'hallSubmit')(launch, formData);
    await _need(onHallBack, 'hallSubmit back').save(launch, formData);
    return HallSubmitOutcome.nextStep;
  }

  Future<void> Function(int instId)? onHallRevoke;

  @override
  Future<void> hallRevoke(int instId) => _need(onHallRevoke, 'hallRevoke')(instId);

  // 第 2 期写操作要的几样，按需给。
  Future<List<ActivitySummary>> Function()? onUpcomingActivities;
  Future<ActivityDetail> Function(int id)? onActivityDetail;
  Future<RegistrationState> Function(int id)? onActivityRegistration;
  Future<String?> Function()? onActivityContactPhone;
  Future<String> Function(int id)? onRegisterActivity;
  Future<String> Function(int registrationId)? onCancelActivity;
  Future<List<JoinedActivity>> Function()? onJoinedActivities;
  Future<ScoreBreakdown> Function()? onActivityScores;
  Future<Map<ActivityKind, String>> Function()? onActivityTypeNames;
  Future<List<VisitorCampus>> Function()? onVisitorCampuses;
  Future<CampusRules> Function(VisitorCampus campus)? onVisitorRules;
  Future<List<String>> Function()? onVisitorPurposes;
  Future<List<VisitorApprover>> Function()? onVisitorApprovers;
  Future<List<PastVisitor>> Function()? onPastVisitors;
  Future<List<VisitorBooking>> Function()? onVisitorBookings;
  Future<void> Function(VisitorRequest request)? onSubmitVisitor;
  Future<void> Function(VisitorBooking booking)? onCancelVisitor;
  Future<CardHolder> Function()? onCardHolder;
  Future<void> Function(CardHolder holder)? onReportCardLoss;
  Future<void> Function(CardHolder holder)? onCancelCardLoss;
  Future<List<EvaluationBatch>> Function()? onEvaluationBatches;
  Future<EvaluationRound> Function(EvaluationBatch batch)? onEvaluationRound;
  Future<(Questionnaire, EvaluationAnswers?)> Function(EvaluationBatch batch, EvaluationCourse course)? onEvaluationForm;
  Future<void> Function(EvaluationBatch batch, EvaluationCourse course, Questionnaire form, EvaluationAnswers answers)?
      onSaveEvaluation;
  Future<bool> Function(EvaluationBatch batch)? onEvaluationWindowOpen;
  Future<void> Function(EvaluationBatch batch, List<EvaluationCourse> courses)? onSubmitEvaluations;

  @override
  Future<List<ActivitySummary>> upcomingActivities() => _need(onUpcomingActivities, 'upcomingActivities')();
  @override
  Future<ActivityDetail> activityDetail(int id) => _need(onActivityDetail, 'activityDetail')(id);
  @override
  Future<RegistrationState> activityRegistration(int id) => _need(onActivityRegistration, 'activityRegistration')(id);
  @override
  Future<String?> activityContactPhone() => _need(onActivityContactPhone, 'activityContactPhone')();
  @override
  Future<String> registerActivity(int id) => _need(onRegisterActivity, 'registerActivity')(id);
  @override
  Future<String> cancelActivityRegistration(int registrationId) => _need(onCancelActivity, 'cancelActivity')(registrationId);
  @override
  Future<List<JoinedActivity>> joinedActivities() => _need(onJoinedActivities, 'joinedActivities')();
  @override
  Future<ScoreBreakdown> activityScores() => _need(onActivityScores, 'activityScores')();
  @override
  Future<Map<ActivityKind, String>> activityTypeNames() => _need(onActivityTypeNames, 'activityTypeNames')();
  @override
  Future<List<VisitorCampus>> visitorCampuses() => _need(onVisitorCampuses, 'visitorCampuses')();
  @override
  Future<CampusRules> visitorRules(VisitorCampus campus) => _need(onVisitorRules, 'visitorRules')(campus);
  @override
  Future<List<String>> visitorPurposes() => _need(onVisitorPurposes, 'visitorPurposes')();
  @override
  Future<List<VisitorApprover>> visitorApprovers() => _need(onVisitorApprovers, 'visitorApprovers')();
  @override
  Future<List<PastVisitor>> pastVisitors() => _need(onPastVisitors, 'pastVisitors')();
  @override
  Future<List<VisitorBooking>> visitorBookings() => _need(onVisitorBookings, 'visitorBookings')();
  @override
  Future<void> submitVisitor(VisitorRequest request) => _need(onSubmitVisitor, 'submitVisitor')(request);
  @override
  Future<void> cancelVisitor(VisitorBooking booking) => _need(onCancelVisitor, 'cancelVisitor')(booking);
  @override
  Future<CardHolder> cardHolder() => _need(onCardHolder, 'cardHolder')();
  @override
  Future<void> reportCardLoss(CardHolder holder) => _need(onReportCardLoss, 'reportCardLoss')(holder);
  @override
  Future<void> cancelCardLoss(CardHolder holder) => _need(onCancelCardLoss, 'cancelCardLoss')(holder);
  @override
  Future<List<EvaluationBatch>> evaluationBatches() => _need(onEvaluationBatches, 'evaluationBatches')();
  @override
  Future<EvaluationRound> evaluationRound(EvaluationBatch batch) => _need(onEvaluationRound, 'evaluationRound')(batch);
  @override
  Future<(Questionnaire, EvaluationAnswers?)> evaluationForm(EvaluationBatch batch, EvaluationCourse course) =>
      _need(onEvaluationForm, 'evaluationForm')(batch, course);
  @override
  Future<void> saveEvaluation(EvaluationBatch batch, EvaluationCourse course, Questionnaire form, EvaluationAnswers answers) =>
      _need(onSaveEvaluation, 'saveEvaluation')(batch, course, form, answers);
  @override
  Future<bool> evaluationWindowOpen(EvaluationBatch batch) => _need(onEvaluationWindowOpen, 'evaluationWindowOpen')(batch);
  @override
  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses) =>
      _need(onSubmitEvaluations, 'submitEvaluations')(batch, courses);

  Future<RepairForm> Function(RepairKind kind)? onRepairForm;
  Future<RepairIdentity> Function()? onRepairIdentity;
  Future<RepairRoute> Function(RepairKind kind)? onRepairRoute;

  Future<String> Function(String path, String name)? onRepairUpload;

  /// 不给时当作没有报修单：查申请进度的测试大多与报修无关。
  Future<List<RepairTicket>> Function()? onRepairTickets;
  Future<void> Function(RepairKind kind, Map<String, Object> body)? onSubmitRepair;

  @override
  Future<RepairForm> repairForm(RepairKind kind) => _need(onRepairForm, 'repairForm')(kind);
  @override
  Future<RepairIdentity> repairIdentity() => _need(onRepairIdentity, 'repairIdentity')();
  @override
  Future<RepairRoute> repairRoute(RepairKind kind) => _need(onRepairRoute, 'repairRoute')(kind);
  @override
  Future<String> repairUpload(String path, String name) => _need(onRepairUpload, 'repairUpload')(path, name);
  @override
  Future<List<RepairTicket>> repairTickets() => onRepairTickets?.call() ?? Future.value(const []);
  @override
  Future<void> submitRepair(RepairKind kind, Map<String, Object> body) => _need(onSubmitRepair, 'submitRepair')(kind, body);
}

/// 测试里的「现在」：2026年11月30日（周一）10:00。
final testNow = DateTime(2026, 11, 30, 10);

/// 测试里的工具上下文。授权设置默认是「自动办理可撤销的操作」：可撤销的直接办，撤不回
/// 的放卡片，与授权关出现以前的行为相同，不调核对模型。
ToolContext contextWith(
  FakeData data, {
  RefTable? refs,
  HallFillings? fillings,
  AuthStore? auth,
  HallHistory? history,
  ChatWorkspace? workspace,
}) =>
    ToolContext(
      workspace: workspace,
      data: data,
      refs: refs ?? RefTable(),
      now: testNow,
      fillings: fillings,
      auth: auth ?? MemoryAuthStore(const AuthSettings(mode: AuthMode.reversible)),
      history: history,
    );

/// 测试里一段对话的授权事实：[model] 是核对模型，不给就是一调用就报错的那个（不该走到核对）。
AuthSession testAuthSession(AuthStore store, {CheckModel? model, AuthLog? log}) => AuthSession(
      store: store,
      connect: (_) => model ?? const NoCheckModel(), defaultModel: () => 'test-model',
      now: () => testNow,
      log: log,
    );

/// 照 App 自带的授权插件判断一步。
extension AuthDecide on AuthSession {
  static final _kernel = loopKernel();

  Future<Verdict> decide({required String tool, required Consequence consequence, required WriteStep step}) =>
      _kernel.call(agentAuthorize, AuthorizeRequest(session: this, tool: tool, consequence: consequence, step: step));
}

/// 不该被调到的核对模型。
class NoCheckModel implements CheckModel {
  const NoCheckModel();

  @override
  Future<String> answer(List<ChatMessage> messages, {required int maxTokens}) =>
      throw StateError('这一步不该调用核对模型');
}

/// 照给定的答复一次次回话的核对模型，请求都记下来。
class ScriptedCheckModel implements CheckModel {
  ScriptedCheckModel(this.replies);

  /// 依次的答复；是 Exception 的就抛出来。
  final List<Object> replies;
  final requests = <List<ChatMessage>>[];

  @override
  Future<String> answer(List<ChatMessage> messages, {required int maxTokens}) async {
    requests.add(messages);
    if (requests.length > replies.length) throw StateError('核对模型被多调了一次：${messages.last.content}');
    final reply = replies[requests.length - 1];
    if (reply is Exception) throw reply;
    return reply as String;
  }
}

ToolArgs args(Map<String, Object?> raw) => ToolArgs(Map<String, dynamic>.from(raw));

/// 测试里的授权设置：从给定的一份起，改了只留在内存里。默认「自动办理可撤销的操作」，
/// 与授权关出现以前的行为相同。
class FixedAuthSettings extends AuthSettingsNotifier {
  FixedAuthSettings([this.initial = const AuthSettings(mode: AuthMode.reversible)]);

  final AuthSettings initial;

  @override
  Future<AuthSettings> build() async => initial;

  @override
  Future<void> persist(AuthSettings settings) async {}
}
