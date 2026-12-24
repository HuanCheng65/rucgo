/// 组件组合：回答里的组件标签，与标签按编号引用的数据。
///
/// 分两层。数据组件是工具查到的一条条数据（一节课、一条预约、一门成绩），每条有
/// 一个编号，内容只来自工具，模型写不了；排布组件（[ViewLayout]）由模型选，用一行
/// 自闭合标签把几条数据排在一起：
///
///     <timeline title="12月1日 周二" refs="c_1 c_2 bk_3"/>
///
/// 操作跟着数据走，由数据的种类与上下文决定（刚约下的预约有「撤销」，同一时段的其
/// 他候选有「换成这间」），模型不写操作。
///
/// 另有一个入口组件 `<open>`：把要去办事的页面（事项页、预约页）或 App 里
/// 的一页（课表、校园卡、付款码、服务页的功能）放成一行入口，用户点了才打开：
///
///     <open refs="m_2"/>
///     <open to="timetable" week="13"/>
library;

import 'dart:convert';
import '../agenda/agenda.dart' show TodoDue;
import '../mail/mail_client.dart' show MailSummary;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../systems/hall/hall.dart';
import '../systems/portal/notice.dart';
import '../systems/reserve/reserve.dart' show ReserveApproval;
import '../systems/undergraduate/exams.dart' show examSlot;
import '../systems/visitor/visitor.dart' show VisitorStatus;
import 'actions.dart';
import 'campus/session.dart';
import 'places/amap_route.dart' show AmapPath, AmapWeather, TransitRoute;
import 'places/campus_places.dart' show LngLat;
import 'results.dart';

// ---------------------------------------------------------------------------
// 数据组件
// ---------------------------------------------------------------------------

/// 一条能被标签引用的数据。
sealed class ViewItem {
  const ViewItem();

  /// 记进对话记录的写法（见 `state/reply_archive.dart`），[ViewItem.fromJson] 读回。
  /// 能按的（[acts]）不在这里记：它们背后的卡按快照记、重建，见 `chat_cards.dart`。
  Map<String, Object?>? toJson();

  /// 读回 [toJson] 写的。[image] 按文件名取另存的图（见 [FigureItem.file]），取不到的
  /// 图与认不出的为空。
  static ViewItem? fromJson(Map<String, dynamic> j, {required Uint8List? Function(String file) image}) {
    String s(String key) => j[key] as String;
    String? o(String key) => j[key] as String?;
    DateTime at(String key) => DateTime.parse(j[key] as String);
    DateTime? maybe(String key) => switch (j[key]) {
          final String v => DateTime.parse(v),
          _ => null,
        };
    Duration? minutes(String key) => switch (j[key]) {
          final int m => Duration(minutes: m),
          _ => null,
        };
    return switch (j['type']) {
      'course' => CourseItem(CourseEntry.fromJson(j)),
      'event' => EventItem(title: s('title'), place: s('place'), from: at('from'), to: at('to'), allDay: j['allDay'] as bool),
      'todo' => TodoItem(
          title: s('title'),
          due: switch ((maybe('day'), maybe('at'))) {
            (final DateTime day, _) => TodoDue.day(day),
            (_, final DateTime at) => TodoDue.at(at),
            _ => null,
          },
          done: j['done'] as bool,
        ),
      'exam' => ExamItem(course: s('course'), time: s('time'), place: o('place'), seat: o('seat')),
      'reservation' => ReservationItem(
          place: s('place'),
          status: s('status'),
          date: maybe('date'),
          from: minutes('from'),
          to: minutes('to'),
          periodText: o('periodText') ?? '',
        ),
      'space' => SpaceItem(
          place: s('place'),
          date: at('date'),
          free: [
            for (final w in (j['free'] as List).cast<List<dynamic>>())
              (Duration(minutes: w[0] as int), Duration(minutes: w[1] as int)),
          ],
          platform: SpacePlatform.values.byName(s('platform')),
          approval: switch (o('approval')) {
            final String a => ReserveApproval.values.byName(a),
            _ => null,
          },
          category: o('category'),
          people: o('people'),
          address: o('address') ?? '',
          page: AppLink.fromJson(j['page']),
        ),
      'grade' => GradeItem(term: s('term'), row: GradeRow.fromJson(j)),
      'balance' => BalanceItem(j['cents'] as int),
      'power' => PowerItem(dorm: s('dorm'), kwh: (j['kwh'] as num).toDouble()),
      'notice' => NoticeItem(Notice.fromRecord(j)),
      'mail' => MailItem(MailSummary.fromJson(j)),
      'page' => PageItem(CampusPage.fromJson(j)),
      'figure' => switch (image(s('file'))) {
          final Uint8List bytes => FigureItem(
              image: CampusImage.fromJson(j),
              bytes: bytes,
              width: j['width'] as int,
              height: j['height'] as int,
            ),
          null => null,
        },
      'place' => PlaceItem(
          name: s('name'),
          location: LngLat.fromJson(j['location'] as Map<String, dynamic>),
          kind: o('kind'),
          detail: o('detail'),
          tel: o('tel'),
          openToday: o('openToday'),
          distance: o('distance'),
        ),
      'route' => RouteItem(
          to: LngLat.fromJson(j['to'] as Map<String, dynamic>),
          toName: s('toName'),
          from: LngLat.fromJson(j['from'] as Map<String, dynamic>),
          fromName: o('fromName'),
          paths: [for (final p in (j['paths'] as List).cast<Map<String, dynamic>>()) AmapPath.fromJson(p)],
          transit: switch (j['transit']) {
            final Map<String, dynamic> t => TransitRoute.fromJson(t),
            _ => null,
          },
        ),
      'weather' => WeatherItem(AmapWeather.fromJson(j)),
      'matter' => MatterItem(HallMatter.fromRecord(j)),
      'application' => ApplicationItem(HallApplication.fromRecord(j)),
      'activity' => ActivityItem(s('name'), begin: at('begin'), end: at('end'), place: s('place')),
      'visitor' => VisitorItem(
          visitors: s('visitors'),
          from: at('from'),
          to: at('to'),
          campus: s('campus'),
          status: VisitorStatus.values.byName(s('status')),
        ),
      'evaluation' => EvaluationItem(
          course: s('course'),
          teacher: s('teacher'),
          progress: EvaluationProgress.values.byName(s('progress')),
          score: o('score'),
        ),
      'plugin' => PluginCardItem(plugin: s('plugin'), point: s('point'), title: s('title'), data: j['data']),
      _ => null,
    };
  }

