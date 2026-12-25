import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;

import '../python/python.dart';
import '../workspace/dir_fs.dart';
import '../workspace/file_tools.dart';
import '../workspace/workspace.dart';
import 'skills.dart';

/// 外壳脚本，工作区与建应用共用。
Future<String> loadShell() => rootBundle.loadString('assets/miniapp/shell.js');

List<String> _segments(String path) {
  final segments = <String>[if (!path.startsWith('/')) 'work'];
  for (final s in path.split('/')) {
    if (s == '..') {
      if (segments.isNotEmpty) segments.removeLast();
    } else if (s.isNotEmpty && s != '.') {
      segments.add(s);
    }
  }
  return segments;
}

/// [path] 的完整写法：相对路径从 /work 算，去掉 . 与 ..。
String fullPath(String path) => '/${_segments(path).join('/')}';

/// 工作区路径 [path]（/work、/files 下的）对应磁盘上的哪个文件，相对路径从 /work 算。不在这两个
/// 文件夹里，或文件不存在时为空。[work]、[files] 是它们在磁盘上的位置。
File? fileInWorkspace(String path, {required String? work, required String? files}) {
  final segments = _segments(path);
  final folder = switch (segments.firstOrNull) { 'work' => work, 'files' => files, _ => null };
  if (folder == null) return null;
  final file = File([folder, ...segments.skip(1)].join('/'));
  if (!file.existsSync()) return null;
  // 代码能在 /work 里建符号链接，指到外面的不认。
  return file.resolveSymbolicLinksSync().startsWith('${Directory(folder).resolveSymbolicLinksSync()}/') ? file : null;
}

/// 一段对话（或一个自动任务）的工作区：read、write、edit、bash 四件工具在里面干活，
/// 太长的工具结果也存在这里（见 `ToolBox.run`）。
///
/// 挂载：
/// - /work：可读写，只属于这段对话。对话存着时在 [workDir]，跟着对话保存、删对话时一起删；
///   不存时在临时文件夹里，换对话时删掉。
/// - /files：用户在这段对话里发来的文件和 web_fetch 下载的文件，只读。放在 [filesDir]，存与删同 /work。
/// - /skills：做法说明，只读（见 `skills.dart`）。
/// - /apps：用户装的迷你应用的源码，只读，一个应用一个文件夹。
/// - /tmp：临时文件夹，用完即弃。
/// - /system/fonts：手机自带的字体，只读，画图时用。路径与安卓上一致。
///
/// 第一次用到时才起（要开一个 isolate、载入外壳脚本），一段对话一个，换对话时 [dispose]。
class ChatWorkspace {
  ChatWorkspace({
    required this.shell,
    this.workDir,
    this.filesDir,
    this.apps,
    this.skills = builtinSkills,
    this.fontsDir = systemFonts,
    Python? python,
  }) : _python = python ?? Python.shared;

  /// 外壳脚本（assets/miniapp/shell.js）。
  final Future<String> Function() shell;

  /// /work、/files 在磁盘上的位置；为空时放在临时文件夹里。
  final String? workDir;
  final String? filesDir;

  /// 手机的字体在磁盘上的位置，没有这个文件夹时不挂。
  final String fontsDir;

  /// /apps 下挂哪些应用。
  final Future<List<DirMount>> Function()? apps;

  final Python _python;

  /// 正在跑的 python 等它完成就停，见 [stopPython]。
  var _stop = Completer<void>();

  /// /skills 下放哪几份，起工作区时定下。
  List<Skill> skills;

  /// /work 的上限：一个文件、文件个数、总大小。
  static const limits = DirLimits(maxFileBytes: 5 * 1024 * 1024, maxFiles: 500, maxBytes: 50 * 1024 * 1024);

  static const systemFonts = '/system/fonts';

  static const _tmpLimits = DirLimits(maxFiles: 2000, maxBytes: 200 * 1024 * 1024);

  late final Directory _tmp = Directory.systemTemp.createTempSync('remi-chat-');
  bool _tmpMade = false;

  String _tmpDir(String name) {
    _tmpMade = true;
    return (Directory('${_tmp.path}/$name')..createSync()).path;
  }

  /// 用户发来的和 web_fetch 下载的文件放在磁盘上的哪里（/files）。
  String get filesPath => filesDir ?? _tmpDir('files');

  /// /work 在磁盘上的位置。
  late final String _workPath = workDir ?? _tmpDir('work');

