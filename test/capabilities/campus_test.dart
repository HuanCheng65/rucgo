import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/campus/common.dart';
import 'package:rucgo/capabilities/campus/academic.dart';
import 'package:rucgo/capabilities/campus/card.dart';
import 'package:rucgo/capabilities/campus/life.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/canteen.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/repair.dart';
import 'package:rucgo/state/sports.dart';
import 'package:rucgo/systems/canteen/canteen.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/systems/sports/traffic.dart';
import 'package:rucgo/systems/undergraduate/free_rooms.dart';

class _Caller implements CapabilityCaller {
  _Caller(this.scopes);

  @override
  String get id => 'test';
  @override
  String get name => 'test';
  @override
  final Set<String> scopes;

  @override
  Future<bool> confirm(Capability capability, String summary) async => true;
}

void main() {
  late ProviderContainer container;
  late CapabilityRegistry registry;
  final caller = _Caller({'crowd:read', 'repair:read', 'notices:read', 'academic:read'});

  setUp(() {
    container = ProviderContainer(retry: (_, _) => null, overrides: [
      roomTermProvider.overrideWith((ref) async => RoomTerm(
            code: '2026-2027-1',
            firstMonday: DateTime(2026, 9, 7),
            weeks: 18,
            periods: const [
              RoomPeriod(name: '第一大节', smallPeriods: '01,02', start: 800, end: 930),
              RoomPeriod(name: '第二大节', smallPeriods: '03,04', start: 1000, end: 1130),
            ],
          )),
      vacanciesProvider.overrideWith((ref, key) async => [
            BuildingVacancy(id: 'j2', name: '公共教学二楼', campus: '中关村校区', free: 3 + key.$2, total: 40),
            const BuildingVacancy(id: 'j3', name: '公共教学三楼', campus: '中关村校区', free: 1, total: 30),
          ]),
      freeRoomsProvider.overrideWith((ref, key) async => [FreeRoom(name: '${key.$3.name}2101', type: '多媒体教室')]),
      venueTrafficProvider.overrideWith((ref) async => const [
            SiteTraffic(
                site: TrafficSite(id: 1, name: '游泳馆', venue: '世纪馆'), inside: 42, today: null, hours: {}, days: []),
          ]),
      canteenCampusProvider.overrideWith((ref, campus) async => CanteenBoard(
            windowStart: '11:00',
            windowEnd: '11:30',
            updatedAt: DateTime(2026, 12, 12, 11, 20),
            places: [
              CanteenPlace(name: campus == Campus.tongzhou ? '通州食堂' : '中区食堂', current: 90, peak: 100),
            ],
          )),
      repairTicketsProvider.overrideWith((ref) async => throw StateError('当前身份不能报修')),
      noticeDetailProvider.overrideWith((ref, id) async => NoticeDetail(
            id: id,
            articleId: 1,
            title: '寒假安排',
            org: '学生处',
            publishedAt: DateTime(2026, 12, 1, 9),
            categories: const [],
            visitCount: 3,
            contentHtml: '<p>第一段</p>\n\n\n<p>第二段<br>续</p>',
            attachments: [NoticeAttachment(name: '附件.pdf', url: Uri.parse('https://example.com/a.pdf'))],
          )),
    ]);
    final data = CampusData(() async => container);
    registry = CapabilityRegistry([
      ...academicCapabilities(data),
      ...cardCapabilities(data),
      ...lifeCapabilities(data),
    ]);
  });
  tearDown(() => container.dispose());

  test('只读能力都是 read，名字不重复且都带 scope', () {
    final all = [
      ...academicCapabilities(CampusData(() async => container)),
      ...cardCapabilities(CampusData(() async => container)),
      ...lifeCapabilities(CampusData(() async => container)),
    ];
    expect(all.length, greaterThanOrEqualTo(20));
    for (final c in all) {
      expect(c.consequence, Consequence.read, reason: c.name);
      expect(c.scope, contains(':read'), reason: c.name);
    }
    expect(all.map((c) => c.name).toSet().length, all.length);
  });

  test('空闲教室：默认各楼空几间，给楼名才列教室；学期外报 not_available', () async {
    final all = await registry.call('academic.rooms.free', {'date': '2026-12-14', 'period': 2}, caller) as Map;
    expect(all['period'], {'index': 2, 'name': '第二大节', 'start': '10:00', 'end': '11:30'});
    expect((all['periods'] as List).length, 2);
    expect(all['buildings'], [
      {'name': '公共教学二楼', 'campus': '中关村校区', 'free': 4, 'total': 40},
      {'name': '公共教学三楼', 'campus': '中关村校区', 'free': 1, 'total': 30},
    ]);
    expect(all['rooms'], isNull);

    final one = await registry.call('academic.rooms.free', {'date': '2026-12-14', 'period': 1, 'building': '教学三'},
        caller) as Map;
    expect(one['rooms'], [
      {'name': '公共教学三楼2101', 'type': '多媒体教室'},
    ]);

    await expectLater(registry.call('academic.rooms.free', {'date': '2026-08-01'}, caller),
        throwsA(isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.notAvailable)));
    await expectLater(registry.call('academic.rooms.free', {'date': '2026-12-14', 'period': 3}, caller),
        throwsA(isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.invalid)));
    await expectLater(
        registry.call('academic.rooms.free', {'date': '2026-12-14', 'building': '图书馆'}, caller),
        throwsA(isA<CapabilityError>().having((e) => e.message, 'message', contains('公共教学二楼'))));
  });

  test('人流换成对外的写法', () async {
    expect(await registry.call('sports.crowd.get@1', null, caller), [
      {'site': '游泳馆', 'venue': '世纪馆', 'inside': 42, 'today': null},
    ]);
    final canteens = await registry.call('canteen.crowd.get@1', {'campus': 'tongzhou'}, caller) as Map;
    expect(canteens['updatedAt'], '2026-12-12T11:20:00');
    expect(canteens['places'], [
      {'name': '通州食堂', 'current': 90, 'peak': 100, 'crowding': 'packed'},
    ]);
  });

  test('参数不对报 invalid，身份没有的一项报 not_available', () async {
    await expectLater(registry.call('canteen.crowd.get@1', {'campus': 'mars'}, caller),
        throwsA(isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.invalid)));
    await expectLater(registry.call('repair.tickets.list@1', null, caller),
        throwsA(isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.notAvailable)));
  });

  test('取数依赖没装上时报错误码，不把异常原文交给应用', () async {
    final e = await registry
        .call('card.account.get@1', null, _Caller({'card:read'}))
        .then<Object?>((_) => null, onError: (Object e) => e);
    expect(e, isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.notAvailable));
    expect((e! as CapabilityError).message, isNot(contains('ProviderScope')));
  });

  test('没声明的权限不给', () async {
    await expectLater(registry.call('card.account.get@1', null, caller),
        throwsA(isA<CapabilityError>().having((e) => e.code, 'code', CapabilityError.denied)));
  });

  test('通知全文去掉排版', () async {
    final notice = await registry.call('notices.get@1', {'id': 7}, caller) as Map;
    expect(notice['title'], '寒假安排');
    expect(notice['text'], isNot(contains('<')));
    expect(notice['text'], contains('第一段'));
    expect(notice['attachments'], [
      {'name': '附件.pdf', 'url': 'https://example.com/a.pdf'},
    ]);
  });
}
