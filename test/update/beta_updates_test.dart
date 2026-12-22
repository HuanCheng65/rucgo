import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/update/update_policy.dart';
import 'package:rucgo/update/update_provider.dart';
import 'package:rucgo/update/update_state.dart';

import '../support/reminders.dart' show MemoryPrefs;
import '../support/update.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory cache;
  late MemoryPrefs prefs;
  late FakeChannel channel;
  final now = DateTime(2026, 12, 23, 9);

  setUp(() {
    cache = Directory.systemTemp.createTempSync('beta_updates');
    // 今天已经查过：换渠道后仍要立即重查。
    prefs = MemoryPrefs({UpdateKeys.lastCheck: '2026-12-23'});
    channel = FakeChannel(
      manifest: () => fakeManifest(versionName: '0.2.0', versionCode: 20099),
      beta: () => fakeManifest(versionName: '0.3.0-beta.1', versionCode: 30030),
      apk: fakeApk,
    );
  });
  tearDown(() => cache.deleteSync(recursive: true));

  ProviderContainer container() {
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: updateOverrides(
        channel: channel,
        installer: FakeInstaller(),
        prefs: prefs,
        cache: cache,
        now: () => now,
        installed: '0.2.0+3f2a1c9',
      ),
    );
    addTearDown(c.dispose);
    c.listen(updateProvider, (_, _) {});
    return c;
  }

  test('默认关；打开后立即查到测试版，关掉后不再提示它', () async {
    final c = container();
    expect(c.read(betaUpdatesProvider), isFalse);

    await c.read(betaUpdatesProvider.notifier).set(true);
    expect(c.read(betaUpdatesProvider), isTrue);
    expect(prefs.values[UpdateKeys.beta], isTrue);
    expect(c.read(updateProvider).newer?.versionName, '0.3.0-beta.1');

    await c.read(betaUpdatesProvider.notifier).set(false);
    expect(c.read(updateProvider), isA<UpdateUpToDate>());
  });

  test('检查途中换渠道，旧渠道的结果作废', () async {
    final c = container();
    final notifier = c.read(updateProvider.notifier);
    final old = notifier.check();
    await c.read(betaUpdatesProvider.notifier).set(true);
    await old;
    expect(c.read(updateProvider).newer?.versionName, '0.3.0-beta.1');
  });

  test('下载途中不能换渠道', () async {
    final gate = channel.gate = Completer<void>();
    final c = container();
    await c.read(betaUpdatesProvider.notifier).set(true);
    final downloading = c.read(updateProvider.notifier).download();
    await Future<void>.delayed(Duration.zero);
    expect(c.read(updateProvider), isA<UpdateDownloading>());
    await expectLater(c.read(updateProvider.notifier).recheck(), throwsStateError);
    gate.complete();
    await downloading;
    expect(c.read(updateProvider), isA<UpdateReadyToInstall>());
  });
}
