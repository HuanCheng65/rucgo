import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../net/traffic.dart';
import 'manifest.dart';
import 'update_failure.dart';

/// 用户取消了下载。不是错误：界面回到「有新版本」。
class DownloadCancelled implements Exception {
  const DownloadCancelled();
}

/// 向发布渠道取版本说明、下载安装包。
///
/// 自己一个 [Dio]，不用 `net/http_client.dart` 的 RucHttp：发布渠道与学校无关，
/// 请求里不带 Cookie、不带 WebView 的 User-Agent，也不经过登录态那一套拦截器。
/// User-Agent 是 dart:io 的默认值。
class UpdateClient {
  UpdateClient({Dio? dio, required this.cacheDir})
      : _dio = dio ??
            (Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              // 下载时是两块数据之间最长等多久，不是整个文件。
              receiveTimeout: const Duration(seconds: 30),
            ))..httpClientAdapter = MeteredAdapter(TrafficUse.download));

  final Dio _dio;

  /// 关闭底层连接池。
  void close() => _dio.close();

  /// 应用缓存目录。安装包下到它下面的 update/。
  final Future<Directory> Function() cacheDir;

  /// 取最新版本的说明。[includeBeta] 时正式版与测试版里取较新的那个：测试版之后出了
  /// 正式版，或正式版先出了修订版，各自照版本号比。
  ///
  /// 网络问题抛对应的 [UpdateFailure]，格式不对抛 [UpdateBadManifest]。
  Future<UpdateInfo> fetchLatest({required bool includeBeta}) async {
    if (!includeBeta) return _fetch(latestManifestUrl);
    final stable = await _fetch(latestManifestUrl);
    final beta = await _fetchBeta();
    return beta != null && beta.versionCode > stable.versionCode ? beta : stable;
  }

  /// 最新的测试版；从没发过测试版时为 null。只有 404 表示没发过，其余的错照报。
  Future<UpdateInfo?> _fetchBeta() async {
    try {
      return await _fetch(betaManifestUrl);
    } on UpdateServerError catch (e) {
      if (e.statusCode == HttpStatus.notFound) return null;
      rethrow;
    }
  }

  Future<UpdateInfo> _fetch(Uri url) async {
    final Response<String> response;
    try {
      response = await _dio.getUri<String>(
        url,
        // 发布新版只换这一个文件，不能让中间的缓存把旧的留住。
        options: Options(responseType: ResponseType.plain, headers: {'Cache-Control': 'no-cache'}),
      );
    } on DioException catch (e) {
      throw classifyNetworkError(e) ?? e;
    }
    try {
      return UpdateInfo.parse(response.data!);
    } on UpdateManifestError catch (e) {
      throw UpdateBadManifest(e);
    }
  }

  /// 把 [apk] 下到应用缓存目录，校验大小与摘要后返回文件。
  ///
  /// 每次都从头下：先清掉目录里以前下的包（包括没下完的）。校验不过的删掉，抛
  /// [UpdateIntegrityError]；用 [cancel] 取消时删掉半截文件，抛 [DownloadCancelled]。
  Future<File> download(
    ApkAsset apk, {
    required String fileName,
    required CancelToken cancel,
    void Function(int received, int total)? onProgress,
  }) async {
    final dir = Directory('${(await cacheDir()).path}/update');
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);

    final part = File('${dir.path}/$fileName.part');
    try {
      await _dio.downloadUri(
        apk.url,
        part.path,
        cancelToken: cancel,
        onReceiveProgress: onProgress,
        deleteOnError: true,
      );
    } on DioException catch (e) {
      // deleteOnError 在取消时不一定删得掉：取消那一刻流还停在半截，dio 关文件、删文件
      // 都在报错之后才轮到。这里自己删一次，不留半截文件。
      try {
        await part.delete();
      } on PathNotFoundException {
        // 还没建出来，或 dio 先删掉了。
      }
      if (CancelToken.isCancel(e)) throw const DownloadCancelled();
      throw classifyNetworkError(e) ?? e;
    }

    await verifyApk(part, apk);
    return part.rename('${dir.path}/$fileName');
  }
}

/// 核对 [file] 的大小与 SHA-256 是否与 [expected] 一致；不一致就删掉文件并抛
/// [UpdateIntegrityError]。
Future<void> verifyApk(File file, ApkAsset expected) async {
  final size = await file.length();
  if (size != expected.size) {
    await file.delete();
    throw UpdateIntegrityError(expected: 'size ${expected.size}', actual: 'size $size');
  }
  final digest = (await sha256.bind(file.openRead()).first).toString();
  if (digest != expected.sha256) {
    await file.delete();
    throw UpdateIntegrityError(expected: 'sha256 ${expected.sha256}', actual: 'sha256 $digest');
  }
}
