/// 准时叫醒：系统的精确闹钟，到点起一个前台服务，在里面做事。原生那边见 packages/rucgo_device 的
/// DueAlarm.kt。
///
/// 只给要求准时的任务用。平常的叫醒走 WorkManager，系统会按省电的需要推迟。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 后台运行的几样条件，进页面、从系统设置回来时读一次。
@immutable
class BackgroundAccess {
  const BackgroundAccess({required this.unrestricted, required this.alarms, this.maker = ''});

  /// 不受限制：不是安卓。
  static const free = BackgroundAccess(unrestricted: true, alarms: true);

  /// 系统的电池优化对 App 关着：静置时也能联网。
  final bool unrestricted;

  /// 能设精确闹钟。只有安卓 12 能关掉。
  final bool alarms;

  /// 手机厂商，小写。
  final String maker;

  bool get ready => unrestricted && alarms;

  /// 另有「自启动」开关的几家。系统不告诉应用它开没开。
  bool get managesAutostart => const {
    'xiaomi', 'redmi', 'poco', 'oppo', 'realme', 'oneplus', 'vivo', 'iqoo', 'huawei', 'honor', 'meizu',
  }.contains(maker);

  /// 打开关闭电池优化的入口时，出来的是「省电策略」页，没有系统弹窗。
  bool get isXiaomi => const {'xiaomi', 'redmi', 'poco'}.contains(maker);

  @override
  bool operator ==(Object other) =>
      other is BackgroundAccess && other.unrestricted == unrestricted && other.alarms == alarms && other.maker == maker;

  @override
  int get hashCode => Object.hash(unrestricted, alarms, maker);
}

abstract interface class ExactAlarm {
  /// 到 [at] 准时叫醒，办的是 [name]。只留一个，新的盖掉旧的。
  Future<void> set(DateTime at, {required String title, required String stop, required String target});
  Future<void> cancel();

  Future<BackgroundAccess> access();

  /// 请用户关掉电池优化。
  Future<void> requestUnrestricted();

  /// 打开「闹钟和提醒」的授权页（安卓 12）。
  Future<void> openAlarmSettings();

  /// 打开系统里 App 自己的那一页，各家的「自启动」都从那里进。
  Future<void> openAppSettings();
}

class PlatformExactAlarm implements ExactAlarm {
  const PlatformExactAlarm();

  static const _channel = MethodChannel('rucgo/due');
  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<T?> _call<T>(String method, [Object? arguments]) async {
    if (!_android) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      // 没有原生那边：测试、桌面调试。
      return null;
    }
  }

  @override
  Future<void> set(DateTime at, {required String title, required String stop, required String target}) => _call(
    'set',
    {'at': at.millisecondsSinceEpoch, 'note': jsonEncode({'title': title, 'stop': stop, 'target': target})},
  );

  @override
  Future<void> cancel() => _call('cancel');

  @override
  Future<BackgroundAccess> access() async => switch (await _call<Map<Object?, Object?>>('access')) {
    final m? => BackgroundAccess(
      unrestricted: m['unrestricted']! as bool,
      alarms: m['alarms']! as bool,
      maker: (m['maker']! as String).toLowerCase(),
    ),
    null => BackgroundAccess.free,
  };

  @override
  Future<void> requestUnrestricted() => _call('requestUnrestricted');

  @override
  Future<void> openAlarmSettings() => _call('openAlarmSettings');

  @override
  Future<void> openAppSettings() => _call('openAppSettings');
}

final exactAlarmProvider = Provider<ExactAlarm>((ref) => const PlatformExactAlarm(), name: 'exactAlarm');
