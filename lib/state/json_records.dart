/// 一条一个文件的小记录：前台与后台各写各的，不会互相盖掉。
library;

import 'dart:convert';
import 'dart:io';

abstract interface class JsonRecords {
  /// 全部，按编号排。
  Future<List<({String id, Map<String, dynamic> record})>> all();

  Future<void> put(String id, Map<String, Object?> record);

  /// 返回原来在不在：前台与后台同时来取，只有一边拿得到。
  Future<bool> remove(String id);

  Future<void> clear();
}

class MemoryJsonRecords implements JsonRecords {
  final _all = <String, String>{};

  @override
  Future<List<({String id, Map<String, dynamic> record})>> all() async => [
        for (final MapEntry(:key, :value) in _all.entries)
          (id: key, record: jsonDecode(value) as Map<String, dynamic>),
      ];

  @override
  Future<void> put(String id, Map<String, Object?> record) async => _all[id] = jsonEncode(record);

  @override
  Future<bool> remove(String id) async => _all.remove(id) != null;

  @override
  Future<void> clear() async => _all.clear();
}

/// 存在一个文件夹里。
class FileJsonRecords implements JsonRecords {
  FileJsonRecords(this.directory);

  final Directory directory;

  File _file(String id) => File('${directory.path}/$id.json');

  @override
  Future<List<({String id, Map<String, dynamic> record})>> all() async {
    if (!await directory.exists()) return const [];
    final files = [
      await for (final f in directory.list())
        if (f is File && f.path.endsWith('.json')) f,
    ]..sort((a, b) => a.path.compareTo(b.path));
    final records = <({String id, Map<String, dynamic> record})>[];
    for (final f in files) {
      try {
        final name = f.uri.pathSegments.last;
        records.add((
          id: name.substring(0, name.length - '.json'.length),
          record: jsonDecode(await f.readAsString()) as Map<String, dynamic>,
        ));
      } on FileSystemException {
        // 正好被另一边取走了。
      } on FormatException {
        await f.delete();
      }
    }
    return records;
  }

  @override
  Future<void> put(String id, Map<String, Object?> record) async {
    await directory.create(recursive: true);
    // 先写在旁边再换名：写到一半被关掉，不留下读不懂的。
    final part = File('${_file(id).path}.part');
    await part.writeAsString(jsonEncode(record), flush: true);
    await part.rename(_file(id).path);
  }

  @override
  Future<bool> remove(String id) async {
    try {
      await _file(id).delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  @override
  Future<void> clear() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  }
}
