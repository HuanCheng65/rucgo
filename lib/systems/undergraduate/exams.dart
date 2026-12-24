import '../json.dart';

/// 本科教务「考试日程查询」（资源码 XSMH0604）的数据。研究生账号也能查，但研究生
/// 的考试不在这里排，所以多半是空的。
///
/// **字段含义来自网页的文案文件 `XSMH0604.json`：**`lb_kcmc` 是「考场名称」，`lb_kskc` 是
/// 「考试课程」。所以格子里 `kcmc_name` 是考场，`kc_name` 才是课程，别按拼音猜反。
///
/// 考试时间只有开考时刻，如「2026-12-28 14:00」（2026-12-24 对照同学的真实页面）。考多久由
/// 任课老师定，学校不给，见 [ExamSlot]。

/// 一次考试安排的批次，如「2026-2027 学年秋季学期 期末考试」。
class ExamBatch {
  const ExamBatch({
    required this.id,
    required this.term,
    required this.name,
    required this.note,
  });

  /// 查这一批的考试时要带上（`kwgl001id`）。
  final String id;

  /// 学期代码，如「2026-2027-1」。
  final String term;

  /// 「期末考试」。
  final String name;

  /// 教务处写在这一批上的说明（冲突课程何时补考、几点开考），没有时为 null。
  final String? note;
}

/// `findKwglPkcsszlb` 回的全部批次里，属于 [term] 的那几个。
List<ExamBatch> parseExamBatches(Map<String, dynamic> body, String term) {
  _check(body, '考试批次');
  final items = (body['data'] as Map?)?['items'];
  if (items is! List) {
    throw FormatException('考试批次没有 data.items：${describeJsonShape(body)}');
  }
  return [
    for (final row in items.cast<Map<String, dynamic>>())
      if (row['jczy013id'] == term)
        ExamBatch(
          id: _text(row, 'id'),
          term: term,
          name: _text(row, 'ksmc_name'),
          note: switch (row['bz']) {
            final String note when note.trim().isNotEmpty => note.trim(),
            _ => null,
          },
        ),
  ];
}

/// 一场考试。
class Exam {
  const Exam({
    required this.course,
    required this.time,
    required this.session,
    required this.weekday,
    required this.room,
    required this.seat,
    required this.className,
    required this.conflict,
  });

  /// 考试课程（`kc_name`）。
  final String course;

  /// 考试时间，服务端拼好的文字（`newformatkssj`）。要用时刻的地方读 [slot]。
  final String time;

  /// 场次，如「第一周上午」（表的行）。
  final String session;

  /// 星期几，1 是星期一（表的列）。
  final int weekday;

  /// 考场（`kcmc_name`）。还没分配考场时可能没有。
  final String? room;

  /// 座位号（`zwh`）。网页也是有才显示。
  final String? seat;

  /// 课堂名称（`ktmc`），如「数据结构01班」。
  final String? className;

  /// 与别的考试时间冲突（`sfct` 为 1），网页标红。
  final bool conflict;

  /// 从 [time] 读出的时段。读不出，或者日期与学校排的星期对不上，是 null：这时只把原文
  /// 显示出来，不拿来排提醒、写日程。
  ExamSlot? get slot => switch (examSlot(time)) {
        final slot? when slot.day.weekday == weekday => slot,
        _ => null,
      };
}

/// 一场考试占着哪天的几点到几点（相对那天零点）。
///
/// 学校只给开考时刻时 [endKnown] 为 false，[to] 按半天算：上午的到 12:00，下午的到 18:00，
/// 晚上的到零点。它只用来占住时间、决定什么时候算过去，**不能当成结束时间写给用户看**。
typedef ExamSlot = ({DateTime day, Duration from, Duration to, bool endKnown});

/// 年、月、日，分隔符是「-」「/」「.」或「年」「月」（「日」可有可无）。
final _date = RegExp(r'(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})');

/// 时:分，冒号可以是全角的。
final _clock = RegExp(r'(\d{1,2})\s*[:：]\s*(\d{2})');

