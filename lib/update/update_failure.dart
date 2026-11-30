import 'dart:io';

import 'package:dio/dio.dart';

import 'manifest.dart';

/// 检查、下载、安装更新时出的错。界面按种类给出原因与下一步；原始错误留在
/// [cause] 里，供「复制错误信息」用，不直接显示。
sealed class UpdateFailure implements Exception {
  const UpdateFailure([this.cause]);

  final Object? cause;

  @override
  String toString() => '$runtimeType(${cause ?? ''})';
}

/// 连不上发布渠道：没网、域名解析不了、连接被拒。
class UpdateOffline extends UpdateFailure {
  const UpdateOffline(super.cause);
}

/// 连上了但等太久：建立连接、发送或接收超时。
class UpdateTimeout extends UpdateFailure {
  const UpdateTimeout(super.cause);
}

/// 下载到一半断了。重新下载会从头开始。
class UpdateInterrupted extends UpdateFailure {
  const UpdateInterrupted(super.cause);
}

/// 发布渠道回了非 2xx。
class UpdateServerError extends UpdateFailure {
  const UpdateServerError(this.statusCode, [super.cause]);

  final int? statusCode;
}

/// `latest.json` 格式不对。
class UpdateBadManifest extends UpdateFailure {
  const UpdateBadManifest(UpdateManifestError super.cause);
}

/// 这一版没有本机能装的 ABI。
class UpdateNoApkForDevice extends UpdateFailure {
  const UpdateNoApkForDevice(this.supportedAbis);

  final List<String> supportedAbis;
}

/// 下载下来的安装包大小或摘要对不上，已删掉。
class UpdateIntegrityError extends UpdateFailure {
  const UpdateIntegrityError({required this.expected, required this.actual})
      : super();

  /// 形如「size 20123456」「sha256 ab12…」。
  final String expected;
  final String actual;

  @override
  String toString() => 'UpdateIntegrityError(应为 $expected，实为 $actual)';
}

/// 系统安装器没能打开。
class UpdateInstallFailed extends UpdateFailure {
  const UpdateInstallFailed(super.cause);
}

/// 把网络层的错归到上面几种。只认识确定的几类；其余原样抛出，是程序错误。
///
/// 与 `net/http_client.dart` 的 `isOffline` 不同，连接超时单独算 [UpdateTimeout]：
/// 发布渠道在境外，校园网下「连得上但很慢」与「根本没网」要分开说。
UpdateFailure? classifyNetworkError(Object error) {
  if (error is! DioException) return null;
  return switch (error.type) {
    DioExceptionType.connectionError => UpdateOffline(error),
    DioExceptionType.connectionTimeout ||
    DioExceptionType.sendTimeout ||
    DioExceptionType.receiveTimeout =>
      UpdateTimeout(error),
    DioExceptionType.badResponse =>
      UpdateServerError(error.response?.statusCode, error),
    // 连接建立之后在读响应体时断开，dio 不再包成 connectionError，而是原样带着
    // 底层的 SocketException / HttpException。下载大文件时最常见。
    DioExceptionType.unknown
        when error.error is SocketException || error.error is HttpException =>
      UpdateInterrupted(error),
    _ => null,
  };
}
