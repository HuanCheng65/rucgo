/// 写应用时的项目：每个应用一个文件夹，草稿随改随存，「添加/更新」时存成一个版本，可以回到旧版本。
///
/// ```
/// <根>/<应用编号>/draft/…           正在改的文件（App.tsx、app.json、*.ts、*.test.ts）
/// <根>/<应用编号>/versions/<n>/…    第 n 版的全部文件
/// <根>/<应用编号>/versions.json     [{n, note, at}]，旧的在前
/// <根>/<应用编号>/chat.jsonl        制作页的对话记录，一行一条，只追加（见 [chat]）
/// <根>/<应用编号>/name              应用叫什么（app.json 写好以前也有），制作中的列表用
/// ```
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show mapEquals;

import '../../agent/tasks/task_log.dart';
import '../../workspace/dir_fs.dart';

class AppVersion {
  const AppVersion(this.number, this.note, this.at);

  factory AppVersion.fromJson(Map<String, Object?> j) =>
      AppVersion(j['n']! as int, j['note'] as String? ?? '', DateTime.parse(j['at']! as String));

  final int number;

  /// 这一版改了什么（模型写的一句话）。
  final String note;
  final DateTime at;

  Map<String, Object?> toJson() => {'n': number, 'note': note, 'at': at.toIso8601String()};
}

class AppProject {
  AppProject(this.dir);

  final Directory dir;

  /// 目录名。
  String get id => dir.path.substring(dir.path.lastIndexOf('/') + 1);

  Directory get _draft => Directory('${dir.path}/draft');
  Directory _version(int n) => Directory('${dir.path}/versions/$n');
  File get _index => File('${dir.path}/versions.json');
  File get _chat => File('${dir.path}/chat.jsonl');
  File get _name => File('${dir.path}/name');

  /// 制作页的对话记录：给模型的消息与 Remi 后台任务一样记（[TaskMessagesEntry]、
  /// [TaskCompactedEntry]），界面上的每一轮记一条 [BuildRoundEntry]。读不懂的一行跳过
  /// （进程在写那一行时没了）。
  Future<List<TaskLogEntry>> chat() async {
    if (!await _chat.exists()) return const [];
    final out = <TaskLogEntry>[];
    for (final line in await _chat.readAsLines()) {
      if (line.trim().isEmpty) continue;
      try {
        out.add(TaskLogEntry.fromJson(jsonDecode(line) as Map<String, dynamic>));
      } on Object {
        continue;
      }
    }
    return out;
  }

  /// 往对话记录末尾追加。
  Future<void> record(List<TaskLogEntry> entries) async {
    if (entries.isEmpty) return;
    await dir.create(recursive: true);
    await _chat.writeAsString(
      entries.map((e) => '${jsonEncode(e.toJson())}\n').join(),
      mode: FileMode.append,
      flush: true,
    );
  }

  /// 说过话的项目才有对话记录：制作中的列表只列这些。
  Future<bool> get hasChat => _chat.exists();

  Future<String?> name() async => await _name.exists() ? (await _name.readAsString()).trim() : null;

  Future<void> setName(String name) async {
    await dir.create(recursive: true);
    await _name.writeAsString(name);
  }

  /// 最近一次动它的时间（制作中的列表按它排）。
  Future<DateTime?> get touched async => await _chat.exists() ? (await _chat.stat()).modified : null;

  /// 单个文件最大 256 KB，整个项目最多 200 个文件。
  static const maxFileBytes = 256 * 1024;
  static const maxFiles = 200;

  /// 草稿文件夹挂进外壳时的规矩：同上，不许点开头的名字。
  static const limits = DirLimits(maxFileBytes: maxFileBytes, maxFiles: maxFiles, hidden: false);

  /// 草稿文件夹（挂在 /app）。不存在时建好。
  Future<String> draftPath() async => (await _draft.create(recursive: true)).path;

