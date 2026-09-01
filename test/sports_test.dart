import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/sports/sports.dart';

Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/$name.json').readAsStringSync());

/// 2026-09-01 从 cgyy 的公开接口取下的真实响应，只留了四个有代表性的场地。
List<SportsSite> _sites() {
  final grouped = sportsObject(_fixture('sports_sites'))['venueSiteInfo'] as Map;
  return [
    for (final rows in grouped.values)
      for (final row in rows as List)
        SportsSite.fromJson(row as Map<String, dynamic>),
  ];
}

/// **这一份不是抓下来的响应，是按真机上读到的结构装配的。**
///
/// 时段表要会话才拿得到，而调试页对成功响应只显示 80 个字符（响应体里带着姓名与
/// 手机号）。字段名、类型与嵌套关系来自真机打印的结构，状态取值来自前端包里的
/// `RESERVATION_STATUS = {FREE:1, DISABLED:2, RESERVATION:3, RESERVED:4}`——
/// 两样都不是猜的，编的只有具体数值与排列。
SportsDay _day() =>
    SportsDay.fromJson(sportsObject(_fixture('sports_day')), '2026-09-03');

void main() {
  group('场地清单', () {
    test('按真实响应解析', () {
      final byName = {for (final s in _sites()) s.name: s};

      expect(byName.keys, containsAll(['主馆羽毛球', '泳池', '田径场', '拳道馆健身房']));
      expect(byName['主馆羽毛球']!.venueName, '世纪馆');
      expect(byName['主馆羽毛球']!.campusName, '中关村校区');
      expect(byName['主馆羽毛球']!.sportName, '羽毛球');
    });

    test('场地标识取 id，不取 siteId', () {
      // 这个接口里每一条的 siteId 都是 null，而 id 才是 day/info 要的
      // venueSiteId。取错了每次都会问到同一个不存在的场地。
      final badminton = _sites().firstWhere((s) => s.name == '主馆羽毛球');

      expect(badminton.id, 1);
    });

    test('不开放预约的场地照样列出来，只是标着不可约', () {
      // 41 个场地里有 15 个如此（室外场地、更衣室）。悄悄滤掉会让人以为它不存在，
      // 而它在网页上是看得见的。
      final track = _sites().firstWhere((s) => s.name == '田径场');

      expect(track.bookable, isFalse);
    });

    test('要会员卡与线下购票是两件事', () {
      final byName = {for (final s in _sites()) s.name: s};

      // 泳池两样都占：要卡，也在现场付。
      expect(byName['泳池']!.needsMemberCard, isTrue);
      expect(byName['泳池']!.offlineTicket, isTrue);
      // 羽毛球只是线下购票，不要卡。
      expect(byName['主馆羽毛球']!.needsMemberCard, isFalse);
      expect(byName['主馆羽毛球']!.offlineTicket, isTrue);
    });

    test('钱不进预约流程', () {
      // 41 个场地全部 isTimePay=0、isFee 为空，所以模型里根本没有费用字段。
      // 这条用例守的是那个判断——真出现按次收费，它会先在这里露出来。
      final raw = sportsObject(_fixture('sports_sites'))['venueSiteInfo'] as Map;
      for (final rows in raw.values) {
        for (final row in rows as List) {
          final site = row as Map<String, dynamic>;
          expect(site['isTimePay'], 0, reason: '${site['siteName']}');
          expect(site['isFee'], isNull, reason: '${site['siteName']}');
        }
      }
    });
  });

  group('时段表', () {
    test('时段按起始时刻排序，服务端给的顺序不作数', () {
      // 装配用的那份里 09:00 排在 08:00 前面，与真机上见到的一样乱。
      final slots = _day().slots;

      expect(slots.map((s) => s.label), ['08:00-09:00', '09:00-10:00']);
      expect(slots.first.from, const Duration(hours: 8));
    });

    test('单元格按时段标识挂在每一行上', () {
      final first = _day().spaces.first;

      expect(first.name, '1号');
      expect(first.cells.keys, containsAll([15112, 15113]));
      expect(first.cells[15112]!.status, SportsCell.free);
    });

    test('不在时段清单里的数字键不当成时段', () {
      // 行上除了时段还有 id、venueSiteId 这些普通字段，靠「键名是数字」来分，
      // 服务端哪天加一个数字键名的字段就会被当成时段。以 spaceTimeInfo 为准。
      final second = _day().spaces[1];

      expect(second.cells.keys, [15112]);
      expect(second.cells.containsKey(99999), isFalse);
    });

    test('约满的格子状态仍是空闲，不能只看状态', () {
      // 判据照抄网页：reservationStatus === FREE **且** alreadyNum < 总数。
      // 只看状态会把已经约满的说成可约——这是一格允许多人时才露出来的错。
      final day = _day();
      final cells = day.spaces.first.cells;

      expect(day.totalPerSlot, 1);
      expect(cells[15112]!.status, SportsCell.free);
      expect(day.isBookable(cells[15112]!), isTrue);

      expect(cells[15113]!.status, SportsCell.free, reason: '状态一样是空闲');
      expect(cells[15113]!.alreadyNum, 1);
      expect(day.isBookable(cells[15113]!), isFalse, reason: '但已经约满了');
    });

    test('停用的格子不可约，并且记着被占用', () {
      final cell = _day().spaces[1].cells[15112]!;

      expect(cell.status, 2);
      expect(cell.takenUp, isTrue);
      expect(_day().isBookable(cell), isFalse);
    });

    test('带回下单要用的令牌与可提前天数', () {
      final day = _day();

      expect(day.token, isNotEmpty);
      expect(day.advanceDays, 3);
    });

    test('问的那天不在返回里就抛出，不交出一张空表', () {
      // 交空表的话，界面显示的是「这天没有场地」，而真相是接口形状变了。
      expect(() => SportsDay.fromJson(sportsObject(_fixture('sports_day')),
          '2026-09-09'), throwsA(isA<FormatException>()));
    });
  });

  group('时刻', () {
    test('解析 HH:mm', () {
      expect(parseClock('08:30'), const Duration(hours: 8, minutes: 30));
    });

    test('读不出来就抛，不给默认值', () {
      // 时段读错一位，人就会在错误的时间去。
      for (final bad in ['上午', '8', '', '八点:三十']) {
        expect(() => parseClock(bad), throwsA(isA<FormatException>()),
            reason: bad);
      }
    });
  });

  group('信封', () {
    test('code 200 才是成功', () {
      expect(sportsObject({'code': 200, 'message': 'OK', 'data': <String, dynamic>{}}),
          isEmpty);
    });

    test('拒绝的文字原样示人', () {
      // 没买会员卡、超出可约天数，服务端都靠这句话说明，它要直接给用户看。
      expect(
        () => parseSportsEnvelope(
            {'code': 250, 'message': '参数错误，randCodeKey 不能为空', 'data': null}),
        throwsA(isA<SportsRejected>()
            .having((e) => '$e', 'toString', '参数错误，randCodeKey 不能为空')
            .having((e) => e.code, 'code', 250)),
      );
    });

    test('data 形状不符时抛出，而不是当作空', () {
      expect(() => sportsObject({'code': 200, 'message': 'OK', 'data': null}),
          throwsA(isA<FormatException>()));
    });
  });
}
