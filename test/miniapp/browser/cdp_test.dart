import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/miniapp/browser/cdp.dart';

/// 在一个抽象本地套接字上假扮 WebView 的 DevTools。
Future<(Cdp, HttpServer)> _fake(FutureOr<void> Function(WebSocket ws, Map<String, dynamic> msg) onCommand) async {
  final address = InternetAddress('@rucgo_cdp_test_${DateTime.now().microsecondsSinceEpoch}', type: InternetAddressType.unix);
  final server = HttpServer.listenOn(await ServerSocket.bind(address, 0));
  server.listen((request) async {
    if (request.uri.path == '/json/list') {
      request.response.write(jsonEncode([
        {'id': 'A1', 'type': 'page', 'title': '教务', 'url': 'https://jw.example/'},
      ]));
      await request.response.close();
    } else if (request.uri.path == '/devtools/page/A1') {
      // 连接由客户端那头关。
      // ignore: close_sinks
      final ws = await WebSocketTransformer.upgrade(request);
      ws.listen((data) => onCommand(ws, jsonDecode(data as String) as Map<String, dynamic>));
    } else {
      request.response.statusCode = 404;
      await request.response.close();
    }
  });
  return (Cdp(address), server);
}

void main() {
  test('列出页面，连上一个发命令、收结果与事件', () async {
    final (cdp, server) = await _fake((ws, msg) {
      if (msg['method'] == 'Runtime.evaluate') {
        ws.add(jsonEncode({'method': 'Runtime.consoleAPICalled', 'params': {'type': 'log'}}));
        ws.add(jsonEncode({'id': msg['id'], 'result': {'result': {'value': '教务'}}}));
      } else {
        ws.add(jsonEncode({'id': msg['id'], 'error': {'message': "'${msg['method']}' wasn't found"}}));
      }
    });
    addTearDown(() => server.close(force: true));

    final [target] = await cdp.targets();
    expect((target.id, target.url), ('A1', 'https://jw.example/'));
    final session = await cdp.attach(target);
    final event = session.events.first;
    final result = await session.send('Runtime.evaluate', {'expression': 'document.title'});
    expect(result['result']['value'], '教务');
    expect((await event).method, 'Runtime.consoleAPICalled');
    await expectLater(session.send('Nope.nope'), throwsA(isA<CdpError>()));
    await session.close();
    await expectLater(session.send('Runtime.evaluate'), throwsA(isA<CdpError>()));
  });

  test('页面那边断开，等着的命令都报错', () async {
    final (cdp, server) = await _fake((ws, msg) => ws.close());
    addTearDown(() => server.close(force: true));
    final session = await cdp.attach((await cdp.targets()).single);
    await expectLater(session.send('Page.reload'), throwsA(isA<CdpError>()));
    expect(session.closed, isTrue);
  });

  test('调试没打开时套接字不存在', () async {
    final cdp = Cdp(InternetAddress('@rucgo_cdp_test_none', type: InternetAddressType.unix));
    await expectLater(cdp.targets(), throwsA(isA<SocketException>()));
  });
}
