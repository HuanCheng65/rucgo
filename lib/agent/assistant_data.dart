import '../state/smartcard.dart';
import '../systems/booking/booking.dart';
import '../systems/booking/space_catalog.dart';
import '../systems/graduate/grades.dart';
import '../systems/graduate/timetable.dart';
import '../systems/hall/hall.dart';
import '../systems/portal/identity.dart';
import '../systems/portal/notice.dart';
import '../systems/portal/schedule.dart';
import '../systems/reserve/reserve.dart';
import '../systems/smartcard/smartcard.dart';
import '../systems/undergraduate/exams.dart';
import '../systems/undergraduate/free_rooms.dart';
import '../systems/undergraduate/transcript.dart';

/// 工具取数的口子。
///
/// 正式运行时每一项都转给应用里已有的 provider（见 `state/assistant.dart`），与各页面
/// 共用缓存与登录态；测试里换成假的，只喂工具要的那几样。工具不直接碰仓库。
abstract interface class AssistantData {
  /// 当前身份的培养层次，决定课表与成绩去哪查。
  Future<StudyLevel?> studyLevel();

  /// 门户日程：课、校历、我的日历。区间不超过一周（见 [PortalRepository.schedule]）。
  Future<List<ScheduleDay>> schedule(DateTime from, DateTime to);

  /// 日程里的班级名 → 课程名与色板序号，只读本机缓存的课表。
  Future<Map<String, ({String course, int tint})>> courseTints();

  Future<List<(ExamBatch, List<Exam>)>> exams();

  /// 空间预约的记录，两份部署合在一起。
  Future<List<Reservation>> reservations();

  /// 社区空间（办事大厅预约模块）的记录。
  Future<List<ReserveOrder>> communityOrders();

  Future<List<(Term, List<Grade>)>> graduateGrades();
  Future<UndergradTranscript> undergraduateTranscript();

  Future<NoticePage> notices(NoticeQuery query, {required int rows});
  Future<NoticeFilters> noticeFilters();

  /// 一条通知的正文。**门户会把它标成已读。**
  Future<NoticeDetail> noticeDetail(int id);

  Future<CardAccount> cardAccount();

  /// 本月的流水，新的在前。
  Future<List<Trade>> monthTrades();
  Future<DormPower> dormPower();

  Future<SpaceCatalog> spaceCatalog();
  Future<List<RoomType>> roomTypes(Venue venue);
  Future<List<Room>> rooms(RoomType type, DateTime date);

  Future<List<ReserveResource>> communityResources();
  Future<List<ReserveSlot>> communitySlots(int resourceId, DateTime date);

  Future<RoomTerm> roomTerm();
  Future<List<BuildingVacancy>> vacancies(DateTime day, int period);
  Future<List<FreeRoom>> freeRooms(DateTime day, int period, BuildingVacancy building);

  Future<List<HallMatter>> hallMatters();
  Future<List<HallApplication>> hallApplications();
  Future<HallCounts> hallCounts();

  /// 通知消息的第一页。
  Future<HallMessagePage> hallMessages();
}
