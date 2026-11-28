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
