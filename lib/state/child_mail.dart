/// 主对话与单独办事的对话之间还没送到的消息：先存下再送，送到了删掉。App 中途被关掉，下次打开接着送。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

abstract interface class ChildMail {
  /// 还没送到的，早的在前。
  Future<List<({String id, Map<String, dynamic> letter})>> all();

  Future<void> put(String id, Map<String, Object?> letter);

  /// 返回原来在不在：前台与后台同时来取，只有一边拿得到。
  Future<bool> remove(String id);
}

class MemoryChildMail implements ChildMail {
  final _letters = <String, String>{};

  @override
  Future<List<({String id, Map<String, dynamic> letter})>> all() async => [
        for (final MapEntry(:key, :value) in _letters.entries)
          (id: key, letter: jsonDecode(value) as Map<String, dynamic>),
      ];

  @override
  Future<void> put(String id, Map<String, Object?> letter) async => _letters[id] = jsonEncode(letter);

  @override
  Future<bool> remove(String id) async => _letters.remove(id) != null;
}

/// 一条一个文件：前台与后台各写各的，不会互相盖掉。
class FileChildMail implements ChildMail {
  FileChildMail(this.directory);

  final Directory directory;

  File _file(String id) => File('${directory.path}/$id.json');

  @override
  Future<List<({String id, Map<String, dynamic> letter})>> all() async {
    if (!await directory.exists()) return const [];
    final files = [
      await for (final f in directory.list())
        if (f is File && f.path.endsWith('.json')) f,
    ]..sort((a, b) => a.path.compareTo(b.path));
    final letters = <({String id, Map<String, dynamic> letter})>[];
    for (final f in files) {
      try {
        final name = f.uri.pathSegments.last;
        letters.add((
          id: name.substring(0, name.length - '.json'.length),
          letter: jsonDecode(await f.readAsString()) as Map<String, dynamic>,
        ));
      } on FileSystemException {
        // 正好被另一边取走了。
      } on FormatException {
        await f.delete();
      }
    }
    return letters;
  }

  @override
  Future<void> put(String id, Map<String, Object?> letter) async {
    await directory.create(recursive: true);
    // 先写在旁边再换名：写到一半被关掉，不留下读不懂的。
    final part = File('${_file(id).path}.part');
    await part.writeAsString(jsonEncode(letter), flush: true);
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
}

final childMailProvider = Provider<ChildMail>((ref) => MemoryChildMail(), name: 'childMail');
