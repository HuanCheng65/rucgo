import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/sources.dart';

const _both = Source('both', Duration(minutes: 15));
const _one = Source('one', Duration(minutes: 15));

final _down = Uri.parse('https://down.example.invalid/a');
final _up = Uri.parse('https://up.example.invalid/a');

/// [unreachable] 里的主机当场连不上，别的隔一会儿才回应。
class _Hosts implements HttpClientAdapter {
  final unreachable = <String>{};
  final asked = <String>[];

  int count(Uri url) => asked.where((h) => h == url.host).length;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    final host = options.uri.host;
    asked.add(host);
    if (unreachable.contains(host)) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'refused',
        error: const SocketException('Connection refused'),
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return ResponseBody.fromString('ok', 200);
  }

  @override
  void close({bool force = false}) {}
}

/// 有请求拿到了回应以后，哪些因为连不上而失败的可以不等退避、立刻重试。
void main() {
  late _Hosts hosts;
  late RucHttp http;

  setUp(() {
    hosts = _Hosts();
    http = RucHttp(jar: CookieJar(), userAgent: 'test', adapter: hosts);
  });

  ProviderContainer watching(FutureProvider<Object?> provider) {
    final container = ProviderContainer.test(retry: (_, _) => null);
    container.listen(provider, (_, _) {}, onError: (_, _) {});
    return container;
  }

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 300));

  test('同时问两个网站，一个连不上：不因为另一个有回应就反复重试', () async {
    hosts.unreachable.add(_down.host);
    watching(FutureProvider(
      // 好的那个要跳几次（换票），坏的那个失败时它还没走完。
      (ref) => ref.source(_both, () => Future.wait([
            http.trace(_down),
            () async {
              await http.trace(_up);
              await http.trace(_up);
            }(),
          ])),
      name: 'both',
    ));
    await settle();
    expect(hosts.count(_down), lessThanOrEqualTo(2));
  });

  test('一个网站连不上：别的网站回应多少次，最多提前重试一次', () async {
    hosts.unreachable.add(_down.host);
    watching(FutureProvider((ref) => ref.source(_one, () => http.trace(_down)), name: 'one'));
    await settle();
    for (var i = 0; i < 5; i++) {
      await http.trace(_up);
      await settle();
    }
    expect(hosts.count(_down), 2);
  });

  test('那个网站自己有了回应：立刻重试', () async {
    hosts.unreachable.add(_down.host);
    final one = FutureProvider((ref) => ref.source(_one, () => http.trace(_down)), name: 'one');
    final container = watching(one);
    await settle();
    await http.trace(_up);
    await settle();
    expect(container.read(one).hasError, isTrue);

    hosts.unreachable.clear();
    await http.trace(_down);
    await settle();
    expect(container.read(one).hasValue, isTrue);
  });

  test('断网以后又连上：之前也连不上的网站有了回应，就都重试', () async {
    hosts.unreachable.addAll([_down.host, _up.host]);
    final one = FutureProvider((ref) => ref.source(_one, () => http.trace(_down)), name: 'one');
    final container = watching(one);
    await settle();
    // 提前重试的那一次已经用掉。
    hosts.unreachable.remove(_up.host);
    await http.trace(_up);
    await settle();
    hosts.unreachable.add(_up.host);
    await expectLater(http.trace(_up), throwsA(isA<DioException>()));

    hosts.unreachable.clear();
    await http.trace(_up);
    await settle();
    expect(container.read(one).hasValue, isTrue);
  });
}
