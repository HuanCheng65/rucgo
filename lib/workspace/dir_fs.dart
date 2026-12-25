/// 外壳（assets/miniapp/shell.js）里挂上的真实文件夹：同步桥 `rucgo.fs` 背后的读写。
///
/// 一个 [DirFs] 管一个文件夹，路径都相对它（以 / 开头）。规矩在这里守：出不了这个文件夹
/// （.. 与链接都不认）、只读的写不进、单个文件和文件数有上限、可以不许点开头的名字。
/// 失败答 `{e: 错误码, m: 说明}`，外壳照 node 的样子报给命令（ENOENT、EROFS……）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 一个文件夹挂载的规矩。
class DirLimits {
  const DirLimits({this.readOnly = false, this.maxFileBytes, this.maxFiles, this.maxBytes, this.hidden = true});

  factory DirLimits.fromJson(Map<String, Object?> j) => DirLimits(
        readOnly: j['readOnly'] == true,
        maxFileBytes: j['maxFileBytes'] as int?,
        maxFiles: j['maxFiles'] as int?,
        maxBytes: j['maxBytes'] as int?,
        hidden: j['hidden'] != false,
      );

  final bool readOnly;

  /// 单个文件最多多少字节。
  final int? maxFileBytes;

  /// 最多多少个文件。
  final int? maxFiles;

  /// 全部文件加起来最多多少字节。
  final int? maxBytes;

  /// 许不许点开头的文件名。不许时列目录也看不到它们。
  final bool hidden;

  Map<String, Object?> toJson() => {
        if (readOnly) 'readOnly': true,
        'maxFileBytes': ?maxFileBytes,
        'maxFiles': ?maxFiles,
        'maxBytes': ?maxBytes,
        if (!hidden) 'hidden': false,
      };
}

/// 读写失败：[code] 是 ENOENT、EROFS 这类错误码。
class DirFsError implements Exception {
  const DirFsError(this.code, [this.detail]);
  final String code;
  final String? detail;
}

/// 整个换掉一个文件：写在旁边，写完再换上去。同时在读的看到的不是旧的就是新的，读不到半份。
void replaceFile(String path, List<int> bytes) {
  final cut = path.lastIndexOf('/') + 1;
  final draft = File('${path.substring(0, cut)}.${path.substring(cut)}.new');
  try {
    draft
      ..writeAsBytesSync(bytes, flush: true)
      ..renameSync(path);
  } on Object {
    if (draft.existsSync()) draft.deleteSync();
    rethrow;
  }
}

class DirFs {
  DirFs(this.root, [this.limits = const DirLimits()]);

  /// 文件夹的绝对路径。
  final String root;
  final DirLimits limits;

  /// 处理外壳发来的一次调用：`[op, path, ...]`（挂载编号已由调用方去掉）。
  Object? handle(List<Object?> message) {
    try {
      final [op as String, path as String, ...args] = message;
      return switch (op) {
        'stat' => _stat(path),
        'ls' => _ls(path),
        'read' => utf8.decode(_read(path), allowMalformed: true),
        'readBytes' => base64.encode(_read(path)),
        'write' => _write(path, utf8.encode(args.first! as String), append: false),
        'append' => _write(path, utf8.encode(args.first! as String), append: true),
        'writeBytes' => _write(path, base64.decode(args.first! as String), append: false),
        'appendBytes' => _write(path, base64.decode(args.first! as String), append: true),
        'mkdir' => _mkdir(path, recursive: args.firstOrNull == true),
        'rm' => _rm(path, recursive: args.elementAtOrNull(0) == true, force: args.elementAtOrNull(1) == true),
        'cp' => _cp(path, args.first! as String, recursive: args.elementAtOrNull(1) == true),
        'mv' => _mv(path, args.first! as String),
        'all' => _all(),
        _ => throw DirFsError('EINVAL', '不认识 $op'),
      };
    } on DirFsError catch (f) {
      return {'e': f.code, 'm': ?f.detail};
    } on FileSystemException catch (e) {
      return {'e': _code(e), 'm': e.osError?.message ?? e.message};
    }
  }

  static String _code(FileSystemException e) => switch (e.osError?.errorCode) {
        2 => 'ENOENT',
        13 => 'EACCES',
        17 => 'EEXIST',
        20 => 'ENOTDIR',
        21 => 'EISDIR',
        28 => 'ENOSPC',
        39 || 66 => 'ENOTEMPTY',
        _ => 'EIO',
      };

