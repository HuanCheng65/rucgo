import '../agenda/agenda.dart';
import '../agenda/book.dart';
import '../courses/my_course.dart';
import '../courses/obe_match.dart';
import '../handin/handin.dart';
import '../state/activities.dart' show ScoreBreakdown;
import '../state/evaluation.dart' show EvaluationRound;
import '../state/obe.dart' show ObeWork;
import '../systems/obe/obe.dart' show ObeFile;
import '../state/smartcard.dart';
import '../systems/activities/activity.dart';
import '../systems/booking/booking_site.dart';
import '../systems/canteen/canteen.dart' as canteen;
import '../systems/course_catalog.dart';
import '../systems/finance/finance_repository.dart';
import '../systems/graduate/study_plan.dart';
import '../systems/sports/traffic.dart';
import '../systems/hall/engine.dart';
import '../systems/hall/form.dart';
import '../systems/hall/form_draft.dart';
import '../systems/booking/booking.dart';
import '../systems/booking/space_catalog.dart';
import '../systems/graduate/grades.dart';
import '../systems/graduate/timetable.dart';
import '../systems/hall/hall.dart';
import '../systems/portal/identity.dart';
import '../systems/portal/notice.dart';
import '../systems/portal/schedule.dart';
import '../systems/repair/repair.dart';
import '../systems/reserve/reserve.dart';
import '../systems/smartcard/smartcard.dart';
import '../systems/evaluation.dart';
import '../systems/undergraduate/exams.dart';
import '../systems/undergraduate/free_rooms.dart';
import '../systems/undergraduate/transcript.dart';
import '../systems/visitor/visitor.dart';
import '../web/access.dart';
import 'campus/session.dart';
import 'terms.dart';

/// 各门课的作业与课件。[connected] 是登录过课程平台 OBE；[matched] 里有课件；[failed] 是没取到的
/// 几样，名字对原因。
typedef CourseWork = ({
  bool connected,
  List<MyCourse> courses,
  List<ObeWork> works,
  List<ObeMatched> matched,
  List<Handin> handins,
  Map<String, Object> failed,
});

/// 工具取数的口子。
///
/// 正式运行时每一项都转给应用里已有的 provider（见 `state/assistant.dart`），与各页面
/// 共用缓存与登录态；测试里换成假的，只喂工具要的那几样。工具不直接碰仓库。
abstract interface class AssistantData {
  /// 当前身份的培养层次，决定课表与成绩去哪查。
  Future<StudyLevel?> studyLevel();

  /// 当前身份的主属组织：学生是所在学院，教职工是所在单位。门户原话。
  Future<String?> organization();

  /// 门户日程：课、校历、我的日历。区间不超过一周（见 [PortalRepository.schedule]）。
  Future<List<ScheduleDay>> schedule(DateTime from, DateTime to);

  /// 日程里的班级名 → 课程名与色板序号，只读本机缓存的课表。
  Future<Map<String, ({String course, int tint})>> courseTints();

  Future<List<(ExamBatch, List<Exam>)>> exams();

  /// 空间预约的记录，两份部署合在一起。
  Future<List<Reservation>> reservations();

  /// 成长空间（办事大厅预约模块）的记录。
  Future<List<ReserveOrder>> communityOrders();

  /// 课表的学期清单（新的在前）与 [today] 所在的本学期，学期代码是学校的写法。毕业
  /// 了没有本学期时 current 为空。每次现取。
  Future<({List<Term> terms, Term? current})> timetableTerms(DateTime today);

  /// [term] 这学期课表里的课程名，去重。每次现取。
  Future<List<String>> termCourses(Term term);

  /// 本学期与 [today] 是第几教学周，只读本机缓存：拼每一问的 `<context>` 用，不为它
  /// 发请求。没缓存过课表的学期清单、或者不在读，为空。
  Future<CurrentTerm?> cachedCurrentTerm(DateTime today);

  /// 校历上本学期的最后一天（寒暑假开始的前一天）的 23:59。已经放假、读不到校历为空。
  Future<DateTime?> semesterEnd(DateTime today);

  Future<List<(Term, List<Grade>)>> graduateGrades();
  Future<UndergradTranscript> undergraduateTranscript();

  Future<NoticePage> notices(NoticeQuery query, {required int rows});
  Future<NoticeFilters> noticeFilters();

  /// 一条通知的正文。**门户会把它标成已读。**
  Future<NoticeDetail> noticeDetail(int id);

  /// 取学校网站上的一页或一个附件，跟完跳转，原样给出字节。不登录、不判断会话：这些
  /// 网站都是公开的。校外经 WebVPN 透明代理，地址不改写。
  Future<CampusResponse> campusFetch(Uri url);

  /// 在不可见的浏览器里打开学校网站上的一页，等脚本把内容画出来，给出画好的整页
  /// HTML（UTF-8）与最后落在的地址。只给内容由脚本生成、[campusFetch] 取回来没有
  /// 字的页面用：要起一个 WebView，慢。
  Future<CampusResponse> campusRender(Uri url);

