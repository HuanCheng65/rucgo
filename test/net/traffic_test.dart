import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/net/traffic.dart';
import 'package:rucgo/ui/settings/traffic_page.dart';

class _Server implements HttpClientAdapter {
  _Server({this.length});

  final int? length;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    await requestStream?.drain<void>();
    return ResponseBody(Stream.fromIterable([Uint8List(300), Uint8List(700)]), 200, headers: {
      if (length != null) Headers.contentLengthHeader: ['$length'],
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory dir;
  late TrafficLog log;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('traffic');
    log = TrafficLog(() async => dir);
  });
  tearDown(() => dir.delete(recursive: true));

  Future<TrafficUsed> through({int? length}) async {
    final dio = Dio()..httpClientAdapter = MeteredAdapter(TrafficUse.model, inner: _Server(length: length), to: log);
    await dio.post<List<int>>('https://a.example/', data: 'x' * 50, options: Options(responseType: ResponseType.bytes));
    return (await log.read()).values.single[TrafficUse.model]!;
  }

  test('数收发的正文', () async => expect(await through(), (sent: 50, received: 1000)));

  test('压缩过的按网上走的算', () async => expect(await through(length: 400), (sent: 50, received: 400)));

  test('按天、按用途合计；读不出的行跳过', () async {
    final day = DateTime(2026, 12, 26, 9);
    await log.add(TrafficUse.model, sent: 1, received: 2, at: day);
    await log.add(TrafficUse.model, sent: 10, received: 20, at: day);
    await log.add(TrafficUse.picture, sent: 0, received: 5, at: DateTime(2026, 12, 25));
    await File('${dir.path}/traffic.log').writeAsString('2026-12-26 mod', mode: FileMode.append);
    expect(await log.read(), {
      '2026-12-26': {TrafficUse.model: (sent: 11, received: 22)},
      '2026-12-25': {TrafficUse.picture: (sent: 0, received: 5)},
    });
  });

  test('文件大了就合并，去掉太久的', () async {
    final file = File('${dir.path}/traffic.log');
    await file.writeAsString('2026-01-01 model 1 1\n${'2026-12-25 model 1 2\n' * 7000}');
    await log.add(TrafficUse.model, sent: 5, received: 5, at: DateTime(2026, 12, 26));
    expect(await file.readAsLines(), ['2026-12-25 model 7000 14000', '2026-12-26 model 5 5']);
  });

  test('系统的各段与用途按天归在一起，新的在前', () {
    TrafficSpan span(int day, int hour, {required bool wifi, required int bytes}) => TrafficSpan(
      from: DateTime(2026, 12, day, hour), to: DateTime(2026, 12, day, hour + 2), sent: bytes, received: 0, wifi: wifi, foreground: true);
    final days = trafficDays(
      [span(25, 8, wifi: false, bytes: 3), span(25, 10, wifi: true, bytes: 4), span(26, 8, wifi: true, bytes: 1)],
      {'2026-12-26': {TrafficUse.school: (sent: 1, received: 1)}},
    );
    expect([for (final d in days) d.date.day], [26, 25]);
    expect(days.first.uses, hasLength(1));
    expect((days.last.sum(), days.last.sum((s) => !s.wifi)), (7, 3));
  });
}
