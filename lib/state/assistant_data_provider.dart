/// 助手工具取数适配器：将各业务系统的 Riverpod provider 统一暴露给 [AssistantData]。
library;

import 'dart:async';
import 'dart:convert' show utf8;

import 'package:dio/dio.dart' show ResponseType;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../agenda/agenda.dart';
import '../agenda/book.dart';
import '../agent/assistant_data.dart';
import '../agent/campus/session.dart' show CampusResponse;
import '../agent/terms.dart';
import '../agent/tools/format.dart' show two;
import '../net/page_render.dart';
import '../systems/activities/activity.dart';
import '../systems/booking/booking.dart';
import '../systems/booking/booking_site.dart';
import '../systems/booking/space_catalog.dart';
import '../systems/canteen/canteen.dart' as canteen;
import '../systems/course_catalog.dart';
import '../systems/finance/finance_repository.dart';
import '../systems/graduate/grades.dart';
import '../systems/graduate/study_plan.dart';
import '../systems/graduate/timetable.dart';
import '../systems/graduate/timetable_source.dart';
import '../systems/hall/engine.dart';
import '../systems/hall/form.dart';
import '../systems/hall/form_draft.dart';
import '../systems/hall/hall.dart';
import '../systems/portal/identity.dart';
import '../systems/portal/notice.dart';
import '../systems/portal/schedule.dart';
import '../systems/repair/repair.dart';
import '../systems/reserve/reserve.dart';
import '../systems/smartcard/smartcard.dart';
import '../systems/sports/traffic.dart';
import '../systems/evaluation.dart';
import '../systems/undergraduate/exams.dart';
import '../systems/undergraduate/free_rooms.dart';
import '../systems/undergraduate/transcript.dart';
import '../systems/visitor/visitor.dart';
import 'academic.dart';
import 'activities.dart';
import 'agenda.dart';
import 'agenda_book.dart';
import 'booking.dart';
import 'canteen.dart';
import 'dependencies.dart';
import 'evaluation.dart';
import 'graduate.dart';
import 'hall.dart';
import 'identity.dart';
import 'portal.dart';
import 'repair.dart';
import 'reserve.dart';
import 'smartcard.dart';
import 'sports.dart';
import 'term_calendar.dart';
import 'visitor.dart';

/// 成长空间所在的那个预约大厅，与服务页「成长空间」打开的是同一个。
const communitySpaceHallId = 3;

/// 给出工具取数的口子。参数是界面上「不分校区的那份部署归入的校区名」，空间预约的
/// 场馆清单拿它当键，与空间预约页取同一份。
final assistantDataProvider = Provider<AssistantData Function(String mainCampus)>(
  (ref) => (mainCampus) => ProviderAssistantData(ref.container, mainCampus: mainCampus),
  name: 'assistantData',
);

/// 工具取数转给应用里已有的 provider：与各页面共用缓存与登录态，取过的不再取。
///
/// 每次都挂一个监听再读、读完就撤：autoDispose 的那些没人监听时会在取数途中被回收。
class ProviderAssistantData implements AssistantData {
  ProviderAssistantData(this._container, {required this.mainCampus});

  final ProviderContainer _container;
  final String mainCampus;

  Future<T> _get<T>(ProviderListenable<Future<T>> provider) async {
    final sub = _container.listen(provider, (_, _) {});
    try {
      return await sub.read();
    } finally {
      sub.close();
    }
  }

  @override
  Future<StudyLevel?> studyLevel() async => (await _get(accountProvider.future)).current.level;

  @override
  Future<String?> organization() async => (await _get(accountProvider.future)).current.orgName;

  @override
  Future<List<ScheduleDay>> schedule(DateTime from, DateTime to) =>
      _get(scheduleRangeProvider((from: from, to: to)).future);

  @override
  Future<Map<String, ({String course, int tint})>> courseTints() => _get(scheduleCoursesProvider.future);

  @override
  Future<List<(ExamBatch, List<Exam>)>> exams() => _get(examsProvider.future);