  /// 搜索和读校外网页要用的几样；用户关闭了联网时为空。每次用时现取，设置改了下一次就生效。
  Future<WebAccess?> web();

  Future<CardAccount> cardAccount();

  /// 本月的流水，新的在前。
  Future<List<Trade>> monthTrades();

  /// [month]（那个月的头一天）的流水，新的在前。当月只到今天。
  Future<List<Trade>> tradesIn(DateTime month);

  /// [month]（那个月的头一天）按类别分的账单。
  Future<MonthlyBill> monthlyBill(DateTime month);
  Future<DormPower> dormPower();

  /// 研究生的学分进度：培养方案、成绩、本学期课表合起来算。本科没有可取的接口。
  Future<CreditProgress> creditProgress();

  /// 本学期各门课的作业与课件。
  Future<CourseWork> courseWork();

  /// 把作业附件或课件 [file] 下载到 [path]。
  Future<void> courseFile(ObeFile file, String path);

  /// 全校课程查询的学期清单（新的在前）与默认学期，本科查教务，其余查研究生系统。
  Future<({List<Term> terms, Term initial})> courseTerms();

  /// 全校课程查询的一页，[page] 从 1 起，一页 [coursePageSize] 门。
  Future<CoursePage> searchCourses(Term term, String keyword, {int page = 1});

  /// 关键字是否也匹配教师、课程代码与教室（研究生系统是，本科只匹配课程名）。
  Future<bool> courseKeywordMatchesTeacher();

  /// 缴费与发放，现取。财务系统只在校园网里开放，校外抛 [CampusNetworkOnly]。
  Future<FinanceRecord> finance();

  /// 上次取回、存在本机的缴费与发放，没有为空。
  Future<FinanceRecord?> cachedFinance();

  /// [campus] 各食堂此刻的人数。不用登录。
  Future<canteen.CanteenBoard> canteens(canteen.Campus campus);

  /// 装了闸机的几个体育场地此刻的人流。不用登录。
  Future<List<SiteTraffic>> venueTraffic();

  Future<SpaceCatalog> spaceCatalog();
  Future<List<RoomType>> roomTypes(Venue venue);
  Future<List<Room>> rooms(RoomType type, DateTime date);

  /// 这类空间现在能约的那几天（含今天）。
  Future<List<DateTime>> openDates(RoomType type);

  Future<List<ReserveResource>> communityResources();
  Future<List<ReserveSlot>> communitySlots(int resourceId, DateTime date);

  /// 一处成长空间在 [from]–[to]（含）每天的时段格，一次请求，按日期分组。
  Future<Map<DateTime, List<ReserveSlot>>> communitySlotsRange(int resourceId, DateTime from, DateTime to);

  Future<RoomTerm> roomTerm();
  Future<List<BuildingVacancy>> vacancies(DateTime day, int period);
  Future<List<FreeRoom>> freeRooms(DateTime day, int period, BuildingVacancy building);

  Future<List<HallMatter>> hallMatters();
  Future<List<HallApplication>> hallApplications();
  Future<HallCounts> hallCounts();

  /// 通知消息的第一页。
  Future<HallMessagePage> hallMessages();

  // -------------------------------------------------------------------------
  // 写操作。做完以后，各页面缓存着的相应数据一并作废。
  // -------------------------------------------------------------------------

  /// 这个站点下单时可选的用途。各站不同（图书馆是学习讨论那一套，jyc 是面试、自习）。
  Future<List<UseType>> useTypes(BookingSite site);

  /// 这间房预约时要另填的栏目。一间房一次请求。
  Future<List<ExtraField>> extraFields(Room room);

  /// 这间房的用途清单与要另填的字段。
  Future<({List<UseType> useTypes, List<ExtraField> extraFields})> roomForm(Room room);

  /// 按学号或工号找到一个人，并换好下单要用的标识。找不到或不止一个时抛
  /// [ArgumentError]，原话说明。
  Future<BookingUser> bookingUser(BookingSite site, String number);

  Future<void> bookRoom({
    required Room room,
    required DateTime date,
    required Duration from,
    required Duration to,
    required String useTypeId,
    required List<BookingUser> participants,
    required Map<String, String> extras,
  });

  Future<void> cancelReservation(Reservation reservation);

  Future<ReserveResourceDetail> communityDetail(int resourceId);
  Future<ReserveBooked> bookCommunity(int resourceId, List<ReserveSlot> slots);
  Future<void> cancelCommunity(ReserveOrder order);

  /// 发起一个表单事项要的东西，见 [HallRepository.launch]。
  /// [back] 为真时退回上一步再取（先要 [hallSubmit] 一次 `back`）。[reserveId] 是
  /// 从预约进来的预约号，表单的数据源凭它取回约下的资源与时段。
  Future<HallLaunch> hallLaunch(HallFormMatter matter, {bool back = false, int? reserveId});

  /// 为 [launch] 起一份草稿（连同规则引擎）。**调用方负责 [HallDraft.dispose]。**
  Future<HallDraft> hallDraft(HallLaunch launch);

  Future<Map<String, Object?>> hallDataSource(DataSourceRequest request, HallLaunch launch);

