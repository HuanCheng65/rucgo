/// 自动任务存在哪：每个任务一份 JSON，每段任务对话一份记录（只追加）。
///
/// 后台与前台不会同时跑任务（后台见 App 开着就交给前台，见 `background/worker.dart`），
/// 所以这里只在一个 isolate 里把写排成一个接一个；换 isolate 以后要重新从盘上读。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'task.dart';
import 'task_log.dart';

abstract interface class TaskStore {
  Future<List<AgentTask>> all();
  Future<AgentTask?> get(String id);
  Future<void> put(AgentTask task);

  /// 删掉任务与它的对话记录、工作区（退出登录、用户删除时）。
  Future<void> delete(String id);

  /// 这个任务的工作区 /work 放在哪（后台每一遍与任务对话共用）。不存在磁盘上的为空。
  String? workDir(String id);

  /// 用户在任务对话里发来的文件（工作区的 /files）放在哪，删任务时一起删。不存在磁盘上的为空。
  String? filesDir(String id);

  Future<void> clear();

  /// 这段任务对话的记录，按先后。
  Future<List<TaskLogEntry>> log(String id);

  /// 记录末尾的几条，从满足 [from] 的最后一条起，按先后；都不满足是全部。从后往前读，记录很长也不用读完。
  Future<List<TaskLogEntry>> tail(String id, bool Function(TaskLogEntry entry) from);
  Future<void> append(String id, TaskLogEntry entry);
}

class MemoryTaskStore implements TaskStore {
  final _tasks = <String, AgentTask>{};
  final _logs = <String, List<TaskLogEntry>>{};

  @override
  Future<List<AgentTask>> all() async => [..._tasks.values]..sort((a, b) => a.created.compareTo(b.created));

  @override
  Future<AgentTask?> get(String id) async => _tasks[id];

  @override
  String? workDir(String id) => null;

  @override
  String? filesDir(String id) => null;

  @override
  Future<void> put(AgentTask task) async => _tasks[task.id] = task;

  @override
  Future<void> delete(String id) async {
    _tasks.remove(id);
    _logs.remove(id);
  }

  @override
  Future<void> clear() async {
    _tasks.clear();
    _logs.clear();
  }

  @override
  Future<List<TaskLogEntry>> log(String id) async => [...?_logs[id]];

  @override
  Future<List<TaskLogEntry>> tail(String id, bool Function(TaskLogEntry entry) from) async {
    final all = await log(id);
    final at = all.lastIndexWhere(from);
    return at < 0 ? all : all.sublist(at);
  }

  @override
  Future<void> append(String id, TaskLogEntry entry) async => (_logs[id] ??= []).add(entry);
}

class FileTaskStore implements TaskStore {
  FileTaskStore(this.directory);

  final Directory directory;

  Future<void> _tail = Future.value();

  /// 写一个接一个：同一 isolate 里并行的几次检查不互相盖掉。
  Future<T> _serial<T>(Future<T> Function() job) {
    final result = _tail.then((_) => job());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  File _task(String id) => File('${directory.path}/$id.json');
  File _log(String id) => File('${directory.path}/$id.log.jsonl');

  @override
  String workDir(String id) => '${directory.path}/$id.work';

  @override
  String filesDir(String id) => '${directory.path}/$id.files/sent';

  @override
  Future<List<AgentTask>> all() => _serial(() async {
        if (!await directory.exists()) return const [];
        final tasks = [
          await for (final f in directory.list())
            if (f is File && f.path.endsWith('.json'))
              AgentTask.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>),
        ];
        return tasks..sort((a, b) => a.created.compareTo(b.created));
      });

  @override
  Future<AgentTask?> get(String id) => _serial(() async {
        final f = _task(id);
        if (!await f.exists()) return null;
        return AgentTask.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
      });

  @override
  Future<void> put(AgentTask task) => _serial(() async {
        await directory.create(recursive: true);
        // 先写临时文件再改名：写到一半被杀掉，留下的是旧的完整一份。
        final tmp = File('${_task(task.id).path}.tmp');
        await tmp.writeAsString(jsonEncode(task.toJson()), flush: true);
        await tmp.rename(_task(task.id).path);
      });

