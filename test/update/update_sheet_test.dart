import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/update/update_policy.dart';
import 'package:rucgo/update/update_provider.dart';
import 'package:rucgo/update/update_state.dart';
import 'package:rucgo/ui/update/update_sheet.dart';

import '../support/reminders.dart' show MemoryPrefs;
import '../support/update.dart';

void main() {
  late Directory cache;
  late MemoryPrefs prefs;
  late FakeInstaller installer;
  late FakeChannel channel;
  late ProviderContainer container;
  var now = DateTime(2026, 11, 30, 9);

  setUp(() {
    cache = Directory.systemTemp.createTempSync('update_sheet');
    prefs = MemoryPrefs({UpdateKeys.lastCheck: '2026-11-30'});
    installer = FakeInstaller();
    channel = FakeChannel(manifest: fakeManifest, apk: fakeApk);
    now = DateTime(2026, 11, 30, 9);
  });
  tearDown(() => cache.deleteSync(recursive: true));

  /// 一页空白，上面一个按钮弹面板。检查更新照真的走，只是背后的渠道、安装器是假的。
  Future<void> host(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: updateOverrides(
          channel: channel, installer: installer, prefs: prefs, cache: cache, now: () => now),
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: Scaffold(
          body: Consumer(builder: (context, ref, _) {
            ref.watch(updateProvider);
            // 外壳里就是这样听的。
            ref.listen(updateProvider, (previous, next) => sayDownloaded(context, ref, previous, next));
            return Center(
              child: TextButton(
                onPressed: () => showUpdateSheet(context),
                child: const Text('open'),
              ),
            );
          }),
        ),
      ),
    ));
    container = ProviderScope.containerOf(tester.element(find.text('open')));
    await tester.pump();
    // 建起来时那次静默检查被「今天查过」挡掉了（它在假时钟里走不完）；把记录去掉，
    // 在真的异步里查这一次。
    prefs.values.remove(UpdateKeys.lastCheck);
    await tester.runAsync(() => container.read(updateProvider.notifier).checkSilently());
    await tester.pump();
  }

  UpdateState state() => container.read(updateProvider);

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  /// 下载要读写真文件，在假时钟里走不完，放到真的异步里跑。
  Future<void> download(WidgetTester tester) async {
    await tester.runAsync(() => container.read(updateProvider.notifier).download());
    await tester.pumpAndSettle();
  }

  testWidgets('有新版本：标题带版本号，说明、大小、发布日期，可以稍后', (tester) async {
    await host(tester);
    expect(state(), isA<UpdateAvailable>().having((s) => s.announce, 'announce', isTrue));
    await open(tester);

    expect(find.text('新版本\uFFFC0.2.0-beta.1', findRichText: true), findsOneWidget);
    expect(find.text('新增应用内检查更新'), findsOneWidget);
    expect(find.text('64.0 KB'), findsOneWidget);
    expect(find.text('11月30日'), findsOneWidget);
    expect(find.text('下载并安装'), findsOneWidget);
    expect(find.text('稍后'), findsOneWidget);
  });

  testWidgets('有分组的说明：一组一块，组名在上，每条短标题加一行说明，不再显示逐行简版', (tester) async {
    channel = FakeChannel(
      manifest: () => fakeManifest(
          sections: '[{"title":"Remi","items":[{"title":"代办更多事项","body":"报名活动、评教"}]},'
              '{"title":"修复","items":[{"body":"修正若干显示问题"}]}]'),
      apk: fakeApk,
    );
    await host(tester);
    await open(tester);

    expect(find.text('Remi'), findsOneWidget);
    expect(find.text('代办更多事项'), findsOneWidget);
    expect(find.text('报名活动、评教'), findsOneWidget);
    expect(find.text('修复'), findsOneWidget);
    expect(find.text('修正若干显示问题'), findsOneWidget);
    expect(find.text('新增应用内检查更新'), findsNothing);
  });

  testWidgets('下载中：按钮变成进度，没有稍后；面板开着下完就交给安装器并关上', (tester) async {
    await host(tester);
    await open(tester);
    channel.gate = Completer();

    late Future<void> running;
    await tester.runAsync(() async {
      running = container.read(updateProvider.notifier).download();
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(state(), isA<UpdateDownloading>());
    expect(find.text('0.0 / 0.1 MB'), findsOneWidget);
    expect(find.text('取消下载'), findsOneWidget);
    expect(find.text('稍后'), findsNothing);
    expect(find.text('下载并安装'), findsNothing);

    await tester.runAsync(() async {
      channel.gate!.complete();
      await running;
    });
    await tester.pumpAndSettle();

    expect(installer.installed, hasLength(1));
    expect(installer.installed.single.readAsBytesSync(), fakeApk);
    expect(find.text('新增应用内检查更新'), findsNothing);
  });

  /// 开始下载，停在半路，把面板收起来。
  Future<({Future<void> done})> collapse(WidgetTester tester) async {
    await host(tester);
    await open(tester);
    channel.gate = Completer();
    late Future<void> running;
    await tester.runAsync(() async {
      running = container.read(updateProvider.notifier).download();
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('取消下载'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('取消下载'), findsNothing);
    expect(state(), isA<UpdateDownloading>());
    return (done: running);
  }

  testWidgets('下载中收起面板：接着下，下好了说一声，点「安装」才打开安装器', (tester) async {
    final (done: running) = await collapse(tester);
    await tester.runAsync(() async {
      channel.gate!.complete();
      await running;
    });
    await tester.pumpAndSettle();
    expect(installer.installed, isEmpty);
    expect(find.text('新版本已下载'), findsOneWidget);

    await tester.tap(find.text('安装'));
    await tester.pumpAndSettle();
    expect(installer.installed, hasLength(1));
    expect(find.text('新增应用内检查更新'), findsNothing);
  });

  testWidgets('收起以后下载出错：提示条说原因，点「重试」接着下', (tester) async {
    final (done: running) = await collapse(tester);
    channel.fail = (o) => DioException.connectionError(requestOptions: o, reason: 'Failed host lookup');
    // 下到一半断了：取消这一次，按没网重来。
    await tester.runAsync(() async {
      container.read(updateProvider.notifier).cancelDownload();
      await running;
      await container.read(updateProvider.notifier).download();
    });
    await tester.pumpAndSettle();
    expect(find.text('无法连接更新服务器，请检查网络后重试。'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('取消下载回到有新版本，不留半截文件', (tester) async {
    await host(tester);
    await open(tester);
    channel.gate = Completer();
    late Future<void> running;
    await tester.runAsync(() async {
      running = container.read(updateProvider.notifier).download();
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    expect(find.text('取消下载'), findsOneWidget);
    // 点「取消下载」调的就是它；点按要在假时钟里派发，下载却在真的异步里，这里直接调。
    await tester.runAsync(() async {
      container.read(updateProvider.notifier).cancelDownload();
      await running;
    });
    channel.gate!.complete();
    await tester.pumpAndSettle();

    expect(state(), isA<UpdateAvailable>());
    expect(find.text('下载并安装'), findsOneWidget);
    expect(Directory('${cache.path}/update').listSync(), isEmpty);
  });

  testWidgets('没网：按钮上方说原因，重试，复制下载链接', (tester) async {
    await host(tester);
    await open(tester);
    channel.fail = (o) => DioException.connectionError(requestOptions: o, reason: 'Failed host lookup');
    await download(tester);

    expect(find.text('无法连接更新服务器，请检查网络后重试。'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
        (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(find.text('复制下载链接'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(copied, endsWith('apk/0.2.0-beta.1/rucgo-0.2.0-beta.1-arm64-v8a.apk'));
    // 提示条会落在面板底下，就在按钮上原地说，过两秒换回来。
    expect(find.text('已复制下载链接'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('复制下载链接'), findsOneWidget);

    // 网通了，重试就能下完。
    channel.fail = null;
    await download(tester);
    expect(installer.installed, hasLength(1));
  });

  testWidgets('超时单独说', (tester) async {
    await host(tester);
    await open(tester);
    channel.fail = (o) => DioException(requestOptions: o, type: DioExceptionType.receiveTimeout);
    await download(tester);
    expect(find.text('连接更新服务器超时，部分网络下较慢，请稍后重试。'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('包的摘要对不上：说校验失败，不交给安装器', (tester) async {
    // 大小一样、内容不同。
    channel = FakeChannel(manifest: fakeManifest, apk: Uint8List.fromList(fakeApk.reversed.toList()));
    await host(tester);
    await open(tester);
    await download(tester);
    expect(find.text('安装包校验失败，请重新下载。'), findsOneWidget);
    expect(installer.installed, isEmpty);
    expect(Directory('${cache.path}/update').listSync(), isEmpty);
  });

  testWidgets('稍后：当天不再弹，关于页仍记得有新版本；同一版明天也不弹，更新的一版照弹', (tester) async {
    await host(tester);
    await open(tester);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();

    expect(find.text('下载并安装'), findsNothing);
    expect(state(), isA<UpdateAvailable>().having((s) => s.announce, 'announce', isFalse));
    expect(state().newer?.versionName, '0.2.0-beta.1');
    expect(prefs.values[UpdateKeys.snoozed], 20030);

    // 同一天再进前台：不再去查。
    final before = channel.manifestRequests;
    await tester.runAsync(() => container.read(updateProvider.notifier).checkSilently());
    expect(channel.manifestRequests, before);

    // 第二天查到的还是这一版：不弹。
    now = DateTime(2026, 12, 1, 9);
    await tester.runAsync(() => container.read(updateProvider.notifier).checkSilently());
    expect(channel.manifestRequests, before + 1);
    expect(state(), isA<UpdateAvailable>().having((s) => s.announce, 'announce', isFalse));

    // 出了更新的一版：弹。
    now = DateTime(2026, 12, 2, 9);
    channel.manifest = () => fakeManifest(versionName: '0.2.0-beta.2', versionCode: 20031);
    await tester.runAsync(() => container.read(updateProvider.notifier).checkSilently());
    expect(state(), isA<UpdateAvailable>().having((s) => s.announce, 'announce', isTrue));
  });

  testWidgets('没有安装未知应用的权限：先说明，去设置，回来自动接着装', (tester) async {
    installer.allowed = false;
    await host(tester);
    await open(tester);
    await download(tester);

    expect(find.text('允许安装应用'), findsOneWidget);
    await tester.tap(find.text('前往系统设置'));
    await tester.pumpAndSettle();
    // 确认框是下载那一段（真的异步里）弹出来的，点完以后的那一步也在那边接着走。
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    expect(installer.settingsOpened, 1);
    expect(installer.installed, isEmpty);

    // 在系统设置里开了权限，回到应用。
    installer.allowed = true;
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pumpAndSettle();

    expect(installer.installed, hasLength(1));
    expect(find.text('新增应用内检查更新'), findsNothing);
  });
}
