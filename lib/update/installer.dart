import 'dart:io';

import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';

import 'update_failure.dart';

/// 把安装包交给系统安装器，以及安装前要问系统的几件事。
///
/// 原生侧见 `android/.../InstallChannel.kt`。交给安装器用 open_filex：它自带
/// FileProvider，应用缓存目录在它的路径表里。
class Installer {
  const Installer();

  static const _channel = MethodChannel('rucgo/install');

  /// 本机支持的 ABI，优先的在前。
  Future<List<String>> supportedAbis() async =>
      (await _channel.invokeListMethod<String>('supportedAbis'))!;

  /// 用户是否已允许本应用「安装未知应用」。
  Future<bool> canInstallPackages() async =>
      (await _channel.invokeMethod<bool>('canInstallPackages'))!;

  /// 打开系统设置里本应用的「安装未知应用」授权页。
  Future<void> openInstallSettings() => _channel.invokeMethod<void>('openInstallSettings');

  /// 打开系统安装器。安装器弹出即返回，装没装由用户在安装器里决定。
  Future<void> install(File apk) async {
    final result =
        await OpenFilex.open(apk.path, type: 'application/vnd.android.package-archive');
    if (result.type != ResultType.done) {
      throw UpdateInstallFailed('${result.type.name}: ${result.message}');
    }
  }
}