  /// 带操作（撤销、提交、取消）：模型没摆进任何标签时也要接在回答最后。
  bool get acts => false;

  /// 在时间线上的位置：某天的某一刻。没有确切时刻的为空，排在最后。
  DateTime? get start => null;
}

/// 一节课。
class CourseItem extends ViewItem {
  const CourseItem(this.course);

  final CourseEntry course;

  @override
  DateTime get start => course.from;

  @override
  Map<String, Object?> toJson() => {'type': 'course', ...course.toJson()};
}

/// 个人日程里的一件事。
class EventItem extends ViewItem {
  const EventItem({required this.title, required this.place, required this.from, required this.to, required this.allDay});

  final String title;
  final String place;
  final DateTime from;
  final DateTime to;
  final bool allDay;

  @override
  DateTime? get start => allDay ? null : from;

  @override
  Map<String, Object?> toJson() => {'type': 'event', 'title': title, 'place': place, 'from': from.toIso8601String(), 'to': to.toIso8601String(), 'allDay': allDay};
}

/// 一件待办，查到时的样子。
class TodoItem extends ViewItem {
  const TodoItem({required this.title, required this.due, required this.done});

  final String title;
  final TodoDue? due;
  final bool done;

  @override
  Map<String, Object?> toJson() => {
        'type': 'todo',
        'title': title,
        'day': ?due?.day?.toIso8601String(),
        'at': ?due?.at?.toIso8601String(),
        'done': done,
      };
}

/// 一场考试。时间是学校系统拼好的一句话，原样显示。
class ExamItem extends ViewItem {
  const ExamItem({required this.course, required this.time, this.place, this.seat});

  final String course;
  final String time;
  final String? place;
  final String? seat;

  @override
  DateTime? get start => switch (examSlot(time)) { final s? => s.day.add(s.from), null => null };

  @override
  Map<String, Object?> toJson() => {'type': 'exam', 'course': course, 'time': time, 'place': ?place, 'seat': ?seat};
}

/// 已有的一条预约（研讨间这类空间的一条，或成长空间的一单）。成长空间的一单不止一段、
/// 或服务端只给了一句话时，[date] 等为空，只有拼好的 [periodText]。
class ReservationItem extends ViewItem {
  const ReservationItem({
    required this.place,
    required this.status,
    this.date,
    this.from,
    this.to,
    this.periodText = '',
  });

  final String place;
  final String status;
  final DateTime? date;
  final Duration? from;
  final Duration? to;
  final String periodText;

  @override
  DateTime? get start => date == null || from == null ? null : date!.add(from!);

  @override
  Map<String, Object?> toJson() => {
        'type': 'reservation',
        'place': place,
        'status': status,
        'date': ?date?.toIso8601String(),
        'from': ?from?.inMinutes,
        'to': ?to?.inMinutes,
        'periodText': periodText,
      };
}

/// 助手刚约下的一段，能撤销。
class BookedItem extends ViewItem {
  const BookedItem(this.booking);

  final SpaceBooking booking;

  @override
  bool get acts => true;

  @override
  DateTime get start => booking.slot.date.add(booking.slot.from);

  /// 能按：不在这里记，见 [ViewItem.toJson]。
  @override
  Map<String, Object?>? toJson() => null;
}