/// 从 [Exam.time] 读出时段：日期，其后第一个时刻是开考，再有一个是结束。读不出、日期或开考
/// 时刻不成立是 null。真实的写法是「2026-12-28 14:00」，别的写法也尽量认。
ExamSlot? examSlot(String time) {
  final date = _date.firstMatch(time);
  if (date == null) return null;
  final [year, month, dayOfMonth] = [for (var i = 1; i <= 3; i++) int.parse(date[i]!)];
  final day = DateTime(year, month, dayOfMonth);
  // DateTime 会把 2 月 30 日悄悄进位成 3 月 2 日，进了位就是日期本身不成立。
  if (day.month != month || day.day != dayOfMonth) return null;

  final clocks = _clock.allMatches(time.substring(date.end)).toList();
  Duration? clock(int i) {
    if (i >= clocks.length) return null;
    final (hour, minute) = (int.parse(clocks[i][1]!), int.parse(clocks[i][2]!));
    return hour > 23 || minute > 59 ? null : Duration(hours: hour, minutes: minute);
  }

  final from = clock(0);
  if (from == null) return null;
  final to = clock(1);
  if (to != null && to > from) return (day: day, from: from, to: to, endKnown: true);
  final halfDay = Duration(hours: from.inHours < 12 ? 12 : from.inHours < 18 ? 18 : 24);
  return (day: day, from: from, to: halfDay, endKnown: false);
}

/// `findXsksapNew` 回的「场次 × 星期」表，摊成一串考试。
///
/// 表是一行一个场次（第一周上午、第一周下午……）、一列一天，一行读完才到下一行，所以周三
/// 上午会读在周一下午前面。这里按开考时刻从早到晚排，时间读不出的排在最后、保持原来的先后。
///
/// 空格子是空字符串，有考试的格子是数组（网页模板逐条遍历它）。别的形状没见过，
/// 抛出。
List<Exam> parseExams(Map<String, dynamic> body) {
  _check(body, '考试安排');
  final rows = body['data'];
  if (rows is! List) {
    throw FormatException('考试安排的 data 不是数组：${describeJsonShape(body)}');
  }
  final exams = <Exam>[];
  for (final row in rows.cast<Map<String, dynamic>>()) {
    final session = _text(row, 'sjjdname');
    for (var weekday = 1; weekday <= 7; weekday++) {
      final cell = row['xq$weekday'];
      if (cell == '' || cell == null) continue;
      if (cell is! List) {
        throw FormatException('$session 星期$weekday 的格子是 ${cell.runtimeType}，'
            '预期空字符串或数组');
      }
      for (final item in cell.cast<Map<String, dynamic>>()) {
        exams.add(Exam(
          course: _text(item, 'kc_name'),
          time: _text(item, 'newformatkssj'),
          session: session,
          weekday: weekday,
          room: _optional(item, 'kcmc_name'),
          seat: _optional(item, 'zwh'),
          className: _optional(item, 'ktmc'),
          conflict: '${item['sfct']}' == '1',
        ));
      }
    }
  }
  DateTime? start(Exam e) => switch (e.slot) { final slot? => slot.day.add(slot.from), null => null };
  final timed = [for (final (i, e) in exams.indexed) if (start(e) case final at?) (at, i, e)]
    ..sort((a, b) => a.$1 == b.$1 ? a.$2.compareTo(b.$2) : a.$1.compareTo(b.$1));
  return [for (final (_, _, e) in timed) e, for (final e in exams) if (e.slot == null) e];
}

void _check(Map<String, dynamic> body, String what) {
  if (body['errorCode'] != 'success') {
    throw FormatException('$what返回「${body['errorMessage'] ?? body['errorCode']}」');
  }
}

String _text(Map<String, dynamic> row, String key) => switch (row[key]) {
      final String value when value.trim().isNotEmpty => value.trim(),
      final value => throw FormatException('$key 是「$value」，不是非空文字'),
    };

/// 网页里「有才显示」的那几项：没有就是 null。
String? _optional(Map<String, dynamic> row, String key) => switch (row[key]) {
      null => null,
      final String value => value.trim().isEmpty ? null : value.trim(),
      final value => '$value',
    };
