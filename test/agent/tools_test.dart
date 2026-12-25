import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/campus/session.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/views.dart';
import 'package:rucgo/agent/tools/card_overview.dart';
import 'package:rucgo/agent/tools/classroom_free.dart';
import 'package:rucgo/agent/tools/day_overview.dart';
import 'package:rucgo/agent/tools/grades_search.dart';
import 'package:rucgo/agent/tools/hall_search.dart';
import 'package:rucgo/agent/tools/hall_status.dart';
import 'package:rucgo/agent/tools/space_search.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/systems/graduate/grades.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/evaluation.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/systems/undergraduate/free_rooms.dart';
import 'package:rucgo/systems/undergraduate/transcript.dart';

import 'fake_data.dart';

/// 结果编成 JSON 再读回来：发给模型的正是这一份，顺带验证编得出来。
Map<String, dynamic> json(ToolOutput output) => jsonDecode(encodeToolResult(output.data)) as Map<String, dynamic>;

/// 经过执行器跑一次，拿到发回模型的文本与给界面的结果。
Future<ToolRun> runThrough(AgentTool tool, FakeData data, Map<String, Object?> raw, {RefTable? refs}) =>
    ToolBox([tool], context: contextWith(data, refs: refs))
        .run(ToolCall(id: 'c', name: tool.name, arguments: jsonEncode(raw)));

final _expired = SessionExpired(portalSystem, Uri.parse('https://my.ruc.edu.cn/'), Uri.parse('https://cas.ruc.edu.cn/cas/login'));

ScheduleEvent _event(String title, int category, DateTime from, DateTime to, {String location = '', String note = ''}) =>
    ScheduleEvent(title: title, location: location, note: note, category: '', categoryId: category, from: from, to: to);

