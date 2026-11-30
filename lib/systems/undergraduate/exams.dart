import '../json.dart';

/// 本科教务「考试日程查询」（资源码 XSMH0604）的数据。研究生账号也能查，但研究生
/// 的考试不在这里排，所以多半是空的。
///
/// **字段含义来自网页：**表头文案文件 `XSMH0604.json`（「考场名称」「考试课程」
/// 「考试时间」「座位号」）与页面模板。2026-11-28 两个身份本学期都没有考试，真实的
/// 有考试的回包还没见过；考试时间是服务端拼好的展示文字，网页原样显示，这里也原样
/// 显示。考试提醒要开考时刻，按猜的几种格式从这段文字里读，见 `examStart`。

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

  /// 考试课程（`kcmc_name`）。
  final String course;

  /// 考试时间，服务端拼好的文字（`newformatkssj`），原样显示。
  final String time;

  /// 场次，如「第一周上午」（表的行）。
  final String session;

  /// 星期几，1 是星期一（表的列）。
  final int weekday;

  /// 考场（`kc_name`）。还没分配考场时可能没有。
  final String? room;

  /// 座位号（`zwh`）。网页也是有才显示。
  final String? seat;

  /// 课堂名称（`ktmc`），如「数据结构01班」。
  final String? className;

  /// 与别的考试时间冲突（`sfct` 为 1），网页标红。
  final bool conflict;
}

/// 一场考试在哪天、几点到几点（相对那天零点）。
typedef ExamSlot = ({DateTime day, Duration from, Duration to});

/// 「2027-01-05 08:00-10:00」。服务端拼好的展示文字，只认这一种写法。
final _examTime = RegExp(r'^(\d{4})-(\d{2})-(\d{2})\s+(\d{1,2}):(\d{2})\s*[-–~]\s*(\d{1,2}):(\d{2})$');

/// 从 [Exam.time] 读出日子与起止。别的写法、日期或时刻不成立的读不懂，是 null：
/// 那是展示文字，学校改了写法也照样能显示，用到时刻的地方各自决定读不懂怎么办。
ExamSlot? examSlot(String time) {
  final m = _examTime.firstMatch(time.trim());
  if (m == null) return null;
  int n(int i) => int.parse(m[i]!);
  final day = DateTime(n(1), n(2), n(3));
  final from = Duration(hours: n(4), minutes: n(5));
  final to = Duration(hours: n(6), minutes: n(7));
  if (day.month != n(2) || day.day != n(3) || to <= from || n(4) > 23 || n(6) > 23) return null;
  return (day: day, from: from, to: to);
}

/// `findXsksapNew` 回的「场次 × 星期」表，摊成一串考试。
///
/// 表本身就是时间顺序：行是「第一周上午、第一周下午、第二周上午……」，列是星期一
/// 到星期日。按行、再按列读下来，就是先后顺序，不用解析考试时间的文字。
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
          course: _text(item, 'kcmc_name'),
          time: _text(item, 'newformatkssj'),
          session: session,
          weekday: weekday,
          room: _optional(item, 'kc_name'),
          seat: _optional(item, 'zwh'),
          className: _optional(item, 'ktmc'),
          conflict: '${item['sfct']}' == '1',
        ));
      }
    }
  }
  return exams;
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
