// 对话记录里各类数据的写法：每一类都填满所有字段，记下、过一遍 JSON、读回、再记一次，
// 两次记下的要一样。新加一类或给一类加了字段，在这里补上它的样例。
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/campus/session.dart';
import 'package:rucgo/agent/places/amap_route.dart';
import 'package:rucgo/agent/places/campus_places.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/views.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/systems/reserve/reserve.dart' show ReserveApproval;
import 'package:rucgo/systems/visitor/visitor.dart' show VisitorStatus;

Map<String, dynamic> _json(Object? v) => jsonDecode(jsonEncode(v)) as Map<String, dynamic>;

final _at = DateTime(2026, 12, 11, 14, 30);
final _notice = Notice(
  id: 1,
  articleId: 2,
  title: '关于期末考试安排的通知',
  org: '教务处',
  publishedAt: _at,
  pinned: true,
  read: false,
  external: Uri.parse('https://example.com/a'),
);
const _form = HallFormMatter(id: 3, name: '在读证明', departments: ['教务处', '学生处'], views: 9, guide: '<p>指南</p>', pcOnly: true);
final _link = HallLinkMatter(id: 4, name: '离校', departments: const ['学生处'], views: 1, guide: '', url: Uri.parse('https://v.ruc.edu.cn/x'));
const _reserve = HallReserveMatter(id: 5, name: '成长空间', departments: [], views: 2, guide: '', sourceType: 1, listed: true);
final _transit = TransitRoute(
  taxiFee: '35',
  plans: [
    TransitPlan(
      seconds: 1800,
      meters: 9000,
      walkMeters: 600,
      fee: '3',
      night: true,
      legs: [
        const WalkLeg(meters: 300, seconds: 240, points: [LngLat(116.3, 39.9), LngLat(116.31, 39.91)]),
        const RideLeg(
          line: '地铁4号线',
          toward: '安河桥北',
          subway: true,
          from: '人民大学',
          to: '西直门',
          stops: 3,
          seconds: 600,
          points: [LngLat(116.32, 39.92)],
          entrance: 'A口',
          exit: 'B口',
          firstAt: '05:10',
          lastAt: '23:30',
        ),
      ],
    ),
  ],
);
final _weather = AmapWeather(
  area: '海淀区',
  adcode: '110108',
  reportedAt: '2026-12-11 14:00:00',
  now: const WeatherNow(weather: '晴', temperature: '3', humidity: '20', windDirection: '北', windPower: '≤3'),
  days: [WeatherDay(date: DateTime(2026, 12, 11), dayWeather: '晴', nightWeather: '多云', high: '5', low: '-4', dayWind: '北', dayPower: '1-3')],
);

final List<ViewItem> _items = [
  CourseItem(CourseEntry(name: '数据结构', location: '公教二 2101', from: _at, to: _at.add(const Duration(hours: 2)), tint: 3)),
  EventItem(title: '组会', place: '理工楼', from: _at, to: _at.add(const Duration(hours: 1)), allDay: false),
  const ExamItem(course: '高等数学', time: '1月8日 9:00-11:00', place: '明德楼', seat: '12'),
  ReservationItem(place: '立德 309', status: '已预约', date: DateTime(2026, 12, 12), from: const Duration(hours: 19), to: const Duration(hours: 21), periodText: '19:00-21:00'),
  SpaceItem(
    place: '图书馆 · 研讨间 A',
    date: DateTime(2026, 12, 12),
    free: const [(Duration(hours: 9), Duration(hours: 11))],
    platform: SpacePlatform.community,
    approval: ReserveApproval.approval,
    category: '小型研讨室',
    people: '1-6 人',
    address: '品园 3 楼',
    page: const CommunityLink(7, '研讨室', category: '小型研讨室'),
  ),
  const GradeItem(term: '2026 秋', row: GradeRow(course: '线性代数', credits: 3.5, score: '92')),
  const BalanceItem(8640),
  const PowerItem(dorm: '品园 3-101', kwh: 12.5),
  NoticeItem(_notice),
  PageItem(CampusPage(url: Uri.parse('https://jw.ruc.edu.cn/a.pdf'), title: '校历', site: '本科生院', date: _at, attachment: true)),
  FigureItem(
    image: CampusImage(url: Uri.parse('https://x/a.png'), label: '全景图', source: '校园风光', page: Uri.parse('https://x/p')),
    bytes: Uint8List.fromList([1, 2, 3]),
    width: 640,
    height: 480,
  ),
  const PlaceItem(name: '清真餐厅', location: LngLat(116.31, 39.97), kind: '食堂', detail: '中区食堂一楼', tel: '010-1', openToday: '06:30-21:00', distance: '约 180 米'),
  RouteItem(
    to: const LngLat(116.31, 39.97),
    toName: '西直门',
    from: const LngLat(116.30, 39.96),
    fromName: '东门',
    paths: const [AmapPath(mode: TravelMode.walk, meters: 800, seconds: 600, points: [LngLat(116.3, 39.9)], steps: ['向北走'])],
    transit: _transit,
  ),
  WeatherItem(_weather),
  const MatterItem(_form),
  MatterItem(_link),
  const MatterItem(_reserve),
  ApplicationItem(HallApplication(
    instId: 1,
    appId: 2,
    name: '在读证明',
    status: 2,
    statusText: '已完成',
    node: '审批人',
    created: _at,
    finished: _at,
    viewPage: Uri.parse('https://service.ruc.edu.cn/v'),
    thirdParty: true,
    revocable: true,
  )),
  ActivityItem('讲座', begin: _at, end: _at.add(const Duration(hours: 2)), place: '逸夫会堂'),
  VisitorItem(visitors: '张三', from: _at, to: _at, campus: '中关村', status: VisitorStatus.valid),
  const EvaluationItem(course: '数据结构', teacher: '李老师', progress: EvaluationProgress.saved, score: '95'),
];

