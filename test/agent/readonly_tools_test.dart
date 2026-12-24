import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/card_overview.dart';
import 'package:rucgo/agent/tools/course_search.dart';
import 'package:rucgo/agent/tools/crowd_now.dart';
import 'package:rucgo/agent/tools/day_overview.dart';
import 'package:rucgo/agent/tools/degree_progress.dart';
import 'package:rucgo/agent/tools/finance_overview.dart';
import 'package:rucgo/systems/canteen/canteen.dart';
import 'package:rucgo/systems/course_catalog.dart';
import 'package:rucgo/systems/finance/finance.dart';
import 'package:rucgo/systems/finance/finance_repository.dart';
import 'package:rucgo/systems/graduate/study_plan.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/sports/traffic.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';

import 'fake_data.dart';

Map<String, dynamic> json(ToolOutput output) => jsonDecode(encodeToolResult(output.data)) as Map<String, dynamic>;

Future<ToolRun> runThrough(AgentTool tool, FakeData data, Map<String, Object?> raw) =>
    ToolBox([tool], context: contextWith(data)).run(ToolCall(id: 'c', name: tool.name, arguments: jsonEncode(raw)));

Exam _exam(String course, String time) =>
    Exam(course: course, time: time, session: '', weekday: examSlot(time)?.day.weekday ?? 1, room: null, seat: null, className: null, conflict: false);

