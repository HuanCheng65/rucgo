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
library;

import '../systems/hall/hall.dart';
import '../systems/portal/notice.dart';
import 'actions.dart';
import 'campus/session.dart';
import 'results.dart';

// ---------------------------------------------------------------------------
// 数据组件
// ---------------------------------------------------------------------------

/// 一条能被标签引用的数据。
sealed class ViewItem {
  const ViewItem();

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
}

/// 一场考试。时间是学校系统拼好的一句话，原样显示。
class ExamItem extends ViewItem {
  const ExamItem({required this.course, required this.time, this.place, this.seat});

  final String course;
  final String time;
  final String? place;
  final String? seat;
}

/// 已有的一条预约（研讨间这类空间的一条，或成长空间的一单）。成长空间的记录不带
/// 日期与起止，那时 [date] 等为空，只有服务端拼好的 [periodText]。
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
}

/// 助手刚约下的一段，能撤销。
class BookedItem extends ViewItem {
  const BookedItem(this.booking);

  final SpaceBooking booking;

  @override
  bool get acts => true;

  @override
  DateTime get start => booking.slot.date.add(booking.slot.from);
}

/// 一处能约的空间与它这一天的空闲时段。
class SpaceItem extends ViewItem {
  const SpaceItem({
    required this.place,
    required this.date,
    required this.free,
    this.people,
    this.address = '',
    this.swap,
    this.swapFrom,
  });

  final String place;
  final DateTime date;
  final List<(Duration, Duration)> free;

  /// 容纳人数的写法，如「1-6 人」。成长空间不按人数约时为空。
  final String? people;
  final String address;

  /// 刚约下的那段（[swapFrom]）可以换到这里：同一时段空着、人数合得上、有同样的用途、
  /// 不用另填。
  final SwapTarget? swap;
  final SpaceBooking? swapFrom;
}

/// 一门课这学期的成绩。
class GradeItem extends ViewItem {
  const GradeItem({required this.term, required this.row});

  final String term;
  final GradeRow row;
}

/// 校园卡余额，单位分。
class BalanceItem extends ViewItem {
  const BalanceItem(this.cents);

  final int cents;
}

/// 宿舍电量。
class PowerItem extends ViewItem {
  const PowerItem({required this.dorm, required this.kwh});

  final String dorm;
  final double kwh;
}

class NoticeItem extends ViewItem {
  const NoticeItem(this.notice);

  final Notice notice;
}

/// 学校网站上的一页（全站搜索的一条结果），点了在内置浏览器里打开。
class PageItem extends ViewItem {
  const PageItem(this.page);

  final CampusPage page;
}

/// 办事大厅的一个事项。
class MatterItem extends ViewItem {
  const MatterItem(this.matter);

  final HallMatter matter;
}

/// 自己提交过的一条申请与它的进度。
class ApplicationItem extends ViewItem {
  const ApplicationItem(this.application);

  final HallApplication application;
}

/// 一份代填的申请，卡上能补栏、能提交。
class FillingItem extends ViewItem {
  const FillingItem(this.card);

  final HallFillCard card;

  @override
  bool get acts => true;
}

/// 等用户按「取消预约」的一条预约。
class CancelItem extends ViewItem {
  const CancelItem(this.card);

  final CancelBookingCard card;

  @override
  bool get acts => true;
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
  const ViewTag({required this.layout, required this.title, required this.refs});