/// 空间属于哪个平台：两套系统数据不相通，用户的说法可能指任一边。
enum SpacePlatform {
  /// 办事大厅的成长空间（学生社区宿舍楼里）。
  community,

  /// 空间预约（图书馆、藏书馆、立德楼等）。
  rooms,
}

/// 一处能约的空间与它这一天的空闲时段。
class SpaceItem extends ViewItem {
  const SpaceItem({
    required this.place,
    required this.date,
    required this.free,
    required this.platform,
    this.approval,
    this.category,
    this.people,
    this.address = '',
    this.swap,
    this.swapFrom,
    this.page,
  });

  /// 它的预约页，`<open>` 组件用。
  final AppLink? page;

  final String place;
  final DateTime date;
  final List<(Duration, Duration)> free;
  final SpacePlatform platform;

  /// 成长空间约下后怎样才算数；空间预约与没取到规则的为空。自动任务按它判断审批制
  /// 的在不在授权范围里，不认文字。
  final ReserveApproval? approval;

  /// 审批制：约下后要交申请表，审批通过才算约成。
  bool get needsApproval => approval == ReserveApproval.approval;

  /// 成长空间的类别（小型研讨室、大型活动室、党建活动室）；空间预约为空。
  final String? category;

  /// 容纳人数的写法，如「1-6 人」。成长空间不按人数约时为空。
  final String? people;
  final String address;

  /// 刚约下的那段（[swapFrom]）可以换到这里：同一时段空着、人数合得上、有同样的用途、
  /// 不用另填。
  final SwapTarget? swap;
  final SpaceBooking? swapFrom;

  /// 换间（[swap]）只在当时那一问里有用：不记。
  @override
  Map<String, Object?> toJson() => {
        'type': 'space',
        'place': place,
        'date': date.toIso8601String(),
        'free': [for (final (a, b) in free) [a.inMinutes, b.inMinutes]],
        'platform': platform.name,
        'approval': ?approval?.name,
        'category': ?category,
        'people': ?people,
        'address': address,
        'page': ?page?.toJson(),
      };
}

/// 一门课这学期的成绩。
class GradeItem extends ViewItem {
  const GradeItem({required this.term, required this.row});

  final String term;
  final GradeRow row;

  @override
  Map<String, Object?> toJson() => {'type': 'grade', 'term': term, ...row.toJson()};
}

/// 校园卡余额，单位分。
class BalanceItem extends ViewItem {
  const BalanceItem(this.cents);

  final int cents;

  @override
  Map<String, Object?> toJson() => {'type': 'balance', 'cents': cents};
}

/// 宿舍电量。
class PowerItem extends ViewItem {
  const PowerItem({required this.dorm, required this.kwh});

  final String dorm;
  final double kwh;

  @override
  Map<String, Object?> toJson() => {'type': 'power', 'dorm': dorm, 'kwh': kwh};
}

class NoticeItem extends ViewItem {
  const NoticeItem(this.notice);

  final Notice notice;

  @override
  Map<String, Object?> toJson() => {'type': 'notice', ...notice.toRecord()};
}

/// 插件画的一张卡片：[data] 交给插件 [plugin] 在包装点 [point] 上登记的画法。迷你应用在 view、action 里写
/// `card`，自带插件用 wrapWidget 登记（见 `ui/assistant/view_components.dart`）。
class PluginCardItem extends ViewItem {
  const PluginCardItem({required this.plugin, required this.point, required this.title, required this.data});

  /// `Plugin.id`。
  final String plugin;
  final String point;

  /// 回答没有给标题时用。
  final String title;

  /// JSON 里能写的值。
  final Object? data;

  @override
  Map<String, Object?> toJson() => {'type': 'plugin', 'plugin': plugin, 'point': point, 'title': title, 'data': data};
}

/// 学校网站上的一页（全站搜索的一条结果），点了在内置浏览器里打开。
class PageItem extends ViewItem {
  const PageItem(this.page);

  final CampusPage page;

  @override
  Map<String, Object?> toJson() => {'type': 'page', ...page.toJson()};
}

/// 邮箱里的一封邮件，点了打开它。
class MailItem extends ViewItem {
  const MailItem(this.mail);

  final MailSummary mail;

  @override
  Map<String, Object?> toJson() => {'type': 'mail', ...mail.toJson()};
}

/// 一封起草中的邮件：编辑、发送。
class MailDraftItem extends ViewItem {
  const MailDraftItem(this.card);

  final MailDraftCard card;

  @override
  bool get acts => true;

  /// 能按：不在这里记，见 [ViewItem.toJson]。
  @override
  Map<String, Object?>? toJson() => null;
}

/// 助手看过的一张图（`img_`），可以用 `<figure>` 放进回答。[bytes] 是原图，宽高是原图的。
/// 只有看过（附给了模型）的图才有这一条：没看过的只是一个链接（[PageItem]），放不进
/// 回答，免得把校徽、横幅这类图放上来。
class FigureItem extends ViewItem {
  const FigureItem({required this.image, required this.bytes, required this.width, required this.height});

