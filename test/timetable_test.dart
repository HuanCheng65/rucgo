import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';

/// 2026-09-05 从 yjs2 取下的真实返回，**只把姓名、院系与课程名换成了占位符**。
///
/// 结构一律原样：七条教学任务（其中一条免修免考、没有排课）、十七行逐节排课、
/// 一套十四节的节次方案、三十位的周次位图，连同「同一门课的教师栏次序不同」这个
/// 真实特征都保留着——那正是合并连堂时最容易踩空的地方。
Map<String, dynamic> _body() =>
    timetableBody(asJsonObject(File('test/fixtures/timetable.json').readAsStringSync()));

const _term = Term(code: '20261', name: '2026-2027学年 第一学期');

Timetable _timetable() => Timetable.fromJson(_body(), _term);

void main() {
  group('教学任务', () {
    test('按真实返回解析', () {
      final byName = {
        for (final course in _timetable().courses) course.className: course
      };

      expect(byName.keys, hasLength(7));
      expect(byName['计算机网络01']!.courseName, '计算机网络');
      expect(byName['计算机网络01']!.teachers, '教师己');
      expect(byName['计算机网络01']!.firstDay, DateTime(2026, 9, 7));
    });

    test('没有排课的任务照样列出来，只是标着没有排课', () {
      // 免修免考的语言基础是一条真实选课记录，`PKSJDD` 是空的。悄悄滤掉，学生就
      // 会以为自己没选过这门课；而它在学校那个页面上是看得见的。
      final course = _timetable()
          .courses
          .firstWhere((c) => c.className.startsWith('语言基础'));

      expect(course.scheduled, isFalse);
      expect(course.firstDay, isNull);
    });
  });

  group('排课合并', () {
    test('连堂的几节并成一块', () {
      // 服务端第 7、8、9 节各给一行，学生眼里那是一节课。
      final network = _timetable()
          .meetings
          .where((m) => m.room == '立德807' && m.weekday == 1)
          .toList();

      expect(network, hasLength(1));
      expect(network.single.fromPeriod, 7);
      expect(network.single.toPeriod, 9);
    });

    test('教师栏的次序不影响合并', () {
      // 同一门课的四行，教师栏分别是「甲,乙,丙」与「乙,甲,丙」——同一批人，次序
      // 不同。若把它算进分组的键，这一块会被拆成三块。
      final politics = _timetable()
          .meetings
          .where((m) => m.room == '教三3101')
          .toList();

      expect(politics, hasLength(1));
      expect(politics.single.fromPeriod, 1);
      expect(politics.single.toPeriod, 4);
    });

    test('隔开的两段不并成一块', () {
      // 上午第 4 节与下午第 7 节之间隔着午休。并起来就成了一块横跨中午的假课。
      final rows = [
        _row(weekday: 1, period: 3),
        _row(weekday: 1, period: 4),
        _row(weekday: 1, period: 7),
        _row(weekday: 1, period: 8),
      ];

      final merged = mergeMeetings(rows);

      expect(merged.map((m) => '${m.fromPeriod}-${m.toPeriod}'), ['3-4', '7-8']);
    });

    test('同一门课不同周次的安排分开算', () {
      // 单双周分开排课时，两段的位图不同，教室也常常不同。并在一起就说不清哪一
      // 周该去哪间。
      final merged = mergeMeetings([
        _row(weekday: 2, period: 5, weeks: '1010101010'),
        _row(weekday: 2, period: 6, weeks: '0101010101'),
      ]);

      expect(merged, hasLength(2));
    });
  });

  group('周次', () {
    test('位图决定哪一周有课，不看那句中文', () {
      final writing = _timetable()
          .meetings
          .firstWhere((m) => m.room == '立德607');

      expect(writing.weeksLabel, '1-8', reason: '「周」在解析时去掉，由界面按语言加');
      expect(writing.inWeek(1), isTrue);
      expect(writing.inWeek(8), isTrue);
      expect(writing.inWeek(9), isFalse);
      expect(writing.inWeek(0), isFalse, reason: '周次从 1 起算');
      expect(writing.inWeek(99), isFalse, reason: '越界不能当成有课');
    });

    test('整学期的周数取自位图长度', () {
      expect(_timetable().weekCount, 30);
    });

    test('ZCMC 去掉「周」，与本科的写法一致', () {
      Meeting meeting(String zcmc) => Meeting.fromJson({..._row(weekday: 1, period: 1), 'ZCMC': zcmc});
      expect(meeting('1-16周').weeksLabel, '1-16');
      expect(meeting('1-4,6-16周').weeksLabel, '1-4,6-16');
      expect(meeting('3周').weeksLabel, '3');
    });

    test('没见过的周次写法抛出，不猜', () {
      Meeting meeting(String zcmc) => Meeting.fromJson({..._row(weekday: 1, period: 1), 'ZCMC': zcmc});
      expect(() => meeting('1-16'), throwsA(isA<FormatException>()), reason: '缺了「周」');
      expect(() => meeting('1-15周(单)'), throwsA(isA<FormatException>()));
      expect(() => meeting('1-8周,10-16周'), throwsA(isA<FormatException>()));
      expect(() => meeting(''), throwsA(isA<FormatException>()));
    });
  });

  group('教学周对应的日期', () {
    test('由首次上课日期推出第一周的星期一', () {
      // 服务端没有给这个日期，是本客户端推的：首次上课日 2026-09-07 是星期一、
      // 第 1 周，于是第一周的星期一就是这天。校历上的「学期开始」也是这天。
      final timetable = _timetable();

      expect(timetable.firstMonday, DateTime(2026, 9, 7));
      expect(timetable.dayOf(week: 3, weekday: 4), DateTime(2026, 9, 24));
      expect(timetable.weekOf(DateTime(2026, 9, 24)), 3);
    });

    test('学期之外没有周次', () {
      final timetable = _timetable();

      expect(timetable.weekOf(DateTime(2026, 9, 5)), isNull, reason: '学期还没开始');
      expect(timetable.weekOf(DateTime(2027, 9, 5)), isNull, reason: '早过完了');
    });

    test('各门课推出的日期不一致就抛，不挑一个用', () {
      // 差一周的课表看起来完全正常，只是每一格都错。宁可整页报错。
      final body = _body();
      final rows = body['rwList'] as List;
      final other = rows.firstWhere(
          (r) => (r as Map)['BJMC'] == '数据库原理01') as Map<String, dynamic>;
      other['SCSKRQ'] = '2026-09-17';

      expect(() => Timetable.fromJson(body, _term), throwsA(isA<StateError>()));
    });

    test('没有课的学期不报错，只是没有日期', () {
      // 往届学期返回的是空的 rwList／jgList。那是一份空课表，不是一次失败。
      final empty = Timetable.fromJson({
        'code': 1,
        'rwList': <dynamic>[],
        'jgList': <dynamic>[],
        'jcfaList': (_body()['jcfaList'] as List),
      }, _term);

      expect(empty.courses, isEmpty);
      expect(empty.firstMonday, isNull);
      expect(empty.weekOf(DateTime(2026, 9, 7)), isNull);
    });
  });

  group('节次', () {
    test('把 800、1046 读成时刻', () {
      final periods = _timetable().periodPlans['01']!;

      expect(periods, hasLength(14));
      expect(periods.first.index, 1);
      expect(periods.first.from, const Duration(hours: 8));
      expect(periods[3].from, const Duration(hours: 10, minutes: 46));
      expect(periods.last.to, const Duration(hours: 21, minutes: 10));
    });

    test('按排课行指定的方案取节次，不写死一套', () {
      final timetable = _timetable();
      final meeting = timetable.meetings.first;

      expect(meeting.planCode, '01');
      expect(timetable.periodsOf(meeting), hasLength(14));
    });

    test('装配时就查三段之间的连接，不等到画的时候', () {
      // 画到一半抛出的异常在正式包里只是一块灰色方块；取数时抛出的会被界面收成
      // 一张写着原因的卡片。所以这两条要在构造函数里查。
      final body = _body();
      (body['jgList'] as List).add(_row(weekday: 3, period: 5, plan: '09'));

      expect(() => Timetable.fromJson(body, _term),
          throwsA(isA<FormatException>()), reason: '节次方案不存在');

      final orphan = _body();
      (orphan['jgList'] as List).add(_row(weekday: 3, period: 5, cls: '查无此班'));

      expect(() => Timetable.fromJson(orphan, _term),
          throwsA(isA<FormatException>()), reason: '班级不在教学任务里');
    });

    test('引用了不存在的方案就抛', () {
      // 取不到节次就说不出这块课几点开始，画出来的格子会落在错误的行上。
      final timetable = _timetable();
      final stray = _meeting(planCode: '09');

      expect(() => timetable.periodsOf(stray), throwsA(isA<FormatException>()));
    });
  });

  group('某一天的课', () {
    test('按周次与星期取', () {
      final timetable = _timetable();

      // 第 1 周星期一有两节：下午的计算机网络与晚上的学术写作。
      expect(timetable.on(week: 1, weekday: 1), hasLength(2));
      // 学术写作只到第 8 周，第 9 周星期一就只剩一节。
      expect(timetable.on(week: 9, weekday: 1), hasLength(1));
      expect(timetable.on(week: 1, weekday: 3), isEmpty);
    });

    test('每一块都找得到它所属的教学任务', () {
      final timetable = _timetable();

      for (final meeting in timetable.meetings) {
        expect(timetable.courseOf(meeting).classCode, meeting.classCode);
      }
    });
  });

  group('信封', () {
    test('课表接口的成功是整数 1', () {
      expect(() => timetableBody({'code': '1'}), throwsA(isA<FormatException>()),
          reason: '字符串的 1 是另一类接口的写法');
      expect(() => timetableBody({'code': 0}), throwsA(isA<FormatException>()));
    });

    test('分页接口的成功是 0，取的是 datas 里同名那一段', () {
      final rows = gsappRows({
        'code': '0',
        'datas': {
          'kfdxnxqcx': {
            'rows': [
              {'XNXQDM': '20261', 'XNXQDM_DISPLAY': '2026-2027学年 第一学期'},
            ],
          },
        },
      }, 'kfdxnxqcx');

      expect(Term.fromJson(rows.single).code, '20261');
    });

    test('形状不符时抛出，而不是当作空', () {
      expect(() => gsappRows({'code': '0', 'datas': null}, 'kfdxnxqcx'),
          throwsA(isA<FormatException>()));
      expect(() => gsappList('不是数组', 'rwList'),
          throwsA(isA<FormatException>()));
    });
  });

  group('字段', () {
    test('字符串的 null 与真的 null 一样读成空', () {
      // 拼接过的字段上见得到字符串 "null"。当成内容显示出来就是界面上的一个
      // 「null」。
      expect(gsappText(null), '');
      expect(gsappText('null'), '');
      expect(gsappText('  立德807  '), '立德807');
    });

    test('整数字段两种写法都认，读不出来就抛', () {
      expect(gsappInt(7, 'XQ'), 7);
      expect(gsappInt('7', 'XQ'), 7);
      expect(() => gsappInt('星期一', 'XQ'), throwsA(isA<FormatException>()));
    });

    test('日期读不出来就抛，不给默认值', () {
      expect(gsappDay('2026-09-07'), DateTime(2026, 9, 7));
      expect(gsappDay(null), isNull);
      expect(() => gsappDay('九月七日'), throwsA(isA<FormatException>()));
    });
  });
}

/// 造一行排课，只填合并逻辑关心的字段。
Map<String, dynamic> _row({
  required int weekday,
  required int period,
  String weeks = '111111111111111100000000000000',
  String plan = '01',
  String cls = '班级',
}) =>
    {
      'BJDM': cls,
      'XQ': weekday,
      'KSJCDM': period,
      'JSJCDM': period,
      'JASMC': '立德807',
      'JASDM': '100100YJS018',
      'ZCMC': '1-16周',
      'ZCBH': weeks,
      'JCFADM': plan,
    };

Meeting _meeting({required String planCode}) =>
    Meeting.fromJson({..._row(weekday: 1, period: 1), 'JCFADM': planCode});
