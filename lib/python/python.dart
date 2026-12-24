/// Remi 的 bash 里的 python 和 pip。
///
/// Python 第一次用到时从发布渠道下载，解开后放在应用数据目录的 python/ 下，以后都用这一份；做它的脚本在
/// packages/remi_python/bundle/。每条命令是系统隔离进程里的一次新的运行（packages/remi_python）：
/// 看得到的只有挂上去的文件夹，能连的只有公网地址，拿不到 App 的登录信息。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:remi_python/remi_python.dart';

import '../update/manifest.dart' show updateBaseUrl;
import '../update/update_failure.dart' show classifyNetworkError;

/// 一条 python 命令的结果。
typedef PythonResult = ({Uint8List stdout, String stderr, int exitCode});

class Python {
  Python({this.process = const RemiPython(), this.bundle = current, Dio? dio, Future<Directory> Function()? support})
    : _dio =
          dio ??
          Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 30))),
      _support = support ?? getApplicationSupportDirectory;

  static final shared = Python();

  /// 现在用的是哪一份。由 .github/workflows/python.yml 做好上传，换新的时改这一行。
  static const current = (sha256: 'b5633a0f4385246970ac730a76ad9f888fcb13353501f182ca334de022a6c878', size: 24547790);

  /// 标准库按次版本分开放，pip 装的库也是：换了次版本，以前装的不能再用。
  static const _version = '3.13';

  static const _limit = Duration(seconds: 120);

  /// 装库要下载，多给一些时间。
  static const _pipLimit = Duration(minutes: 5);

  /// 输出最多读回多少。
  static const _mostOutput = 4 * 1024 * 1024;

  final RemiPython process;
  final ({String sha256, int size}) bundle;
  final Dio _dio;
  final Future<Directory> Function() _support;

  /// 正在下载时是进度（0 到 1），否则为空。界面用。
  final ValueNotifier<double?> downloading = ValueNotifier(null);

  Future<Directory>? _home;
  var _next = 1;

  /// 运行一次 `python [arguments]`。用不了、下载不下来也写成一条命令的结果，由模型告诉用户。
  /// [stopped] 完成后停下。
  Future<PythonResult> run(
    List<String> arguments, {
    required List<PythonMount> mounts,
    required String cwd,
    Map<String, String> environment = const {},
    Uint8List? stdin,
    Future<void>? stopped,
  }) async {
    if (!await process.supported()) return _failed('这部手机不能运行 Python，需要 64 位的安卓系统。');
    final Directory home;
    try {
      home = await _install();
    } on DioException catch (e) {
      return _failed(
        'Python 第一次使用时需要下载（约 ${(bundle.size / 1e6).round()} MB），没有下载成功：'
        '${classifyNetworkError(e) == null ? e : '网络连接失败'}。请用户检查网络后重试。',
      );
    }
    final io = await Directory.systemTemp.createTemp('python-');
    // 也是隔离进程的实例名，安卓只收字母、数字、下划线和点。
    final id = '${identityHashCode(this)}_${_next++}';
    var over = false;
    unawaited(stopped?.then((_) => over ? null : process.stop(id)));
    try {
      final input = stdin == null ? null : File('${io.path}/in');
      await input?.writeAsBytes(stdin!);
      final output = File('${io.path}/out'), errors = File('${io.path}/err');
      final limit = arguments.length > 1 && arguments[0] == '-m' && arguments[1] == 'pip' ? _pipLimit : _limit;
      final outcome = await process.run(
        id: id,
        mounts: [
          (at: '/python/user', folder: '${home.parent.path}/user-$_version', writable: true),
          (at: '/python', folder: home.path, writable: false),
          ...mounts,
        ],
        cwd: cwd,
        arguments: arguments,
        environment: environment,
        input: input?.path,
        output: output.path,
        errors: errors.path,
        limit: limit,
      );
      final said = utf8.decode(await _read(errors), allowMalformed: true);
      final (code, why) = switch (outcome) {
        (code: final int code, ended: _) => (code, ''),
        (code: _, ended: 'timeout') => (124, 'python 运行超过 ${limit.inSeconds} 秒，已停止。\n'),
        (code: _, ended: 'stopped') => (130, 'python 已停止。\n'),
        _ => (137, 'python 进程意外退出，可能是内存不足。\n'),
      };
      return (
        stdout: await _read(output),
        stderr: said.isEmpty || said.endsWith('\n') || why.isEmpty ? '$said$why' : '$said\n$why',
        exitCode: code,
      );
    } finally {
      over = true;
      await io.delete(recursive: true);
    }
  }

  static PythonResult _failed(String why) => (stdout: Uint8List(0), stderr: '$why\n', exitCode: 127);

  static Future<Uint8List> _read(File file) async {
    if (!await file.exists()) return Uint8List(0);
    final opened = await file.open();
    try {
      return await opened.read(_mostOutput);
    } finally {
      await opened.close();
    }
  }

  /// 装好的 Python 在哪，没装的先装。几条命令同时要时只装一次；没装成的下次再试。
  Future<Directory> _install() {
    final pending = _home ??= _fetch();
    pending.then((_) {}, onError: (Object _) => _home = null);
    return pending;
  }

  Future<Directory> _fetch() async {
    final root = Directory('${(await _support()).path}/python');
    final home = Directory('${root.path}/${bundle.sha256}');
    await Directory('${root.path}/user-$_version').create(recursive: true);
    if (await home.exists()) return home;
    // 没下完的、以前的版本。
    await for (final old in root.list()) {
      if (!old.path.endsWith('/user-$_version')) await old.delete(recursive: true);
    }
    final zip = File('${root.path}/download.zip');
    downloading.value = 0;
    try {
      await _dio.download(
        '$updateBaseUrl/python/${bundle.sha256}.zip',
        zip.path,
        onReceiveProgress: (got, _) => downloading.value = (got / bundle.size).clamp(0, 1),
      );
      final digest = '${await sha256.bind(zip.openRead()).first}';
      if (digest != bundle.sha256) throw StateError('下载的 Python 内容不对：$digest');
      final part = Directory('${root.path}/part');
      await process.unpack(zip: zip.path, to: part.path);
      // 解完才改名：有这个文件夹就说明是完整的。
      return await part.rename(home.path);
    } finally {
      downloading.value = null;
      if (await zip.exists()) await zip.delete();
    }
  }
}