  @override
  Future<List<Reservation>> reservations() => _get(myReservationsProvider.future);

  @override
  Future<List<ReserveOrder>> communityOrders() => _get(reserveOrdersProvider.future);

  @override
  Future<({List<Term> terms, Term? current})> timetableTerms(DateTime today) async {
    switch (await studyLevel()) {
      case StudyLevel.undergraduate:
        final repo = _container.read(undergraduateRepositoryProvider);
        final terms = await repo.terms();
        final code = repo.currentTermCode;
        return (terms: terms, current: code == null ? null : terms.firstWhere((t) => t.code == code));
      case StudyLevel.graduate:
        final repo = _container.read(graduateRepositoryProvider);
        final terms = await repo.terms();
        final current = await graduateCurrentTerm(terms, today, (t) async => (await repo.timetable(t)).timetable.firstMonday);
        return (terms: terms, current: current);
      case final level:
        throw StateError('当前身份（${level?.name ?? '未知'}）没有课表');
    }
  }

  @override
  Future<List<String>> termCourses(Term term) async {
    final TimetableSource source = switch (await studyLevel()) {
      StudyLevel.undergraduate => _container.read(undergraduateRepositoryProvider),
      StudyLevel.graduate => _container.read(graduateRepositoryProvider),
      final level => throw StateError('当前身份（${level?.name ?? '未知'}）没有课表'),
    };
    final timetable = (await source.timetable(term)).timetable;
    return {for (final c in timetable.courses) c.courseName.trim()}.toList();
  }

  @override
  Future<CurrentTerm?> cachedCurrentTerm(DateTime today) async {
    final Term? current;
    final TimetableSource source;
    final String? Function(Term) code;
    switch (await studyLevel()) {
      case StudyLevel.undergraduate:
        final repo = _container.read(undergraduateRepositoryProvider);
        final terms = (await repo.cachedTerms())?.value;
        final now = repo.currentTermCode;
        current = terms == null || now == null ? null : terms.where((t) => t.code == now).firstOrNull;
        source = repo;
        code = undergradTermCode;
      case StudyLevel.graduate:
        final repo = _container.read(graduateRepositoryProvider);
        final terms = (await repo.cachedTerms())?.value ?? const <Term>[];
        current = await graduateCurrentTerm(
            terms, today, (t) async => (await repo.cachedTimetable(t))?.value.timetable.firstMonday);
        source = repo;
        code = graduateTermCode;
      case _:
        return null;
    }
    if (current == null) return null;
    final timetable = (await source.cachedTimetable(current))?.value.timetable;
    return CurrentTerm(term: current, code: code(current), week: timetable?.weekOf(today));
  }

  @override
  Future<DateTime?> semesterEnd(DateTime today) async {
    final calendar = await _get(termCalendarProvider.future);
    final day = DateTime(today.year, today.month, today.day);
    if (!day.isBefore(calendar.breakStart)) return null;
    final last = calendar.breakStart.subtract(const Duration(days: 1));
    return DateTime(last.year, last.month, last.day, 23, 59);
  }

  @override
  Future<List<(Term, List<Grade>)>> graduateGrades() => _get(gradesProvider.future);

  @override
  Future<UndergradTranscript> undergraduateTranscript() => _get(undergradTranscriptProvider.future);

  @override
  Future<NoticePage> notices(NoticeQuery query, {required int rows}) =>
      _container.read(portalRepositoryProvider).notices(rows: rows, query: query);

  @override
  Future<NoticeFilters> noticeFilters() => _get(noticeFiltersProvider.future);

  @override
  Future<NoticeDetail> noticeDetail(int id) => _get(noticeDetailProvider(id).future);

  @override
  Future<CampusResponse> campusFetch(Uri url) async {
    final (landed, response) =
        await _container.read(sessionManagerProvider).http.trace(url, responseType: ResponseType.bytes);
    return CampusResponse(
      url: landed,
      status: response.statusCode!,
      contentType: response.headers.value('content-type') ?? '',
      bytes: response.data as List<int>,
    );
  }

