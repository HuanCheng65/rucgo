/// 同一个进程里几个 isolate 之间的互斥锁。
///
/// 后台取数、迷你应用的定时任务、收到短信、点通知按钮，各在自己的 isolate 里跑，都会
/// 打开同一个 Cookie 罐。PersistCookieJar 写盘是整表重写，两边同时写，后写的会把先写
/// 的盖掉（登录态丢了要重新登录）。所以后台这几处都先拿这把锁，拿到了才打开罐子。
///
/// 文件锁（fcntl）按进程算，同一进程的两个 isolate 都拿得到，挡不住。这里用名册
/// （IsolateNameServer）登记端口名：登记是原子的，名字已被占用就登记不上。拿着锁的
/// isolate 被系统杀掉时名字还留在名册上，等的一方会去问它；问不应就当作死锁清掉。
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

/// 后台打开 Cookie 罐之前拿的锁。
const cookieLock = 'rucgo.lock.cookies';

const _held = #isolateLocksHeld;

/// 拿到锁 [name] 再跑 [body]，跑完放开。同一个调用链里再拿同一把锁直接进（不会自己
/// 等自己）。等了 [timeout] 还拿不到抛 [TimeoutException]。
Future<T> withIsolateLock<T>(
  String name,
  Future<T> Function() body, {
  Duration timeout = const Duration(minutes: 5),
  Duration poll = const Duration(milliseconds: 300),
}) async {
  final held = Zone.current[_held] as Set<String>? ?? const {};
  if (held.contains(name)) return body();

  final port = ReceivePort();
  // 有人来问「还在不在」：回一声。
  port.listen((message) {
    if (message is SendPort) message.send(true);
  });
  final deadline = DateTime.now().add(timeout);
  try {
    while (!IsolateNameServer.registerPortWithName(port.sendPort, name)) {
      final holder = IsolateNameServer.lookupPortByName(name);
      if (holder != null && !await _alive(holder)) {
        // 清之前再看一眼：别把刚被别人正经拿到的锁清掉。
        if (IsolateNameServer.lookupPortByName(name) == holder) IsolateNameServer.removePortNameMapping(name);
        continue;
      }
      if (DateTime.now().isAfter(deadline)) throw TimeoutException('等锁 $name 超时', timeout);
      await Future<void>.delayed(poll);
    }
    try {
      return await runZoned(body, zoneValues: {_held: {...held, name}});
    } finally {
      if (IsolateNameServer.lookupPortByName(name) == port.sendPort) IsolateNameServer.removePortNameMapping(name);
    }
  } finally {
    port.close();
  }
}

/// 有没有人正拿着锁 [name]。拿着的 isolate 已经没了的不算。
Future<bool> isolateLockHeld(String name) async => switch (IsolateNameServer.lookupPortByName(name)) {
  final holder? => _alive(holder),
  null => false,
};

Future<bool> _alive(SendPort holder) async {
  final answer = ReceivePort();
  try {
    holder.send(answer.sendPort);
    await answer.first.timeout(const Duration(seconds: 2));
    return true;
  } on TimeoutException {
    return false;
  } finally {
    answer.close();
  }
}
