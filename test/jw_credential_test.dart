import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/credentials.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/auth/token_vault.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/net/webvpn.dart';

/// 本科教务凭据的取用：并发共用一次读取、只认教务自己的拒绝、只丢用过的那一份、
/// 落盘的凭据先用。2026-12-01 内测反馈「经常要重新登录或者卡住」时逐条排查出来的。

typedef _Answer = Future<void> Function(String? token);

/// 每个请求交给 [answer] 决定成败；记下每次带的凭据。
class _Http implements RucHttp {
  _Http(this.answer);

  final _Answer answer;
  final sent = <String?>[];

  @override
  Future<Response<dynamic>> postJson(Uri url, Object body, RemoteSystem system,
      {Map<String, String> headers = const {}}) async {
    sent.add(headers['token']);
    await answer(headers['token']);
    return Response(
        requestOptions: RequestOptions(path: url.toString()),
        statusCode: 200,
        data: {'errorCode': 'success'});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

class _Store implements SessionStore {
  @override
  Future<int> harvest(List<Uri> origins) async => 0;

  @override
  Future<void> clear() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该用到 ${invocation.memberName}');
}

final _probe = undergraduateSystem.probe;

Never _rejectedByJw(String? token) =>
    throw SessionExpired(undergraduateSystem, _probe, _probe);

String _jwt(DateTime expiry) {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${part({'alg': 'HS256'})}.'
      '${part({'exp': expiry.millisecondsSinceEpoch ~/ 1000})}.sig';
}

void main() {
  test('同时来的几个请求只开一次 WebView 读凭据', () async {
    var reads = 0;
    final gate = Completer<void>();
    Future<StorageRead> read(Uri origin, String key,
        {required bool Function(Uri page) atLogin, String? rejected}) async {
      reads++;
      await gate.future;
      return const StorageRead.found('TOKEN');
    }

    final http = _Http((_) async {});
    final sessions = SessionManager(store: _Store(), http: http, readStorage: read);
    final requests = [
      for (var i = 0; i < 4; i++) sessions.post(undergraduateSystem, _probe, const {}),
    ];
    await Future<void>.delayed(Duration.zero);
    gate.complete();
    await Future.wait(requests);

    expect(reads, 1);
    expect(http.sent, List.filled(4, 'TOKEN'));
  });

  test('网关登不上不算教务拒了凭据：重试照用本地存储里那个', () async {
    final asked = <String?>[];
    Future<StorageRead> read(Uri origin, String key,
        {required bool Function(Uri page) atLogin, String? rejected}) async {
      asked.add(rejected);
      return const StorageRead.found('GOOD');
    }

    var first = true;
    final http = _Http((token) async {
      if (first) {
        first = false;
        throw SessionExpired(webvpnSystem, WebVpn.signIn, WebVpn.signIn);
      }
    });
    final sessions = SessionManager(store: _Store(), http: http, readStorage: read);

    await sessions.post(undergraduateSystem, _probe, const {});

    // 只读了一次，没有把好好的凭据记成被拒、再去等一个新的。
    expect(asked, [null]);
    expect(http.sent, ['GOOD', 'GOOD']);
  });

  test('拿旧凭据的请求后失败，不会把别人刚换来的新凭据删掉', () async {
    final storage = <String>['OLD'];
    Future<StorageRead> read(Uri origin, String key,
        {required bool Function(Uri page) atLogin, String? rejected}) async =>
        StorageRead.found(rejected == 'OLD' ? 'NEW' : storage.last);

    // 第二个拿 OLD 的请求晚一步才被拒，那时第一个已经用 NEW 成功了。
    final slow = Completer<void>();
    var oldSeen = 0;
    final http = _Http((token) async {
      if (token == 'OLD') {
        oldSeen++;
        if (oldSeen == 2) await slow.future;
        _rejectedByJw(token);
      }
      if (token != 'NEW') _rejectedByJw(token);
    });
    final sessions = SessionManager(store: _Store(), http: http, readStorage: read);

    final a = sessions.post(undergraduateSystem, _probe, const {});
    final b = sessions.post(undergraduateSystem, _probe, const {});
    await a;
    slow.complete();
    await b;

    // 之后的请求直接用 NEW，不再读本地存储、也不把 NEW 当成被拒。
    http.sent.clear();
    await sessions.post(undergraduateSystem, _probe, const {});
    expect(http.sent, ['NEW']);
    expect(sessions.rejectedToken(undergraduateSystem), 'OLD');
  });

  test('落盘的凭据先用，不开 WebView；被拒了就删掉', () async {
    final vault = MemoryTokenVault();
    await vault.write(SystemId.undergraduate, 'SAVED');
    final asked = <String?>[];
    Future<StorageRead> read(Uri origin, String key,
        {required bool Function(Uri page) atLogin, String? rejected}) async {
      asked.add(rejected);
      return const StorageRead.found('FRESH');
    }

    var round = 0;
    final http = _Http((token) async {
      if (round > 0 && token != 'FRESH') _rejectedByJw(token);
    });
    final sessions =
        SessionManager(store: _Store(), http: http, readStorage: read, tokens: vault);

    await sessions.post(undergraduateSystem, _probe, const {});
    expect(asked, isEmpty);

    // 进程重开：缓存没了，落盘的还在。这次 SAVED 被拒，换成 FRESH 并落盘。
    round = 1;
    final again =
        SessionManager(store: _Store(), http: http, readStorage: read, tokens: vault);
    await again.post(undergraduateSystem, _probe, const {});
    expect(asked, ['SAVED']);
    expect(await vault.read(SystemId.undergraduate), 'FRESH');
  });

  test('后台进程用得上落盘的凭据', () async {
    final vault = MemoryTokenVault();
    await vault.write(SystemId.undergraduate, 'SAVED');
    final http = _Http((_) async {});
    final background = SessionManager(
        store: _Store(), http: http, webView: false, tokens: vault);

    await background.post(undergraduateSystem, _probe, const {});
    expect(http.sent, ['SAVED']);
  });

  test('过期的落盘凭据不拿去发', () async {
    final vault = MemoryTokenVault();
    await vault.write(SystemId.undergraduate,
        _jwt(DateTime.now().subtract(const Duration(minutes: 5))));
    final fresh = _jwt(DateTime.now().add(const Duration(hours: 12)));
    Future<StorageRead> read(Uri origin, String key,
            {required bool Function(Uri page) atLogin, String? rejected}) async =>
        StorageRead.found(fresh);

    final http = _Http((_) async {});
    final sessions =
        SessionManager(store: _Store(), http: http, readStorage: read, tokens: vault);
    await sessions.post(undergraduateSystem, _probe, const {});
    expect(http.sent, [fresh]);
  });

  test('换身份时落盘的凭据一并清掉', () async {
    final vault = MemoryTokenVault();
    await vault.write(SystemId.undergraduate, 'SAVED');
    final sessions = SessionManager(store: _Store(), http: _Http((_) async {}), tokens: vault);
    await sessions.forgetCredentials();
    expect(await vault.read(SystemId.undergraduate), isNull);
  });

  group('jwtExpired', () {
    final now = DateTime(2026, 12, 1, 12);
    test('过期与快过期的算', () {
      expect(jwtExpired(_jwt(now.subtract(const Duration(hours: 1))), now: now), isTrue);
      expect(jwtExpired(_jwt(now.add(const Duration(seconds: 10))), now: now), isTrue);
      expect(jwtExpired(_jwt(now.add(const Duration(hours: 1))), now: now), isFalse);
    });
    test('读不懂的不算', () {
      expect(jwtExpired('FRESH', now: now), isFalse);
      expect(jwtExpired('a.b.c', now: now), isFalse);
    });
  });

  group('FileTokenVault', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('vault'));
    tearDown(() => dir.delete(recursive: true));

    test('写进去读得出，清掉就没了', () async {
      final vault = FileTokenVault(File('${dir.path}/tokens.json'));
      expect(await vault.read(SystemId.undergraduate), isNull);
      await vault.write(SystemId.undergraduate, 'T');
      expect(await FileTokenVault(File('${dir.path}/tokens.json')).read(SystemId.undergraduate), 'T');
      await vault.clear();
      expect(await vault.read(SystemId.undergraduate), isNull);
    });

    test('文件坏了当作没有', () async {
      final file = File('${dir.path}/tokens.json')..writeAsStringSync('{坏');
      expect(await FileTokenVault(file).read(SystemId.undergraduate), isNull);
    });
  });

  test('删被拒凭据的脚本把两个值都编码好', () {
    final script = dropDeadTokenScript('qzdatasoft', 'a"b');
    expect(script, contains('"qzdatasoft"'));
    expect(script, contains(r'"a\"b"'));
    expect(dropDeadTokenScript('k', null), contains('rejected = null'));
  });
}