  @override
  Future<CampusResponse> campusRender(Uri url) async {
    final page = await renderPage(url);
    return CampusResponse(
      url: page.url,
      status: 200,
      contentType: 'text/html; charset=utf-8',
      bytes: utf8.encode(page.html),
    );
  }

  @override
  Future<CardAccount> cardAccount() => _get(cardAccountProvider.future);

  @override
  Future<List<Trade>> monthTrades() => _get(monthTradesProvider((thisMonth(), TradeKind.all)).future);

  @override
  Future<List<Trade>> tradesIn(DateTime month) => _get(monthTradesProvider((month, TradeKind.all)).future);

  @override
  Future<MonthlyBill> monthlyBill(DateTime month) =>
      _get(monthlyBillProvider('${month.year}-${two(month.month)}').future);

  @override
  Future<DormPower> dormPower() => _get(dormPowerProvider.future);

  @override
  Future<CreditProgress> creditProgress() => _get(creditProgressProvider.future);

  @override
  Future<({List<Term> terms, Term initial})> courseTerms() => _get(courseTermsProvider.future);

  @override
  Future<CoursePage> searchCourses(Term term, String keyword, {int page = 1}) async =>
      (await _get(courseCatalogProvider.future)).searchCourses(term, keyword, page: page);

  @override
  Future<bool> courseKeywordMatchesTeacher() async => (await _get(courseCatalogProvider.future)).keywordMatchesTeacher;

  @override
  Future<FinanceRecord> finance() => _container.read(financeRepositoryProvider).fetch();

  @override
  Future<FinanceRecord?> cachedFinance() => _container.read(financeRepositoryProvider).cached();

  @override
  Future<canteen.CanteenBoard> canteens(canteen.Campus campus) => _get(canteenCampusProvider(campus).future);

  @override
  Future<List<SiteTraffic>> venueTraffic() => _get(venueTrafficProvider.future);

  @override
  Future<SpaceCatalog> spaceCatalog() => _get(spaceCatalogProvider(mainCampus).future);

  @override
  Future<List<RoomType>> roomTypes(Venue venue) => _get(roomTypesProvider(venue).future);

  @override
  Future<List<Room>> rooms(RoomType type, DateTime date) => _get(roomsProvider((type, date)).future);

  @override
  Future<List<DateTime>> openDates(RoomType type) => _get(openDatesProvider(type).future);

  @override
  Future<List<ReserveResource>> communityResources() => _get(reserveResourcesProvider(communitySpaceHallId).future);

  @override
  Future<List<ReserveSlot>> communitySlots(int resourceId, DateTime date) async {
    final byDay = await _get(reserveSlotsProvider((resource: resourceId, from: date, to: date)).future);
    return byDay[date] ?? const [];
  }

  @override
  Future<Map<DateTime, List<ReserveSlot>>> communitySlotsRange(int resourceId, DateTime from, DateTime to) =>
      _get(reserveSlotsProvider((resource: resourceId, from: from, to: to)).future);

  @override
  Future<RoomTerm> roomTerm() => _get(roomTermProvider.future);

  @override
  Future<List<BuildingVacancy>> vacancies(DateTime day, int period) => _get(vacanciesProvider((day, period)).future);

  @override
  Future<List<FreeRoom>> freeRooms(DateTime day, int period, BuildingVacancy building) =>
      _get(freeRoomsProvider((day, period, building)).future);

  @override
  Future<List<HallMatter>> hallMatters() => _get(hallMattersProvider.future);

  @override
  Future<List<HallApplication>> hallApplications() => _get(hallApplicationsProvider.future);

  @override
  Future<HallCounts> hallCounts() => _get(hallCountsProvider.future);

  @override
  Future<HallMessagePage> hallMessages() => _get(hallMessagesProvider.future);

  // 写操作：直接用仓库，做完把各页面缓存着的那份作废，回到那些页面看到的是新的。

  @override
  Future<List<UseType>> useTypes(BookingSite site) => _container.read(bookingRepositoryProvider).useTypes(site);