void main() {
  group('day_overview', () {
    final today = DateTime(2026, 11, 30);
    FakeData data({bool examsFail = false}) => FakeData(
          onSchedule: (from, to) async => [
            ScheduleDay(day: today, events: [
              _event('调休：按周三课表上课', -5, today, today.add(const Duration(hours: 23, minutes: 59))),
              _event('网络与通信01', -2, today.add(const Duration(hours: 14)), today.add(const Duration(hours: 15, minutes: 35)),
                  location: '明德主楼 0302', note: '课程:网络与通信01;上课时间：星期1 第7～9节;老师:鄂金龙'),
              _event('组会', 0, today.add(const Duration(hours: 19)), today.add(const Duration(hours: 20))),
            ]),
          ],
          tints: () async => {'网络与通信01': (course: '网络与通信', tint: 3)},
          examList: examsFail
              ? () async => throw _expired
              : () async => [
                    (
                      const ExamBatch(id: 'b', term: 't', name: '期末考试', note: null),
                      const [
                        Exam(course: '数据结构', time: '2026-11-30 09:00-11:00', session: '', weekday: 1, room: '公教二 2101', seat: '12', className: null, conflict: false),
                        Exam(course: '离散数学', time: '第十八周周三上午', session: '', weekday: 3, room: null, seat: null, className: null, conflict: false),
                      ],
                    ),
                  ],
          reservationList: () async => [
            Reservation(site: librarySite, id: '1', roomName: '图书馆 B305', date: today, from: const Duration(hours: 16), to: const Duration(hours: 18), status: 0, statusText: '已预约', signText: '未签到'),
            Reservation(site: librarySite, id: '2', roomName: '图书馆 B306', date: today, from: const Duration(hours: 8), to: const Duration(hours: 9), status: 2, statusText: '已取消', signText: ''),
          ],
          orders: () async => const [
            ReserveOrder(id: 1, resourceId: 9, resourceName: '品园三楼讨论室', address: '', periodText: '19:00-21:00', statusText: '待使用', cancellable: true),
          ],
        );

    test('合并课程、校历、日程、考试与预约，课程名与配色换成课表里的', () async {
      final out = await const DayOverviewTool().run(args({}), contextWith(data()));
      final day = (json(out)['days'] as List).single as Map<String, dynamic>;
      expect(day['date'], '2026-11-30');
      expect(day['weekday'], '周一');
      expect(day['courses'], [
        {'id': 'c_1', 'time': '14:00-15:35', 'name': '网络与通信', 'place': '明德主楼 0302', 'teacher': '鄂金龙'},
      ]);
      expect(day['calendar'], ['调休：按周三课表上课']);
      // 课、日程、有日期的考试、预约都有编号，默认写法是这一天的时间线，按时刻排，
      // 课在下午的预约之前；预约的编号与 booking_cancel 的一样，能直接交给它。
      final reservation = (day['reservations'] as List).single['id'] as String;
      expect(reservation, startsWith('bk_'));
      final view = json(out)['view'] as String;
      expect(view, startsWith('<timeline title="11月30日 周一" refs="'));
      expect(view.indexOf('c_1'), lessThan(view.indexOf(reservation)));
      expect(out.items['c_1'], isA<CourseItem>());
      expect(out.items[reservation], isA<ReservationItem>());
      expect(out.items[(day['exams'] as List).single['id']], isA<ExamItem>());
      expect((day['events'] as List).single['title'], '组会');
      expect((day['exams'] as List).single['course'], '数据结构');
      expect((day['reservations'] as List).single['place'], '图书馆 B305');
      // 认不出日期的考试与不带日期的社区预约单列，不悄悄丢掉。
      expect((json(out)['exams_without_date']['items'] as List).single['course'], '离散数学');
      expect((json(out)['community_reservations']['items'] as List).single['place'], '品园三楼讨论室');

      final card = out.cards.single as CoursesCard;
      expect(card.courses.single.tint, 3);
      expect(card.notes, ['调休：按周三课表上课']);
      expect(out.counts[DataKind.courses], 1);
    });

    test('某一类取不到，其余照样返回，并写明缺了哪类、下一步怎么办', () async {
      final out = await const DayOverviewTool().run(args({}), contextWith(data(examsFail: true)));
      final result = json(out);
      expect((result['days'] as List).single['courses'], isNotEmpty);
      final missing = (result['unavailable'] as List).single as Map<String, dynamic>;
      expect(missing['what'], '考试');
      expect(missing['reason'], contains('重新登录'));
      expect(out.missing, {DataKind.exams});
    });

    test('include 只取要的几类；区间按周切开去问日程', () async {
      final asked = <(DateTime, DateTime)>[];
      final out = await const DayOverviewTool().run(
        args({'from': '2026-11-30', 'to': '2026-12-10', 'include': ['calendar']}),
        contextWith(FakeData(onSchedule: (from, to) async {
          asked.add((from, to));
          return [];
        })),
      );
      expect(asked, [
        (DateTime(2026, 11, 30), DateTime(2026, 12, 6)),
        (DateTime(2026, 12, 7), DateTime(2026, 12, 10)),
      ]);
      expect(json(out)['days'], hasLength(11));
      // 超过三天不配课程卡。
      expect(out.cards, isEmpty);
    });

    test('参数不对时说清楚该怎么给', () async {
      final run = await runThrough(const DayOverviewTool(), FakeData(), {'date': '12月1日'});
      expect(run.failure, contains('YYYY-MM-DD'));
      final long = await runThrough(const DayOverviewTool(), FakeData(), {'from': '2026-12-01', 'to': '2026-12-31'});
      expect(long.failure, contains('最多查 14 天'));
    });
  });

  group('grades_search', () {
    // 教务学期字典：代码就是统一写法，名字与成绩里的一致。
    const fall = Term(code: '2026-2027-1', name: '2026-2027学年秋季学期');
    const spring = Term(code: '2025-2026-2', name: '2025-2026学年春季学期');
    const dictionary = [fall, spring];
    const transcript = UndergradTranscript([
      UndergradTerm(name: '2026-2027学年秋季学期', earnedCredits: 5, gpa: '3.70', gradedCredits: 5, gradedPoints: 18.5, courses: [
        UndergradCourse(name: '数据结构', category: '', nature: '必修', credits: 3, score: '93', gradePoint: 4.0),
        UndergradCourse(name: '体育', category: '', nature: '必修', credits: 2, score: '优', gradePoint: null),
      ]),
      UndergradTerm(name: '2025-2026学年春季学期', earnedCredits: 2, gpa: '3.30', gradedCredits: 2, gradedPoints: 6.6, courses: [
        UndergradCourse(name: '线性代数', category: '', nature: '必修', credits: 2, score: '85', gradePoint: 3.3),
      ]),
    ]);
    FakeData undergradWith({
      Term? current = fall,
      UndergradTranscript grades = transcript,
      Future<List<String>> Function(Term)? courses,
      Future<({List<Term> terms, Term? current})> Function()? book,
    }) =>
        FakeData(
          level: () async => StudyLevel.undergraduate,
          transcript: () async => grades,
          onTimetableTerms: book ?? () async => (terms: dictionary, current: current),
          onTermCourses: courses ?? (_) async => ['数据结构', '体育', '操作系统', '毕业实习'],
        );
    final undergrad = undergradWith();

    test('不给学期就是本学期：带学期代码、绩点与总绩点，pending 是本学期课表里还没登分的课', () async {
      final out = await const GradesSearchTool().run(args({}), contextWith(undergrad));
      final result = json(out);
      expect(result['term'], '2026-2027-1');
      expect(result['term_name'], '2026-2027学年秋季学期');
      expect(result['gpa'], '3.70');
      expect(result['overall_gpa'], isNotNull);
      expect((result['courses'] as List).first, {'id': 'g_1', 'course': '数据结构', 'credits': 3, 'score': '93', 'grade_point': 4.0, 'category': '必修'});
      expect(result['view'], startsWith('<list title="'));
      expect((out.items['g_1'] as GradeItem).row.score, '93');
      expect(result['pending'], ['操作系统', '毕业实习']);
      expect(result['note'], contains('pending'));
      final card = out.cards.single as GradesCard;
      expect(card.rows, hasLength(2));
      expect(card.pending, ['操作系统', '毕业实习']);
      expect(card.mayBeWithheld, isFalse);
    });

    test('本学期的课都登了分：pending 为空，说明都出了', () async {
      final out = json(await const GradesSearchTool().run(args({}),
          contextWith(undergradWith(courses: (_) async => ['数据结构', '体育']))));
      expect(out['pending'], isEmpty);
      expect(out['note'], '本学期课表里的课都已登分');
    });

    test('本学期一门都没登分：如实给 0 门，课都在 pending 里，不回落到上学期', () async {
      const next = Term(code: '2026-2027-2', name: '2026-2027学年春季学期');
      final data = undergradWith(
        book: () async => (terms: const [next, fall, spring], current: next),
        courses: (_) async => ['编译原理', '计算机网络'],
      );
      final out = await const GradesSearchTool().run(args({}), contextWith(data));
      final result = json(out);
      expect(result['term'], '2026-2027-2');
      expect(result['courses'], isEmpty);
      expect(result['pending'], ['编译原理', '计算机网络']);
      final card = out.cards.single as GradesCard;
      expect(card.rows, isEmpty);
      expect(card.pending, ['编译原理', '计算机网络']);
    });

    test('有没评教的课：pending 里可能有已登分的，结果与卡片都说明', () async {
      final data = undergradWith(grades: UndergradTranscript(transcript.terms, withheld: 1));
      final out = await const GradesSearchTool().run(args({}), contextWith(data));
      expect(json(out)['note'], contains('要先评教'));
      expect((out.cards.single as GradesCard).mayBeWithheld, isTrue);
    });

    test('取不到本学期的课表：照常给成绩，missing 说明判断不了哪些课还没出', () async {
      final out = json(await const GradesSearchTool().run(args({}),
          contextWith(undergradWith(courses: (_) async => throw StateError('断网')))));
      expect(out['term'], '2026-2027-1');
      expect(out.containsKey('pending'), isFalse);
      expect(out.containsKey('note'), isFalse);
      expect((out['unavailable'] as List).single['what'], contains('本学期课表'));
    });

    test('取不到学期清单：成绩照给，本科学期没有代码，用学期名指；不算 pending', () async {
      final out = json(await const GradesSearchTool().run(args({}),
          contextWith(undergradWith(book: () async => throw StateError('断网')))));
      expect(out['term'], isNull);
      expect(out['term_name'], '2026-2027学年秋季学期');
      expect(out.containsKey('pending'), isFalse);
      expect((out['unavailable'] as List).single['what'], contains('学期清单'));
    });

    test('毕业了没有本学期：不给学期就是最近一个有成绩的学期，不算 pending', () async {
      final out = json(await const GradesSearchTool().run(args({}), contextWith(undergradWith(current: null))));
      expect(out['term'], '2026-2027-1');
      expect(out.containsKey('pending'), isFalse);
    });

    test('按学期代码查别的学期；按课程名在所有学期里找；「全部」给逐学期汇总', () async {
      final last = json(await const GradesSearchTool().run(args({'term': '2025-2026-2'}), contextWith(undergrad)));
      expect(last['term_name'], '2025-2026学年春季学期');
      expect(last.containsKey('pending'), isFalse);
      final byCourse = json(await const GradesSearchTool().run(args({'course': '线性'}), contextWith(undergrad)));
      expect((byCourse['matches'] as List).single['term'], '2025-2026-2');
      final all = json(await const GradesSearchTool().run(args({'term': '全部'}), contextWith(undergrad)));
      expect([for (final t in all['terms'] as List) (t['term'], t['courses'])], [('2026-2027-1', 2), ('2025-2026-2', 1)]);
    });

    test('研究生：学期代码换成统一写法，没见过的学期留原名、代码为 null，照样能按原名查', () async {
      const third = Term(code: '20263', name: '2026-2027学年 第三学期');
      const first = Term(code: '20261', name: '2026-2027学年 第一学期');
      Grade grade(Term t, String course) => Grade(term: t, code: 'X', course: course, category: '专业必修课', credits: 3, score: '93', scale: '百分制', passed: true, attempt: '首修', gradePoint: 4);
      final data = FakeData(
        level: () async => StudyLevel.graduate,
        gradList: () async => [
          (third, [grade(third, '暑期调研')]),
          (first, [grade(first, '高级计算机网络')]),
        ],
        onTimetableTerms: () async => (terms: const [first], current: first),
        onTermCourses: (_) async => ['高级计算机网络', '机器学习'],
      );
      final out = json(await const GradesSearchTool().run(args({}), contextWith(data)));
      expect(out['term'], '2026-2027-1');
      expect(out.containsKey('gpa'), isFalse);
      expect((out['courses'] as List).single['course'], '高级计算机网络');
      expect(out['pending'], ['机器学习']);
      final all = json(await const GradesSearchTool().run(args({'term': '全部'}), contextWith(data)));
      expect([for (final t in all['terms'] as List) t['term']], [null, '2026-2027-1']);
      final byName = json(await const GradesSearchTool().run(args({'term': '2026-2027学年第三学期'}), contextWith(data)));
      expect((byName['courses'] as List).single['course'], '暑期调研');
    });

    test('合并调用用的规范化：不给学期换成本学期代码，学校原名换成代码，代码、「全部」与按课程查原样', () async {
      final context = contextWith(undergrad);
      Future<Map<String, Object?>> norm(Map<String, Object?> raw) => const GradesSearchTool().normalize(args(raw), context);
      expect(await norm({}), {'term': '2026-2027-1'});
      expect(await norm({'term': '2025-2026学年春季学期'}), {'term': '2025-2026-2'});
      expect(await norm({'term': '2025-2026-2'}), {'term': '2025-2026-2'});
      expect(await norm({'term': '全部'}), {'term': '全部'});
      expect(await norm({'course': '线性'}), {'course': '线性'});
      // 毕业了没有本学期：不给就是不给。
      expect(await const GradesSearchTool().normalize(args({}), contextWith(undergradWith(current: null))), isEmpty);
    });

    test('没有这个学期、或者身份查不了成绩时说清楚', () async {
      final miss = await runThrough(const GradesSearchTool(), undergrad, {'term': '2019-2020-1'});
      expect(miss.failure, contains('有成绩的学期是：2026-2027-1、2025-2026-2'));
      final other = await runThrough(const GradesSearchTool(), FakeData(level: () async => StudyLevel.other), {});
      expect(other.failure, contains('切换到学生身份'));
    });
  });

  group('card_overview', () {
    test('余额、本月流水与电量，配余额与电量卡', () async {
      final out = await const CardOverviewTool().run(
        args({}),
        contextWith(FakeData(
          account: () async => CardAccount(balance: 8640, statusLabel: '正常', validUntil: DateTime(2030), lastTradeAt: null, serial: 's', holder: 'h', kind: 'k'),
          trades: () async => [
            Trade(merchant: '东区食堂', kind: '持卡人消费', amount: -1250, at: DateTime(2026, 11, 29, 12, 5), terminal: ''),
            Trade(merchant: '微信充值', kind: '充值', amount: 10000, at: DateTime(2026, 11, 28), terminal: ''),
          ],
          power: () async => const DormPower(
            MyDorm(building: DormBuilding(name: '品园3楼', group: '1'), floor: '4', room: DormRoom(id: '3-412')),
            Electricity(kwh: 23.6, pricePerKwh: 0.5),
          ),
        )),
      );
      final result = json(out);
      expect(result['balance'], {'id': 'bal_1', 'amount': '86.40'});
      expect(result['view'], '<compare refs="bal_1 pw_1"/>');
      expect(result['this_month']['spent'], '12.50');
      expect((result['this_month']['recent'] as List).first['amount'], '-12.50');
      expect(result['power'], {'id': 'pw_1', 'dorm': '品园3楼 412', 'kwh': 23.6});
      final card = out.cards.single as BalanceCard;
      expect((card.balance, card.kwh, card.dorm), (8640, 23.6, '品园3楼 412'));
    });

    test('没绑定宿舍时说明，取不到的那项写进 missing', () async {
      final out = await const CardOverviewTool().run(
        args({'include': ['balance', 'power']}),
        contextWith(FakeData(account: () async => throw _expired, power: () async => const DormPower(null, null))),
      );
      final result = json(out);
      expect(result['power']['note'], contains('没有绑定宿舍'));
      expect((result['unavailable'] as List).single['what'], '余额');
      expect(out.cards, isEmpty);
    });

    test('include 里有不认得的值时报错', () async {
      final run = await runThrough(const CardOverviewTool(), FakeData(), {'include': ['water']});
      expect(run.failure, contains('只能是'));
    });
  });

  group('space_search', () {
    final venue = Venue(site: librarySite, id: 'v', name: '图书馆', floors: 4, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), order: 0, campusId: '');
    final type = RoomType(venue: venue, id: 't', name: '研讨间', order: 0);
    Room room(String name, List<({Duration from, Duration to})> blocked, {int minUsers = 1, int maxUsers = 6}) => Room(
          type: type,
          id: name,
          name: name,
          address: '二层',
          floor: '2',
          capacity: 6,
          policy: BookPolicy(minDuration: const Duration(minutes: 30), maxDuration: const Duration(hours: 4), minUsers: minUsers, maxUsers: maxUsers, openDays: 3),
          availability: DayAvailability(date: DateTime(2026, 12, 1), opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), slice: const Duration(minutes: 30), blocked: blocked),
        );

    FakeData data({List<ScheduleDay> schedule = const []}) => FakeData(
          reservationList: () async => [
            for (var i = 0; i < 3; i++)
              Reservation(site: librarySite, id: '$i', roomName: 'B305', date: DateTime(2026, 11, 1), from: Duration.zero, to: Duration.zero, status: 1, statusText: '', signText: '', useTypeId: i == 0 ? 'u2' : 'u1'),
          ],
          onSchedule: (from, to) async => schedule,
          onUseTypes: (_) async => const [UseType(id: 'u1', name: '学习讨论', order: 0), UseType(id: 'u2', name: '自习', order: 1)],
          catalog: () async => SpaceCatalog(campuses: [CampusGroup(name: '中关村校区', venues: [venue])], failures: const {}),
          onRoomTypes: (v) async => [type],
          onOpenDates: (_) async => [DateTime(2026, 11, 30), DateTime(2026, 12, 1), DateTime(2026, 12, 2)],
          onExtraFields: (r) async => r.name == 'B305'
              ? const [
                  ExtraField(field: 'theme', label: '主题', kind: ExtraFieldKind.line, required: true),
                  ExtraField(field: 'kind', label: '类别', kind: ExtraFieldKind.unsupported, required: false),
                ]
              : const [],
          onRooms: (t, d) async => [
            room('B301', [(from: const Duration(hours: 12), to: const Duration(hours: 15))]),
            room('B305', [(from: const Duration(hours: 13), to: const Duration(hours: 14))]),
            room('B310', const [], minUsers: 3),
          ],
          resources: () async => const [
            ReserveResource(hallId: 3, id: 9, name: '品园三楼讨论室', campus: '', building: '', address: '品园三楼', capacity: 8, department: ''),
          ],
          orders: () async => const [],
          onSlots: (id, d) async => [
            ReserveSlot(timeId: 1, date: d, label: '14:00-15:00', from: const Duration(hours: 14), to: const Duration(hours: 15), status: 1, margin: 1, total: 1, opensOn: null),
            ReserveSlot(timeId: 2, date: d, label: '15:00-16:00', from: const Duration(hours: 15), to: const Duration(hours: 16), status: 0, margin: 0, total: 1, opensOn: null),
          ],
        );

    test('按时间、时长、人数筛出空闲时段，约过的排前面，候选给短编号', () async {
      final refs = RefTable();
      final out = await const SpaceSearchTool().run(
        args({'date': '2026-12-01', 'from': '12:00', 'to': '18:00', 'minutes': 120, 'people': 2}),
        contextWith(data(), refs: refs),
      );
      final candidates = json(out)['candidates'] as List;
      // B310 要 3 人以上，排除；成长空间只有一小时空着，不够两小时。
      expect([for (final c in candidates) c['place']], ['图书馆 · B305', '图书馆 · B301']);
      expect(candidates.first['history'], '你约过 3 次');
      // 可选用途是这个站点的真实清单；上次选的取最近一条记录的。
      expect(candidates.first['purposes'], ['学习讨论', '自习']);
      expect(candidates.first['last_purpose'], '自习');
      expect(candidates.first['free'], ['14:00-18:00']);
      expect(candidates[1]['free'], ['15:00-18:00']);
      expect(candidates.first['id'], 'sp_1');
      // 要另填的栏目随候选给出，第一次 space_book 就能填上；没有的写「无」。
      expect(candidates.first['extras'], [
        {'name': '主题', 'required': true, 'type': '自由文本'},
        {'name': '类别', 'required': false, 'type': '选项类，助手填不了，要在预约页填'},
      ]);
      expect(candidates[1]['extras'], '无');
      expect(refs.get<AppLink>('sp_1', '空间'), isA<RoomLink>());
    });

    test('没说人数不按人数筛；没说时长按最短可约时长；空闲时段避开这一天的课', () async {
      final day = DateTime(2026, 12, 1);
      final out = await const SpaceSearchTool().run(
        args({'date': '2026-12-01', 'kind': '研讨'}),
        contextWith(data(schedule: [
          ScheduleDay(day: day, events: [
            ScheduleEvent(title: '高等数学', location: '教一 101', note: '', category: '课表', categoryId: -2,
                from: day.add(const Duration(hours: 8)), to: day.add(const Duration(hours: 9, minutes: 40))),
          ]),
        ])),
      );
      final result = json(out);
      expect(result.containsKey('people'), isFalse);
      expect(result['avoided_classes'], ['08:00-09:40 高等数学']);
      final b310 = (result['candidates'] as List).firstWhere((c) => c['place'] == '图书馆 · B310');
      expect(b310['people'], '3-6 人');
      expect(b310['free'], ['10:00-22:00']);
    });

    test('成长空间按可约的时段给出', () async {
      final out = await const SpaceSearchTool().run(
        args({'date': '2026-12-01', 'kind': '社区', 'minutes': 60}),
        contextWith(data()),
      );
      final c = (json(out)['candidates'] as List).single;
      expect(c['place'], '品园三楼讨论室');
      expect(c['free'], ['14:00-15:00']);
      // 不够两小时就不算。
      final long = await const SpaceSearchTool().run(
        args({'date': '2026-12-01', 'kind': '社区', 'minutes': 120}),
        contextWith(data()),
      );
      // 查过、没够长的：写「都约满了」，不给可能被误读的空列表。
      expect(json(long).containsKey('candidates'), isFalse);
      expect(json(long)['note'], '查过的空间这段时间都约满了');
    });

    test('kind 写「成长空间」「成长」也查成长空间，不把剩下的「空间」当研讨间的筛选词', () async {
      for (final kind in ['成长空间', '成长', '社区空间']) {
        final out = await const SpaceSearchTool().run(
          args({'date': '2026-12-01', 'kind': kind, 'minutes': 60}),
          contextWith(data()),
        );
        final c = (json(out)['candidates'] as List).single;
        expect(c['place'], '品园三楼讨论室', reason: kind);
        expect(c['platform'], '成长空间', reason: kind);
      }
    });

    test('某一类取不到写进 missing，其余照常；不能查过去的日子', () async {
      final failing = FakeData(
        reservationList: () async => const [],
        onSchedule: (from, to) async => const [],
        catalog: () async => throw _expired,
        resources: () async => const [],
        orders: () async => const [],
      );
      final out = await const SpaceSearchTool().run(args({'date': '2026-12-01'}), contextWith(failing));
      expect((json(out)['unavailable'] as List).single['what'], '研讨间等空间');
      expect(out.missing, {DataKind.spaces});
      final past = await runThrough(const SpaceSearchTool(), failing, {'date': '2026-11-01'});
      expect(past.failure, contains('已经过去'));
      final none = await runThrough(const SpaceSearchTool(), failing, {});
      expect(none.failure, contains('date 必填'));
    });
  });

  group('classroom_free', () {
    final term = RoomTerm(code: '2026-2027-1', firstMonday: DateTime(2026, 9, 7), weeks: 18, periods: const [
      RoomPeriod(name: '第一大节', smallPeriods: '01,02', start: 800, end: 930),
      RoomPeriod(name: '第二大节', smallPeriods: '03,04', start: 1000, end: 1130),
    ]);
    const building = BuildingVacancy(id: 'b', name: '公共教学一楼', campus: '中关村', free: 5, total: 40);
    FakeData data() => FakeData(
          term: () async => term,
          onVacancies: (d, i) async => [building, const BuildingVacancy(id: 'c', name: '明德主楼', campus: '中关村', free: 0, total: 30)],
          onFreeRooms: (d, i, b) async => const [FreeRoom(name: '1101', type: '多媒体教室'), FreeRoom(name: '1102', type: '')],
        );

    test('今天不给大节就从下一个没结束的查起，只列有空的楼', () async {
      final out = await const ClassroomFreeTool().run(args({}), contextWith(data()));
      final r = (json(out)['results'] as List).single as Map<String, dynamic>;
      // 现在 10:00，第一大节已经结束。
      expect(r['period'], '第二大节 10:00-11:30');
      expect(r['buildings'], [
        {'name': '公共教学一楼', 'campus': '中关村', 'free': 5},
      ]);
    });

    test('给了楼就列出那栋楼空着的教室', () async {
      final out = await const ClassroomFreeTool().run(args({'building': '公共教学', 'period': 1, 'date': '2026-12-01'}), contextWith(data()));
      final r = (json(out)['results'] as List).single as Map<String, dynamic>;
      expect(r['rooms'], ['1101（多媒体教室）', '1102']);
      expect(out.counts[DataKind.classrooms], 2);
      final row = out.found.single;
      expect((row.label, row.note, row.count, row.details.join(' ')), ('第一大节', '08:00–09:30', 2, '1101 1102'));
    });

    test('不在教学周、大节越界、没有这栋楼时说清楚', () async {
      expect((await runThrough(const ClassroomFreeTool(), data(), {'date': '2027-03-01'})).failure, contains('不在本学期'));
      expect((await runThrough(const ClassroomFreeTool(), data(), {'period': 5})).failure, contains('1 到 2 之间'));
      expect((await runThrough(const ClassroomFreeTool(), data(), {'building': '理工'})).failure, contains('有：公共教学一楼'));
    });
  });

  group('hall_search', () {
    const form = HallFormMatter(id: 1, name: '在读证明（中英文）', departments: ['研究生院'], views: 100, guide: '<p>登录后<b>在线</b>填写。</p>', pcOnly: false);
    const pc = HallFormMatter(id: 2, name: '成绩单打印', departments: ['教务处'], views: 50, guide: '', pcOnly: true);
    final link = HallLinkMatter(id: 3, name: '学生证补办', departments: const [], views: 10, guide: '', url: null);

    test('近义说法也找得到，说明能否在 App 内办与指南摘要，给短编号', () async {
      final refs = RefTable();
      final out = await const HallSearchTool().run(
        args({'query': '在学证明'}),
        contextWith(FakeData(matters: () async => [pc, form, link]), refs: refs),
      );
      final m = (json(out)['matters'] as List).single as Map<String, dynamic>;
      expect(m, {'id': 'm_1', 'name': '在读证明（中英文）', 'departments': '研究生院', 'how': '可以用 hall_fill 填写，用户也可以在 App 中自己填写', 'guide': '登录后在线填写。'});
      expect(refs.get<HallMatter>('m_1', '事项').id, 1);
    });

    test('只能在电脑端办、没有在线入口的分别说明', () async {
      final out = await const HallSearchTool().run(args({'query': '成绩单'}), contextWith(FakeData(matters: () async => [pc, link])));
      expect((json(out)['matters'] as List).single['how'], '只能在电脑上的网页办理');
      final none = await const HallSearchTool().run(args({'query': '学生证'}), contextWith(FakeData(matters: () async => [link])));
      expect((json(none)['matters'] as List).single['how'], contains('没有在线办理入口'));
      final empty = await const HallSearchTool().run(args({'query': '宿舍调换'}), contextWith(FakeData(matters: () async => [link])));
      expect(json(empty)['note'], contains('换更短的关键词'));
    });
  });

  group('hall_status', () {
    HallApplication app(String name, int status, String text) => HallApplication(
          instId: name.length,
          appId: 1,
          name: name,
          status: status,
          statusText: text,
          node: status == 0 ? '学院审核' : null,
          created: DateTime(2026, 11, 20),
          finished: status == 0 ? null : DateTime(2026, 11, 22),
          viewPage: Uri.parse('https://service.ruc.edu.cn/'),
          thirdParty: false,
        );

    test('列出申请的状态与环节，带未读消息', () async {
      final out = await const HallStatusTool().run(
        args({'query': '证明'}),
        contextWith(FakeData(
          applications: () async => [app('在读证明', 0, '办理中'), app('请假', 1, '已办结')],
          counts: () async => const HallCounts(unreadMessages: 1, todo: 0),
          messages: () async => HallMessagePage(messages: [
            HallMessage(id: 1, read: false, kind: '审批通知', text: '你的在读证明申请已通过学院审核', at: DateTime(2026, 11, 21, 9), link: null, instId: null),
          ], total: 1),
        )),
      );
      final result = json(out);
      expect(result['applications'], [
        {'id': 'a_1', 'name': '在读证明', 'status': '办理中', 'ongoing': true, 'step': '学院审核', 'submitted': '2026-11-20'},
      ]);
      expect(result['view'], '<list refs="a_1"/>');
      expect(result['unread_messages'], 1);
      expect((result['latest_unread'] as List).single['text'], contains('学院审核'));
    });

    test('申请取不到时消息照样给出', () async {
      final out = await const HallStatusTool().run(
        args({}),
        contextWith(FakeData(applications: () async => throw _expired, counts: () async => const HallCounts(unreadMessages: 0, todo: 2))),
      );
      final result = json(out);
      expect(result['todo'], 2);
      expect((result['unavailable'] as List).single['what'], '我的申请');
    });
  });

  test('describeFailure：登录失效、二次验证、教务拒绝、预约被拒各有各的下一步', () {
    expect(describeFailure(_expired), contains('重新登录'));
    expect(describeFailure(SecondFactorRequired(portalSystem, Uri(), Uri())), contains('二次身份验证'));
    expect(describeFailure(const JwRejected(message: '不在网上操作时间范围内', code: 'x')), contains('不在网上操作时间范围内'));
    expect(describeFailure(const BookingRejected(message: '访问过于频繁 请稍后再试')), contains('访问过于频繁'));
  });

  test('describeFailure：连不上一个学校网站，说清是这个网站、不让模型说成没网', () {
    final text = describeFailure(const SiteUnreachable(host: 'info.ruc.edu.cn', reason: '连接超时', triedHttps: true));
    expect(text, contains('连不上 info.ruc.edu.cn（连接超时，http 与 https 都试过）'));
    expect(text, contains('不要说成网络不可用'));
    expect(text, contains('句末标上它的编号'));
  });
  // 成长空间 9 处，分布在立德、品园、知行，三类都有；今天是 11 月 30 日（周一）。
  group('space_search 两个平台、几天', () {
    ReserveResource res(int id, String name, String category, String building, (int, int) range) => ReserveResource(
          hallId: 3, id: id, name: name, campus: '中关村校区', building: building,
          address: name.split('-').last, capacity: category == '小型研讨室' ? 8 : 30, department: '',
          category: category, daysAhead: range);
    final resources = [
      res(237, '研讨室-立德公寓310', '小型研讨室', '东南社区', (0, 2)),
      res(238, '研讨室-立德公寓305', '小型研讨室', '东南社区', (0, 2)),
      res(285, '团体活动室-立德公寓224', '大型活动室', '东南社区', (0, 13)),
      res(266, '党建活动室-立德公寓209', '党建活动室', '东南社区', (0, 13)),
      res(290, '研学工坊-立德公寓101', '大型活动室', '东南社区', (0, 13)),
      res(301, '研讨室-品园三楼01', '小型研讨室', '品园社区', (0, 2)),
      res(302, '悦读工坊-品园四楼', '大型活动室', '品园社区', (0, 13)),
      res(320, '研讨室-知行四楼103', '小型研讨室', '知行社区', (0, 2)),
      res(321, '团体活动室-知行四楼', '大型活动室', '知行社区', (0, 13)),
    ];
    ReserveResourceDetail detail(int id) {
      final small = resources.firstWhere((r) => r.id == id).category == '小型研讨室';
      return ReserveResourceDetail(
        id: id, name: '', campus: '', building: '', address: '', capacity: 8, notice: '', subType: 0,
        needsReason: false, needsTeamSize: false, needsCaptcha: false, rangeType: 'd', daysAhead: (0, 13), slotLimit: 2,
        relatedMatterId: small ? 546 : 543,
        // 266 照实测：只有 related_id，表名为空。
        relatedMatterName: id == 266 ? null : small ? '申请表-小型研讨室（备案制）' : '申请表-大型研讨室（审批制）',
      );
    }

    ReserveSlot slot(DateTime d, int hour, {int status = 1, DateTime? opensOn}) => ReserveSlot(
          timeId: hour, date: d, label: '$hour:00-${hour + 1}:00', from: Duration(hours: hour), to: Duration(hours: hour + 1),
          status: status, margin: status == 1 ? 1 : 0, total: 1, opensOn: opensOn);

    final sunday = DateTime(2026, 12, 6);
    final venue = Venue(site: campusSite, id: 'ld', name: '立德楼', floors: 9, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), order: 0, campusId: '');
    final pod = RoomType(venue: venue, id: 'jy', name: '静音舱', order: 0);

    FakeData data({bool full = false, List<(RoomType, DateTime)>? roomCalls, List<int>? catalogCalls, bool openDatesFail = false}) => FakeData(
          reservationList: () async => const [],
          onSchedule: (from, to) async => const [],
          onUseTypes: (_) async => const [UseType(id: 'u1', name: '自习', order: 0)],
          catalog: () async {
            catalogCalls?.add(1);
            return SpaceCatalog(campuses: [CampusGroup(name: '中关村校区', venues: [venue])], failures: const {});
          },
          onRoomTypes: (_) async => [pod],
          onOpenDates: (_) async => openDatesFail
              ? throw const BookingRejected(message: '系统繁忙')
              : [DateTime(2026, 11, 30), DateTime(2026, 12, 1), DateTime(2026, 12, 2)],
          onRooms: (t, d) async {
            roomCalls?.add((t, d));
            return [
              Room(
                type: t, id: 'p1', name: '静音舱 1', address: '', floor: '1', capacity: 1,
                policy: BookPolicy(minDuration: const Duration(minutes: 30), maxDuration: const Duration(hours: 4), minUsers: 1, maxUsers: 1, openDays: 3),
                availability: DayAvailability(date: d, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), slice: const Duration(minutes: 30), blocked: const []),
              ),
            ];
          },
          onExtraFields: (_) async => const [],
          resources: () async => resources,
          orders: () async => const [],
          onSlotsRange: (id, from, to) async => {
            for (var d = from; !d.isAfter(to); d = DateTime(d.year, d.month, d.day + 1))
              d: [
                for (final h in [21, 22])
                  if (full)
                    slot(d, h, status: 3)
                  else if (id == 285 && d == sunday)
                    // 周日这一处还没开放。
                    slot(d, h, status: 5, opensOn: DateTime(2026, 12, 2))
                  else
                    slot(d, h),
              ],
          },
          onCommunityDetail: (id) async => detail(id),
        );

    test('kind=立德：查到立德公寓的成长空间，每个候选写着平台；周六周日一次查完，各带日期', () async {
      final fake = data(roomCalls: []);
      final out = await const SpaceSearchTool().run(
        args({'date': '2026-12-05', 'until': '2026-12-06', 'from': '21:00', 'to': '23:00', 'kind': '立德'}),
        contextWith(fake),
      );
      final result = json(out);
      final candidates = result['candidates'] as List;
      expect({for (final c in candidates) c['place']}, {'团体活动室-立德公寓224', '党建活动室-立德公寓209', '研学工坊-立德公寓101'});
      expect({for (final c in candidates) c['platform']}, {'成长空间'});
      expect(candidates.first['building'], '中关村校区 · 东南社区');
      expect({for (final c in candidates) c['date']}, {'2026-12-05（周六）', '2026-12-06（周日）'});
      // 224 周日还没开放：只有周六那一个。
      expect([for (final c in candidates) if (c['place'] == '团体活动室-立德公寓224') c['date']], ['2026-12-05（周六）']);
      // 一处空间的一天一个编号，周六、周日各一行。
      expect(candidates.map((c) => c['id']).toSet(), hasLength(candidates.length));
      final view = result['view'] as String;
      expect(view, contains('title="12月5日 周六 可约"'));
      expect(view, contains('title="12月6日 周日 可约"'));
      // 一处一次请求，取整段日期；小型研讨室这两天都还没开放，不去问。
      expect({for (final r in fake.slotRangeRequests) r.$1}, {285, 266, 290});
      expect(fake.slotRangeRequests.every((r) => r.$2 == DateTime(2026, 12, 5) && r.$3 == sunday), isTrue);
      // 还没开放的写进 not_open，不当成没空。
      final notOpen = result['not_open'] as Map;
      expect(notOpen['2026-12-05'], contains('成长空间小型研讨室：12月3日起可约'));
      expect(notOpen['2026-12-05'], contains('空间预约只开放含今天在内的 3 天，12月3日起可约'));
      expect(notOpen['2026-12-06'], contains('成长空间大型活动室：12月2日起可约'));
      expect(result.containsKey('note'), isFalse);
    });

    test('空间预约按开放日期查，没开放的日子不逐天请求', () async {
      final calls = <(RoomType, DateTime)>[];
      final out = await const SpaceSearchTool().run(
        args({'date': '2026-12-05', 'until': '2026-12-06', 'platform': '空间预约'}),
        contextWith(data(roomCalls: calls)),
      );
      expect(calls, isEmpty);
      final result = json(out);
      expect(result.containsKey('candidates'), isFalse);
      expect(result.containsKey('note'), isFalse, reason: '没开放不是约满');
      expect((result['not_open'] as Map).keys, ['2026-12-05', '2026-12-06']);
      expect((result['not_open'] as Map)['2026-12-06'], '空间预约只开放含今天在内的 3 天，12月4日起可约');
    });

    test('platform=成长空间 不去请求空间预约；超过 4 处时全部查到', () async {
      final catalogCalls = <int>[];
      final fake = data(catalogCalls: catalogCalls);
      final out = await const SpaceSearchTool().run(
        args({'date': '2026-12-01', 'from': '21:00', 'platform': '成长空间'}),
        contextWith(fake),
      );
      expect(catalogCalls, isEmpty);
      final result = json(out);
      expect(fake.slotRangeRequests, hasLength(9));
      expect(result.containsKey('not_checked'), isFalse);
      expect(result.containsKey('unavailable'), isFalse, reason: '${result['unavailable']}');
      expect(result['candidates'] as List, hasLength(9));
    });

    test('成长空间候选带类别与审批制还是备案制；表名为空按类别判断', () async {
      final refs = RefTable();
      final out = await const SpaceSearchTool().run(
        args({'date': '2026-12-01', 'from': '21:00', 'kind': '成长空间'}),
        contextWith(data(), refs: refs),
      );
      final byPlace = {for (final c in json(out)['candidates'] as List) c['place']: c};
      expect(byPlace['研讨室-立德公寓310']['category'], '小型研讨室');
      expect(byPlace['研讨室-立德公寓310']['approval'], startsWith('备案制'));
      expect(byPlace['团体活动室-立德公寓224']['approval'], startsWith('审批制'));
      expect(byPlace['党建活动室-立德公寓209']['category'], '党建活动室');
      expect(byPlace['党建活动室-立德公寓209']['approval'], startsWith('审批制'));
      // 卡片上的行：平台名，审批制再标「需审批」。
      final items = out.items.values.whereType<SpaceItem>().toList();
      expect(items.every((i) => i.platform == SpacePlatform.community), isTrue);
      expect([for (final i in items) if (i.needsApproval) i.place], isNot(contains('研讨室-立德公寓310')));
      expect([for (final i in items) if (i.needsApproval) i.place], contains('党建活动室-立德公寓209'));
      final link = refs.get<AppLink>(byPlace['党建活动室-立德公寓209']['id'] as String, '空间') as CommunityLink;
      expect(link.category, '党建活动室');
    });

    test('开放日期取不到：这类空间写进 missing，不当成没空', () async {
      final calls = <(RoomType, DateTime)>[];
      final out = await const SpaceSearchTool().run(
        args({'date': '2026-12-01', 'until': '2026-12-02', 'platform': '空间预约'}),
        contextWith(data(roomCalls: calls, openDatesFail: true)),
      );
      final result = json(out);
      expect(calls, isEmpty);
      expect((result['unavailable'] as List).single['what'], '立德楼 · 静音舱 的开放日期');
      expect(result.containsKey('note'), isFalse);
      expect(result.containsKey('candidates'), isFalse);
    });

    test('开放的日子逐天查，空间预约的候选写着平台与场馆', () async {
      final calls = <(RoomType, DateTime)>[];
      final out = await const SpaceSearchTool().run(
        args({'date': '2026-12-01', 'until': '2026-12-02', 'from': '19:00', 'to': '21:00', 'platform': '空间预约'}),
        contextWith(data(roomCalls: calls)),
      );
      expect([for (final c in calls) c.$2], [DateTime(2026, 12, 1), DateTime(2026, 12, 2)]);
      final candidates = json(out)['candidates'] as List;
      expect([for (final c in candidates) c['date']], ['2026-12-01（周二）', '2026-12-02（周三）']);
      expect({for (final c in candidates) c['platform']}, {'空间预约'});
      expect(candidates.first['building'], '立德楼');
      expect(out.items.values.whereType<SpaceItem>().every((i) => i.platform == SpacePlatform.rooms), isTrue);
    });

    test('查过的全约满了才写「都约满了」', () async {
      final out = await const SpaceSearchTool().run(
        args({'date': '2026-12-01', 'from': '21:00', 'platform': '成长空间'}),
        contextWith(data(full: true)),
      );
      final result = json(out);
      expect(result.containsKey('candidates'), isFalse);
      expect(result['note'], '查过的空间这段时间都约满了');
    });

    test('until 与 date 最多跨 7 天，不能早于 date', () async {
      final fake = data();
      expect((await runThrough(const SpaceSearchTool(), fake, {'date': '2026-12-01', 'until': '2026-12-08'})).failure, contains('7 天'));
      expect((await runThrough(const SpaceSearchTool(), fake, {'date': '2026-12-02', 'until': '2026-12-01'})).failure, contains('until'));
      expect((await runThrough(const SpaceSearchTool(), fake, {'date': '2026-12-01', 'platform': '图书馆'})).failure, contains('platform'));
    });
  });
}
