/// files.*：每个调用方一个自己的文件夹。App 自带的插件用同一套（[PluginData]）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../capability.dart';
import 'store.dart';

/// 文件夹里的一个文件。
class FileInfo {
  const FileInfo({required this.path, required this.size, required this.modified});

  /// 相对自己文件夹的路径，用 `/` 分开。
  final String path;
  final int size;
  final DateTime modified;

  Map<String, Object?> toJson() => {'path': path, 'size': size, 'modified': modified.toIso8601String()};
}

/// 一个插件自己的文件夹。路径都是相对的，出不去；写入不会留下半个文件。
abstract class FileArea {
  /// [folder] 里的全部文件（含下级文件夹里的），照路径排。没有这个文件夹是空的。
  Future<List<FileInfo>> list([String folder = '']);

  /// 没有这个文件为空。
  Future<Uint8List?> readBytes(String path);

  Future<void> writeBytes(String path, List<int> bytes);

  /// 删掉一个文件或整个文件夹。没有也不报错。
  Future<void> remove(String path);

  Future<void> clear();

  Future<String?> read(String path) async => switch (await readBytes(path)) {
    null => null,
    final bytes => utf8.decode(bytes),
  };

  Future<void> write(String path, String text) => writeBytes(path, utf8.encode(text));

  /// 哪几行里有 [query]（空白分开的每个词都出现，不分大小写）。不是文字的文件不找。
  Future<List<({String path, int line, String text})>> search(String query, {String folder = '', int limit = 50}) async {
    final words = [for (final w in query.toLowerCase().split(RegExp(r'\s+'))) if (w.isNotEmpty) w];
    final out = <({String path, int line, String text})>[];
    if (words.isEmpty) return out;
    for (final f in await list(folder)) {
      final String text;
      try {
        text = await read(f.path) ?? '';
      } on FormatException {
        continue;
      }
      for (final (i, line) in const LineSplitter().convert(text).indexed) {
        final lower = line.toLowerCase();
        if (!words.every(lower.contains)) continue;
        out.add((path: f.path, line: i + 1, text: line));
        if (out.length >= limit) return out;
      }
    }
    return out;
  }
}