  /// 一份文本文件此刻的内容，没有、读不到为空。不用起工作区。
  ///
  /// 命令和 Python 直接写磁盘，可能正写到一半，也可能写进了不成字的字节：照样读，不报错。
  Future<String?> readText(String path) async {
    try {
      final bytes = await fileAt(path)?.readAsBytes();
      return bytes == null ? null : utf8.decode(bytes, allowMalformed: true);
    } on FileSystemException {
      return null;
    }
  }

  /// 开始办之前先放好一份文本文件。[path] 在 /work 下。
  Future<void> putText(String path, String content) async {
    if (!path.startsWith('/work/')) throw ArgumentError.value(path, 'path', '只能放在 /work 下');
    final file = File('$_workPath/${path.substring('/work/'.length)}');
    await file.parent.create(recursive: true);
    replaceFile(file.path, utf8.encode(content));
  }

  /// 工作区里的一个文件，见 [fileInWorkspace]。
  File? fileAt(String path) => fileInWorkspace(path, work: _workPath, files: filesPath);

  Future<FileTools>? _files;
  Workspace? _ws;
  bool _disposed = false;
  int _saved = 0;

  /// 工作区里的文件工具，第一次调用时起工作区。起不来的抛出，下次再试。
  Future<FileTools> files() {
    if (_disposed) throw StateError('工作区已经关了');
    final pending = _files ??= _start();
    pending.then((_) {}, onError: (Object _) {
      if (identical(_files, pending)) _files = null;
    });
    return pending;
  }

  Future<FileTools> _start() async {
    final skillsDir = _tmpDir('skills');
    for (final MapEntry(key: path, value: content) in skillFiles(skills).entries) {
      final file = File('$skillsDir/$path');
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
    }
    final mounts = [
      DirMount('/work', _workPath, limits: limits),
      DirMount('/files', filesPath, readOnly: true, limits: const DirLimits(hidden: false)),
      DirMount('/tmp', _tmpDir('tmp'), limits: _tmpLimits),
      DirMount('/skills', skillsDir, readOnly: true),
      if (Directory(fontsDir).existsSync()) DirMount(systemFonts, fontsDir, readOnly: true),
      ...?await apps?.call(),
    ];
    for (final m in mounts) {
      await Directory(m.path).create(recursive: true);
    }
    final ws = await Workspace.start(
      shell: await shell(),
      profile: 'remi',
      cwd: '/work',
      debugName: 'chat-workspace',
      mounts: mounts,
      onHost: (call) => _runPython(call, mounts),
    );
    if (_disposed) {
      ws.dispose();
      _dropTmp();
      throw StateError('工作区已经关了');
    }
    _ws = ws;
    return FileTools(ws, cwd: '/work');
  }

  /// 把一段太长的工具结果存进 /work/results/，交回存下的路径。名字按工具名编号，不覆盖
  /// 已有的（重新打开的对话里，以前存的还在）。
  Future<String> save(String tool, String content) =>
      _save('results/${tool.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}', 'json', content);

  /// 把交接时换掉的一段原文存进 /work/history/，交回存下的路径。
  Future<String> saveHistory(String content) => _save('history/part', 'txt', content);

  Future<String> _save(String base, String extension, String content) async {
    final ws = (await files()).ws;
    for (var n = _saved + 1;; n++) {
      final path = '/work/$base-$n.$extension';
      if (await ws.read(path) != null) continue;
      await ws.write(path, content);
      _saved = n;
      return path;
    }
  }

  Future<Map<String, Object?>> _runPython(Map<String, Object?> call, List<DirMount> mounts) async {
    final stdin = call['stdin'] as String?;
    final r = await _python.run(
      (call['args']! as List<Object?>).cast(),
      mounts: [for (final m in mounts) (at: m.at, folder: m.path, writable: !m.readOnly)],
      cwd: call['cwd']! as String,
      environment: (call['env']! as Map<String, Object?>).cast(),
      stdin: stdin == null ? null : base64Decode(stdin),
      stopped: _stop.future,
    );
    return {'stdout': base64Encode(r.stdout), 'stderr': r.stderr, 'exitCode': r.exitCode};
  }

  /// 停下正在跑的 python（用户按了停止）。
  void stopPython() {
    _stop.complete();
    _stop = Completer();
  }

  void dispose() {
    _disposed = true;
    stopPython();
    _ws?.dispose();
    _ws = null;
    _files = null;
    _dropTmp();
  }

  void _dropTmp() {
    if (_tmpMade) _tmp.deleteSync(recursive: true);
    _tmpMade = false;
  }
}
