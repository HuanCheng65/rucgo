/// 工具除了发回模型的 JSON，还交给界面的东西：过程行上的摘要、结果卡、入口。
///
/// 这里只放数据与标识，不放文字：界面上的话一律由界面层按 l10n 拼出来。
library;

import '../systems/booking/booking.dart';
import 'actions.dart';
import 'views.dart';
import 'hall_filling.dart';
import '../systems/hall/hall.dart';
import '../systems/portal/notice.dart';

/// 工具取的一类数据。过程行上的计数与「缺了哪一类」都用它说。
enum DataKind {
  courses,
  calendar,
  events,
  exams,
  reservations,
  communityReservations,
  grades,
  notices,

  /// 学校各网站上的网页（全站搜索的结果）。
  pages,
  balance,
  trades,
  power,
  spaces,
  communitySpaces,
  classrooms,
  matters,
  applications,
  messages,
}

/// 一步在查什么，界面据此写「正在……」与完成后的那句话。
sealed class StepTopic {
  const StepTopic();
}

class DayTopic extends StepTopic {
  const DayTopic(this.from, this.to);

  final DateTime from;
  final DateTime to;
}

class GradesTopic extends StepTopic {
  const GradesTopic();
}

/// 搜学校各网站与门户通知。[site] 是只搜某个单位时它的名称。
class CampusSearchTopic extends StepTopic {
  const CampusSearchTopic(this.query, {this.site});

  final String? query;
  final String? site;
}

/// 读学校网站上的一页、一个附件或目录里的一个单位。[title] 取不到（编号不对）时为空。
class CampusReadTopic extends StepTopic {
  const CampusReadTopic(this.title);

  final String? title;
}

class CardTopic extends StepTopic {
  const CardTopic();
}

class SpacesTopic extends StepTopic {
  const SpacesTopic(this.date);

  final DateTime? date;
}

class ClassroomsTopic extends StepTopic {
  const ClassroomsTopic(this.date);

  final DateTime? date;
}

class HallSearchTopic extends StepTopic {
  const HallSearchTopic(this.query);

  final String query;
}

class HallStatusTopic extends StepTopic {
  const HallStatusTopic();
}

class OpenTopic extends StepTopic {
  const OpenTopic();
}

/// 预约一处空间。[place] 取不到（编号不对）时为空。
class SpaceBookTopic extends StepTopic {
  const SpaceBookTopic(this.place);

  final String? place;
}

/// 列出能取消的预约，或把一条放进待取消的卡片。
class BookingCancelTopic extends StepTopic {
  const BookingCancelTopic({required this.listing});

  final bool listing;
}

class HallFillTopic extends StepTopic {
  const HallFillTopic(this.matter);

  final String? matter;
}

class HallSubmitTopic extends StepTopic {
  const HallSubmitTopic(this.matter);

  final String? matter;
}

/// 记下（或改写）一条记忆，[text] 是记下的内容。
class MemorySaveTopic extends StepTopic {
  const MemorySaveTopic(this.text);

  final String? text;
}

class MemorySearchTopic extends StepTopic {
  const MemorySearchTopic(this.query);

  final String? query;
}

class MemoryDeleteTopic extends StepTopic {
  const MemoryDeleteTopic();
}

class ConversationSearchTopic extends StepTopic {
  const ConversationSearchTopic(this.query);

  final String? query;
}

/// 问用户一个问题。正常情况下不成为一步（见 `AskUserTool`），只在它和别的工具同一
/// 轮调用、报错时出现。
class AskTopic extends StepTopic {
  const AskTopic();
}

/// 模型要了一个不存在的工具。
class UnknownTopic extends StepTopic {
  const UnknownTopic();
}

/// 一次工具调用交给界面的全部东西。
class ToolOutput {
  const ToolOutput({
    required this.data,
    this.counts = const {},
    this.missing = const {},
    this.cards = const [],
    this.links = const [],
    this.items = const {},
  });

  /// 发回模型的那份，会编成 JSON。
  final Object? data;

  /// 查到了几条，过程行的摘要用。
  final Map<DataKind, int> counts;

  /// 取数失败、这一次缺了的那几类。
  final Set<DataKind> missing;

  final List<AssistantCard> cards;
  final List<AppLink> links;

