import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/booking/venue.dart';
import 'package:rucgo/systems/json.dart';

/// 真实响应，2026-09-01 在模拟器上握手成功后取到的场馆清单。
Map<String, dynamic> _fixture() =>
    asJsonObject(File('test/fixtures/booking_venues.json').readAsStringSync());

void main() {
  test('按真实响应解析场馆清单', () {
    final venues = parseBookingList(_fixture(), Venue.fromJson);

    expect(venues, hasLength(2));
    expect(venues.map((v) => v.name), ['图书馆', '藏书馆']);
    expect(venues.first.floors, 5);
  });

  test('开放时刻是从零点起算的分钟数，不是时间串', () {
    // 服务端给的是 480 与 1320 这样的整数。换算若留给界面层，每个用到的地方都要
    // 各写一遍，早晚有一处写错。
    final library = parseBookingList(_fixture(), Venue.fromJson).first;

    expect(library.opensAt, const Duration(hours: 8));
    expect(library.closesAt, const Duration(hours: 22));
  });

  test('十九位的雪花号不能在解析中丢精度', () {
    // 1931943008868405248 超出 2^53。Dart 原生的 int 是 64 位，装得下；这条测试
    // 是为了在有人把它改成 double、或把这份代码搬去 Web 时立刻失败。
    final library = parseBookingList(_fixture(), Venue.fromJson).first;

    expect(library.id, 1931943008868405248);
    expect(library.id.toString(), '1931943008868405248');
  });

  test('status 为假时抛出，并带上服务端给的原因', () {
    // 换令牌失败时实测返回 {"status":false,"code":500,"message":"本地验证token
    // 失败 原因: 解析异常"}。原因必须带出来，否则排查时只知道「失败了」。
    expect(
      () => parseBookingList(
        {'status': false, 'code': 500, 'message': '本地验证token失败'},
        Venue.fromJson,
      ),
      throwsA(isA<FormatException>()
          .having((e) => e.message, 'message', contains('本地验证token失败'))),
    );
  });

  test('data 不是数组时抛出，而不是当作空清单', () {
    expect(
      () => parseBookingList(
        {'status': true, 'code': 200, 'data': <String, dynamic>{}},
        Venue.fromJson,
      ),
      throwsA(isA<FormatException>()),
    );
  });
}
