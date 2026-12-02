/// 助手的记忆：记下的关于这位用户的事。只存在本机，不上传。
///
/// 一条条的记忆（偏好、习惯、常用的人和地方），由模型自己判断记什么、改什么。每一问
/// 都在用户消息里带上全部记忆的一行摘要（「关于你」索引，见 [memoryIndex]），细节由
/// 模型用工具查。以前的对话按关键词翻查的是对话记录（见 `chat_store.dart`）。
///
/// 每条记忆一个小文件：改一条只写那一条，几处同时写也不会互相覆盖。
library;

import 'dart:convert';
import 'dart:io';

/// 一条记忆。
class MemoryEntry {
  const MemoryEntry({required this.id, required this.text, required this.updated});

  /// 形如 `mem_3`，交给模型改、删时用。
  final String id;
  final String text;
  final DateTime updated;

  Map<String, Object?> toJson() => {'id': id, 'text': text, 'updated': updated.toIso8601String()};

  factory MemoryEntry.fromJson(Map<String, dynamic> json) => MemoryEntry(
        id: json['id'] as String,
        text: json['text'] as String,
        updated: DateTime.parse(json['updated'] as String),
      );
}

/// 记忆存在哪。测试里换成 [InMemoryMemoryStore]。
abstract interface class MemoryStore {
  /// 全部记忆，最近改过的在前。
  Future<List<MemoryEntry>> all();

  /// 新增（[id] 为空）或改写一条。改写不存在的 [id] 抛 [ArgumentError]。
  Future<MemoryEntry> save({String? id, required String text, required DateTime now});

  /// 删掉一条。没有这一条抛 [ArgumentError]。
  Future<void> delete(String id);

  /// 全部删掉（退出登录时）。
  Future<void> clear();
}

/// 下一个编号：已有的最大号加一。删掉的号不再用，免得模型拿旧编号改到新的一条上。
String _nextId(Iterable<String> ids, int floor) {
  var max = floor;
  for (final id in ids) {
    final n = int.tryParse(id.replaceFirst('mem_', ''));
    if (n != null && n > max) max = n;
  }
  return 'mem_${max + 1}';
}

class InMemoryMemoryStore implements MemoryStore {
  final _entries = <String, MemoryEntry>{};
  var _issued = 0;

  @override
  Future<List<MemoryEntry>> all() async => [..._entries.values]..sort((a, b) => b.updated.compareTo(a.updated));

  @override
  Future<MemoryEntry> save({String? id, required String text, required DateTime now}) async {
    if (id != null && !_entries.containsKey(id)) throw ArgumentError('没有编号为 $id 的记忆');
    final key = id ?? _nextId(_entries.keys, _issued);
    final n = int.parse(key.replaceFirst('mem_', ''));
    if (n > _issued) _issued = n;
    return _entries[key] = MemoryEntry(id: key, text: text, updated: now);
  }

  @override
  Future<void> delete(String id) async {
    if (_entries.remove(id) == null) throw ArgumentError('没有编号为 $id 的记忆');
  }

  @override
  Future<void> clear() async => _entries.clear();
}

/// 存在应用数据目录下 `assistant/memory/`，一条一个 `mem_N.json`。
class FileMemoryStore implements MemoryStore {
  FileMemoryStore(this.directory);

  final Directory directory;

  /// 发过的最大编号记在这里：删光以后也不从头编。
  File get _counter => File('${directory.path}/.last');

  File _file(String id) => File('${directory.path}/$id.json');

  @override
  Future<List<MemoryEntry>> all() async {
    if (!await directory.exists()) return const [];
    final entries = <MemoryEntry>[];
    await for (final f in directory.list()) {
      if (f is File && f.path.endsWith('.json')) {
        entries.add(MemoryEntry.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>));
      }
    }
    return entries..sort((a, b) => b.updated.compareTo(a.updated));
  }

  @override
  Future<MemoryEntry> save({String? id, required String text, required DateTime now}) async {
    await directory.create(recursive: true);
    if (id != null && !await _file(id).exists()) throw ArgumentError('没有编号为 $id 的记忆');
    final String key;
    if (id != null) {
      key = id;
    } else {
      final issued = await _counter.exists() ? int.parse(await _counter.readAsString()) : 0;
      key = _nextId([for (final e in await all()) e.id], issued);
      await _counter.writeAsString(key.replaceFirst('mem_', ''));
    }
    final entry = MemoryEntry(id: key, text: text, updated: now);
    await _file(key).writeAsString(jsonEncode(entry.toJson()));
    return entry;
  }

  @override
  Future<void> delete(String id) async {
    final file = _file(id);
    if (!await file.exists()) throw ArgumentError('没有编号为 $id 的记忆');
    await file.delete();
  }

  @override
  Future<void> clear() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  }
}

/// 「关于你」索引最多几条、多少字：每一问都带着，长了既费又让模型分心。超出的留给
/// memory_search。
const memoryIndexEntries = 30;
const memoryIndexChars = 1500;

/// 每条在索引里至多这么长。
const _lineChars = 60;

/// 全部记忆的一行摘要，放进 `<memory>`。没有记忆时为空。
String? memoryIndex(List<MemoryEntry> entries) {
  if (entries.isEmpty) return null;
  final lines = <String>[];
  var length = 0;
  for (final e in entries) {
    final flat = e.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final line = '- ${e.id}：${flat.length > _lineChars ? '${flat.substring(0, _lineChars)}…' : flat}';
    if (lines.length >= memoryIndexEntries || length + line.length > memoryIndexChars) break;
    lines.add(line);
    length += line.length + 1;
  }
  final rest = entries.length - lines.length;
  if (rest > 0) lines.add('- 另有 $rest 条，用 memory_search 查');
  return lines.join('\n');
}

/// 按关键词找：空白分开的每个词都出现才算。
bool matchesAll(String text, String query) {
  final words = query.split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  final lower = text.toLowerCase();
  return words.every((w) => lower.contains(w.toLowerCase()));
}