  final CampusImage image;
  final Uint8List bytes;
  final int width;
  final int height;

  /// 图另存成对话附带的文件，按内容起名，同一张图只存一份。
  String get file => '${sha1.convert(bytes)}.img';

  /// 只记文件名与图的来处；字节由存档的一方按 [file] 另存。
  @override
  Map<String, Object?> toJson() => {'type': 'figure', 'file': file, 'width': width, 'height': height, ...image.toJson()};
}

/// 一处地点（`pl_`）：校内地点表里的，或高德搜到的。卡片上有小地图（填了高德 Key 时）
/// 和「查看路线」。
class PlaceItem extends ViewItem {
  const PlaceItem({
    required this.name,
    required this.location,
    this.kind,
    this.detail,
    this.tel,
    this.openToday,
    this.distance,
  });

  final String name;
  final LngLat location;

  /// 什么地方：表里的分类（教学楼、宿舍）或高德的分类（打印店）。
  final String? kind;

  /// 一行附注：表里的备注、高德的地址、离最近的校门多远。
  final String? detail;
  final String? tel;
  final String? openToday;

  /// 离用户多远（「180 米」，推测的写「约 180 米」）。没用位置时为空。
  final String? distance;

  @override
  Map<String, Object?> toJson() => {
        'type': 'place',
        'name': name,
        'location': location.toJson(),
        'kind': ?kind,
        'detail': ?detail,
        'tel': ?tel,
        'openToday': ?openToday,
        'distance': ?distance,
      };
}

/// 一条路线（`rt_`）：步行、骑行、驾车给一条或几条路径，公交给几个方案。
class RouteItem extends ViewItem {
  const RouteItem({
    required this.to,
    required this.toName,
    required this.from,
    this.fromName,
    this.paths = const [],
    this.transit,
  });

  final LngLat to;
  final String toName;
  final LngLat from;

  /// 起点的名字。从用户当前位置出发为空：导航时不给起点，高德自己定位。
  final String? fromName;

  /// 步行、骑行、驾车，第一条是用户要的那种。
  final List<AmapPath> paths;
  final TransitRoute? transit;

  @override
  Map<String, Object?> toJson() => {
        'type': 'route',
        'to': to.toJson(),
        'toName': toName,
        'from': from.toJson(),
        'fromName': ?fromName,
        'paths': [for (final p in paths) p.toJson()],
        'transit': ?transit?.toJson(),
      };
}

/// 一处的天气（`wx_`）。
class WeatherItem extends ViewItem {
  const WeatherItem(this.weather);

  final AmapWeather weather;

  @override
  Map<String, Object?> toJson() => {'type': 'weather', ...weather.toJson()};
}

/// 办事大厅的一个事项。
class MatterItem extends ViewItem {
  const MatterItem(this.matter);

  final HallMatter matter;

  @override
  Map<String, Object?> toJson() => {'type': 'matter', ...matter.toRecord()};
}

/// 自己提交过的一条申请与它的进度。
class ApplicationItem extends ViewItem {
  const ApplicationItem(this.application);

  final HallApplication application;

  @override
  Map<String, Object?> toJson() => {'type': 'application', ...application.toRecord()};
}

/// 一份代填的申请，卡上能补栏、能提交。
class FillingItem extends ViewItem {
  const FillingItem(this.card);

  final HallFillCard card;

  @override
  bool get acts => true;

  /// 能按：不在这里记，见 [ViewItem.toJson]。
  @override
  Map<String, Object?>? toJson() => null;
}

/// 学务中心的一个活动：名称、起止、地点。
class ActivityItem extends ViewItem {
  const ActivityItem(this.name, {required this.begin, required this.end, required this.place});

  final String name;
  final DateTime begin;
  final DateTime end;
  final String place;

  @override
  DateTime get start => begin;

  @override
  Map<String, Object?> toJson() => {'type': 'activity', 'name': name, 'begin': begin.toIso8601String(), 'end': end.toIso8601String(), 'place': place};
}

/// 一条访客预约：访客、日子、校区与状态。
class VisitorItem extends ViewItem {
  const VisitorItem({required this.visitors, required this.from, required this.to, required this.campus, required this.status});

  final String visitors;
  final DateTime from;
  final DateTime to;
  final String campus;
  final VisitorStatus status;

  @override
  DateTime get start => from;

  @override
  Map<String, Object?> toJson() => {
        'type': 'visitor',
        'visitors': visitors,
        'from': from.toIso8601String(),
        'to': to.toIso8601String(),
        'campus': campus,
        'status': status.name,
      };
}

/// 一门课评到哪了。
enum EvaluationProgress { unsaved, saved, submitted }

/// 一门待评的课：课名、教师、评到哪了。
class EvaluationItem extends ViewItem {
  const EvaluationItem({required this.course, required this.teacher, required this.progress, this.score});