  @override
  Future<List<ExtraField>> extraFields(Room room) => _container.read(bookingRepositoryProvider).extraFields(room);

  @override
  Future<({List<UseType> useTypes, List<ExtraField> extraFields})> roomForm(Room room) async {
    final repo = _container.read(bookingRepositoryProvider);
    final extra = await repo.extraFields(room);
    return (useTypes: await repo.useTypes(room.site), extraFields: extra);
  }

  @override
  Future<BookingUser> bookingUser(BookingSite site, String number) async {
    final repo = _container.read(bookingRepositoryProvider);
    final found = [for (final u in await repo.searchUsers(site, number)) if (u.username == number) u];
    if (found.isEmpty) throw ArgumentError('没有学号或工号为 $number 的人');
    if (found.length > 1) throw ArgumentError('学号或工号 $number 对应不止一人');
    return repo.verifyUser(site, found.single);
  }

  @override
  Future<void> bookRoom({
    required Room room,
    required DateTime date,
    required Duration from,
    required Duration to,
    required String useTypeId,
    required List<BookingUser> participants,
    required Map<String, String> extras,
  }) async {
    try {
      await _container.read(bookingRepositoryProvider).book(
            room: room,
            date: date,
            from: from,
            to: to,
            useTypeId: useTypeId,
            participants: participants,
            extras: extras,
          );
    } finally {
      _bookingsChanged();
    }
  }

  @override
  Future<void> cancelReservation(Reservation reservation) async {
    try {
      await _container.read(bookingRepositoryProvider).cancel(reservation);
    } finally {
      _bookingsChanged();
    }
  }

  @override
  Future<ReserveResourceDetail> communityDetail(int resourceId) => _get(reserveResourceProvider(resourceId).future);

  @override
  Future<ReserveBooked> bookCommunity(int resourceId, List<ReserveSlot> slots) async {
    try {
      return await _container.read(reserveRepositoryProvider).book(resourceId, slots);
    } finally {
      _bookingsChanged();
    }
  }

  @override
  Future<void> cancelCommunity(ReserveOrder order) async {
    try {
      await _container.read(reserveRepositoryProvider).cancel(order);
    } finally {
      _bookingsChanged();
    }
  }

  /// 下单、取消之后（不论成败：失败也可能已经改了服务端）作废预约记录与可约情况。
  void _bookingsChanged() {
    _container
      ..invalidate(myReservationsProvider)
      ..invalidate(roomsProvider)
      ..invalidate(reserveOrdersProvider)
      ..invalidate(reserveSlotsProvider);
  }

  @override
  Future<HallLaunch> hallLaunch(HallFormMatter matter, {bool back = false, int? reserveId}) =>
      _container.read(hallRepositoryProvider).launch(matter, back: back, reserveId: reserveId);

  @override
  Future<HallDraft> hallDraft(HallLaunch launch) async {
    final sources = await _get(hallEngineSourcesProvider.future);
    final forms = [for (final f in launch.forms) f.form as HallForm];
    return HallDraft.start(
      await _container.read(hallEngineStarterProvider)(sources),
      forms,
      {for (final f in launch.forms) (f.form as HallForm).id: f.prefill},
      appId: launch.appId,
      // 与填写页一样：从预约进来的，数据源要凭预约号取回约下的资源与时段。
      env: {if (launch.reserveId case final int id) 'reserve_id': '$id'},
    );
  }

  @override
  Future<Map<String, Object?>> hallDataSource(DataSourceRequest request, HallLaunch launch) =>
      _container.read(hallRepositoryProvider).dataSource(request, launch);

  @override
  Future<List<Map<String, dynamic>>> hallSearchPeople(HallLaunch launch, HallForm form, String key, String keyword) =>
      _container.read(hallRepositoryProvider).searchPeople(launch, form, key, keyword);

  @override
  Future<List<RegionNode>> hallRegions() => _get(hallRegionsProvider.future);

  @override
  Future<List<Map<String, dynamic>>> hallCountries() => _get(hallCountriesProvider.future);