  /// 这次给了编号的数据，回答里的组件标签按编号引用（见 views.dart）。
  final Map<String, ViewItem> items;
}

// ---------------------------------------------------------------------------
// 结果卡
// ---------------------------------------------------------------------------

sealed class AssistantCard {
  const AssistantCard();
}

/// 某一天的课，沿用课程色块。
class CoursesCard extends AssistantCard {
  const CoursesCard({required this.day, required this.courses, required this.notes});

  final DateTime day;
  final List<CourseEntry> courses;

  /// 这天的校历备注（调课、放假）。
  final List<String> notes;
}

class CourseEntry {
  const CourseEntry({
    required this.name,
    required this.location,
    required this.from,
    required this.to,
    required this.tint,
  });

  final String name;
  final String location;
  final DateTime from;
  final DateTime to;

  /// 课程色板的序号；本机还没有这门课的配色时为空。
  final int? tint;
}

/// 一个学期的成绩。
class GradesCard extends AssistantCard {
  const GradesCard({
    required this.term,
    required this.rows,
    required this.gpa,
    this.pending = const [],
    this.mayBeWithheld = false,
  });

  final String term;
  final List<GradeRow> rows;

  /// 学校系统给的这学期平均学分绩点；系统不给就是空。
  final String? gpa;

  /// 本学期课表里有、还没登分的课。不是本学期或没取到课表时为空。
  final List<String> pending;

  /// 有没评教的课：[pending] 里可能有已经登分、只是评教前不给看的。
  final bool mayBeWithheld;
}

class GradeRow {
  const GradeRow({required this.course, required this.credits, required this.score});

  final String course;
  final num credits;
  final String score;
}

/// 校园卡余额与宿舍电量，复用余额磁贴与电费磁贴的样子。
class BalanceCard extends AssistantCard {
  const BalanceCard({required this.balance, required this.dorm, required this.kwh});

  /// 余额，单位分。没取到为空。
  final int? balance;

  /// 宿舍的门牌，没绑定或没取到为空。
  final String? dorm;
  final double? kwh;
}

/// 校园检索的结果：门户通知与学校各网站的网页混在一起，按给的顺序。
class SearchResultsCard extends AssistantCard {
  const SearchResultsCard(this.items);

  /// [NoticeItem] 或 [PageItem]。
  final List<ViewItem> items;
}

/// 助手刚约下的一段空间，卡上能撤销。
class SpaceBookedCard extends AssistantCard {
  const SpaceBookedCard(this.booking);

  final SpaceBooking booking;
}

/// 等用户按「取消预约」的一条预约。
class CancelBookingCard extends AssistantCard {
  const CancelBookingCard(this.cancellation);

  final BookingCancellation cancellation;
}

/// 一份代填的申请。同一份申请可能出现在几次回答里，只有 [version] 是最新的那张画
/// 整份表与提交按钮。
class HallFillCard extends AssistantCard {
  const HallFillCard(this.filling, this.version);

  final HallFilling filling;
  final int version;
}

// ---------------------------------------------------------------------------
// 入口
// ---------------------------------------------------------------------------

/// `app_open` 生成的入口：助手回复下方的一行，点了才打开，不自动跳转。
sealed class AppLink {
  const AppLink();
}

/// 服务页登记过的一项原生功能，见 `features`。
class FeatureLink extends AppLink {
  const FeatureLink(this.feature);

  final String feature;
}

/// 课表标签页，可以指定第几周。
class TimetableLink extends AppLink {
  const TimetableLink(this.week);

  final int? week;
}

class CardLink extends AppLink {
  const CardLink();
}

class PayCodeLink extends AppLink {
  const PayCodeLink();
}

class NoticeLink extends AppLink {
  const NoticeLink(this.notice);

  final Notice notice;
}

class MatterLink extends AppLink {
  const MatterLink(this.matter);

  final HallMatter matter;
}

/// 一处空闲的研讨间，打开它的预约页，由用户自己约。
class RoomLink extends AppLink {
  const RoomLink(this.room, this.date);

  final Room room;
  final DateTime date;
}

/// 一处成长空间，打开它的时段页。
class CommunityLink extends AppLink {
  const CommunityLink(this.resourceId, this.name);

  final int resourceId;
  final String name;
}

class WebLink extends AppLink {
  const WebLink(this.url, this.title);

  final Uri url;
  final String title;
}
