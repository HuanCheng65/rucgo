import '../cache.dart';
import 'course_tints.dart';
import 'timetable.dart';

/// 一个学期的课表，连同每门课分到的颜色。
///
/// 两者一起交出去，是因为分色要读写磁盘，而 [Timetable] 是一个纯粹由 JSON 装配出来
/// 的模型，不该碰存储。
class TermTimetable {
  const TermTimetable(this.timetable, this.tints);

  final Timetable timetable;
  final CourseTints tints;
}

/// 课表从哪里来：研究生系统，或本科教务。课表页只认这个接口，按当前身份的培养
/// 层次挑一个。
///
/// 两边的取法、字段都不一样，但交出来的是同一种 [Timetable]，画法一样。
abstract interface class TimetableSource {
  /// 可选的学期，新的在前。
  Future<List<Term>> terms();

  /// 上次取回来的学期清单。没存过返回 null。
  Future<Cached<List<Term>>?> cachedTerms();

  /// 打开课表时先显示哪个学期。
  Term defaultTerm(List<Term> terms);

  /// 某个学期的整份课表，连同配色。
  Future<TermTimetable> timetable(Term term);

  /// 上次取回来的那个学期的课表。没存过返回 null。
  Future<Cached<TermTimetable>?> cachedTimetable(Term term);
}

/// 研究生的本学期。研究生系统不标哪个是本学期，清单（新的在前）里的第一个可能是提前
/// 开放的下学期：按 [today] 取开学日（[start]，取课表的第一周星期一）已到的、开学最晚
/// 的那个。清单新的在前，所以就是第一个开学日已到的。最多看前 [lookahead] 个；都拿
/// 不到开学日（课表还没排）时才退回清单第一个。
Future<Term?> graduateCurrentTerm(
  List<Term> terms,
  DateTime today,
  Future<DateTime?> Function(Term) start, {
  int lookahead = 3,
}) async {
  final day = DateTime(today.year, today.month, today.day);
  for (final term in terms.take(lookahead)) {
    final monday = await start(term);
    if (monday != null && !monday.isAfter(day)) return term;
  }
  return terms.firstOrNull;
}
