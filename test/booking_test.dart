import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/ui/booking/room_timeline.dart';

/// 真实响应，2026-09-01 从浏览器里已登录的空间预约系统抓下来的。
Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/$name.json').readAsStringSync());

/// 标识只在站点内唯一，所以每个模型都得带着自己出自哪个站点。样本取自图书馆
/// 那一份，除非文件名另有说明。
List<Venue> _venues([String fixture = 'booking_venues', BookingSite? site]) =>
    parseBookingList(_fixture(fixture),
        (json) => Venue.fromJson(json, site ?? librarySite));

List<RoomType> _types() => parseBookingList(_fixture('booking_room_types'),
    (json) => RoomType.fromJson(json, _venues().first));

List<Room> _rooms() => parseBookingPage(
    _fixture('booking_rooms'), (json) => Room.fromJson(json, _types().first));

void main() {
  group('场馆', () {
    test('按真实响应解析', () {
      final venues = _venues();

      expect(venues, hasLength(2));
      expect(venues.map((v) => v.name), ['图书馆', '藏书馆']);
      expect(venues.first.floors, 5);
    });

    test('开放时刻是从零点起算的分钟数，不是时间串', () {
      // 服务端给的是 480 与 1320 这样的整数。换算若留给界面层，每个用到的地方都
      // 要各写一遍，早晚有一处写错。
      final library = _venues().first;

      expect(library.opensAt, const Duration(hours: 8));
      expect(library.closesAt, const Duration(hours: 22));
    });
  });

  group('标识', () {
    test('同一套接口里数字与字符串两种写法都要认', () {
      // getVenueList 给的 id 是数字，getRoomList 给的是字符串。都是十九位的雪花
      // 号，服务端显然是为躲开 JavaScript 的精度问题才改的，但没改干净。
      final venue = _venues().first;
      final type = _types().first;

      expect(venue.id, '1931943008868405248', reason: '来自数字');
      expect(type.id, '1963791417223876608', reason: '来自字符串');
      expect(type.venue.id, venue.id, reason: '两种写法要能相等比较');
    });

    test('既不是数字也不是字符串时抛出', () {
      expect(() => readId(null), throwsA(isA<FormatException>()));
    });

    test('整数字段同样两种写法都要认', () {
      // 容纳人数在图书馆那份是数字 3，在校园那份是字符串 "1"。硬转抛出的类型错
      // 只说「String 不是 int」，读不出是哪个字段。
      expect(readInt(3, 'galleryful'), 3);
      expect(readInt('1', 'galleryful'), 1);
    });

    test('整数字段读不出数字时报出字段名', () {
      expect(
        () => readInt('三', 'galleryful'),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'message', contains('galleryful'))),
      );
    });
  });

  group('房间', () {
    List<Room> rooms() => _rooms();

    test('按真实响应解析分页信封', () {
      final list = rooms();

      expect(list, hasLength(4));
      expect(list.first.name, '5-01学习室');
      expect(list.first.address, '图书馆5层');
      expect(list.first.capacity, 3);
    });

    test('预约规则以时长表示', () {
      final policy = rooms().first.policy;

      expect(policy.minDuration, const Duration(minutes: 30));
      expect(policy.maxDuration, const Duration(hours: 4));
      expect(policy.minUsers, 1);
      expect(policy.maxUsers, 3);
      expect(policy.openDays, 3);
    });

    test('可约判断按区间相交，不按端点相等', () {
      // 抓样本时是 13:39，08:00 到 14:00 全在不可约之列。
      final day = rooms().first.availability;

      expect(day.isFree(const Duration(hours: 9), const Duration(hours: 10)),
          isFalse);
      expect(
          day.isFree(const Duration(hours: 8, minutes: 45),
              const Duration(hours: 9, minutes: 15)),
          isFalse,
          reason: '跨在两个不可约段之间也算不可约');
      expect(
          day.isFree(const Duration(hours: 15), const Duration(hours: 16)),
          isTrue);
    });

    test('相邻时段首尾相接不算相交', () {
      // 不可约段是左闭右开的：[480,510) 与 [510,540) 相邻而不重叠。若判成相交，
      // 整条时间轴会连成一片，所有时段都变成不可约。
      final day = rooms().first.availability;

      expect(day.isFree(const Duration(hours: 19), const Duration(hours: 19, minutes: 30)),
          isTrue,
          reason: '19:30 起才不可约，19:00–19:30 应当可约');
    });

    test('返回的天数不是一天就抛出，而不是取第一条', () {
      // 请求里 selectDate 只传一天。静默取第一条会让界面显示另一天的空闲情况，
      // 那种错很难被发现。
      final raw = asJsonObject(
          File('test/fixtures/booking_rooms.json').readAsStringSync());
      final room = ((raw['data'] as Map)['pageList'] as List).first
          as Map<String, dynamic>;
      final twoDays = {
        ...room,
        'roomTimeSliceDtoList': [
          ...room['roomTimeSliceDtoList'] as List,
          ...room['roomTimeSliceDtoList'] as List,
        ],
      };

      expect(() => Room.fromJson(twoDays, _types().first),
          throwsA(isA<FormatException>()));
    });
  });

  group('时间轴', () {
    DayAvailability day() => _rooms().first.availability;

    test('把零散的可约格并成连续区间', () {
      // 抓样本时是 13:39，不可约的是 08:00–14:00 与 19:30–22:00，中间连成一段。
      // 并不起来的话界面会写成十一段各半小时，读的人反而看不出有整块时间。
      expect(intervalsText(freeIntervals(day())), '14:00–19:30');
    });

    test('最早可约取第一段的起点', () {
      expect(earliestFree(day()), const Duration(hours: 14));
    });

    test('全被占满时没有区间，也没有最早可约', () {
      final full = DayAvailability(
        date: DateTime(2026, 9, 1),
        opensAt: const Duration(hours: 8),
        closesAt: const Duration(hours: 10),
        slice: const Duration(minutes: 30),
        blocked: [
          (from: const Duration(hours: 8), to: const Duration(hours: 10))
        ],
      );

      expect(freeIntervals(full), isEmpty);
      expect(earliestFree(full), isNull);
    });

    test('中间被挖掉一段就分成两段，不会连成一片', () {
      final split = DayAvailability(
        date: DateTime(2026, 9, 1),
        opensAt: const Duration(hours: 8),
        closesAt: const Duration(hours: 11),
        slice: const Duration(minutes: 30),
        blocked: [
          (from: const Duration(hours: 9), to: const Duration(hours: 10))
        ],
      );

      expect(intervalsText(freeIntervals(split)), '08:00–09:00、10:00–11:00');
    });
  });

  group('我的预约', () {
    List<Reservation> records() => parseBookingPage(
        _fixture('booking_reservations'),
        (json) => Reservation.fromJson(json, librarySite));

    test('按真实记录解析', () {
      final list = records();

      expect(list, hasLength(1));
      expect(list.first.roomName, '5-02学习室');
      expect(list.first.date, DateTime(2026, 9, 1));
      expect(list.first.from, const Duration(hours: 17, minutes: 30));
      expect(list.first.to, const Duration(hours: 20, minutes: 30));
    });

    test('起止时间与下单时一样是分钟数', () {
      // 记录里的 begin/end 是 1050 与 1230。这与 saveReservation 的表示法一致，
      // 但与房间清单里那套 disableTime 的区间不是一回事，别混用。
      final record = records().first;

      expect(record.from.inMinutes, 1050);
      expect(record.to.inMinutes, 1230);
    });

    test('状态文字照抄服务端，不自己映射', () {
      // status 只见过 0，其余取值未实测。自己写一张映射表只能靠猜，猜错就是把
      // 一条记录的状态说反；服务端已经给了现成的话。
      final record = records().first;

      expect(record.statusText, '已预约');
      expect(record.signText, '未签到');
      expect(record.active, isTrue);
    });

    test('状态码非 0 就不给取消入口', () {
      final raw = asJsonObject(
          File('test/fixtures/booking_reservations.json').readAsStringSync());
      final row = ((raw['data'] as Map)['pageList'] as List).first
          as Map<String, dynamic>;

      final cancelled =
          Reservation.fromJson({...row, 'status': 1}, librarySite);
      expect(cancelled.active, isFalse);
    });
  });

  group('信封', () {
    test('可约日期只放出三天', () {
      final dates = parseBookingDates(_fixture('booking_open_dates'));

      expect(dates, hasLength(3));
      expect(dates.first, DateTime(2026, 9, 1));
    });

    test('服务端拒绝时抛出 BookingRejected，与解析失败分开', () {
      // 两者的下一步完全不同：解析失败是我们读错了它的话，拒绝是它把话说清楚了。
      expect(
        () => parseBookingList(
          {'status': false, 'code': 500, 'message': '不允许邀请自己为参与人'},
          (json) => Venue.fromJson(json, librarySite),
        ),
        throwsA(isA<BookingRejected>()
            .having((e) => e.message, 'message', '不允许邀请自己为参与人')
            .having((e) => e.code, 'code', 500)),
      );
    });

    test('拒绝的文字原样示人，不带类名与信封字段', () {
      // 这条异常会直接显示给用户。「FormatException: … status=false，code=500」
      // 对用户没有意义，只有服务端那句话有。
      const rejected = BookingRejected(message: '该时段已被预约', code: 500);

      expect('$rejected', '该时段已被预约');
    });

    test('data 不是数组时抛出，而不是当作空清单', () {
      expect(
        () => parseBookingList(
          {'status': true, 'code': 200, 'data': <String, dynamic>{}},
          (json) => Venue.fromJson(json, librarySite),
        ),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('站点', () {
    test('每条记录都记着自己出自哪个站点，取消才发得回去', () {
      // 两份部署的雪花号都合法，发错地方只会得到一句读不出原因的错。
      final record = parseBookingPage(_fixture('booking_reservations'),
          (json) => Reservation.fromJson(json, librarySite)).first;

      expect(record.site, same(librarySite));
    });

    test('房间的站点由它的空间类型带下来，不另存一份', () {
      expect(_rooms().first.site, same(librarySite));
    });

    test('空间类型不属于所查的场馆就抛出', () {
      // 请求里指定了场馆，回来的却是别处的类型。放过去只会让下一步拿着对不上的
      // 两个标识去取房间。
      final other = _venues().last;

      expect(
        () => parseBookingList(_fixture('booking_room_types'),
            (json) => RoomType.fromJson(json, other)),
        throwsA(isA<FormatException>()),
      );
    });

    test('限流与服务端自己崩了要分开，两者都是 code 500', () {
      // 认 code 会把「执行异常」也当成限流重发一遍，那次重发注定同样失败。
      const throttled =
          BookingRejected(message: '访问过于频繁 请稍后再试', code: 500);
      const broken =
          BookingRejected(message: '执行异常 请查看日志或联系管理员', code: 500);

      expect(throttled.throttled, isTrue);
      expect(broken.throttled, isFalse);
    });
  });

  group('附加字段', () {
    List<ExtraField> fields() => parseBookingList(
        _fixture('booking_required_option'), ExtraField.fromJson);

    test('按真实响应解析静音舱要填的两项', () {
      final list = fields();

      expect(list.map((f) => f.label), ['主题', '手机号']);
      expect(list.map((f) => f.field), ['theme', 'phone']);
      expect(list.every((f) => f.kind == ExtraFieldKind.line), isTrue);
    });

    test('required 为 0 才是必填', () {
      // 字段名与含义正好相反：网页那边写的是
      // `if (0 === t.required) { 加必填校验 }`，其余取值（实测见过 -1）不校验。
      // 照字面理解会把必填项当成选填放过去，提交时才被服务端拒。
      final list = fields();

      expect(list.first.required, isTrue, reason: '主题的 required 是 0');
      expect(list.last.required, isFalse, reason: '手机号的 required 是 -1');
    });

    test('认不出的类型单独归一类，不当成文本框', () {
      // 下拉、多选的取值映射另有一套规则。当成文本框渲染，填出来的东西服务端认
      // 不得，报错还看不出为什么。
      final select = ExtraField.fromJson({
        'label': '用途',
        'field': 'purpose',
        'required': 0,
        'type': 'SELECT',
        'optionList': [
          {'name': '自习', 'value': '1'}
        ],
      });

      expect(select.kind, ExtraFieldKind.unsupported);
    });
  });

  group('校区', () {
    List<Venue> campusVenues() =>
        _venues('booking_venues_campus', campusSite);

    Map<String, String> campusNames() => {
          for (final c
              in parseBookingList(_fixture('booking_campuses'), Campus.fromJson))
            c.id: c.name
        };

    test('分校区的站点按校区名归组', () {
      final groups = groupByCampus(
        [
          SiteVenues(
            site: campusSite,
            venues: campusVenues(),
            campusNames: campusNames(),
          ),
        ],
        mainCampusName: '中关村校区',
      );

      expect(groups.map((g) => g.name), ['中关村校区', '苏州校区', '通州校区']);
      expect(groups.last.venues.map((v) => v.name), ['京东群学楼', '叶澄海楼']);
    });

    test('不分校区的那份并进中关村，两份部署合成一组', () {
      // zwlib 没有校区这一维：getSchoolList 返回空数组、场馆的 school 是 "0"。
      // 图书馆与藏书馆确实都在中关村，与那边的中关村场馆并作一组才是用户认得的
      // 样子。
      final groups = groupByCampus(
        [
          SiteVenues(site: librarySite, venues: _venues(), campusNames: const {}),
          SiteVenues(
            site: campusSite,
            venues: campusVenues(),
            campusNames: campusNames(),
          ),
        ],
        mainCampusName: '中关村校区',
      );

      // 同一份部署的场馆要连在一起。两边的序号都从 1 起，只按序号排会把藏书馆
      // （图书馆那份的第 2 处）挤到对面所有第 1 处的后面去。
      final main = groups.firstWhere((g) => g.name == '中关村校区');
      expect(main.venues.map((v) => v.name), ['图书馆', '藏书馆', '立德楼']);
      expect(groups, hasLength(3), reason: '两份部署的中关村场馆并作一组');
    });

    test('校区名查不到就自成一组，不并进别处', () {
      // 并进某个已有的组是在替服务端做主，而这一步错了，人会跑错校区。
      final groups = groupByCampus(
        [
          SiteVenues(
            site: campusSite,
            venues: campusVenues(),
            campusNames: const {},
          ),
        ],
        mainCampusName: '中关村校区',
      );

      expect(groups.map((g) => g.name),
          ['立德楼', '苏州校区修远楼', '京东群学楼', '叶澄海楼']);
    });
  });
}