  /// 第 [n] 版的文件夹（挂在 `/apps/<id>`）。
  String versionPath(int n) => _version(n).path;

  /// 草稿里的全部文件，路径相对项目根，如 `App.tsx`、`lib/parse.ts`。
  Future<Map<String, String>> draft() => _read(_draft);

  /// 写一个草稿文件；[content] 为 null 时删掉。路径不合规抛 [ArgumentError]。
  Future<void> write(String path, String? content) async {
    final rel = safePath(path);
    final file = File('${_draft.path}/$rel');
    if (content == null) {
      if (await file.exists()) await file.delete();
      return;
    }
    if (utf8.encode(content).length > maxFileBytes) {
      throw ArgumentError('$rel 超过 ${maxFileBytes ~/ 1024} KB');
    }
    if (!await file.exists() && (await draft()).length >= maxFiles) {
      throw ArgumentError('项目里的文件不能超过 $maxFiles 个');
    }
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  /// 把草稿存成新的一版，返回版本号（从 1 起）。
  Future<AppVersion> saveVersion(String note, {DateTime? at}) async {
    final list = await versions();
    final n = list.isEmpty ? 1 : list.last.number + 1;
    final files = await draft();
    final target = _version(n);
    if (await target.exists()) await target.delete(recursive: true);
    for (final MapEntry(:key, :value) in files.entries) {
      final f = File('${target.path}/$key');
      await f.parent.create(recursive: true);
      await f.writeAsString(value);
    }
    final v = AppVersion(n, note, at ?? DateTime.now());
    await _index.writeAsString(jsonEncode([for (final x in [...list, v]) x.toJson()]));
    return v;
  }

  Future<List<AppVersion>> versions() async {
    if (!await _index.exists()) return const [];
    final list = jsonDecode(await _index.readAsString()) as List<Object?>;
    return [for (final x in list) AppVersion.fromJson(x! as Map<String, Object?>)];
  }

  /// 第 [n] 版的文件。
  Future<Map<String, String>> version(int n) => _read(_version(n));

  /// 草稿回到第 [n] 版（草稿里没存的改动丢掉）。
  Future<void> restore(int n) async {
    final files = await version(n);
    if (files.isEmpty) throw ArgumentError('没有第 $n 版');
    if (await _draft.exists()) await _draft.delete(recursive: true);
    for (final MapEntry(:key, :value) in files.entries) {
      await write(key, value);
    }
  }

  /// 草稿与最新一版是否不同（「更新」按钮亮不亮）。
  Future<bool> get dirty async {
    final list = await versions();
    if (list.isEmpty) return (await draft()).isNotEmpty;
    final a = await draft();
    final b = await version(list.last.number);
    return a.length != b.length || a.entries.any((e) => b[e.key] != e.value);
  }

  /// 草稿里有哪一版都没存过的改动：换成别的版本就找不回来了。
  Future<bool> get unsaved async {
    final a = await draft();
    if (a.isEmpty) return false;
    for (final v in await versions()) {
      if (mapEquals(a, await version(v.number))) return false;
    }
    return true;
  }

  /// 去掉开头的 `/app/`、`./`，不许 `..`、空段和隐藏文件。
  static String safePath(String path) {
    var p = path.trim();
    for (final prefix in ['/app/', './', '/']) {
      if (p.startsWith(prefix)) p = p.substring(prefix.length);
    }
    final parts = p.split('/');
    if (p.isEmpty || parts.any((x) => x.isEmpty || x == '.' || x == '..' || x.startsWith('.'))) {
      throw ArgumentError('路径不合规：$path');
    }
    return parts.join('/');
  }

  static Future<Map<String, String>> _read(Directory d) async {
    final out = <String, String>{};
    if (!await d.exists()) return out;
    await for (final e in d.list(recursive: true)) {
      if (e is File) out[e.path.substring(d.path.length + 1)] = await e.readAsString();
    }
    return out;
  }
}