  /// 相对路径 → 绝对路径。出不去、不许的名字在这里挡下。
  String _abs(String path) {
    final parts = <String>[];
    for (final p in path.split('/')) {
      if (p.isEmpty || p == '.') continue;
      if (p == '..') throw const DirFsError('EACCES', '不能出这个文件夹');
      if (!limits.hidden && p.startsWith('.')) throw const DirFsError('EACCES', '不能用点开头的名字');
      parts.add(p);
    }
    // 路上不许有链接：链接可能指到外面。
    var at = root;
    for (final p in parts) {
      at = '$at/$p';
      if (FileSystemEntity.typeSync(at, followLinks: false) == FileSystemEntityType.link) {
        throw const DirFsError('EACCES', '不认链接');
      }
    }
    return at;
  }

  FileSystemEntityType _type(String abs) => FileSystemEntity.typeSync(abs, followLinks: false);

  void _writable() {
    if (limits.readOnly) throw const DirFsError('EROFS');
  }

  /// 一个文件的全部字节。
  Uint8List bytes(String path) => _read(path);

  Object? _stat(String path) {
    final abs = _abs(path);
    final st = FileStat.statSync(abs);
    return switch (st.type) {
      // 文件夹还没建：里面是空的。
      FileSystemEntityType.notFound when abs == root => {'t': 'd', 'm': 0},
      FileSystemEntityType.notFound => null,
      FileSystemEntityType.directory => {'t': 'd', 'm': st.modified.millisecondsSinceEpoch},
      _ => {'t': 'f', 's': st.size, 'm': st.modified.millisecondsSinceEpoch},
    };
  }

  List<Map<String, String>> _ls(String path) {
    final abs = _abs(path);
    switch (_type(abs)) {
      case FileSystemEntityType.notFound when abs == root:
        return const [];
      case FileSystemEntityType.notFound:
        throw const DirFsError('ENOENT');
      case FileSystemEntityType.directory:
        break;
      default:
        throw const DirFsError('ENOTDIR');
    }
    final out = <Map<String, String>>[];
    for (final e in Directory(abs).listSync(followLinks: false)) {
      final name = e.path.substring(abs.length + 1);
      if (!limits.hidden && name.startsWith('.')) continue;
      if (e is Link) continue;
      out.add({'n': name, 't': e is Directory ? 'd' : 'f'});
    }
    out.sort((a, b) => a['n']!.compareTo(b['n']!));
    return out;
  }

  Uint8List _read(String path) {
    final abs = _abs(path);
    switch (_type(abs)) {
      case FileSystemEntityType.notFound:
        throw const DirFsError('ENOENT');
      case FileSystemEntityType.directory:
        throw const DirFsError('EISDIR');
      default:
        return File(abs).readAsBytesSync();
    }
  }

  void _parent(String abs) {
    final parent = abs.substring(0, abs.lastIndexOf('/'));
    if (parent.length < root.length) return;
    switch (_type(parent)) {
      case FileSystemEntityType.directory:
        return;
      case FileSystemEntityType.notFound:
        throw const DirFsError('ENOENT');
      default:
        throw const DirFsError('ENOTDIR');
    }
  }

  Object? _write(String path, List<int> bytes, {required bool append}) {
    _writable();
    final abs = _abs(path);
    _parent(abs);
    final type = _type(abs);
    if (type == FileSystemEntityType.directory) throw const DirFsError('EISDIR');
    final exists = type != FileSystemEntityType.notFound;
    final old = exists ? File(abs).lengthSync() : 0;
    final size = append ? old + bytes.length : bytes.length;
    if (limits.maxFileBytes case final max? when size > max) {
      throw DirFsError('EFBIG', '单个文件最多 ${_kb(max)}');
    }
    _room(files: exists ? 0 : 1, bytes: size - old);
    if (append) {
      File(abs).writeAsBytesSync(bytes, mode: FileMode.append, flush: true);
    } else {
      replaceFile(abs, bytes);
    }
    return null;
  }

  Object? _mkdir(String path, {required bool recursive}) {
    _writable();
    final abs = _abs(path);
    switch (_type(abs)) {
      case FileSystemEntityType.directory:
        if (recursive) return null;
        throw const DirFsError('EEXIST');
      case FileSystemEntityType.notFound:
        if (!recursive) _parent(abs);
        Directory(abs).createSync(recursive: true);
        return null;
      default:
        throw const DirFsError('EEXIST');
    }
  }

