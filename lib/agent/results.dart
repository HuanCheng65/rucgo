/// 工具除了发回模型的 JSON，还交给界面的东西：过程行上的摘要、结果卡、入口。
///
/// 这里只放数据与标识，不放文字：界面上的话一律由界面层按 l10n 拼出来。
library;

import 'dart:typed_data';

import '../systems/booking/booking.dart';
import 'actions.dart';
import 'places/amap_route.dart' show TravelMode;
import 'views.dart';
import 'hall_filling.dart';
import 'repair_filling.dart';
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

  /// 学分进度里的课程类别。
  creditRows,

  /// 全校课程查询查到的开课（教学班）。
  offerings,
  fees,
  payouts,

  /// 食堂或体育场地，人流用。
  crowdPlaces,

  /// 学务中心的活动与积分记录。
  activities,

  /// 访客预约。
  visitorBookings,

  /// 评教的课程。
  evaluationCourses,

  /// 找到的地点。
  places,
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

/// 只查考试。[from]、[to] 都为空是全部考试。
class ExamsTopic extends StepTopic {
  const ExamsTopic(this.from, this.to);

  final DateTime? from;
  final DateTime? to;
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

/// 看网页里的一张图。[title] 是图的说明或所在页面的标题，取不到（编号不对）时为空。
class CampusImageTopic extends StepTopic {
  const CampusImageTopic(this.title);

  final String? title;
}

/// 查校园卡。[month] 是查某个月的流水时那个月的头一天，查本月为空。
class CardTopic extends StepTopic {
  const CardTopic({this.month});

  final DateTime? month;
}

class CreditProgressTopic extends StepTopic {
  const CreditProgressTopic();
}

/// 查全校开课，[query] 是关键字。
class CourseSearchTopic extends StepTopic {
  const CourseSearchTopic(this.query);

  final String? query;
}

class FinanceTopic extends StepTopic {
  const FinanceTopic();
}

class CrowdTopic extends StepTopic {
  const CrowdTopic();
}

/// 调用户接进来的外部服务（MCP）的一个工具。
class ExternalTopic extends StepTopic {
  const ExternalTopic(this.service, this.tool);

  final String service;
  final String tool;
}

/// 找地方，[query] 是地点名或一类地方。
class PlaceSearchTopic extends StepTopic {
  const PlaceSearchTopic(this.query);

  final String? query;
}

class RouteTopic extends StepTopic {
  const RouteTopic(this.to, this.mode);

  final String? to;
  final TravelMode mode;
}

class WeatherTopic extends StepTopic {
  const WeatherTopic(this.where);

  /// 查哪里；没说（学校所在的区）为空。
  final String? where;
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

/// 查活动：[scope] 是 upcoming、joined、scores 之一。
class ActivitySearchTopic extends StepTopic {
  const ActivitySearchTopic({required this.scope, this.query});

  final String scope;
  final String? query;
}

/// 报名一个活动。[name] 取不到（编号不对）时为空。
class ActivityJoinTopic extends StepTopic {
  const ActivityJoinTopic(this.name);

  final String? name;
}

/// 访客预约：只是查往期访客与规则时 [listing] 为真。
class VisitorBookTopic extends StepTopic {
  const VisitorBookTopic({required this.listing});

  final bool listing;
}

/// 校园卡挂失或解挂；[unloss] 为真是解挂。
class CardLossTopic extends StepTopic {
  const CardLossTopic({required this.unloss});

  final bool unloss;
}

/// 评教：列出待评的课，或按用户的话保存。
class EvaluationFillTopic extends StepTopic {
  const EvaluationFillTopic({required this.listing});

  final bool listing;
}

class EvaluationSubmitTopic extends StepTopic {
  const EvaluationSubmitTopic();
}

/// 建一个自动任务。
class TaskCreateTopic extends StepTopic {
  const TaskCreateTopic(this.name);

  final String? name;
}

/// 自动任务的对话里，Remi 给下一次的自己记一句。
class TaskNoteTopic extends StepTopic {
  const TaskNoteTopic();
}

/// 自动任务的对话里，Remi 结束这个任务。
class TaskDoneTopic extends StepTopic {
  const TaskDoneTopic();
}

class TaskCancelTopic extends StepTopic {
  const TaskCancelTopic({required this.listing});

