/// 后台醒来：等网络、出了错也要约下一次。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/background/due_jobs.dart';
import 'package:rucgo/background/network.dart';
import 'package:rucgo/background/refresh_log.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:workmanager/workmanager.dart';

/// 只记下约了什么。
class _Wakes extends WorkmanagerPlatform {
  final asked = <({String name, Duration? wait, ExistingWorkPolicy? policy})>[];

  @override
  Future<void> registerOneOffTask(
    String uniqueName,
    String taskName, {
    Map<String, dynamic>? inputData,
    Duration? initialDelay,
    Constraints? constraints,
    ExistingWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
    String? tag,
    OutOfQuotaPolicy? outOfQuotaPolicy,
    ForegroundServiceConfig? foregroundServiceConfig,
    bool expedited = false,
  }) async => asked.add((name: uniqueName, wait: initialDelay, policy: existingWorkPolicy));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('等网络', () {
    late Directory dir;
    late BackgroundLog log;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('wake');
      log = BackgroundLog(() async => dir);
      addTearDown(() => dir.deleteSync(recursive: true));
    });

    Future<(bool, Duration)> run(int failures) async {
      var left = failures;
      var slept = Duration.zero;
      final online = await waitForNetwork(
        reachable: () async => left-- <= 0,
        state: () async => 'network=none',
        sleep: (d) async => slept += d,
        log: log,
      );
      return (online, slept);
    }

    test('一醒来就能用：不等，也不留记录', () async {
      expect(await run(0), (true, Duration.zero));
      expect(await log.recent(), isEmpty);
    });

    test('过几秒才能用：等到了就开工，记下当时的网络状态', () async {
      expect(await run(3), (true, const Duration(seconds: 10)));
      final run1 = (await log.recent()).single;
      expect((run1.job, run1.outcome, run1.error), ('network', 'online', 'network=none'));
    });

    test('一直不能用：等一分钟就放弃', () async {
      expect(await run(99), (false, const Duration(minutes: 1)));
      expect((await log.recent()).single.outcome, 'offline');
    });
  });

  test('设置读不了，到点的事没做成，也约下一次', () async {
    Workmanager();
    final wakes = _Wakes();
    WorkmanagerPlatform.instance = wakes;
    // 没有存储：打开设置时抛出错误，同 2026-12-27 早上那次。
    SharedPreferencesAsyncPlatform.instance = null;

    await runDueJob();
    expect(wakes.asked, hasLength(1));
    expect(wakes.asked.single.name, 'due-wake');
    expect(wakes.asked.single.wait!.inMinutes, inInclusiveRange(29, 30));
  });
}