  Object? _rm(String path, {required bool recursive, required bool force}) {
    _writable();
    final abs = _abs(path);
    if (abs == root) throw const DirFsError('EPERM', '不能删挂载点本身');
    switch (_type(abs)) {
      case FileSystemEntityType.notFound:
        if (force) return null;
        throw const DirFsError('ENOENT');
      case FileSystemEntityType.directory:
        if (!recursive) throw const DirFsError('EISDIR');
        Directory(abs).deleteSync(recursive: true);
      default:
        File(abs).deleteSync();
    }
    return null;
  }

  Object? _cp(String from, String to, {required bool recursive}) {
    _writable();
    final src = _abs(from);
    final dest = _abs(to);
    _parent(dest);
    switch (_type(src)) {
      case FileSystemEntityType.notFound:
        throw const DirFsError('ENOENT');
      case FileSystemEntityType.directory:
        if (!recursive) throw const DirFsError('EISDIR');
        if (dest == src || dest.startsWith('$src/')) throw const DirFsError('EINVAL', '不能复制到自己里面');
        final files = _files(src);
        _room(files: files.length, bytes: files.fold(0, (n, f) => n + f.lengthSync()));
        Directory(dest).createSync(recursive: true);
        for (final f in files) {
          final target = File('$dest${f.path.substring(src.length)}');
          target.parent.createSync(recursive: true);
          f.copySync(target.path);
        }
      default:
        final size = File(src).lengthSync();
        final type = _type(dest);
        if (type == FileSystemEntityType.directory) throw const DirFsError('EISDIR');
        final old = type == FileSystemEntityType.notFound ? 0 : File(dest).lengthSync();
        _room(files: type == FileSystemEntityType.notFound ? 1 : 0, bytes: size - old);
        File(src).copySync(dest);
    }
    return null;
  }

  Object? _mv(String from, String to) {
    _writable();
    final src = _abs(from);
    final dest = _abs(to);
    if (src == root) throw const DirFsError('EPERM', '不能挪挂载点本身');
    _parent(dest);
    final type = _type(src);
    if (type == FileSystemEntityType.notFound) throw const DirFsError('ENOENT');
    if (dest.startsWith('$src/')) throw const DirFsError('EINVAL', '不能挪到自己里面');
    final there = _type(dest);
    if (type == FileSystemEntityType.directory) {
      if (there == FileSystemEntityType.directory) {
        if (Directory(dest).listSync().isNotEmpty) throw const DirFsError('ENOTEMPTY');
        Directory(dest).deleteSync();
      } else if (there != FileSystemEntityType.notFound) {
        throw const DirFsError('ENOTDIR');
      }
      Directory(src).renameSync(dest);
    } else {
      if (there == FileSystemEntityType.directory) throw const DirFsError('EISDIR');
      File(src).renameSync(dest);
    }
    return null;
  }

  List<String> _all() => [for (final f in _files(root)) f.path.substring(root.length)];

  /// [dir] 下全部文件（不跟链接；不许点开头时跳过它们）。
  List<File> _files(String dir) {
    if (_type(dir) != FileSystemEntityType.directory) return const [];
    return [
      for (final e in Directory(dir).listSync(recursive: true, followLinks: false))
        if (e is File && (limits.hidden || !e.path.substring(dir.length).contains('/.'))) e,
    ];
  }

  /// 再放 [files] 个文件、[bytes] 字节还放得下吗。
  void _room({required int files, required int bytes}) {
    final maxFiles = limits.maxFiles;
    final maxBytes = limits.maxBytes;
    if ((maxFiles == null || files <= 0) && (maxBytes == null || bytes <= 0)) return;
    final all = _files(root);
    if (maxFiles != null && files > 0 && all.length + files > maxFiles) {
      throw DirFsError('ENOSPC', '最多 $maxFiles 个文件');
    }
    if (maxBytes != null && bytes > 0) {
      final used = all.fold(0, (n, f) => n + f.lengthSync());
      if (used + bytes > maxBytes) throw DirFsError('ENOSPC', '这里一共只能放 ${_kb(maxBytes)}');
    }
  }

  static String _kb(int bytes) => bytes >= 1 << 20 ? '${bytes >> 20} MB' : '${bytes >> 10} KB';
}