  @override
  Future<void> delete(String id) => _serial(() async {
        for (final f in [_task(id), _log(id)]) {
          if (await f.exists()) await f.delete();
        }
        for (final dir in [Directory(workDir(id)), Directory(filesDir(id)).parent]) {
          if (await dir.exists()) await dir.delete(recursive: true);
        }
      });

  @override
  Future<void> clear() => _serial(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });

  @override
  Future<List<TaskLogEntry>> log(String id) => _serial(() async {
        final f = _log(id);
        if (!await f.exists()) return const [];
        return [
          for (final line in await f.readAsLines())
            if (line.trim().isNotEmpty) TaskLogEntry.fromJson(jsonDecode(line) as Map<String, dynamic>),
        ];
      });

  static const _chunk = 32 * 1024;

  @override
  Future<List<TaskLogEntry>> tail(String id, bool Function(TaskLogEntry entry) from) => _serial(() async {
        final f = _log(id);
        if (!await f.exists()) return const [];
        final file = await f.open();
        final found = <TaskLogEntry>[];
        bool take(List<int> line) {
          final text = utf8.decode(line).trim();
          if (text.isEmpty) return false;
          final entry = TaskLogEntry.fromJson(jsonDecode(text) as Map<String, dynamic>);
          found.add(entry);
          return from(entry);
        }

        try {
          // 还没有读到开头的那一行，字节按先后。
          var rest = <int>[];
          for (var end = await file.length(); end > 0;) {
            final start = end > _chunk ? end - _chunk : 0;
            await file.setPosition(start);
            rest = [...await file.read(end - start), ...rest];
            end = start;
            for (var at = rest.lastIndexOf(0x0a); at >= 0; at = rest.lastIndexOf(0x0a)) {
              final line = rest.sublist(at + 1);
              rest = rest.sublist(0, at);
              if (take(line)) return found.reversed.toList();
            }
          }
          take(rest);
          return found.reversed.toList();
        } finally {
          await file.close();
        }
      });

  @override
  Future<void> append(String id, TaskLogEntry entry) => _serial(() async {
        await directory.create(recursive: true);
        await _log(id).writeAsString('${jsonEncode(entry.toJson())}\n', mode: FileMode.append, flush: true);
      });
}

/// 任务不再进行（删了、结束了、清空了）时撤掉它排着的通知：到点通知是提前排给系统的，
/// 任务没了它照样会响。所有改任务的路径（卡片上删、task_cancel、后台结束、退出登录）
/// 都经过存储，在这一处撤。
class NoticeCancellingTaskStore implements TaskStore {
  NoticeCancellingTaskStore(this.inner, {required this.cancel, this.changed});

  final TaskStore inner;

  /// 撤掉这个任务排着的通知：它自己那一个，加上相对课表排好的各次（[AgentTask.planned]）。
  final Future<void> Function(AgentTask task) cancel;

  /// 任务建了、改了、删了：下一次什么时候叫醒要重新算。
  final void Function()? changed;

  @override
  Future<List<AgentTask>> all() => inner.all();

  @override
  Future<AgentTask?> get(String id) => inner.get(id);

  @override
  String? workDir(String id) => inner.workDir(id);

  @override
  String? filesDir(String id) => inner.filesDir(id);

  @override
  Future<void> put(AgentTask task) async {
    await inner.put(task);
    if (!task.active) await cancel(task);
    changed?.call();
  }

  @override
  Future<void> delete(String id) async {
    final task = await inner.get(id);
    await inner.delete(id);
    if (task != null) await cancel(task);
    changed?.call();
  }

  @override
  Future<void> clear() async {
    final tasks = await inner.all();
    await inner.clear();
    for (final task in tasks) {
      await cancel(task);
    }
    changed?.call();
  }

  @override
  Future<List<TaskLogEntry>> log(String id) => inner.log(id);

  @override
  Future<List<TaskLogEntry>> tail(String id, bool Function(TaskLogEntry entry) from) => inner.tail(id, from);

  @override
  Future<void> append(String id, TaskLogEntry entry) => inner.append(id, entry);
}
