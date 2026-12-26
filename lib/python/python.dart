/// Remi 的 bash 里的 python 和 pip。
///
/// Python 第一次用到时从发布渠道下载，解开后放在应用数据目录的 python/ 下，以后都用这一份；做它的脚本在
/// packages/remi_python/bundle/。每条命令是系统隔离进程里的一次新的运行（packages/remi_python）：
/// 看得到的只有挂上去的文件夹，能连的只有公网地址，拿不到 App 的登录信息。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:remi_python/remi_python.dart';

import '../net/traffic.dart';
import '../update/manifest.dart' show updateBaseUrl;
import '../update/update_failure.dart' show classifyNetworkError;

/// 占用的空间。[runtime] 是 Python 本身，[libraries] 是 pip 装的全部，[installed] 是其中的每个库，大的在前。
class PythonUsage {
  const PythonUsage({this.runtime = 0, this.libraries = 0, this.installed = const []});

  final int runtime;
  final int libraries;
  final List<({String name, int bytes})> installed;

  int get total => runtime + libraries;
}

/// 一条 python 命令的结果。
typedef PythonResult = ({Uint8List stdout, String stderr, int exitCode});

class Python {
  Python({this.process = const RemiPython(), this.bundle = current, Dio? dio, Future<Directory> Function()? support})
    : _dio =
          dio ??
          (Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 30)))
            ..httpClientAdapter = MeteredAdapter(TrafficUse.download)),
      _support = support ?? getApplicationSupportDirectory;

  static final shared = Python();

  /// 现在用的是哪一份。由 .github/workflows/python.yml 做好上传，换新的时改这一行。
  static const current = (sha256: 'b5633a0f4385246970ac730a76ad9f888fcb13353501f182ca334de022a6c878', size: 24547790);

  /// 标准库按次版本分开放，pip 装的库也是：换了次版本，以前装的不能再用。
  static const version = '3.13';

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
  var _running = 0;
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
    _running++;
    try {
      return await _run(arguments, mounts: mounts, cwd: cwd, environment: environment, stdin: stdin, stopped: stopped);
    } finally {
      _running--;
    }
  }

  Future<PythonResult> _run(
    List<String> arguments, {
    required List<PythonMount> mounts,
    required String cwd,
    required Map<String, String> environment,
    required Uint8List? stdin,
    required Future<void>? stopped,
  }) async {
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
          (at: '/python/user', folder: '${home.parent.path}/user-$version', writable: true),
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

  /// 提前下载。没下载成的抛出。
  Future<void> download() => _install();

  Future<PythonUsage> usage() async => _measure((await _root()).path);

  /// 删掉 pip 装的库。有命令正在运行时不删，返回 false。
  Future<bool> clearLibraries() async {
    if (_running > 0) return false;
    final root = await _root();
    await for (final folder in root.list()) {
      if (_isUser(folder.path)) await folder.delete(recursive: true);
    }
    // 装好的 Python 认为它一直在。
    await Directory('${root.path}/user-$version').create();
    return true;
  }

  /// 连同库一起删掉，下次用到时重新下载。有命令正在运行时不删，返回 false。
  Future<bool> remove() async {
    if (_running > 0 || downloading.value != null) return false;
    _home = null;
    final root = await _root();
    if (!await root.exists()) return true;
    // 先改名：删到一半退出时，剩下的不会被当成完整的 Python。
    final home = Directory('${root.path}/${bundle.sha256}');
    if (await home.exists()) await home.rename('${root.path}/removed');
    await root.delete(recursive: true);
    return true;
  }

  Future<Directory> _root() async => Directory('${(await _support()).path}/python');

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
    final root = await _root();
    final home = Directory('${root.path}/${bundle.sha256}');
    await Directory('${root.path}/user-$version').create(recursive: true);
    if (await home.exists()) return home;
    // 没下完的、以前的版本。
    await for (final old in root.list()) {
      if (!old.path.endsWith('/user-$version')) await old.delete(recursive: true);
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

bool _isUser(String path) => path.split('/').last.startsWith('user-');

/// 几千个文件，放到别的 isolate 里量。
Future<PythonUsage> _measure(String root) => Isolate.run(() {
  int size(FileSystemEntity entity) {
    if (entity is File) return entity.existsSync() ? entity.lengthSync() : 0;
    if (entity is! Directory) return 0;
    return entity.listSync(recursive: true, followLinks: false).whereType<File>().fold(0, (sum, f) => sum + f.lengthSync());
  }

  if (!Directory(root).existsSync()) return const PythonUsage();
  var runtime = 0, libraries = 0;
  for (final folder in Directory(root).listSync(followLinks: false)) {
    _isUser(folder.path) ? libraries += size(folder) : runtime += size(folder);
  }
  final packages = Directory('$root/user-${Python.version}/lib/python${Python.version}/site-packages');
  final installed = <({String name, int bytes})>[
    if (packages.existsSync())
      for (final info in packages.listSync(followLinks: false).whereType<Directory>())
        if (info.path.endsWith('.dist-info')) ?_library(packages, info),
  ];
  return PythonUsage(
    runtime: runtime,
    libraries: libraries,
    installed: installed..sort((a, b) => b.bytes.compareTo(a.bytes)),
  );
});

/// 一个装好的库：名字在 METADATA 里，它的每个文件列在 RECORD 里。
({String name, int bytes})? _library(Directory packages, Directory info) {
  final metadata = File('${info.path}/METADATA'), record = File('${info.path}/RECORD');
  if (!metadata.existsSync() || !record.existsSync()) return null;
  final name = metadata.readAsLinesSync().firstWhere((line) => line.startsWith('Name: '), orElse: () => '');
  if (name.isEmpty) return null;
  var bytes = 0;
  for (final line in record.readAsLinesSync()) {
    // 「路径,校验,大小」，路径里有逗号时带引号。
    final path = line.startsWith('"') ? line.substring(1, line.lastIndexOf('"')) : line.split(',').first;
    final file = File('${packages.path}/$path');
    if (path.isNotEmpty && file.existsSync()) bytes += file.lengthSync();
  }
  return (name: name.substring('Name: '.length).trim(), bytes: bytes);
}
