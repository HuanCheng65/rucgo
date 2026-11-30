import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/update/manifest.dart';
import 'package:rucgo/update/update_client.dart';
import 'package:rucgo/update/update_failure.dart';

/// 按路径回话的假网络层。
class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);

  final FutureOr<ResponseBody> Function(RequestOptions options) respond;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream,
      Future<void>? cancelFuture) async {
    requests.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

final _apkBytes = Uint8List.fromList(List.generate(100000, (i) => i % 251));

ApkAsset _asset({int? size, String? digest}) => ApkAsset(
      path: 'apk/0.2.0/rucgo-0.2.0-arm64-v8a.apk',
      size: size ?? _apkBytes.length,
      sha256: digest ?? sha256.convert(_apkBytes).toString(),
    );

void main() {
  late Directory cache;
  setUp(() => cache = Directory.systemTemp.createTempSync('update_test'));
  tearDown(() => cache.deleteSync(recursive: true));

  UpdateClient client(_Adapter adapter) =>
      UpdateClient(dio: Dio()..httpClientAdapter = adapter, cacheDir: () async => cache);

  Future<File> download(UpdateClient c, ApkAsset apk) =>
      c.download(apk, fileName: 'rucgo.apk', cancel: CancelToken());

  List<FileSystemEntity> leftovers() => Directory('${cache.path}/update').listSync();

  group('检查', () {
    final manifest = File('test/fixtures/update_latest.json').readAsStringSync();

    test('取到 latest.json，请求里没有 Cookie 与自定的 User-Agent', () async {
      final adapter = _Adapter((_) => ResponseBody.fromString(manifest, 200));
      final info = await client(adapter).fetchLatest();

      expect(info.versionName, (jsonDecode(manifest) as Map)['versionName']);
      final request = adapter.requests.single;
      expect(request.uri, latestManifestUrl);
      final headers = request.headers.keys.map((k) => k.toLowerCase());
      expect(headers, isNot(contains('cookie')));
      expect(headers, isNot(contains('user-agent')));
    });

    test('格式不对报 UpdateBadManifest', () async {
      final adapter = _Adapter((_) => ResponseBody.fromString('<html>', 200));
      expect(client(adapter).fetchLatest(), throwsA(isA<UpdateBadManifest>()));
    });

    test('没网、超时、服务端出错分开报', () async {
      final offline = _Adapter((o) => throw DioException.connectionError(
          requestOptions: o, reason: 'Failed host lookup'));
      await expectLater(client(offline).fetchLatest(), throwsA(isA<UpdateOffline>()));

      final timeout = _Adapter((o) =>
          throw DioException(requestOptions: o, type: DioExceptionType.connectionTimeout));
      await expectLater(client(timeout).fetchLatest(), throwsA(isA<UpdateTimeout>()));

      final missing = _Adapter((_) => ResponseBody.fromString('', 404));
      await expectLater(
          client(missing).fetchLatest(),
          throwsA(isA<UpdateServerError>().having((e) => e.statusCode, 'statusCode', 404)));
    });
  });

  group('下载', () {
    test('校验通过后落盘，不留半截文件', () async {
      final progress = <int>[];
      final adapter = _Adapter((_) => ResponseBody.fromBytes(_apkBytes, 200));
      final file = await client(adapter).download(_asset(),
          fileName: 'rucgo.apk',
          cancel: CancelToken(),
          onProgress: (received, _) => progress.add(received));

      expect(file.readAsBytesSync(), _apkBytes);
      expect(file.path, startsWith(cache.path));
      expect(progress.last, _apkBytes.length);
      expect(leftovers().map((e) => e.path), [file.path]);
    });

    test('摘要对不上：删掉并报错', () async {
      final adapter = _Adapter((_) => ResponseBody.fromBytes(_apkBytes, 200));
      await expectLater(
          download(client(adapter), _asset(digest: 'a' * 64)),
          throwsA(isA<UpdateIntegrityError>()
              .having((e) => e.expected, 'expected', startsWith('sha256'))));
      expect(leftovers(), isEmpty);
    });

    test('大小对不上：删掉并报错', () async {
      final adapter = _Adapter((_) => ResponseBody.fromBytes(_apkBytes, 200));
      await expectLater(download(client(adapter), _asset(size: _apkBytes.length + 1)),
          throwsA(isA<UpdateIntegrityError>()
              .having((e) => e.expected, 'expected', startsWith('size'))));
      expect(leftovers(), isEmpty);
    });

    test('下到一半断开报 UpdateInterrupted，不留半截文件', () async {
      final adapter = _Adapter((_) => ResponseBody(
            Stream.fromIterable([_apkBytes.sublist(0, 1000)])
                .followedBy(const SocketException('Connection reset by peer')),
            200,
          ));
      await expectLater(download(client(adapter), _asset()), throwsA(isA<UpdateInterrupted>()));
      expect(leftovers(), isEmpty);
    });

    test('重新下载时清掉上一次的包', () async {
      final adapter = _Adapter((_) => ResponseBody.fromBytes(_apkBytes, 200));
      final c = client(adapter);
      await c.download(_asset(), fileName: 'old.apk', cancel: CancelToken());
      final file = await c.download(_asset(), fileName: 'new.apk', cancel: CancelToken());
      expect(leftovers().map((e) => e.path), [file.path]);
    });

    test('取消时报 DownloadCancelled', () async {
      final cancel = CancelToken();
      final adapter = _Adapter((_) => ResponseBody(
            Stream.fromFuture(Future(() {
              cancel.cancel();
              return _apkBytes.sublist(0, 1000);
            })).followedBy(Stream.fromFuture(Future.delayed(
                const Duration(milliseconds: 50), () => _apkBytes.sublist(1000)))),
            200,
          ));
      await expectLater(
          client(adapter).download(_asset(), fileName: 'rucgo.apk', cancel: cancel),
          throwsA(isA<DownloadCancelled>()));
      expect(leftovers(), isEmpty);
    });
  });
}

extension<T> on Stream<T> {
  Stream<T> followedBy(Object next) async* {
    yield* this;
    if (next is Stream<T>) {
      yield* next;
    } else {
      throw next;
    }
  }
}