  final ViewLayout layout;
  final String? title;
  final List<String> refs;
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

final _names = {for (final l in ViewLayout.values) l.name: l};

/// 一整行是一个标签：`<名字 属性…/>`，前后可以有空白。
final _tagLine = RegExp(r'^\s*<([a-z]+)((?:\s+[a-z]+="[^"]*")*)\s*/>\s*$');
final _attribute = RegExp(r'([a-z]+)="([^"]*)"');

/// 读一行标签。不是标签、名字不认得的为空：那一行照普通文字处理不了（会露出尖括号），
/// 所以由 [splitAnswer] 丢掉。
ViewTag? _tag(RegExpMatch m) {
  final layout = _names[m[1]];
  if (layout == null) return null;
  final attributes = {for (final a in _attribute.allMatches(m[2] ?? '')) a[1]!: a[2]!};
  final title = attributes['title']?.trim();
  return ViewTag(
    layout: layout,
    title: title == null || title.isEmpty ? null : title,
    refs: (attributes['refs'] ?? '').split(RegExp(r'[\s,，]+')).where((r) => r.isNotEmpty).toList(),
  );
}

/// 这一行像是标签的开头（`<`，后面跟着的字母是某个组件名的开头，或者名字已完整、
/// 属性还没写完），而且还没写完：流式时先不显示，等 `/>` 到了再说。
bool _pendingTag(String line) {
  final m = RegExp(r'^\s*<([a-z]*)(.*)$').firstMatch(line);
  if (m == null) return false;
  final name = m[1]!;
  final rest = m[2]!;
  if (rest.isEmpty) return _names.keys.any((n) => n.startsWith(name));
  if (!_names.containsKey(name)) return false;
  return !rest.contains('>');
}

/// 把回答拆成文字段与标签段。一整行是标签才算标签；不认得的标签整行丢掉。
///
/// [streaming] 为真时，最后一行若还是半截标签就先不给，免得露出半截尖括号；认出不是
/// 标签（名字对不上，或换了行还没合上）就照文字放出来。
List<AnswerSegment> splitAnswer(String text, {bool streaming = false}) {
  final lines = text.split('\n');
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
    final m = _tagLine.firstMatch(line);
    if (m == null) {
      buffer.add(line);
      continue;
    }
    flush();
    if (_tag(m) case final ViewTag tag) out.add(TagSegment(tag));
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

class ComponentPart extends AnswerPart {
  const ComponentPart({required this.layout, required this.title, required this.items});

  final ViewLayout layout;
  final String? title;
  final List<ViewItem> items;
}

/// 一次回答怎么排。
class AnswerLayout {
  const AnswerLayout({required this.parts, required this.trailing});

  /// 一个能认出的组件都没有：整段照原样作文字，下方仍放结果卡（回退到组件之前的做法）。
  bool get fallback => !parts.any((p) => p is ComponentPart);

  final List<AnswerPart> parts;

  /// 带操作、模型没摆进任何组件的数据，接在最后。
  final List<ViewItem> trailing;
}

/// 同一个可按的东西（同一份申请、同一条预约）在几次工具结果里各有一条：认它们是同
/// 一件。
Object _identity(ViewItem item) => switch (item) {
      BookedItem(:final booking) => booking,
      FillingItem(:final card) => card.filling,
      CancelItem(:final card) => card.cancellation,
      _ => item,
    };

/// 按标签排一次回答。[lookup] 按编号找数据：先找这次回答里的，再找对话里更早的；
/// 找不到的编号丢掉，一个都找不到的标签整个丢掉。[own] 是这次回答里给了编号的数据，
/// 按出现的先后，带操作而没被摆进去的接在最后。同一份申请填了几次只认最后那张。
AnswerLayout layoutAnswer(
  String text, {
  required ViewItem? Function(String id) lookup,
  required List<ViewItem> own,
  bool streaming = false,
}) {
  final latest = <Object, ViewItem>{for (final item in own) _identity(item): item};
  ViewItem current(ViewItem item) => latest[_identity(item)] ?? item;
  final parts = <AnswerPart>[];
  final placed = <Object>{};
  for (final segment in splitAnswer(text, streaming: streaming)) {
    switch (segment) {
      case TextSegment(:final text):
        parts.add(TextPart(text));
      case TagSegment(:final tag):
        final items = <ViewItem>[];
        for (final id in tag.refs) {
          final found = lookup(id);
          if (found == null) continue;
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
  return AnswerLayout(parts: parts, trailing: trailing);
}