final List<StepTopic> _topics = [
  DayTopic(_at, _at),
  ExamsTopic(_at, _at),
  const GradesTopic(),
  const CampusSearchTopic('考试', site: '本科生院'),
  const CampusReadTopic('通知'),
  const CampusImageTopic('全景'),
  CardTopic(month: DateTime(2026, 11)),
  const CreditProgressTopic(),
  const CourseWorkTopic('数据库'),
  const CourseSearchTopic('数据'),
  const FinanceTopic(),
  const CrowdTopic(),
  const ExternalTopic('高德', 'maps_weather'),
  const PlaceSearchTopic('打印店'),
  const RouteTopic('西直门', TravelMode.transit),
  const WeatherTopic('海淀'),
  SpacesTopic(_at),
  ClassroomsTopic(_at, building: '立德楼', period: 7),
  const HallSearchTopic('证明'),
  const HallStatusTopic(),
  const SpaceBookTopic('立德 309'),
  const BookingCancelTopic(listing: true),
  const HallFillTopic('在读证明'),
  const HallSubmitTopic('在读证明'),
  const MemorySaveTopic('常去图书馆'),
  const MemorySearchTopic('图书馆'),
  const MemoryDeleteTopic(),
  const ConversationSearchTopic('上次'),
  const AskTopic(),
  const ActivitySearchTopic(scope: 'upcoming', query: '讲座'),
  const ActivityJoinTopic('讲座'),
  const VisitorBookTopic(listing: true),
  const CardLossTopic(unloss: true),
  const EvaluationFillTopic(listing: true),
  const EvaluationSubmitTopic(),
  const TaskCreateTopic('每周约研讨间'),
  const TaskNoteTopic(),
  const TaskDoneTopic(),
  const TaskCancelTopic(listing: true),
  const ArchivedTopic('查询校园卡'),
  const UnknownTopic(),
];

void main() {
  test('组件引用的数据：每一类记下、读回、再记一次都一样', () {
    final files = <String, Uint8List>{};
    for (final item in _items) {
      if (item is FigureItem) files[item.file] = item.bytes;
      final first = _json(item.toJson());
      final back = ViewItem.fromJson(first, image: (f) => files[f]);
      expect(back.runtimeType, item.runtimeType, reason: '$first');
      expect(_json(back!.toJson()), first, reason: '${item.runtimeType}');
    }
    // 每个类都有样例。
    expect({for (final i in _items) i.toJson()!['type']}, hasLength(19));
  });

  test('图的文件没了：这一张不画', () {
    final figure = _items.whereType<FigureItem>().single;
    expect(ViewItem.fromJson(_json(figure.toJson()), image: (_) => null), isNull);
  });

  test('一步查了什么：每一种记下、读回都一样', () {
    for (final topic in _topics) {
      final first = _json(topic.toJson());
      final back = StepTopic.fromJson(first);
      expect(back.runtimeType, topic.runtimeType, reason: '$first');
      expect(_json(back.toJson()), first);
    }
    expect({for (final t in _topics) t.toJson()['k']}, hasLength(_topics.length));
  });

  test('入口与只供看的卡：记下、读回都一样；空间预约的房间记成服务页入口', () {
    final links = <AppLink>[
      const FeatureLink('grades'),
      const TimetableLink(13),
      const CardLink(),
      const PayCodeLink(),
      NoticeLink(_notice),
      const MatterLink(_form),
      const CommunityLink(7, '研讨室', category: '小型'),
      WebLink(Uri.parse('https://x'), '网页'),
    ];
    for (final link in links) {
      final first = _json(link.toJson());
      expect(_json(AppLink.fromJson(first)!.toJson()), first);
    }
    final cards = <DisplayCard>[
      CoursesCard(day: _at, courses: [CourseEntry(name: 'a', location: 'b', from: _at, to: _at, tint: 1)], notes: const ['调课']),
      const GradesCard(term: '秋', rows: [GradeRow(course: 'a', credits: 2, score: '90')], gpa: '3.9', pending: ['b'], mayBeWithheld: true),
      const BalanceCard(balance: 100, dorm: '品园', kwh: 3.5),
      const LocationOffCard(),
    ];
    for (final card in cards) {
      final first = _json(card.toJson());
      expect(_json(DisplayCard.fromJson(first)!.toJson()), first);
    }
  });
}
