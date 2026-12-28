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
import 'dart:math' show max;

import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../capabilities/general/files.dart';
import 'opening.dart';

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

/// 全部记忆，存在记忆插件自己的文件夹里：一条一个 `mem_N.json`。改过以后通知读它的界面。
class MemoryStore extends ChangeNotifier {
  MemoryStore(this.files);

  final FileArea files;

  /// 发过的最大编号记在这里：删光以后也不从头编，免得模型拿旧编号改到新的一条上。
  static const counter = 'last.txt';

  /// 以前的版本写在这里（[FileArea] 不收点开头的名字），搬过来时改名。
  static const earlierCounter = '.last';

  static String _file(String id) => '$id.json';
  static final _isEntry = RegExp(r'^mem_\d+$');

  /// 全部记忆，最近改过的在前。
  Future<List<MemoryEntry>> all() async {
    final entries = <MemoryEntry>[];
    for (final f in await files.list()) {
      if (!f.path.endsWith('.json')) continue;
      if (await files.read(f.path) case final text?) {
        entries.add(MemoryEntry.fromJson(jsonDecode(text) as Map<String, dynamic>));
      }
    }
    return entries..sort((a, b) => b.updated.compareTo(a.updated));
  }

  Future<void> _need(String id) async {
    if (!_isEntry.hasMatch(id) || await files.readBytes(_file(id)) == null) throw ArgumentError('没有编号为 $id 的记忆');
  }

  /// 新增（[id] 为空）或改写一条。改写不存在的 [id] 抛 [ArgumentError]。
  Future<MemoryEntry> save({String? id, required String text, required DateTime now}) async {
    final String key;
    if (id != null) {
      await _need(id);
      key = id;
    } else {
      final last = [
        int.tryParse(await files.read(counter) ?? '') ?? 0,
        for (final e in await all()) int.parse(e.id.replaceFirst('mem_', '')),
      ].reduce(max);
      key = 'mem_${last + 1}';
      await files.write(counter, '${last + 1}');
    }
    final entry = MemoryEntry(id: key, text: text, updated: now);
    await files.write(_file(key), jsonEncode(entry.toJson()));
    notifyListeners();
    return entry;
  }

  /// 删掉一条。没有这一条抛 [ArgumentError]。
  Future<void> delete(String id) async {
    await _need(id);
    await files.remove(_file(id));
    notifyListeners();
  }

  /// 把刚删的一条原样写回，编号与时间不变。
  Future<void> restore(MemoryEntry entry) async {
    await files.write(_file(entry.id), jsonEncode(entry.toJson()));
    notifyListeners();
  }
}

/// 把以前存在 [old] 里的记忆搬进 [files]。搬好才删旧的，中途断了下次再来。
Future<void> moveEarlierMemory(Directory old, FileArea files) async {
  if (!await old.exists()) return;
  await for (final f in old.list()) {
    if (f is! File) continue;
    final name = f.uri.pathSegments.last;
    if (name == MemoryStore.earlierCounter) {
      await files.write(MemoryStore.counter, await f.readAsString());
    } else if (name.endsWith('.json')) {
      await files.write(name, await f.readAsString());
    }
  }
  await old.delete(recursive: true);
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

/// `<memory>` 段的标签名。
const memoryTag = 'memory';

/// 对话开头的 `<memory>`：每条一行摘要。比对变化时按全部记忆算，不只是列出来的这几十条。
OpeningBlock memoryBlock(List<MemoryEntry> entries) => OpeningBlock(
      tag: memoryTag,
      text: memoryIndex(entries) ?? '（还没有记忆）',
      facts: {for (final e in entries) e.id: memoryFact(e.id, e.text)},
    );

/// 一条记忆在 `<updates>` 里的写法。
OpeningFact memoryFact(String id, String text) => OpeningFact('记忆 $id', text.replaceAll(RegExp(r'\s+'), ' ').trim());

/// 按关键词找：空白分开的每个词都出现才算。
bool matchesAll(String text, String query) {
  final words = query.split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
  final lower = text.toLowerCase();
  return words.every((w) => lower.contains(w.toLowerCase()));
}
