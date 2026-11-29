/// 全校课程查询：研究生系统（kbcxapp）与本科教务（全校课程表）共用的模型。
library;

import 'graduate/timetable.dart';

/// 一周里的一个时段：星期几、第几到第几节。
typedef CourseSlot = ({int weekday, int firstPeriod, int lastPeriod});

/// 一段上课：哪些周（或哪一天）、星期几第几节、在哪。
class CourseSession {
  const CourseSession({required this.slot, required this.span, required this.room});

  /// 星期 1 是星期一，7 是星期日。研究生的社会实践、教学实习等只写周次（「1-16周」），
  /// 没有固定时段，为 null。
  final CourseSlot? slot;

  /// 上课的周（「1-3,5-8周」「1-5单周,6-8周」，本科的单双周写在后面：「1-16周 单周」）
  /// 或具体日期（「2026-09-05」，研究生的集中授课）。原样显示。
  final String span;

  /// 教室；没排教室的为空。
  final String room;
}

/// 一门开课（一个教学班）。
class CourseOffering {
  const CourseOffering({
    required this.code,
    required this.name,
    required this.className,
    required this.department,
    required this.category,
    required this.credits,
    required this.hours,
    required this.teacher,
    required this.campus,
    required this.sessions,
    required this.enrolled,
    required this.capacity,
  });

  final String code;
  final String name;

  /// 教学班名。多数与课程名相同，不同时（「专硕」「24国商必修」）才值得显示。
  final String className;
  final String department;
  final String category;
  final double credits;
  final int hours;
  final String teacher;

  /// 校区；本科的全校课程表不给，为空。
  final String campus;

  /// 没排课的为空。
  final List<CourseSession> sessions;

  /// 研究生是选课人数，本科是网页上的「修读人数」。
  final int enrolled;

  /// 课容量；本科的全校课程表不给，为 null。
  final int? capacity;
}

typedef CoursePage = ({int total, List<CourseOffering> courses});

/// 能查全校课程的一方：研究生系统或本科教务，按当前身份二选一。
abstract interface class CourseCatalog {
  /// 可查的学期，新的在前。
  Future<List<Term>> courseTerms();

  /// 进页面时默认的学期（当前学期）。
  Term defaultCourseTerm(List<Term> terms);

  /// 关键字除课程名外还匹配代码、教师、教室（研究生系统如此；本科只匹配课程名，
  /// 照各自网页）。
  bool get keywordMatchesTeacher;

  /// 一页课程，[page] 从 1 起。
  Future<CoursePage> searchCourses(Term term, String keyword, {int page = 1});
}

const coursePageSize = 20;

const _weekdays = {'一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '日': 7};

int _weekday(String char, String raw) =>
    _weekdays[char] ?? (throw FormatException('上课时间「$raw」里的星期「$char」不认识'));

/// 研究生的一段：「1-3,5-8周 星期四[1-4节]经济学部楼G023」，集中授课的
/// 「2026-09-05 星期六[1-4节]立德702」，或没有固定时段的「1-16周」。2026-11-29
/// 本学期 2280 门全部符合，其中只写周次的 16 段。
CourseSession parseGraduateSession(String raw) {
  final text = raw.trim();
  if (RegExp(r'^[\d,\-单双]+周$').hasMatch(text)) return CourseSession(slot: null, span: text, room: '');
  final m = RegExp(r'^(.+?)\s*星期(.)\[(\d+)(?:-(\d+))?节\](.*)$').firstMatch(text);
  if (m == null) throw FormatException('研究生上课时间「$raw」的格式不认识');
  final first = int.parse(m.group(3)!);
  return CourseSession(
    slot: (
      weekday: _weekday(m.group(2)!, raw),
      firstPeriod: first,
      lastPeriod: m.group(4) == null ? first : int.parse(m.group(4)!),
    ),
    span: m.group(1)!.trim(),
    room: m.group(5)!.trim(),
  );
}

/// 本科的一段：「1: 1-8周, 单双周,星期四, 1-4节, 修远313」。单双周那一项与教室
/// 都可能是空的（「3: 14-16周, ,星期四, 14节, 」）。2026-11-29 本学期 5214 段全部
/// 符合。「单双周」即每周，不显示。
CourseSession parseUndergraduateSession(String raw) {
  final m = RegExp(r'^\d+:\s*(.+?周),\s*(单双周|单周|双周)?\s*,\s*星期(.),\s*(\d+)(?:-(\d+))?节(?:,\s*(.*))?$')
      .firstMatch(raw.trim());
  if (m == null) throw FormatException('本科上课时间「$raw」的格式不认识');
  final first = int.parse(m.group(4)!);
  final parity = m.group(2);
  return CourseSession(
    slot: (
      weekday: _weekday(m.group(3)!, raw),
      firstPeriod: first,
      lastPeriod: m.group(5) == null ? first : int.parse(m.group(5)!),
    ),
    span: [m.group(1)!.trim(), if (parity == '单周' || parity == '双周') parity!].join(' '),
    room: (m.group(6) ?? '').trim(),
  );
}

/// 这一段上几周。周次是逗号分开的若干项，每项「1」或「1-8」，可带「周」「单周」
/// 「双周」；没带的跟后面最近一项走（「1-3,5-8单周」两项都是单周）。本科把单双周写在
/// 最后（「1-16周 单周」），管全部各项。具体日期（研究生集中授课）算一次。认不出的
/// 抛出，不猜。
int sessionWeeks(CourseSession s) {
  if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s.span)) return 1;
  final whole = RegExp(r'^(.+?周)(?:\s+(单周|双周))?$').firstMatch(s.span);
  if (whole == null) throw FormatException('上课周次「${s.span}」的格式不认识');
  final items = [
    for (final item in whole.group(1)!.split(','))
      RegExp(r'^(\d+)(?:-(\d+))?(单周|双周|周)?$').firstMatch(item) ??
          (throw FormatException('上课周次「${s.span}」里的「$item」不认识')),
  ];
  final weeks = <int>{};
  String? parity;
  for (final item in items.reversed) {
    final suffix = item.group(3);
    final kind = whole.group(2) ?? (suffix ?? parity);
    if (suffix != null) parity = suffix;
    final from = int.parse(item.group(1)!);
    final to = item.group(2) == null ? from : int.parse(item.group(2)!);
    for (var w = from; w <= to; w++) {
      if (kind == '单周' && w.isEven || kind == '双周' && w.isOdd) continue;
      weeks.add(w);
    }
  }
  return weeks.length;
}

/// 卡片上代表这门课的一段：有固定时段的里面，上的周数最多的那段。两边系统都把
/// 补课、调课的单周跟正课并列（「11周 星期四」排在「1-10,12-16周 星期四」前面），
/// 按原顺序取第一段会拿补课当正课。全都没有固定时段的，取第一段。
CourseSession mainSession(List<CourseSession> sessions) {
  final timed = sessions.where((s) => s.slot != null);
  if (timed.isEmpty) return sessions.first;
  return timed.reduce((a, b) => sessionWeeks(b) > sessionWeeks(a) ? b : a);
}