  @override
  Future<Map<String, Object>> hallUploadAttachment(String path, String name) =>
      _container.read(hallRepositoryProvider).uploadAttachment(path, name);

  @override
  Future<HallSubmitOutcome> hallSubmit(HallLaunch launch, Map<int, Map<String, Object?>> formData,
      {bool back = false}) async {
    try {
      return await _container.read(hallRepositoryProvider).submit(launch, formData, back: back);
    } finally {
      _container
        ..invalidate(hallApplicationsProvider)
        ..invalidate(hallCountsProvider);
    }
  }

  @override
  Future<List<ActivitySummary>> upcomingActivities() => _get(upcomingActivitiesProvider.future);

  @override
  Future<ActivityDetail> activityDetail(int id) => _get(activityDetailProvider(id).future);

  @override
  Future<RegistrationState> activityRegistration(int id) =>
      _container.read(activitiesRepositoryProvider).registration(id);

  @override
  Future<String?> activityContactPhone() => _container.read(activitiesRepositoryProvider).contactPhone();

  @override
  Future<String> registerActivity(int id) async {
    try {
      return await _container.read(activitiesRepositoryProvider).register(id);
    } finally {
      _container
        ..invalidate(activityRegistrationProvider(id))
        ..invalidate(joinedActivitiesProvider);
    }
  }

  @override
  Future<String> cancelActivityRegistration(int registrationId) async {
    try {
      return await _container.read(activitiesRepositoryProvider).cancel(registrationId);
    } finally {
      _container
        ..invalidate(activityRegistrationProvider)
        ..invalidate(joinedActivitiesProvider);
    }
  }

  @override
  Future<List<JoinedActivity>> joinedActivities() => _get(joinedActivitiesProvider.future);

  @override
  Future<ScoreBreakdown> activityScores() => _get(scoreBreakdownProvider.future);

  @override
  Future<Map<ActivityKind, String>> activityTypeNames() => _get(activityTypeNamesProvider.future);

  @override
  Future<List<VisitorCampus>> visitorCampuses() => _get(visitorCampusesProvider.future);

  @override
  Future<CampusRules> visitorRules(VisitorCampus campus) => _get(campusRulesProvider(campus).future);

  @override
  Future<List<String>> visitorPurposes() => _get(visitorPurposesProvider.future);

  @override
  Future<List<VisitorApprover>> visitorApprovers() => _get(visitorApproversProvider.future);

  @override
  Future<List<PastVisitor>> pastVisitors() => _get(pastVisitorsProvider.future);

  @override
  Future<List<VisitorBooking>> visitorBookings() => _container.read(visitorRepositoryProvider).bookings();

  @override
  Future<void> submitVisitor(VisitorRequest request) async {
    try {
      await _container.read(visitorRepositoryProvider).submit(request);
    } finally {
      _container
        ..invalidate(visitorBookingsProvider)
        ..invalidate(pastVisitorsProvider);
    }
  }

  @override
  Future<void> cancelVisitor(VisitorBooking booking) async {
    try {
      await _container.read(visitorRepositoryProvider).cancel(booking);
    } finally {
      _container.invalidate(visitorBookingsProvider);
    }
  }

  @override
  Future<CardHolder> cardHolder() => _container.read(smartcardRepositoryProvider).cardHolder();

  @override
  Future<void> reportCardLoss(CardHolder holder) async {
    try {
      await _container.read(smartcardRepositoryProvider).reportLoss(holder);
    } finally {
      _container.invalidate(cardHolderProvider);
    }
  }

  @override
  Future<void> cancelCardLoss(CardHolder holder) async {
    try {
      await _container.read(smartcardRepositoryProvider).cancelLoss(holder);
    } finally {
      _container.invalidate(cardHolderProvider);
    }
  }

  @override
  Future<List<EvaluationBatch>> evaluationBatches() => _get(evaluationBatchesProvider.future);

  @override
  Future<EvaluationRound> evaluationRound(EvaluationBatch batch) async {
    final repo = _container.read(evaluationSourceProvider(batch.system));
    if (await repo.evaluationForbidden(batch)) return EvaluationRound(batch: batch, forbidden: true, courses: const []);
    return EvaluationRound(batch: batch, forbidden: false, courses: await repo.evaluationCourses(batch));
  }

