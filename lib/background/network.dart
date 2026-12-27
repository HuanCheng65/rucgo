/// 后台醒来以后，等网络真的能用再开工。
///
/// 系统说「有网了」才叫醒，但静置（Doze）的手机刚醒来时，网络常常还没对 App 放开，这时域名立刻解析
/// 失败。2026-12-26、27 两天早上的简报都是这样 0 秒就没做成。等一会儿多半就好；要是当场放弃，下一次
/// 叫醒可能在一个多小时以后。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../auth/topology.dart';
import 'refresh_log.dart';

/// 每次没成以后等多久再试，加起来约一分钟。
const _waits = [
  Duration(seconds: 2),
  Duration(seconds: 3),
  Duration(seconds: 5),
  Duration(seconds: 10),
  Duration(seconds: 15),
  Duration(seconds: 25),
];

/// 能联网返回 true，等满了还不行返回 false。没等就好的不留记录。
Future<bool> waitForNetwork({
  Future<bool> Function() reachable = _resolves,
  Future<String?> Function() state = _state,
  Future<void> Function(Duration) sleep = Future<void>.delayed,
  BackgroundLog? log,
}) async {
  if (await reachable()) return true;
  final started = DateTime.now();
  final before = await state();
  var online = false;
  for (final wait in _waits) {
    await sleep(wait);
    if (online = await reachable()) break;
  }
  final after = await state();
  await (log ?? backgroundLog).add(BackgroundRun(
    started,
    'network',
    online ? 'online' : 'offline',
    took: DateTime.now().difference(started),
    error: {?before, ?after}.join('\n'),
  ));
  return online;
}

Future<bool> _resolves() async {
  try {
    final found = await InternetAddress.lookup(casProvider.loginEntry.host).timeout(const Duration(seconds: 5));
    return found.isNotEmpty;
  } on SocketException {
    return false;
  } on TimeoutException {
    return false;
  }
}

/// 系统此刻怎么看这个 App 的网络，写进记录里查原因用。
Future<String?> _state() async {
  try {
    return await const MethodChannel('rucgo/due').invokeMethod<String>('network');
  } on MissingPluginException {
    return null;
  } on PlatformException catch (error) {
    return '$error';
  }
}