  /// 人员搜索栏搜人，见 [HallRepository.searchPeople]。
  Future<List<Map<String, dynamic>>> hallSearchPeople(HallLaunch launch, HallForm form, String key, String keyword);

  /// 地区栏的省市区字典，见 [HallRepository.regions]。
  Future<List<RegionNode>> hallRegions();

  /// 国家栏的国家列表，见 [HallRepository.countries]。
  Future<List<Map<String, dynamic>>> hallCountries();

  /// 上传一个附件，返回附件栏里存的 `{name, url, id}`，见 [HallRepository.uploadAttachment]。
  /// 只在用户按「提交申请」时调用。
  Future<Map<String, Object>> hallUploadAttachment(String path, String name);

  /// 提交当前这一步；[back] 为真时是退回上一步前把这一步存一下，不发起。
  Future<HallSubmitOutcome> hallSubmit(HallLaunch launch, Map<int, Map<String, Object?>> formData, {bool back = false});

  /// 撤回一条还在审批中的申请（[HallApplication.revocable] 为真的）。
  Future<void> hallRevoke(int instId);

  // 学务中心的活动（见 ActivitiesRepository）。

  /// 还没结束的活动，按开始时间排。
  Future<List<ActivitySummary>> upcomingActivities();

  Future<ActivityDetail> activityDetail(int id);

  /// 详情页按钮的状态：能不能报、报过没有、报名记录标识。每次现取。
  Future<RegistrationState> activityRegistration(int id);

  /// 报名用的联系手机号；没登记为空（要先在网页上填写并验证）。
  Future<String?> activityContactPhone();

  /// 报名，返回学校的原话。
  Future<String> registerActivity(int id);

  /// 取消报名，返回学校的原话。
  Future<String> cancelActivityRegistration(int registrationId);

  /// 自己参与过的活动，从晚到早。
  Future<List<JoinedActivity>> joinedActivities();

  /// 素拓积分，按类别分项。
  Future<ScoreBreakdown> activityScores();

  /// 活动类别的名字。
  Future<Map<ActivityKind, String>> activityTypeNames();

  // 人大通的访客预约（见 VisitorRepository）。

  Future<List<VisitorCampus>> visitorCampuses();

  Future<CampusRules> visitorRules(VisitorCampus campus);

  Future<List<String>> visitorPurposes();

  Future<List<VisitorApprover>> visitorApprovers();

  /// 以前约过的访客，手机号与证件号已解密。
  Future<List<PastVisitor>> pastVisitors();

  /// 自己发起的预约，近的在前。每次现取。
  Future<List<VisitorBooking>> visitorBookings();

  Future<void> submitVisitor(VisitorRequest request);

  /// 取消一次提交（同一批的几天、几位一起）。
  Future<void> cancelVisitor(VisitorBooking booking);

  // 校园卡挂失。

  /// 这张卡的状态，每次现取。
  Future<CardHolder> cardHolder();

  Future<void> reportCardLoss(CardHolder holder);

  Future<void> cancelCardLoss(CardHolder holder);

  // 评教（见 EvaluationSource）。

  Future<List<EvaluationBatch>> evaluationBatches();

  /// 一个批次里本人的情况：是否被禁评、各门课评到哪了。每次现取。
  Future<EvaluationRound> evaluationRound(EvaluationBatch batch);

  Future<(Questionnaire, EvaluationAnswers?)> evaluationForm(EvaluationBatch batch, EvaluationCourse course);

  Future<void> saveEvaluation(EvaluationBatch batch, EvaluationCourse course, Questionnaire form, EvaluationAnswers answers);

  /// 学校此刻允许提交。
  Future<bool> evaluationWindowOpen(EvaluationBatch batch);

  Future<void> submitEvaluations(EvaluationBatch batch, List<EvaluationCourse> courses);

  // 报修（表单中心的三张表，见 RepairRepository）。

  Future<RepairForm> repairForm(RepairKind kind);

  Future<RepairIdentity> repairIdentity();

  /// 提交时的去向与受理人，提交前现取。
  Future<RepairRoute> repairRoute(RepairKind kind);

  /// 上传报修单上的一张照片，返回学校存下的文件名。
  Future<String> repairUpload(String path, String name);

  /// 本人的报修单，新的在前。
  Future<List<RepairTicket>> repairTickets();

  Future<void> submitRepair(RepairKind kind, Map<String, Object> body);

  // 日程与待办（见 state/agenda.dart）。

  /// 本机自己添加的日程，从 [from] 到 [to]（含）。
  Future<List<AgendaEvent>> ownEvents(DateTime from, DateTime to);

  /// 全部待办，学校系统里的也在内。[failed] 是没取到的来源。
  Future<AgendaTodoList> agendaTodos();

  /// 从今天到学期末已知的日程，算「下次课前」用。
  Future<List<AgendaEvent>> agendaAhead();

  /// 改待办与自己添加的日程，一组全部做成或全部不做。
  Future<AgendaResult> changeAgenda(List<AgendaChange> changes);
}

typedef AgendaTodoList = ({List<AgendaTodo> open, List<AgendaTodo> done, List<SourceState> failed});
