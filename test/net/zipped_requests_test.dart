import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/net/zipped_requests.dart';

class _Server implements HttpClientAdapter {
  _Server({this.unzips = true, this.status = 200});

  final bool unzips;
  final int status;
  final got = <({bool zipped, int length, String text})>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final bytes = await requestStream!.expand((c) => c).toList();
    final zipped = options.headers[HttpHeaders.contentEncodingHeader] == 'gzip';
    expect(options.headers[Headers.contentLengthHeader], '${bytes.length}');
    got.add((zipped: zipped, length: bytes.length, text: String.fromCharCodes(zipped ? gzip.decode(bytes) : bytes)));
    return ResponseBody.fromString('', zipped && !unzips ? 400 : status);
  }

  @override
  void close({bool force = false}) {}
}

class _Plain implements PlainHosts {
  final hosts = <String>{};

  @override
  Future<Set<String>> read() async => hosts;

  @override
  Future<void> add(String host) async => hosts.add(host);
}

void main() {
  final long = 'course ' * 2000;
  late _Plain plain;
  setUp(() => plain = _Plain());

  Future<int?> post(_Server server, String body) async {
    final dio = Dio()..httpClientAdapter = ZippedRequests(server, plain: plain);
    final response = await dio.post<String>('https://m.example/chat', data: body, options: Options(validateStatus: (_) => true));
    return response.statusCode;
  }

  test('压着发，内容不变', () async {
    final server = _Server();
    expect(await post(server, long), 200);
    expect(server.got.single.zipped, isTrue);
    expect(server.got.single.text, long);
    expect(server.got.single.length, lessThan(long.length ~/ 10));
  });

  test('短的不压', () async {
    final server = _Server();
    await post(server, 'hi');
    expect(server.got.single.zipped, isFalse);
  });

  test('不收压缩的：原样再发，以后直接原样发', () async {
    final server = _Server(unzips: false);
    expect(await post(server, long), 200);
    expect(await post(server, long), 200);
    expect([for (final g in server.got) g.zipped], [true, false, false]);
    expect(server.got.last.text, long);
    expect(plain.hosts, {'m.example'});
  });

  test('请求本身有错：交回原样发的结果，不当成不收压缩', () async {
    expect(await post(_Server(status: 400), long), 400);
    expect(plain.hosts, isEmpty);
  });

  test('没钱、Key 不对：不重发', () async {
    final server = _Server(status: 402);
    expect(await post(server, long), 402);
    expect(server.got, hasLength(1));
  });
}