  final String course;
  final String teacher;
  final EvaluationProgress progress;

  /// 保存过的总评分，没保存为空。
  final String? score;

  @override
  Map<String, Object?> toJson() => {'type': 'evaluation', 'course': course, 'teacher': teacher, 'progress': progress.name, 'score': ?score};
}

/// 等用户按「预约」的一段。
class PendingBookingItem extends ViewItem {
  const PendingBookingItem(this.card);

  final PendingBookingCard card;

  @override
  bool get acts => true;

  /// 能按：不在这里记，见 [ViewItem.toJson]。
  @override
  Map<String, Object?>? toJson() => null;
}

/// 等用户确认的一件事（报名、访客预约、挂失、提交评教）。
class PendingActionItem extends ViewItem {
  const PendingActionItem(this.card);

  final PendingActionCard card;

  @override
  bool get acts => true;

  /// 能按：不在这里记，见 [ViewItem.toJson]。
  @override
  Map<String, Object?>? toJson() => null;
}

/// 办成的一件事，卡上能撤回。
class ActionResultItem extends ViewItem {
  const ActionResultItem(this.card);

  final ActionResultCard card;

  @override
  bool get acts => true;

  /// 能按：不在这里记，见 [ViewItem.toJson]。
  @override
  Map<String, Object?>? toJson() => null;
}

/// 等用户确认的须知与声明。
class DeclarationItem extends ViewItem {
  const DeclarationItem(this.card);

  final DeclarationCard card;

  @override
  bool get acts => true;

  /// 能按：不在这里记，见 [ViewItem.toJson]。
  @override
  Map<String, Object?>? toJson() => null;
}

/// 一个自动任务。
class TaskItem extends ViewItem {
  const TaskItem(this.card);

  final TaskCard card;

  @override
  bool get acts => true;

  /// 能按：不在这里记，见 [ViewItem.toJson]。
  @override
  Map<String, Object?>? toJson() => null;
}

/// 一张代填的报修单。
class RepairFillItem extends ViewItem {
  const RepairFillItem(this.card);

  final RepairFillCard card;

  @override
  bool get acts => true;

  /// 能按：不在这里记，见 [ViewItem.toJson]。
  @override
  Map<String, Object?>? toJson() => null;
}

/// 重开的旧对话里一张待确认卡（已过期、已办或暂不办理），见 `reply_archive.dart`。
class ConfirmItem extends ViewItem {
  const ConfirmItem(this.card);

  final TaskConfirmCard card;

  @override
  bool get acts => true;

  /// 能按：不在这里记，见 [ViewItem.toJson]。
  @override
  Map<String, Object?>? toJson() => null;
}

/// 等用户按「取消预约」的一条预约。
class CancelItem extends ViewItem {
  const CancelItem(this.card);

  final CancelBookingCard card;

  @override
  bool get acts => true;

  /// 能按：不在这里记，见 [ViewItem.toJson]。
  @override
  Map<String, Object?>? toJson() => null;
}

// ---------------------------------------------------------------------------
// 排布组件与标签
// ---------------------------------------------------------------------------

/// 排布组件，由模型选。
enum ViewLayout {
  /// 几条放在一张卡里，彼此不分先后（如一张申请配上相关的通知）。
  group,

  /// 一条一行，按给的顺序。
  list,

  /// 按时刻排在一条线上：一天的课和预约。
  timeline,

  /// 几条并排比较（几门成绩、余额与电量）。
  compare,
}

/// 回答里的一个组件标签，编号原样保留，查不到的在排版时丢掉。
class ViewTag {
  const ViewTag({required this.layout, required this.title, required this.refs, this.figure = false});

  final ViewLayout layout;
  final String? title;
  final List<String> refs;

  /// `<figure>`：只放看过的图，别的编号丢掉。
  final bool figure;
}

/// 回答里的一个入口标签：按编号（[refs]）给数据对应的页面，或按 [to] 给 App 里的
/// 一页（timetable、card、pay_code，或服务页的一项功能的标识）。
class OpenTag {
  const OpenTag({this.refs = const [], this.to, this.week});

  final List<String> refs;
  final String? to;

  /// [to] 为 timetable 时的第几周。
  final int? week;
}

/// 回答拆开的一段：一段 Markdown 文字，或一个标签。
sealed class AnswerSegment {
  const AnswerSegment();
}

class TextSegment extends AnswerSegment {
  const TextSegment(this.text);

  final String text;
}

class TagSegment extends AnswerSegment {
  const TagSegment(this.tag);

  final ViewTag tag;
}

class OpenSegment extends AnswerSegment {
  const OpenSegment(this.tag);

  final OpenTag tag;
}

final _names = {for (final l in ViewLayout.values) l.name: l};

/// 认得的标签名：四种排布、图、入口，以及入口的旧写法 `app_open`（以前是一个工具，模型
/// 有时照着写成文字）。
final _known = {..._names.keys, 'figure', 'open', 'app_open'};

