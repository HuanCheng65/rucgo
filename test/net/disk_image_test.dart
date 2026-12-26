import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/net/disk_image.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late ImageFiles files;
  late HttpServer server;
  late int asked;
  late List<int> body;
  late int status;
  late Uri url;

  setUp(() async {
    dir = Directory('${(await Directory.systemTemp.createTemp('images')).path}/images');
    files = ImageFiles(() async => dir);
    asked = 0;
    body = _png;
    status = 200;
    // 测试环境里 HttpClient 一律回 400，这里要真的。
    server = await HttpOverrides.runZoned(() => HttpServer.bind('127.0.0.1', 0));
    server.listen((request) {
      asked++;
      request.response
        ..statusCode = status
        ..add(body)
        ..close();
    });
    url = Uri.parse('http://127.0.0.1:${server.port}/a.png');
    debugNetworkImageHttpClientProvider = () => HttpOverrides.runWithHttpOverrides(HttpClient.new, _Real());
  });
  tearDown(() async {
    debugNetworkImageHttpClientProvider = null;
    await server.close(force: true);
    await dir.parent.delete(recursive: true);
  });

  /// 当作 App 重新打开过：内存里的都没了。
  Future<bool> load({int? width}) async {
    imageCache
      ..clear()
      ..clearLiveImages();
    ImageProvider provider = DiskNetworkImage(url, files: files);
    if (width != null) provider = ResizeImage(provider, width: width);
    final done = Completer<bool>();
    provider.resolve(ImageConfiguration.empty).addListener(ImageStreamListener(
      (_, _) => done.complete(true),
      onError: (_, _) => done.complete(false),
    ));
    final shown = await done.future.timeout(const Duration(seconds: 3));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return shown;
  }

  Future<void> age(Duration by) async {
    for (final f in dir.listSync().whereType<File>()) {
      f.setLastModifiedSync(DateTime.now().subtract(by));
    }
  }

  test('下过的不再下；大图与缩略图用同一份', () async {
    expect(await load(), isTrue);
    expect(await load(), isTrue);
    expect(await load(width: 1), isTrue);
    expect(asked, 1);
  });

  test('过了期再下一次，下不到时用旧的', () async {
    await load();
    await age(const Duration(days: 15));
    status = 500;
    expect(await load(), isTrue);
    expect(asked, 2);
    status = 200;
    await load();
    await load();
    expect(asked, 3);
  });

  test('不是图片的不存，下次还会再取', () async {
    body = utf8.encode('<html>请登录</html>');
    expect(await load(), isFalse);
    body = _png;
    expect(await load(), isTrue);
    expect(asked, 2);
  });

  test('存的坏了就重下', () async {
    await load();
    dir.listSync().whereType<File>().single.writeAsBytesSync([1, 2, 3]);
    expect(await load(), isTrue);
    expect(asked, 2);
  });

  test('超出上限先删最早的', () async {
    final small = ImageFiles(() async => dir, limit: 250);
    dir.createSync(recursive: true);
    for (final (i, days) in [(1, 3), (2, 2), (3, 1)]) {
      File('${dir.path}/old$i')
        ..writeAsBytesSync(Uint8List(100))
        ..setLastModifiedSync(DateTime.now().subtract(Duration(days: days)));
    }
    await small.write(url, Uint8List(100));
    expect(dir.listSync().map((f) => f.uri.pathSegments.last), allOf(hasLength(2), contains('old3')));
  });
}

class _Real extends HttpOverrides {}