  @override
  Future<(Questionnaire, EvaluationAnswers?)> evaluationForm(EvaluationBatch batch, EvaluationCourse course) =>
      _container.read(evaluationSourceProvider(batch.system)).evaluationForm(batch, course);

  @override
  Future<void> saveEvaluation(
      EvaluationBatch batch, EvaluationCourse course, Questionnaire form, EvaluationAnswers answers) async {
    try {
      await _container.read(evaluationSourceProvider(batch.system)).saveEvaluation(batch, course, form, answers);
    } finally {
      _container.invalidate(evaluationRoundProvider(batch));
    }
  }

  @override
  Future<bool> evaluationWindowOpen(EvaluationBatch batch) =>
      _container.read(evaluationSourceProvider(batch.system)).evaluationWindowOpen(batch);

  @override
  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses) async {
    try {
      await _container.read(evaluationSourceProvider(batch.system)).submitEvaluations(batch, courses);
    } finally {
      _container.invalidate(evaluationRoundProvider(batch));
    }
  }

  @override
  Future<RepairForm> repairForm(RepairKind kind) => _get(repairFormProvider(kind).future);

  @override
  Future<RepairIdentity> repairIdentity() => _container.read(repairRepositoryProvider).identity();

  @override
  Future<RepairRoute> repairRoute(RepairKind kind) => _container.read(repairRepositoryProvider).route(kind);

  @override
  Future<List<RepairTicket>> repairTickets() => _container.read(repairRepositoryProvider).tickets();

  @override
  Future<void> submitRepair(RepairKind kind, Map<String, Object> body) async {
    try {
      await _container.read(repairRepositoryProvider).submit(kind, body);
    } finally {
      _container.invalidate(repairTicketsProvider);
    }
  }

  @override
  Future<void> hallRevoke(int instId) async {
    try {
      await _container.read(hallRepositoryProvider).revoke(instId);
    } finally {
      _container
        ..invalidate(hallApplicationsProvider)
        ..invalidate(hallCountsProvider);
    }
  }

  @override
  Future<List<AgendaEvent>> ownEvents(DateTime from, DateTime to) async {
    // 校历决定「放假跳过」的那几天；取不到时照常显示。
    await _get(storedTermProvider.future).then<void>((_) {}, onError: (_) {});
    return _get(agendaOwnEventsProvider((from: from, to: to)).future);
  }

  @override
  Future<AgendaTodoList> agendaTodos() async {
    // 有跟着课走的截止时，先等课取来再读，读到的才是调课以后的。
    if (followsEvents(await _get(agendaBookProvider.future))) {
      await agendaAhead().then<void>((_) {}, onError: (_) {});
    }
    final ready = Completer<AgendaTodos>();
    final sub = _container.listen(agendaTodosProvider, (_, todos) {
      if (!ready.isCompleted && todos.sources.every((s) => s.status != SourceStatus.loading)) ready.complete(todos);
    }, fireImmediately: true);
    try {
      final todos = await ready.future;
      final failed = [for (final s in todos.sources) if (s.status == SourceStatus.failed) s];
      return (open: todos.open, done: todos.done, failed: failed);
    } finally {
      sub.close();
    }
  }

  @override
  Future<List<AgendaEvent>> agendaAhead() async {
    // 日程里只有班级名，课程名在课表里：先取到它，才能按课程名找到课。
    final names = _container.listen(scheduleCoursesProvider, (_, _) {});
    final booked = _container.listen(agendaAheadProvider, (_, _) {});
    try {
      await _container.read(scheduleCoursesProvider.future).then<void>((_) {}, onError: (_) {});
      return await _container.read(agendaAheadProvider.future);
    } finally {
      names.close();
      booked.close();
    }
  }

  @override
  Future<AgendaResult> changeAgenda(List<AgendaChange> changes) => _container.read(agendaChangeProvider)(changes);
}