  final bool listing;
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
    this.items = const {},
    this.images = const [],
    this.location,
  });

  /// 发回模型的那份，会编成 JSON。
  final Object? data;

  /// 查到了几条，过程行的摘要用。
  final Map<DataKind, int> counts;

  /// 取数失败、这一次缺了的那几类。
  final Set<DataKind> missing;

  final List<AssistantCard> cards;

  /// 这次给了编号的数据，回答里的组件标签按编号引用（见 views.dart）。
  final Map<String, ViewItem> items;

  /// 要给模型看的图。工具结果只能是文字，图由对话循环附在结果后面的一条消息里（见
  /// `AgentLoop`）。
  final List<ToolImage> images;

  /// 这一步用了用户的位置：过程行上写出来。
  final LocationUse? location;
}

/// 一步怎么用的位置。
enum LocationUse {
  /// 按用户当前的位置排了远近。
  here,

  /// 没有位置权限，按今天上一节课的教室推测的。
  guessed,

  /// 用户说「我」，从当前位置出发（路线、周边）。
  from,
}

/// 工具读到、要附给模型看的一张图。
class ToolImage {
  const ToolImage({required this.id, required this.source, required this.jpeg, this.piece});

  /// 图的编号（img_ 开头）。
  final String id;

  /// 图从哪来：所在网页的标题。
  final String source;

  /// 缩过、转成 JPEG 的图。
  final Uint8List jpeg;

  /// 长图切成几段时，这是第几段（如「第 1/3 段」）；整张为空。
  final String? piece;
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

/// 没有位置权限：「未获得位置权限」与「前往设置」。
class LocationOffCard extends AssistantCard {
  const LocationOffCard();
}

/// 助手刚约下的一段空间，卡上能撤销。
class SpaceBookedCard extends AssistantCard {
  const SpaceBookedCard(this.booking);

  final SpaceBooking booking;
}

/// 等用户按「预约」的一段：授权关没有放行，做成了待确认卡片。
class PendingBookingCard extends AssistantCard {
  const PendingBookingCard(this.booking);

  final PendingBooking booking;
}

/// 待确认的一件事（报名、访客预约、挂失、提交评教）。
class PendingActionCard extends AssistantCard {
  const PendingActionCard(this.action);

  final PendingAction action;
}

/// 自动任务后台没办成、等用户按「办理」的一步。
class TaskConfirmCard extends AssistantCard {
  const TaskConfirmCard(this.confirm);

  final TaskConfirm confirm;
}

/// 办成的一件事，能撤回的带撤回键。
class ActionResultCard extends AssistantCard {
  const ActionResultCard(this.result);

  final ActionResult result;
}

/// 一个事项的须知与本人声明，等用户按「确认」。
class DeclarationCard extends AssistantCard {
  const DeclarationCard(this.declaration);

  final HallDeclaration declaration;
}

/// 等用户按「取消预约」的一条预约。
class CancelBookingCard extends AssistantCard {
  const CancelBookingCard(this.cancellation);

  final BookingCancellation cancellation;
}

/// 一张代填的报修单。同一张可能出现在几次回答里，只有 [version] 是最新的那张画按钮。
class RepairFillCard extends AssistantCard {
  const RepairFillCard(this.filling, this.version);

  final RepairFilling filling;
  final int version;
}

/// 一个自动任务（原型第 1 屏「已创建自动任务」）：检查时间、执行、授权、结束，底部
/// 「修改」「删除任务」。
class TaskCard extends AssistantCard {
  const TaskCard(this.handle);

  final TaskHandle handle;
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

/// 回答里 `<open>` 组件的一行入口，点了才打开，不自动跳转。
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
  const CommunityLink(this.resourceId, this.name, {this.category});

  final int resourceId;
  final String name;

  /// 资源清单里的类别（小型研讨室、大型活动室、党建活动室）；没给为空。
  final String? category;
}

class WebLink extends AppLink {
  const WebLink(this.url, this.title);

  final Uri url;
  final String title;
}
