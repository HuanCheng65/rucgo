import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../state/dependencies.dart';
import '../state/settings.dart' show appVersionProvider;
import 'installer.dart';
import 'manifest.dart';
import 'update_client.dart';
import 'update_failure.dart';
import 'update_policy.dart';
import 'update_state.dart';
import 'version.dart';

final updateClientProvider = Provider<UpdateClient>(
  (ref) {
    final client = UpdateClient(cacheDir: getApplicationCacheDirectory);
    ref.onDispose(client.close);
    return client;
  },
  name: 'updateClient',
);

final installerProvider = Provider<Installer>((ref) => const Installer(), name: 'installer');

final updatePolicyProvider = Provider<UpdatePolicy>(
  (ref) => UpdatePolicy(ref.watch(preferencesProvider)),
  name: 'updatePolicy',
);

/// 「接收测试版更新」的开关。
final betaUpdatesProvider =
    NotifierProvider<BetaUpdatesNotifier, bool>(BetaUpdatesNotifier.new, name: 'betaUpdates');

class BetaUpdatesNotifier extends Notifier<bool> {
  @override
  bool build() => ref.watch(updatePolicyProvider).beta;

  /// 存下开关，再按新渠道查一次。下载中不能换。
  Future<void> set(bool value) async {
    await ref.read(updatePolicyProvider).setBeta(value);
    state = value;
    await ref.read(updateProvider.notifier).recheck();
  }
}

final updateProvider =
    NotifierProvider<UpdateNotifier, UpdateState>(UpdateNotifier.new, name: 'update');

/// 检查、下载、安装更新。
///
/// 每天第一次进前台（含冷启动）静默查一次；[check] 是用户点的，不受限制。
class UpdateNotifier extends Notifier<UpdateState> {
  CancelToken? _cancel;

  UpdateClient get _client => ref.read(updateClientProvider);
  Installer get _installer => ref.read(installerProvider);
  UpdatePolicy get _policy => ref.read(updatePolicyProvider);

  @override
  UpdateState build() {
    final lifecycle = AppLifecycleListener(onResume: _onResume);
    ref.onDispose(lifecycle.dispose);
    // 冷启动不会触发 onResume。
    Future.microtask(checkSilently);
    return const UpdateIdle();
  }

  Future<int> _installedCode() async {
    final info = await ref.read(appVersionProvider.future);
    return versionCodeOf(stripBuildMetadata(info.version));
  }

  bool get _busy => state is UpdateChecking || state is UpdateDownloading;

  /// 从系统设置回来：刚给了「安装未知应用」权限，接着打开安装器。其余时候是每天一次
  /// 的静默检查。
  Future<void> _onResume() async {
    if (state case UpdateReadyToInstall(needsPermission: true)) return install();
    return checkSilently();
  }

  /// 进前台时调用。今天已经查过、或者正有事在进行时什么都不做。
  Future<void> checkSilently() async {
    if (_busy || state is UpdateReadyToInstall) return;
    if (!_policy.dueToday) return;

    state = const UpdateChecking(silent: true);
    final beta = _policy.beta;
    final UpdateInfo info;
    try {
      info = await _client.fetchLatest(includeBeta: beta);
    } on UpdateFailure catch (e) {
      if (_policy.beta != beta) return;
      state = UpdateFailed(e, silent: true);
      return;
    }
    // 查的时候换了渠道：结果作废，由 [recheck] 那一次说了算。
    if (_policy.beta != beta) return;
    await _policy.recordChecked();

    final installed = await _installedCode();
    state = info.versionCode > installed
        ? UpdateAvailable(info,
            forced: UpdatePolicy.isForced(info, installedCode: installed),
            announce: _policy.shouldAnnounce(info, installedCode: installed))
        : const UpdateUpToDate();
  }

