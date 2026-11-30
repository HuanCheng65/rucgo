import 'dart:io';

import 'package:flutter/foundation.dart';

import 'manifest.dart';
import 'update_failure.dart';

/// 应用内更新走到了哪一步。界面只看它。
@immutable
sealed class UpdateState {
  const UpdateState();

  /// 已知的比当前新的版本：有新版本、下载中、待安装，以及下载或安装出错时。界面据此
  /// 挂红点。
  UpdateInfo? get newer => switch (this) {
        UpdateAvailable(:final info) ||
        UpdateDownloading(:final info) ||
        UpdateReadyToInstall(:final info) =>
          info,
        UpdateFailed(:final info) => info,
        _ => null,
      };
}

/// 还没查。
class UpdateIdle extends UpdateState {
  const UpdateIdle();
}

class UpdateChecking extends UpdateState {
  const UpdateChecking({required this.silent});

  /// 进前台时自动查的，不是用户点的。
  final bool silent;
}

class UpdateUpToDate extends UpdateState {
  const UpdateUpToDate();
}

/// 有新版本，还没下载。
class UpdateAvailable extends UpdateState {
  const UpdateAvailable(this.info, {required this.forced, this.announce = false});

  final UpdateInfo info;

  /// 当前版本已低于最低可用版本，不给「稍后」。
  final bool forced;

  /// 是静默检查查到、而且没被「稍后」过：外壳该主动弹面板。用户点「稍后」之后为假，
  /// 版本信息仍留着，关于页照样显示有新版本。
  final bool announce;
}

class UpdateDownloading extends UpdateState {
  const UpdateDownloading(this.info,
      {required this.forced, required this.received, required this.total});

  final UpdateInfo info;
  final bool forced;
  final int received;

  /// 总字节数，取自 `latest.json` 的 size。
  final int total;

  double get progress => total == 0 ? 0 : (received / total).clamp(0, 1).toDouble();
}

/// 下好、校验过了，等用户打开安装器。
class UpdateReadyToInstall extends UpdateState {
  const UpdateReadyToInstall(this.info, this.apk,
      {required this.forced, this.needsPermission = false});

  final UpdateInfo info;
  final File apk;
  final bool forced;

  /// 上一次点安装时发现没有「安装未知应用」权限。界面引导去系统设置，回来再点安装。
  final bool needsPermission;
}

class UpdateFailed extends UpdateState {
  const UpdateFailed(this.reason, {required this.silent, this.info, this.forced = false});

  final UpdateFailure reason;

  /// 出错的是静默检查。界面可以不打扰用户。
  final bool silent;

  /// 下载、安装时出错才有：重试直接再下这一版，不必再查一遍。
  final UpdateInfo? info;
  final bool forced;
}
