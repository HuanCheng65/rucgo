// 后台几个 isolate 轮流用 Cookie 罐的锁。
import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/background/isolate_lock.dart';

void main() {
  const name = 'test.lock';
  tearDown(() => IsolateNameServer.removePortNameMapping(name));

  test('同时来的两个轮流跑；同一条调用链里再拿直接进', () async {
    final log = <String>[];
    Future<void> job(String id) => withIsolateLock(name, () async {
          log.add('$id 进');
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await withIsolateLock(name, () async => log.add('$id 里面'));
          log.add('$id 出');
        }, poll: const Duration(milliseconds: 10));
    await Future.wait([job('a'), job('b')]);
    expect(log, ['a 进', 'a 里面', 'a 出', 'b 进', 'b 里面', 'b 出']);
    expect(IsolateNameServer.lookupPortByName(name), isNull);
  });

  test('拿着锁的已经没了（问不应）：清掉接着拿', () async {
    final dead = ReceivePort();
    IsolateNameServer.registerPortWithName(dead.sendPort, name);
    dead.close();
    expect(await withIsolateLock(name, () async => 1), 1);
  });

  test('拿着锁的还在：等到超时', () async {
    final alive = ReceivePort()..listen((m) => (m as SendPort).send(true));
    addTearDown(alive.close);
    IsolateNameServer.registerPortWithName(alive.sendPort, name);
    await expectLater(
      withIsolateLock(name, () async => 1, timeout: const Duration(milliseconds: 100), poll: const Duration(milliseconds: 20)),
      throwsA(isA<TimeoutException>()),
    );
  });
}
