import 'package:rucgo/agent/assistant_data.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/systems/graduate/grades.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/systems/undergraduate/free_rooms.dart';
import 'package:rucgo/systems/undergraduate/transcript.dart';

/// 没给的那一项被取到时抛这个：测试里看得出是哪一项没准备。
class NotProvided implements Exception {
  const NotProvided(this.what);
  final String what;

  @override
  String toString() => '测试没有准备 $what';
}

/// 工具测试用的假数据：每一项给一个函数，没给的取到就抛 [NotProvided]。
class FakeData implements AssistantData {
  FakeData({
    this.level,
    this.onSchedule,
    this.tints,
    this.examList,
    this.reservationList,
    this.orders,
    this.gradList,
    this.transcript,
    this.onNotices,
    this.filters,
    this.onDetail,
    this.account,
    this.trades,
    this.power,
    this.catalog,
    this.onRoomTypes,
    this.onRooms,
    this.resources,
    this.onSlots,
    this.term,
    this.onVacancies,
    this.onFreeRooms,
    this.matters,
    this.applications,
    this.counts,
    this.messages,
  });

  final Future<StudyLevel?> Function()? level;
  final Future<List<ScheduleDay>> Function(DateTime, DateTime)? onSchedule;
  final Future<Map<String, ({String course, int tint})>> Function()? tints;
  final Future<List<(ExamBatch, List<Exam>)>> Function()? examList;
  final Future<List<Reservation>> Function()? reservationList;
  final Future<List<ReserveOrder>> Function()? orders;
  final Future<List<(Term, List<Grade>)>> Function()? gradList;
  final Future<UndergradTranscript> Function()? transcript;
  final Future<NoticePage> Function(NoticeQuery, int)? onNotices;
  final Future<NoticeFilters> Function()? filters;
  final Future<NoticeDetail> Function(int)? onDetail;
  final Future<CardAccount> Function()? account;
  final Future<List<Trade>> Function()? trades;
  final Future<DormPower> Function()? power;
  final Future<SpaceCatalog> Function()? catalog;
  final Future<List<RoomType>> Function(Venue)? onRoomTypes;
  final Future<List<Room>> Function(RoomType, DateTime)? onRooms;
  final Future<List<ReserveResource>> Function()? resources;
  final Future<List<ReserveSlot>> Function(int, DateTime)? onSlots;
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
  Future<List<(Term, List<Grade>)>> graduateGrades() => _need(gradList, 'graduateGrades')();
  @override
  Future<UndergradTranscript> undergraduateTranscript() => _need(transcript, 'transcript')();
  @override
  Future<NoticePage> notices(NoticeQuery query, {required int rows}) => _need(onNotices, 'notices')(query, rows);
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
  Future<List<ReserveResource>> communityResources() => _need(resources, 'communityResources')();
  @override
  Future<List<ReserveSlot>> communitySlots(int resourceId, DateTime date) =>
      _need(onSlots, 'communitySlots')(resourceId, date);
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
}

/// 测试里的「现在」：2026年11月30日（周一）10:00。
final testNow = DateTime(2026, 11, 30, 10);

ToolContext contextWith(FakeData data, {RefTable? refs}) =>
    ToolContext(data: data, refs: refs ?? RefTable(), now: testNow);

ToolArgs args(Map<String, Object?> raw) => ToolArgs(Map<String, dynamic>.from(raw));
