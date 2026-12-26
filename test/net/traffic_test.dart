import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/net/traffic.dart';
import 'package:rucgo/ui/settings/traffic_page.dart';

class _Server implements HttpClientAdapter {
  _Server(this.body, {this.zipped = false});

  final List<int> body;
  final bool zipped;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    await requestStream?.drain<void>();
    final sent = Uint8List.fromList(zipped ? gzip.encode(body) : body);
    return ResponseBody(Stream.fromIterable([sent.sublist(0, 5), sent.sublist(5)]), 200, headers: {
      if (zipped) HttpHeaders.contentEncodingHeader: ['gzip'],
    });
  }

  @override
  void close({bool force = false}) {}
}

class _Empty extends _Server {
  _Empty() : super(const []);

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async =>
      ResponseBody(const Stream.empty(), 200, headers: {HttpHeaders.contentEncodingHeader: ['gzip']});
}

void main() {
  late Directory dir;
  late TrafficLog log;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('traffic');
    log = TrafficLog(() async => dir);
  });
  tearDown(() => dir.delete(recursive: true));

  Future<TrafficUsed> through({bool zipped = false}) async {
    final body = List.filled(1000, 7);
    final dio = Dio()..httpClientAdapter = MeteredAdapter(TrafficUse.model, inner: _Server(body, zipped: zipped), to: log);
    final got = await dio.post<List<int>>('https://a.example/', data: 'x' * 50, options: Options(responseType: ResponseType.bytes));
    expect(got.data, body);
    return (await log.read()).values.single[TrafficUse.model]!;
  }

  test('数收发的正文', () async => expect(await through(), (sent: 50, received: 1000)));

  test('压缩过的按网上走的算', () async => expect(await through(zipped: true), (sent: 50, received: gzip.encode(List.filled(1000, 7)).length)));

  test('声明压缩却没有正文的（跳转）照样读得完', () async {
    final dio = Dio()..httpClientAdapter = MeteredAdapter(TrafficUse.school, inner: _Empty(), to: log);
    expect((await dio.get<List<int>>('https://a.example/', options: Options(responseType: ResponseType.bytes))).data, isEmpty);
  });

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

  test('没单独记的：从第二天起用系统的总数减', () {
    final days = trafficDays(
      [TrafficSpan(from: DateTime(2026, 12, 27, 8), to: DateTime(2026, 12, 27, 10), sent: 100, received: 50, wifi: true)],
      {
        '2026-12-26': {TrafficUse.model: (sent: 1, received: 1)},
        '2026-12-27': {TrafficUse.model: (sent: 60, received: 10), TrafficUse.school: (sent: 5, received: 60)},
      },
    );
    expect(days.first.whole, isTrue);
    expect(days.first.rest, (sent: 35, received: 0));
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
    expect([for (final d in days) d.whole], [false, false], reason: '开始记的那天不完整');
    expect((days.last.sum(), days.last.sum((s) => !s.wifi)), (7, 3));
  });
}