void main() {
  group('day_overview 只查考试', () {
    final data = FakeData(
      examList: () async => [
        (
          const ExamBatch(id: 'b', term: '2026-2027-1', name: '期末考试', note: null),
          [_exam('线性代数', '2027-01-12 14:00-16:00'), _exam('数据结构', '2027-01-08 09:00-11:00'), _exam('体育', '第十八周周三上午')],
        ),
      ],
    );

    test('不给日期时列出全部，按日期排，认不出日期的放后面', () async {
      final out = await const DayOverviewTool().run(
        args({
          'include': ['exams'],
        }),
        contextWith(data),
      );
      final result = json(out);
      expect([for (final e in result['exams'] as List) e['course']], ['数据结构', '线性代数']);
      expect(result['exams'][0]['date'], '2027-01-08（周五）');
      expect((result['exams_without_date']['items'] as List).single['course'], '体育');
      expect(result['view'], '<list title="考试安排" refs="ex_2 ex_1 ex_3"/>');
      expect(out.counts[DataKind.exams], 3);
    });

    test('只查考试时不受 14 天限制，范围外的不列', () async {
      final run = await runThrough(const DayOverviewTool(), data, {
        'include': ['exams'],
        'from': '2026-12-01',
        'to': '2027-01-10',
      });
      expect(run.failure, isNull);
      final result = jsonDecode(run.content) as Map<String, dynamic>;
      expect([for (final e in result['exams'] as List) e['course']], ['数据结构']);
      expect(result['range'], '2026-12-01 至 2027-01-10');
    });

    test('查别的类别时仍然限 14 天，报错里说清只查考试不限', () async {
      final run = await runThrough(const DayOverviewTool(), data, {'from': '2026-12-01', 'to': '2027-01-10'});
      expect(run.failure, contains('只查考试时'));
    });

    test('过程行：全部与一段', () {
      final context = contextWith(data);
      expect(
        const DayOverviewTool().topic(
          args({
            'include': ['exams'],
          }),
          context,
        ),
        isA<ExamsTopic>().having((t) => t.from, 'from', isNull),
      );
      expect(
        const DayOverviewTool().topic(
          args({
            'include': ['exams'],
            'date': '2027-01-08',
          }),
          context,
        ),
        isA<ExamsTopic>().having((t) => t.to, 'to', DateTime(2027, 1, 8)),
      );
    });
  });

  group('card_overview 按月', () {
    final trades = [
      Trade(merchant: '东区食堂', kind: '持卡人消费', amount: -1250, at: DateTime(2026, 10, 29, 12, 5), terminal: ''),
      Trade(merchant: '东区食堂', kind: '持卡人消费', amount: -800, at: DateTime(2026, 10, 20, 18), terminal: ''),
      Trade(merchant: '知行1浴室', kind: '持卡人消费', amount: -300, at: DateTime(2026, 10, 18, 21), terminal: ''),
      Trade(merchant: '微信充值', kind: '充值', amount: 10000, at: DateTime(2026, 10, 1), terminal: ''),
    ];

    test('给了月份取那个月的流水与类别，商户按支出排', () async {
      DateTime? asked;
      final out = await const CardOverviewTool().run(
        args({
          'include': ['trades'],
          'month': '2026-10',
        }),
        contextWith(
          FakeData(
            onTradesIn: (m) async {
              asked = m;
              return trades;
            },
            onMonthlyBill: (m) async => const MonthlyBill(
              total: 2350,
              items: [
                BillItem(category: '餐饮消费', amount: 2050),
                BillItem(category: '洗浴消费', amount: 300),
              ],
            ),
          ),
        ),
      );
      expect(asked, DateTime(2026, 10));
      final month = json(out)['month_trades'];
      expect(month['month'], '2026-10');
      expect(month['spent'], '23.50');
      expect(month['merchants'][0], {'merchant': '东区食堂', 'spent': '20.50', 'times': 2});
      expect(month['by_category'][1], {'category': '洗浴消费', 'amount': '3.00'});
      expect(out.counts[DataKind.trades], 4);
    });

    test('本月写成月份时照旧查本月，不取账单', () async {
      final out = await const CardOverviewTool().run(
        args({
          'include': ['trades'],
          'month': '2026-11',
        }),
        contextWith(FakeData(trades: () async => trades)),
      );
      expect(json(out)['this_month']['spent'], '23.50');
    });

    test('月份写错或还没到时报错', () async {
      expect((await runThrough(const CardOverviewTool(), FakeData(), {'month': '10月'})).failure, contains('YYYY-MM'));
      expect((await runThrough(const CardOverviewTool(), FakeData(), {'month': '2027-01'})).failure, contains('还没到'));
    });

    test('账单取不到只缺类别', () async {
      final out = await const CardOverviewTool().run(
        args({
          'include': ['trades'],
          'month': '2026-10',
        }),
        contextWith(FakeData(onTradesIn: (_) async => trades, onMonthlyBill: (_) async => throw StateError('x'))),
      );
      final result = json(out);
      expect(result['month_trades']['spent'], '23.50');
      expect((result['unavailable'] as List).single['what'], contains('按类别'));
    });
  });

  group('degree_progress', () {
    final progress = CreditProgress(
      total: 32,
      earned: 20,
      studying: 6,
      rows: [
        ProgressRow(
          names: const ['专业必修课'],
          minimum: 12,
          earned: 9,
          studying: 3,
          courses: const [
            ProgressCourse(code: 'a', name: '高级算法', credits: 3, state: CourseState.earned),
            ProgressCourse(code: 'b', name: '分布式系统', credits: 3, state: CourseState.studying),
            ProgressCourse(code: 'c', name: '机器学习', credits: 3, state: CourseState.open),
          ],
        ),
        ProgressRow(names: const ['政治理论课', '第一外语课'], minimum: 6, earned: 6.5, studying: 0, courses: const []),
      ],
    );

    test('研究生：各类要求、已修、在修、还差', () async {
      final out = await const DegreeProgressTool().run(
        args({}),
        contextWith(FakeData(level: () async => StudyLevel.graduate, progress: () async => progress)),
      );
      final result = json(out);
      expect(result['total'], {
        'required': '32',
        'earned': '20',
        'studying': '6',
        'remaining': '12',
        'remaining_after_this_term': '6',
      });
      final first = result['categories'][0];
      expect(first['remaining'], '3');
      expect(first['studying_courses'], ['分布式系统（3 学分）']);
      expect(first['open'], ['机器学习（3 学分）']);
      final pooled = result['categories'][1];
      expect(pooled['note'], contains('合起来'));
      expect(pooled['remaining'], '0');
      expect(pooled['earned'], '6.5');
    });

    test('本科生：说明只在教务网页，给入口', () async {
      final run = await runThrough(
        const DegreeProgressTool(),
        FakeData(level: () async => StudyLevel.undergraduate),
        {},
      );
      expect(run.failure, contains('<open to="creditProgress"/>'));
    });
  });

  group('course_search', () {
    const now = Term(code: '2026-2027-1', name: '2026-2027学年秋季学期');
    const next = Term(code: '2026-2027-2', name: '2026-2027学年春季学期');
    CourseOffering offering(String teacher) => CourseOffering(
      code: 'CS101',
      name: '机器学习',
      className: '机器学习',
      department: '信息学院',
      category: '专业选修',
      credits: 3,
      hours: 48,
      teacher: teacher,
      campus: '',
      sessions: const [
        CourseSession(slot: (weekday: 3, firstPeriod: 3, lastPeriod: 4), span: '1-16周', room: '理工配楼 101'),
      ],
      enrolled: 80,
      capacity: null,
    );
    FakeData data({bool teacherKeyword = false, int total = 2}) => FakeData(
      keywordMatchesTeacher: teacherKeyword,
      onCourseTerms: () async => (terms: const [next, now], initial: now),
      onSearchCourses: (term, keyword, page) async => (total: total, courses: [offering('张三'), offering('李四')]),
    );

    test('按学期代码查，节次与教室写成一段', () async {
      final out = await const CourseSearchTool().run(
        args({'query': '机器学习', 'term': '2026-2027-2'}),
        contextWith(data()),
      );
      final result = json(out);
      expect(result['term'], '2026-2027-2');
      expect(result['courses'][0]['times'], ['1-16周 星期三 第3-4节 理工配楼 101']);
      expect(result['courses'][0]['credits'], 3);
      expect(result.containsKey('more'), isFalse);
    });

    test('按老师在这一页里再筛，有下一页时说明', () async {
      final out = await const CourseSearchTool().run(
        args({'query': '机器学习', 'teacher': '李四'}),
        contextWith(data(total: 45)),
      );
      final result = json(out);
      expect([for (final c in result['courses'] as List) c['teacher']], ['李四']);
      expect(result['more'], contains('还有更多'));
      expect(result['filtered'], contains('其余几页还没看'));
    });

    test('本科只给老师查不了；没有的学期列出可查的', () async {
      expect((await runThrough(const CourseSearchTool(), data(), {'teacher': '李四'})).failure, contains('只能按课程名查'));
      final graduate = await const CourseSearchTool().run(
        args({'teacher': '李四'}),
        contextWith(data(teacherKeyword: true)),
      );
      expect(json(graduate)['courses'], hasLength(1));
      expect(
        (await runThrough(const CourseSearchTool(), data(), {'query': 'x', 'term': '2019-2020-1'})).failure,
        contains('2026-2027-2、2026-2027-1'),
      );
    });
  });

  group('finance_overview', () {
    final record = FinanceRecord(
      fees: const [
        FeeItem(year: 2027, item: '学费', due: 800000, paid: 0, refunded: 0, waived: 0, owed: 800000),
        FeeItem(year: 2026, item: '学费', due: 800000, paid: 600000, refunded: 0, waived: 0, owed: 200000),
      ],
      payouts: [
        PayoutMonth(2026, 11, [
          Payout(
            year: 2026,
            month: 11,
            category: '助学金',
            project: '(奖助金)国家助学金（5811）',
            summary: '',
            gross: 60000,
            tax: 0,
            deduction: 0,
            net: 60000,
            recordedOn: DateTime(2026, 11, 20),
          ),
          Payout(
            year: 2026,
            month: 11,
            category: '劳务费',
            project: '劳务费某项目',
            summary: '',
            gross: 100000,
            tax: 2000,
            deduction: 0,
            net: 98000,
            recordedOn: DateTime(2026, 11, 25),
          ),
        ]),
        PayoutMonth(2025, 12, [
          Payout(
            year: 2025,
            month: 12,
            category: '奖学金',
            project: '(奖助金)学业奖学金（5811）',
            summary: '',
            gross: 800000,
            tax: 0,
            deduction: 0,
            net: 800000,
            recordedOn: DateTime(2025, 12, 10),
          ),
        ]),
      ],
      fetchedAt: DateTime(2026, 11, 28, 9, 30),
    );

    test('缴费与发放，以后学年的不算欠费', () async {
      final out = await const FinanceOverviewTool().run(args({}), contextWith(FakeData(onFinance: () async => record)));
      final result = json(out);
      expect(result['owed_now'], '2000.00');
      expect(result['fees'][0]['note'], contains('2027年8月起'));
      expect(result['payouts']['months'][0]['net'], '1580.00');
      expect(result['payouts']['net_total'], '9580.00');
      expect(result.containsKey('stale'), isFalse);
    });

    test('按关键字与年份筛发放', () async {
      final out = await const FinanceOverviewTool().run(
        args({
          'include': ['payouts'],
          'keyword': '奖学金',
          'year': 2025,
        }),
        contextWith(FakeData(onFinance: () async => record)),
      );
      final payouts = json(out)['payouts'];
      expect(payouts['months'], hasLength(1));
      expect(payouts['months'][0]['items'][0]['name'], '学业奖学金');
    });

    test('校外连不上时给上次存下的，并写明取到的时间', () async {
      final out = await const FinanceOverviewTool().run(
        args({}),
        contextWith(
          FakeData(onFinance: () async => throw const CampusNetworkOnly('x'), onCachedFinance: () async => record),
        ),
      );
      expect(json(out)['stale'], allOf(contains('校园网'), contains('2026-11-28 09:30')));
    });

    test('连不上又没有存过的，报校园网', () async {
      final run = await runThrough(
        const FinanceOverviewTool(),
        FakeData(onFinance: () async => throw const CampusNetworkOnly('x')),
        {},
      );
      expect(run.failure, contains('校园网'));
    });
  });

  group('crowd_now', () {
    test('食堂按人少排，场馆给在馆人数', () async {
      final out = await const CrowdNowTool().run(
        args({}),
        contextWith(
          FakeData(
            onCanteens: (campus) async => CanteenBoard(
              windowStart: '09:30',
              windowEnd: '10:00',
              updatedAt: DateTime(2026, 11, 30, 10),
              places: const [
                CanteenPlace(name: '东区食堂', current: 90, peak: 100),
                CanteenPlace(name: '西区食堂', current: 10, peak: 100),
              ],
            ),
            traffic: () async => [
              SiteTraffic(
                site: trafficSites.first,
                inside: 23,
                today: 80,
                hours: const {10: TrafficCount(inNum: 12, outNum: 3)},
                days: const [],
              ),
              SiteTraffic(site: trafficSites[1], inside: null, today: null, hours: const {}, days: const []),
            ],
          ),
        ),
      );
      final result = json(out);
      expect(result['canteens']['places'][0], {'name': '西区食堂', 'people': 10, 'peak': 100, 'level': '宽松'});
      expect(result['canteens']['places'][1]['level'], '非常拥挤');
      expect(result['gyms'][0], {'name': '世纪馆健身房', 'inside': 23, 'today': 80, 'this_hour_in': 12});
      expect(result['gyms'][1], {'name': '游泳馆泳池'});
      expect(out.counts[DataKind.crowdPlaces], 4);
    });

    test('一处取不到时另一处照给', () async {
      final out = await const CrowdNowTool().run(
        args({'campus': '通州'}),
        contextWith(FakeData(onCanteens: (campus) async => throw StateError('$campus'), traffic: () async => const [])),
      );
      final result = json(out);
      expect((result['unavailable'] as List).single['what'], '食堂人数');
      expect(out.missing, {DataKind.crowdPlaces});
    });
  });
}
