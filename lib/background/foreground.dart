/// App 还开着（界面的 isolate 还在，哪怕退到了后台）时，后台把活交给界面那边做。
///
/// **同一时刻只有一方在写 Cookie 罐与设置。**两边各在自己的 isolate 里有一份罐子与设置的内存副本，
/// PersistCookieJar 写盘是整表重写，两边同时写，后写的会把先写的盖掉。
///
/// 这里只管交接，不知道活是什么：界面这一侧按名字登记各种活（[ForegroundJobs.start]），后台那一侧
/// 按名字交（[handOff]），等做完才返回。等着的时候系统认为后台还在跑，进程不会被冻住。
library;

import 'dart:async';
import 'dart:developer' as developer;
import 'dart:isolate';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 界面的 isolate 登记的端口名。
const _port = 'rucgo.foreground';

/// 一种活：在界面的容器里做，交回一份结果。
typedef ForegroundJob = Future<Map<String, Object?>> Function(ProviderContainer container);

/// App 开着没有。只看名册，不问它应不应。
bool get appOpen => IsolateNameServer.lookupPortByName(_port) != null;

class ForegroundJobs {
  ForegroundJobs._(this._receive, this._sub);

  final ReceivePort _receive;
  final StreamSubscription<Object?> _sub;

  /// 后台交过来、还没做完的有几件。
  static int _handed = 0;
  static bool get busy => _handed > 0;

  /// 由外壳在界面起来时调，销毁时 [stop]。
  static ForegroundJobs start(ProviderContainer Function() container, Map<String, ForegroundJob> jobs) {
    final receive = ReceivePort();
    IsolateNameServer.removePortNameMapping(_port);
    IsolateNameServer.registerPortWithName(receive.sendPort, _port);
    // 订阅交给 _sub，在 stop() 里取消。
    // ignore: cancel_subscriptions
    final sub = receive.listen((message) {
      final [name as String, reply as SendPort] = message as List<Object?>;
      final job = jobs[name] ?? (throw ArgumentError('不认识后台交来的活：$name'));
      // 先回一声在，做完了再把结果交回去。
      reply.send(true);
      unawaited(_do(name, job, container()).then(reply.send));
    });
    return ForegroundJobs._(receive, sub);
  }

  static Future<Map<String, Object?>> _do(String name, ForegroundJob job, ProviderContainer container) async {
    _handed++;
    try {
      return await job(container);
    } on Object catch (e, st) {
      developer.log('后台交来的 $name 没做成：$e', name: 'background', error: e, stackTrace: st);
      return {'error': '$e'};
    } finally {
      _handed--;
    }
  }

  /// 名册上还是自己时才除名。换身份时外壳整个重建，新的一个先登记、旧的后销毁；
  /// 不看是谁就除名，会把新登记的那个除掉，之后后台以为界面不在、自己去做。
  void stop() {
    if (IsolateNameServer.lookupPortByName(_port) == _receive.sendPort) {
      IsolateNameServer.removePortNameMapping(_port);
    }
    unawaited(_sub.cancel());
    _receive.close();
  }
}

/// 问「在不在」到收到回话的时限。
///
/// 登记的端口在界面的 isolate 没走 stop 就没了时（进程里的引擎被系统拆掉）仍留在名册上，往上面发消息
/// 不报错、只是没人收。等不到回话就当界面不在。
const _answerWithin = Duration(seconds: 5);

/// 交回来的结果；[within] 以内没做完的，[done] 为 false，界面那边接着做。
typedef Handed = ({bool done, Map<String, Object?> result});

/// 后台这一侧：App 开着就把 [name] 交过去，等它做完。App 没开着返回空，由后台自己做。
Future<Handed?> handOff(String name, {required Duration within}) async {
  final foreground = IsolateNameServer.lookupPortByName(_port);
  if (foreground == null) return null;
  final reply = ReceivePort();
  final answers = StreamIterator<Object?>(reply);
  try {
    foreground.send([name, reply.sendPort]);
    try {
      await answers.moveNext().timeout(_answerWithin);
    } on TimeoutException {
      IsolateNameServer.removePortNameMapping(_port);
      return null;
    }
    try {
      await answers.moveNext().timeout(within);
      return (done: true, result: (answers.current! as Map).cast<String, Object?>());
    } on TimeoutException {
      return (done: false, result: const <String, Object?>{});
    }
  } finally {
    await answers.cancel();
    reply.close();
  }
}