/// 一整行是一个自闭合标签：`<名字 属性…/>`，前后可以有空白。
final _tagLine = RegExp(r'^\s*<([a-z][a-z_]*)((?:\s+[a-z_]+\s*=\s*"[^"]*")*)\s*/?>\s*$');
final _attribute = RegExp(r'([a-z_]+)\s*=\s*"([^"]*)"');

/// 一整行像是一个标签（尖括号里以字母开头，可能写坏了）：认不出的整行不显示，免得把
/// 尖括号与属性露给用户。
final _anyTagLine = RegExp(r'^\s*</?[a-z][a-z_]*(?:\s[^<>]*)?/?>\s*$');

/// 思考与调工具前的话里夹着的组件标签（如「用 `<open refs="sp_1"/>` 交给用户」）：这些
/// 话原样显示在过程行里，标签只对模型有意义，去掉。只认组件名，「`<5` 人」这类不动；
/// 还在流式输出、没写完的那个尾巴也去掉。
String hideComponentTags(String text) {
  final names = _known.join('|');
  var out = text
      .replaceAll(RegExp('</?(?:$names)(?:\\s+[a-z_]+\\s*=\\s*"[^"]*")*\\s*/?>'), '')
      .replaceFirst(RegExp('</?(?:$names)\\s[^<>]*\$'), '');
  // 名字还没写全的尾巴（「`<ope`」）：是某个组件名的开头才去掉，「`a<b`」不动。
  if (RegExp(r'</?([a-z_]*)$').firstMatch(out) case final m?) {
    if (_known.any((n) => n.startsWith(m[1]!))) out = out.substring(0, m.start);
  }
  return out.replaceAll(RegExp(r'[ \t]{2,}'), ' ').replaceAllMapped(RegExp(r' ([,.;:，。；：])'), (m) => m[1]!);
}

/// 旧写法的入口：`<app_open>{"target": …}</app_open>`，可能跨几行。
final _jsonOpen = RegExp(r'<app_open>\s*(\{[\s\S]*?\})\s*</app_open>');

List<String> _refList(String? text) =>
    (text ?? '').split(RegExp(r'[\s,，、]+')).where((r) => r.isNotEmpty).toList();

/// 读一行标签。名字不认得、写法对不上的为空：那一行由 [splitAnswer] 丢掉。
AnswerSegment? _segment(String name, Map<String, String> attributes) {
  if (_names[name] case final ViewLayout layout) {
    final title = attributes['title']?.trim();
    return TagSegment(ViewTag(
      layout: layout,
      title: title == null || title.isEmpty ? null : title,
      refs: _refList(attributes['refs']),
    ));
  }
  // 图：照分组排，只收看过的图（[FigureItem]），见 [layoutAnswer]。
  if (name == 'figure') {
    final title = attributes['title']?.trim();
    final refs = _refList(attributes['refs'] ?? attributes['ref']);
    if (refs.isEmpty) return null;
    return TagSegment(ViewTag(layout: ViewLayout.group, title: title == null || title.isEmpty ? null : title, refs: refs, figure: true));
  }
  if (name == 'open') {
    final to = attributes['to']?.trim();
    final refs = _refList(attributes['refs'] ?? attributes['ref']);
    if (refs.isEmpty && (to == null || to.isEmpty)) return null;
    return OpenSegment(OpenTag(refs: refs, to: to == null || to.isEmpty ? null : to, week: int.tryParse(attributes['week'] ?? '')));
  }
  if (name == 'app_open') return _legacyOpen(attributes);
  return null;
}

/// 旧的 app_open 参数换成入口标签。网页（web）没有编号，不给。
OpenSegment? _legacyOpen(Map<String, Object?> args) {
  final target = args['target']?.toString();
  final ref = args['ref']?.toString();
  return switch (target) {
    'timetable' => OpenSegment(OpenTag(to: 'timetable', week: int.tryParse('${args['week']}'))),
    'card' || 'pay_code' => OpenSegment(OpenTag(to: target)),
    'feature' when args['feature'] != null => OpenSegment(OpenTag(to: args['feature'].toString())),
    'notice' || 'page' || 'matter' || 'space' when ref != null && ref.isNotEmpty => OpenSegment(OpenTag(refs: [ref])),
    _ => null,
  };
}

/// 把跨行的 JSON 旧写法换成一行入口标签，认不出的整段去掉。[streaming] 时末尾还没
/// 合上的那段先不给。
String _normalizeOpen(String text, {required bool streaming}) {
  var s = text.replaceAllMapped(_jsonOpen, (m) {
    Object? args;
    try {
      args = jsonDecode(m[1]!);
    } on FormatException {
      args = null;
    }
    final open = args is Map ? _legacyOpen(args.cast<String, Object?>()) : null;
    if (open == null) return '\n';
    final tag = open.tag;
    final attrs = [
      if (tag.refs.isNotEmpty) 'refs="${tag.refs.join(' ')}"',
      if (tag.to != null) 'to="${tag.to}"',
      if (tag.week != null) 'week="${tag.week}"',
    ];
    return '\n<open ${attrs.join(' ')}/>\n';
  });
  final open = s.lastIndexOf('<app_open>');
  if (open >= 0 && !s.substring(open).contains('</app_open>')) {
    // 没合上：流式时还在写，先不给；写完了也没合上，就是写坏了，同样不给。
    s = s.substring(0, open);
  }
  return s;
}