  /// 用户点了「检查更新」。不看今天查没查过，也不看「稍后」。已经下好的包留着，不重查。
  Future<void> check() async {
    if (_busy || state is UpdateReadyToInstall) return;
    state = const UpdateChecking(silent: false);
    final beta = _policy.beta;
    final UpdateInfo info;
    try {
      info = await _client.fetchLatest(includeBeta: beta);
    } on UpdateFailure catch (e) {
      if (_policy.beta != beta) return;
      state = UpdateFailed(e, silent: false);
      return;
    }
    if (_policy.beta != beta) return;
    final installed = await _installedCode();
    state = info.versionCode > installed
        ? UpdateAvailable(info, forced: UpdatePolicy.isForced(info, installedCode: installed))
        : const UpdateUpToDate();
  }

  /// 换了渠道：原来查到的、下好的都不算数，按新渠道重查。没查成时下一次进前台再试。
  Future<void> recheck() async {
    if (state is UpdateDownloading) throw StateError('下载中不能换更新渠道');
    state = const UpdateIdle();
    await checkSilently();
  }

  /// 用户对这一版点了「稍后」。之后的静默检查不再为它弹面板，更新的版本照样弹；这一版
  /// 仍记作有新版本。
  Future<void> snooze() async {
    final current = state;
    if (current is! UpdateAvailable) {
      throw StateError('只有在「有新版本」时才能稍后，现在是 ${current.runtimeType}');
    }
    if (current.forced) {
      throw StateError('当前版本已低于最低可用版本，不能稍后');
    }
    await _policy.snooze(current.info);
    state = UpdateAvailable(current.info, forced: false);
  }

  /// 这台设备该下的那个安装包的完整地址。界面「复制下载链接」用。
  Future<Uri?> downloadUrl(UpdateInfo info) async =>
      info.apkFor(await _installer.supportedAbis())?.apk.url;

  /// 下载新版本。在「有新版本」或下载、安装出错之后调用。
  Future<void> download() async {
    final (info, forced) = switch (state) {
      UpdateAvailable(:final info, :final forced) => (info, forced),
      UpdateFailed(info: final info?, :final forced) => (info, forced),
      final other => throw StateError('现在是 ${other.runtimeType}，没有可下载的版本'),
    };

    final abis = await _installer.supportedAbis();
    final picked = info.apkFor(abis);
    if (picked == null) {
      state = UpdateFailed(UpdateNoApkForDevice(abis), silent: false, info: info, forced: forced);
      return;
    }

    final cancel = _cancel = CancelToken();
    state = UpdateDownloading(info, forced: forced, received: 0, total: picked.apk.size);
    try {
      final apk = await _client.download(
        picked.apk,
        fileName: 'rucgo-${info.versionName}-${picked.abi}.apk',
        cancel: cancel,
        onProgress: (received, _) => state = UpdateDownloading(info,
            forced: forced, received: received, total: picked.apk.size),
      );
      state = UpdateReadyToInstall(info, apk, forced: forced);
    } on DownloadCancelled {
      state = UpdateAvailable(info, forced: forced);
    } on UpdateFailure catch (e) {
      state = UpdateFailed(e, silent: false, info: info, forced: forced);
    } finally {
      _cancel = null;
    }
  }

  /// 取消正在进行的下载，回到「有新版本」。
  void cancelDownload() => _cancel?.cancel();

  /// 打开系统安装器。没有「安装未知应用」权限时不打开，而是在状态上标出
  /// [UpdateReadyToInstall.needsPermission]，由界面引导去 [openInstallSettings]。
  Future<void> install() async {
    final current = state;
    if (current is! UpdateReadyToInstall) {
      throw StateError('还没有下好的安装包，现在是 ${current.runtimeType}');
    }
    if (!await _installer.canInstallPackages()) {
      state = UpdateReadyToInstall(current.info, current.apk,
          forced: current.forced, needsPermission: true);
      return;
    }
    try {
      await _installer.install(current.apk);
    } on UpdateInstallFailed catch (e) {
      state = UpdateFailed(e, silent: false, info: current.info, forced: current.forced);
      return;
    }
    state = UpdateReadyToInstall(current.info, current.apk, forced: current.forced);
  }

  /// 打开系统设置里本应用的「安装未知应用」授权页。
  Future<void> openInstallSettings() => _installer.openInstallSettings();
}
