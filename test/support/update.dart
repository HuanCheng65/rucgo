import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/update/installer.dart';
import 'package:rucgo/update/update_client.dart';
import 'package:rucgo/update/update_policy.dart';
import 'package:rucgo/update/update_provider.dart';
import 'package:rucgo/update/update_state.dart';

import 'reminders.dart' show MemoryPrefs;

/// 停在某个状态、不联网的检查更新。页面测试里不关心更新的地方用它。
class FixedUpdate extends UpdateNotifier {
  FixedUpdate([this.initial = const UpdateIdle()]);

  final UpdateState initial;

  @override
  UpdateState build() => initial;
}

Override fixedUpdate([UpdateState state = const UpdateIdle()]) =>
    updateProvider.overrideWith(() => FixedUpdate(state));

/// 假的安装器：只记下调用，权限由 [allowed] 定。
class FakeInstaller extends Installer {
  FakeInstaller({this.allowed = true});

  bool allowed;
  final installed = <File>[];
  var settingsOpened = 0;

  @override
  Future<List<String>> supportedAbis() async => const ['arm64-v8a'];

  @override
  Future<bool> canInstallPackages() async => allowed;

  @override
  Future<void> openInstallSettings() async => settingsOpened++;

  @override
  Future<void> install(File apk) async => installed.add(apk);
}

/// 假的发布渠道：`latest.json` 取 [manifest]，`beta.json` 取 [beta]（没给就是 404），
/// 安装包取 [apk]。[gate] 给了就等它完成
/// 才把包的后半截发出来，测「下载中」用。
class FakeChannel implements HttpClientAdapter {
  FakeChannel({required this.manifest, required this.apk, this.beta, this.gate, this.fail});

  String Function() manifest;
  String Function()? beta;
  final Uint8List apk;
  Completer<void>? gate;

  /// 给了就让请求抛它。
  DioException Function(RequestOptions options)? fail;

  var manifestRequests = 0;

  @override
  Future<ResponseBody> fetch(
      RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    if (fail case final fail?) throw fail(options);
    if (options.uri.path.endsWith('latest.json')) {
      manifestRequests++;
      return ResponseBody.fromString(manifest(), 200);
    }
    if (options.uri.path.endsWith('beta.json')) {
      final beta = this.beta;
      return beta == null ? ResponseBody.fromString('', 404) : ResponseBody.fromString(beta(), 200);
    }
    final gate = this.gate;
    final half = apk.length ~/ 2;
    return ResponseBody(
      () async* {
        yield apk.sublist(0, half);
        if (gate != null) await gate.future;
        yield apk.sublist(half);
      }(),
      200,
      headers: {
        Headers.contentLengthHeader: ['${apk.length}'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

final fakeApk = Uint8List.fromList(List.generate(64 * 1024, (i) => i % 241));
final fakeApkSha = sha256.convert(fakeApk).toString();

/// 一份 `latest.json`，安装包是 [fakeApk]。
String fakeManifest({
  String versionName = '0.2.0-beta.1',
  int versionCode = 20030,
  String? minSupported,
  String? sections,
  String? whatsNew,
}) =>
    '{"versionName":"$versionName","versionCode":$versionCode,'
    '"publishedAt":"2026-11-30T02:00:00Z",'
    '${minSupported == null ? '' : '"minSupported":"$minSupported",'}'
    '"notes":["新增应用内检查更新","修正若干问题"],'
    '${sections == null ? '' : '"sections":$sections,'}'
    '${whatsNew == null ? '' : '"whatsNew":$whatsNew,'}'
    '"apk":{"arm64-v8a":{"path":"apk/$versionName/rucgo-$versionName-arm64-v8a.apk",'
    '"size":${fakeApk.length},"sha256":"$fakeApkSha"}}}';

/// 真的 [UpdateNotifier]，背后换成假的渠道、安装器、偏好与时钟，装的是 [installed] 这一版。
List<Override> updateOverrides({
  required FakeChannel channel,
  required FakeInstaller installer,
  required MemoryPrefs prefs,
  required Directory cache,
  DateTime Function()? now,
  String installed = '0.1.0-alpha.3+3f2a1c9',
}) =>
    [
      updateClientProvider.overrideWithValue(
          UpdateClient(dio: Dio()..httpClientAdapter = channel, cacheDir: () async => cache)),
      installerProvider.overrideWithValue(installer),
      updatePolicyProvider.overrideWithValue(UpdatePolicy(prefs, now: now)),
      appVersionProvider.overrideWithValue(AsyncData(PackageInfo(
        appName: 'RUCGo',
        packageName: 'me.starrydream.rucgo',
        version: installed,
        buildNumber: '12003',
      ))),
    ];