/// 这一行像是标签的开头（`<`，后面跟着的字母是某个认得的名字的开头，或者名字已完整、
/// 属性还没写完），而且还没写完：流式时先不显示，等 `/>` 到了再说。
bool _pendingTag(String line) {
  final m = RegExp(r'^\s*<([a-z_]*)(.*)$').firstMatch(line);
  if (m == null) return false;
  final name = m[1]!;
  final rest = m[2]!;
  if (rest.isEmpty) return _known.any((n) => n.startsWith(name));
  if (!_known.contains(name)) return false;
  return !rest.contains('>');
}

/// 把回答拆成文字段与标签段。一整行是标签才算标签；不认得、写坏了的标签整行丢掉。
///
/// [streaming] 为真时，最后一行若还是半截标签就先不给，免得露出半截尖括号；认出不是
/// 标签（名字对不上，或换了行还没合上）就照文字放出来。
List<AnswerSegment> splitAnswer(String text, {bool streaming = false}) {
  final lines = _normalizeOpen(text, streaming: streaming).split('\n');
  if (streaming && lines.isNotEmpty && _pendingTag(lines.last)) lines.removeLast();
  final out = <AnswerSegment>[];
  final buffer = <String>[];
  void flush() {
    if (buffer.isEmpty) return;
    final chunk = buffer.join('\n');
    buffer.clear();
    if (chunk.trim().isNotEmpty) out.add(TextSegment(chunk));
  }

  for (final line in lines) {
    if (_tagLine.firstMatch(line) case final m?) {
      flush();
      final attributes = {for (final a in _attribute.allMatches(m[2] ?? '')) a[1]!: a[2]!};
      if (_segment(m[1]!, attributes) case final AnswerSegment segment) out.add(segment);
      continue;
    }
    if (_anyTagLine.hasMatch(line)) {
      flush();
      continue;
    }
    buffer.add(line);
  }
  flush();
  return out;
}

/// 把 [add] 并进 [base]：同一编号后来的覆盖先前的，但带操作的不被不带操作的盖掉
/// （刚约下的预约随后又被 day_overview 列出来，编号相同，卡上的撤销不能因此没了）。
Map<String, ViewItem> mergeItems(Map<String, ViewItem> base, Map<String, ViewItem> add) {
  final out = {...base};
  for (final MapEntry(:key, value: item) in add.entries) {
    if ((out[key]?.acts ?? false) && !item.acts) continue;
    out[key] = item;
  }
  return out;
}

/// 工具结果里 `view` 的一行：给模型的默认写法。
String viewLine(ViewLayout layout, List<String> refs, {String? title}) =>
    '<${layout.name}${title == null ? '' : ' title="$title"'} refs="${refs.join(' ')}"/>';

/// 标签标题里的日子，如「12月1日 周二」。
String dayTitle(DateTime d) => '${d.month}月${d.day}日 ${const ['周一', '周二', '周三', '周四', '周五', '周六', '周日'][d.weekday - 1]}';


// ---------------------------------------------------------------------------
// 排版
// ---------------------------------------------------------------------------

/// 排好的一段：一段文字，或一个组件和它引用到的数据。
sealed class AnswerPart {
  const AnswerPart();
}

class TextPart extends AnswerPart {
  const TextPart(this.text);

  final String text;
}

/// 一组入口，排成一块分组，一行一个。
class LinksPart extends AnswerPart {
  const LinksPart(this.links);

  final List<AppLink> links;
}

class ComponentPart extends AnswerPart {
  const ComponentPart({required this.layout, required this.title, required this.items});

  final ViewLayout layout;
  final String? title;
  final List<ViewItem> items;
}

/// 一次回答怎么排。
class AnswerLayout {
  const AnswerLayout({required this.parts, required this.trailing, this.sources = const []});

  /// 一个能认出的组件都没有：下方仍放结果卡（回退到组件之前的做法）。入口不算组件。
  bool get fallback => !parts.any((p) => p is ComponentPart);

  final List<AnswerPart> parts;

  /// 带操作、模型没摆进任何组件的数据，接在最后。
  final List<ViewItem> trailing;

  /// 写在 `<open>` 里的网页与通知的编号：它们不排成入口，列进来源（见
  /// [Citations.of] 的 also），免得同一页在入口与来源里各出现一次。
  final List<String> sources;
}

