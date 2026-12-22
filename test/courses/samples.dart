import 'package:rucgo/systems/graduate/timetable.dart';

/// 四门课，数据库系统分讲授与上机两个班。
Timetable sampleTimetable() {
  const courses = [
    ('C01', '传播学概论', '传播学概论01班', '刘敏'),
    ('S01', '社会调查方法', '社会调查方法01班', '赵清'),
    ('D01', '数据库系统', '数据库系统01班', '张孝'),
    ('D02', '数据库系统', '数据库系统上机01班', '张孝,陈默[辅讲]'),
    ('E01', '大学英语', '大学英语01班', '林悦'),
  ];
  Meeting on(String code, int weekday, int from, int to, String room) => Meeting(
        classCode: code,
        weekday: weekday,
        fromPeriod: from,
        toPeriod: to,
        room: room,
        roomCode: room,
        weeksLabel: '1-18',
        weeks: '1' * 18,
        planCode: 'p',
      );
  return Timetable(
    term: const Term(code: '2026-2027-1', name: '2026-2027学年秋季学期'),
    courses: [
      for (final (code, name, className, teacher) in courses)
        CourseTask(
          classCode: code,
          courseCode: code,
          courseName: name,
          className: className,
          teachers: teacher,
          department: '',
          campus: '',
          mode: '',
          placement: '',
          firstDay: null,
          remark: '',
        ),
    ],
    meetings: [
      on('C01', 2, 7, 8, '明德新闻楼 0302'),
      on('S01', 4, 3, 4, '公教二楼 2208'),
      on('D01', 1, 1, 2, '信息楼 104'),
      on('D02', 3, 9, 10, '信息楼 201'),
      on('E01', 5, 5, 6, '公教一楼 1306'),
    ],
    periodPlans: {
      'p': [
        for (var i = 1; i <= 12; i++)
          Period(index: i, name: '第$i节', from: Duration(hours: 7 + i), to: Duration(hours: 7 + i, minutes: 45)),
      ],
    },
    firstMonday: DateTime(2026, 9, 7),
  );
}