/// 核对路径，交回规整过的。空的、绝对的、带 `..` 的都不行。
String filePath(String path) {
  final parts = path.split('/').where((p) => p.isNotEmpty && p != '.').toList();
  if (path.startsWith('/') || parts.isEmpty || path.contains('\u0000') || path.contains(r'\')) {
    throw ArgumentError('路径不对：$path');
  }
  // 点开头的留给 App 自己用（写到一半的、编号）。
  if (parts.any((p) => p.startsWith('.') || utf8.encode(p).length > 200)) throw ArgumentError('文件名不对：$path');
  return parts.join('/');
}

class DiskFileArea extends FileArea {
  DiskFileArea(this._folder);

  final Future<Directory> Function() _folder;

  Future<File> _file(String path) async => File('${(await _folder()).path}/${filePath(path)}');

  @override
  Future<List<FileInfo>> list([String folder = '']) async {
    final root = await _folder();
    final from = folder.isEmpty ? root : Directory('${root.path}/${filePath(folder)}');
    if (!await from.exists()) return const [];
    final out = <FileInfo>[];
    await for (final f in from.list(recursive: true, followLinks: false)) {
      if (f is! File) continue;
      final path = f.path.substring(root.path.length + 1);
      if (path.split('/').any((p) => p.startsWith('.'))) continue;
      final stat = await f.stat();
      // 列的时候正好被删了。
      if (stat.type == FileSystemEntityType.notFound) continue;
      out.add(FileInfo(path: path, size: stat.size, modified: stat.modified));
    }
    return out..sort((a, b) => a.path.compareTo(b.path));
  }

  @override
  Future<Uint8List?> readBytes(String path) async {
    final file = await _file(path);
    return await file.exists() ? file.readAsBytes() : null;
  }

  static var _writes = 0;

  @override
  Future<void> writeBytes(String path, List<int> bytes) async {
    final file = await _file(path);
    await file.parent.create(recursive: true);
    // 几处同时写同一个文件：各写各的临时文件，后改名的为准。
    final tmp = File('${file.parent.path}/.${_writes++}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(file.path);
  }

  @override
  Future<void> remove(String path) async {
    final file = await _file(path);
    if (await FileSystemEntity.isDirectory(file.path)) {
      await Directory(file.path).delete(recursive: true);
    } else if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<void> clear() async {
    final root = await _folder();
    if (await root.exists()) await root.delete(recursive: true);
  }
}

/// 放在内存里的一份：试跑、测试用。
class MemoryFileArea extends FileArea {
  final _files = <String, (Uint8List, DateTime)>{};

  /// 现在的样子留一份，[restore] 放回去。
  Object snapshot() => {..._files};

  void restore(Object snapshot) => _files
    ..clear()
    ..addAll(snapshot as Map<String, (Uint8List, DateTime)>);

  @override
  Future<List<FileInfo>> list([String folder = '']) async {
    final prefix = folder.isEmpty ? '' : '${filePath(folder)}/';
    return [
      for (final MapEntry(:key, :value) in _files.entries)
        if (key.startsWith(prefix)) FileInfo(path: key, size: value.$1.length, modified: value.$2),
    ]..sort((a, b) => a.path.compareTo(b.path));
  }

  @override
  Future<Uint8List?> readBytes(String path) async => _files[filePath(path)]?.$1;

  @override
  Future<void> writeBytes(String path, List<int> bytes) async =>
      _files[filePath(path)] = (Uint8List.fromList(bytes), DateTime.now());

  @override
  Future<void> remove(String path) async {
    final at = filePath(path);
    _files.removeWhere((k, _) => k == at || k.startsWith('$at/'));
  }

  @override
  Future<void> clear() async => _files.clear();
}

/// 一个插件存在本机的全部东西：文件夹 [files]，与按名字存取的小数据 [settings]。
class PluginData {
  const PluginData({required this.files, required this.settings});

  /// 放在内存里的一份。
  PluginData.memory() : files = MemoryFileArea(), settings = MemorySettings();

  final FileArea files;
  final PluginSettings settings;
}

/// 插件的设置：名字对 JSON 值。
abstract interface class PluginSettings {
  Future<Map<String, Object?>> all();

  /// 传空是删掉。
  Future<void> set(String key, Object? value);
}

class MemorySettings implements PluginSettings {
  final _map = <String, Object?>{};

  @override
  Future<Map<String, Object?>> all() async => {..._map};

  @override
  Future<void> set(String key, Object? value) async => value == null ? _map.remove(key) : _map[key] = value;
}

class _StoredSettings implements PluginSettings {
  const _StoredSettings(this._stores, this._id);

  final CallerStores _stores;
  final String _id;

  @override
  Future<Map<String, Object?>> all() async => {...await _stores.read(_id)};

  @override
  Future<void> set(String key, Object? value) =>
      _stores.write(_id, (m) => value == null ? m.remove(key) : m[key] = value);
}

/// 各插件存东西的地方。
abstract interface class PluginStorage {
  PluginData data(String id);

  /// 各家的文件都删掉（退出登录时）。设置留着：那是偏好，不是这个人的内容。
  Future<void> clearFiles();
}

/// 都放在内存里：没有给应用数据目录时（测试）用。
class MemoryPluginStorage implements PluginStorage {
  final _data = <String, PluginData>{};

  @override
  PluginData data(String id) => _data[id] ??= PluginData.memory();

  @override
  Future<void> clearFiles() async {
    for (final d in _data.values) {
      await d.files.clear();
    }
  }
}

/// 存在本机，根目录下一家一个文件夹。
class PluginFolders implements PluginStorage {
  PluginFolders(this._root, [CallerStores? stores]) : _stores = stores ?? CallerStores(_root);

  final Future<Directory> Function() _root;
  final CallerStores _stores;

  FileArea files(String id) =>
      DiskFileArea(() async => Directory('${(await _root()).path}/${CallerStores.safe(id)}/files'));

  @override
  Future<void> clearFiles() async {
    final root = await _root();
    if (!await root.exists()) return;
    await for (final one in root.list()) {
      final files = Directory('${one.path}/files');
      if (await files.exists()) await files.delete(recursive: true);
    }
  }

  @override
  PluginData data(String id) => PluginData(files: files(id), settings: _StoredSettings(_stores, id));
}

/// 一个应用的文件夹最多多大、多少个文件，单个文件最多多大。
const filesLimitBytes = 50 * 1024 * 1024, filesLimitCount = 2000, fileLimitBytes = 5 * 1024 * 1024;

List<Capability> fileCapabilities(FileArea Function(String caller) of) {
  Future<T> checked<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on ArgumentError catch (e) {
      throw CapabilityError(CapabilityError.invalid, '${e.message}');
    }
  }

  return [
    Capability(
      name: 'files.list',
      version: 1,
      consequence: Consequence.read,
      scope: 'store',
      description: '列出自己文件夹里的文件：路径、大小、修改时间。folder 只列一个文件夹里的。',
      run: (caller, args) => checked(
        () async => [for (final f in await of(caller.id).list(args.maybe<String>('folder') ?? '')) f.toJson()],
      ),
    ),
    Capability(
      name: 'files.read',
      version: 1,
      consequence: Consequence.read,
      scope: 'store',
      description: '读一个文件的文字，没有这个文件是 null。as 写 base64 时交回原始字节的 base64。',
      run: (caller, args) => checked(() async {
        final bytes = await of(caller.id).readBytes(args.need<String>('path'));
        if (bytes == null) return null;
        if (args['as'] == 'base64') return base64Encode(bytes);
        try {
          return utf8.decode(bytes);
        } on FormatException {
          throw const CapabilityError(CapabilityError.invalid, '这个文件不是文字，用 base64 读');
        }
      }),
    ),
    Capability(
      name: 'files.write',
      version: 1,
      consequence: Consequence.local,
      scope: 'store',
      description: '写一个文件，已有的整个换掉。text 是文字，base64 是原始字节，给一个。',
      run: (caller, args) => checked(() async {
        final path = filePath(args.need<String>('path'));
        final List<int> bytes;
        if (args.maybe<String>('base64') case final b64?) {
          try {
            bytes = base64Decode(b64);
          } on FormatException {
            throw const CapabilityError(CapabilityError.invalid, 'base64 不对');
          }
        } else {
          bytes = utf8.encode(args.need<String>('text'));
        }
        if (bytes.length > fileLimitBytes) throw const CapabilityError(CapabilityError.limited, '一个文件最大 5 MB');
        final area = of(caller.id);
        final others = [for (final f in await area.list()) if (f.path != path) f];
        if (others.length >= filesLimitCount) {
          throw const CapabilityError(CapabilityError.limited, '最多存 $filesLimitCount 个文件');
        }
        if (others.fold(bytes.length, (sum, f) => sum + f.size) > filesLimitBytes) {
          throw const CapabilityError(CapabilityError.limited, '文件一共最大 50 MB');
        }
        await area.writeBytes(path, bytes);
        return null;
      }),
    ),
    Capability(
      name: 'files.remove',
      version: 1,
      consequence: Consequence.local,
      scope: 'store',
      description: '删掉一个文件或整个文件夹。',
      run: (caller, args) => checked(() async {
        await of(caller.id).remove(args.need<String>('path'));
        return null;
      }),
    ),
    Capability(
      name: 'files.search',
      version: 1,
      consequence: Consequence.read,
      scope: 'store',
      description: '在自己的文件里找字：交回哪个文件、第几行、那一行的内容。几个词用空格分开，要同时出现在一行里。',
      run: (caller, args) => checked(() async => [
        for (final hit in await of(caller.id).search(
          args.need<String>('query'),
          folder: args.maybe<String>('folder') ?? '',
          limit: (args.maybe<num>('limit') ?? 50).toInt().clamp(1, 200),
        ))
          {'path': hit.path, 'line': hit.line, 'text': hit.text},
      ]),
    ),
  ];
}