/// 同一个可按的东西（同一份申请、同一条预约）在几次工具结果里各有一条：认它们是同
/// 一件。
Object _identity(ViewItem item) => switch (item) {
      BookedItem(:final booking) => booking,
      FillingItem(:final card) => card.filling,
      CancelItem(:final card) => card.cancellation,
      PendingBookingItem(:final card) => card.booking,
      DeclarationItem(:final card) => card.declaration,
      PendingActionItem(:final card) => card.action,
      RepairFillItem(:final card) => card.filling,
      TaskItem(:final card) => card.handle,
      ActionResultItem(:final card) => card.result,
      ConfirmItem(:final card) => card.confirm,
      MailDraftItem(:final card) => card.draft,
      _ => item,
    };

/// 一条数据对应的页面，`<open>` 用。没有页面的（课、成绩）为空。
AppLink? pageOf(ViewItem item) => switch (item) {
      NoticeItem(:final notice) => NoticeLink(notice),
      PageItem(:final page) => WebLink(page.url, page.title),
      FigureItem(:final image) when (image.page ?? image.url).scheme.startsWith('http') =>
        WebLink(image.page ?? image.url, image.source ?? image.label),
      MatterItem(:final matter) => MatterLink(matter),
      SpaceItem(:final page) => page,
      _ => null,
    };

/// `<open to=…>` 的 App 页面。[features] 是服务页登记的功能标识，认不出的为空。
AppLink? appPage(OpenTag tag, Set<String> features) => switch (tag.to) {
      'timetable' => TimetableLink(tag.week != null && tag.week! >= 1 && tag.week! <= 30 ? tag.week : null),
      'card' => const CardLink(),
      'pay_code' => const PayCodeLink(),
      final String id when features.contains(id) => FeatureLink(id),
      _ => null,
    };

/// 两个入口是不是同一处：同一条通知、同一个网址、同一个事项算一个。
Object _linkKey(AppLink link) => switch (link) {
      NoticeLink(:final notice) => 'notice:${notice.id}',
      WebLink(:final url) => 'web:${CampusSession.key(url)}',
      MatterLink(:final matter) => 'matter:${matter.runtimeType}:${matter.id}',
      RoomLink(:final room, :final date) => 'room:${room.id}:$date',
      CommunityLink(:final resourceId) => 'community:$resourceId',
      FeatureLink(:final feature) => 'feature:$feature',
      TimetableLink(:final week) => 'timetable:$week',
      CardLink() => 'card',
      PayCodeLink() => 'pay_code',
    };

/// 按标签排一次回答。[lookup] 按编号找数据：先找这次回答里的，再找对话里更早的；
/// 找不到的编号丢掉，一个都找不到的标签整个丢掉。[own] 是这次回答里给了编号的数据，
/// 按出现的先后，带操作而没被摆进去的接在最后。同一份申请填了几次只认最后那张。
/// [features] 见 [appPage]。
AnswerLayout layoutAnswer(
  String text, {
  required ViewItem? Function(String id) lookup,
  required List<ViewItem> own,
  Set<String> features = const {},
  bool streaming = false,
}) {
  final latest = <Object, ViewItem>{for (final item in own) _identity(item): item};
  ViewItem current(ViewItem item) => latest[_identity(item)] ?? item;
  final parts = <AnswerPart>[];
  final placed = <Object>{};
  final opened = <Object>{};
  final sources = <String>[];
  for (final segment in splitAnswer(text, streaming: streaming)) {
    switch (segment) {
      case TextSegment(:final text):
        parts.add(TextPart(text));
      case OpenSegment(:final tag):
        final links = <AppLink>[
          if (appPage(tag, features) case final AppLink link) link,
        ];
        for (final id in tag.refs) {
          final item = lookup(id);
          if (item is NoticeItem || item is PageItem || item is MailItem) {
            // 网页与通知是来源：列进来源，不排成入口。
            sources.add(id);
          } else if (item != null && pageOf(item) != null) {
            links.add(pageOf(item)!);
          }
        }
        links.retainWhere((l) => opened.add(_linkKey(l)));
        // 紧挨着的几个入口标签并成一块。
        if (links.isEmpty) continue;
        if (parts.lastOrNull case LinksPart(links: final before)) {
          parts[parts.length - 1] = LinksPart([...before, ...links]);
        } else {
          parts.add(LinksPart(links));
        }
      case TagSegment(:final tag):
        final items = <ViewItem>[];
        for (final id in tag.refs) {
          final found = lookup(id);
          if (found == null) continue;
          if (tag.figure && found is! FigureItem) continue;
          final item = current(found);
          if (!placed.add(_identity(item))) continue;
          items.add(item);
        }
        if (items.isNotEmpty) parts.add(ComponentPart(layout: tag.layout, title: tag.title, items: items));
    }
  }
  final trailing = <ViewItem>[
    for (final item in latest.values)
      if (item.acts && !placed.contains(_identity(item))) item,
  ];
  return AnswerLayout(parts: parts, trailing: trailing, sources: sources);
}
