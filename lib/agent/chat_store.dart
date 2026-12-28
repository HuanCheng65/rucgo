/// 主对话的对话记录：一段对话一个文件，只追加，只在本机。每问记一条 [ChatTurnEntry]
/// （原话、回答、过程行、卡片），发给模型的消息与任务对话一样逐条记（[TaskMessagesEntry]、
/// [TaskCompactedEntry]），办成的一步记 [TaskDoneEntry]。自动任务的对话不在这里。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:typed_data';

import 'actions.dart' show ActionKind;
import 'chat.dart';
import 'tasks/task_log.dart';
import 'tasks/task_store.dart' show TaskStore;
import 'views.dart' show hideComponentTags;

/// 列表上的一段对话。
class ChatSummary {
  const ChatSummary({
    required this.id,
    required this.title,
    required this.started,
    required this.updated,
    required this.result,
    required this.text,
    this.posted = const {},
    this.openedBy,
  });

  final String id;

  /// 用户改过的名字，没改过是第一问。
  final String title;
  final DateTime started;

  /// 最后一条记录（改名不算）的时刻：列表按它分组、排序，保存期限也按它算。
  final DateTime updated;

  /// 最后一张卡的结果；没有卡、最后一张是暂不办理的为空。
  final ChatResult? result;

  /// 各问的原话与回答连在一起，搜索用。
  final String text;

  /// 别处放进来的那几条（[PostedEntry]），按来源与编号认。
  final Set<({String source, String key})> posted;

  /// 由哪个插件开的，App 自己开的为空。
  final String? openedBy;
}

/// 列表上一段对话标的结果，取最后一张卡。
enum ChatResult {
  booked,
  submitted,
  cancelled,
  done,

  /// 没按的待确认卡：只在开着的那段对话里还能按，别的已过期。
  pending,

  /// 从预约转来、还没交的申请表：重新打开仍可交。
  unsubmitted,
}

/// 由一段对话的记录算出列表上的那一行。一问都没有、也没有别处放进
/// 来的（只有消息的残缺记录）为空。
ChatSummary? summarize(String id, List<TaskLogEntry> log) {
  final turns = [for (final e in log) if (e is ChatTurnEntry) e];
  final posted = [for (final e in log) if (e is PostedEntry) e];
  // 没有告诉用户的不显示，也不算有了进展。
  final shown = [for (final e in posted) if (e.text.isNotEmpty) e];
  if (turns.isEmpty && shown.isEmpty) return null;
  final title = [for (final e in log) if (e is ChatTitleEntry) e.title].lastOrNull ??
      switch (turns.firstOrNull) {
        // 第一问只发了文件：用文件名，不带扩展名。
        ChatTurnEntry(question: '', files: [final f, ...]) => f.name.replaceFirst(RegExp(r'\.[^.]+$'), ''),
        final first => first?.question,
      } ??
      shown.first.text.trim().split('\n').first;
  final cards = latestCards(log);
  final last = [for (final t in turns) ...cards[t.at]!].lastOrNull;
  return ChatSummary(
    id: id,
    title: title,
    started: log.firstWhere((e) => e is ChatTurnEntry || (e is PostedEntry && e.text.isNotEmpty)).at,
    // 改名、由谁开的、插件自己记的事、点的表情不算对话有了新进展。
    updated: log.lastWhere((e) => e is! ChatTitleEntry && e is! ChatOpenedEntry && e is! PluginEntry && e is! ReactedEntry && !(e is PostedEntry && e.text.isEmpty)).at,
    result: last == null ? null : resultOf(last),
    text: [
      for (final e in log)
        if (e is ChatTurnEntry)
          '${e.question}\n${hideComponentTags(e.answer)}'
        else if (e is PostedEntry && e.text.isNotEmpty)
          hideComponentTags(e.text),
    ].join('\n'),
    posted: {for (final e in posted) (source: e.source, key: e.key)},
    openedBy: openerOf(log),
  );
}

/// 一段对话由哪个插件开的。
String? openerOf(List<TaskLogEntry> log) => log.whereType<ChatOpenedEntry>().lastOrNull?.by;

ChatResult? resultOf(CardSnapshot card) => switch (card) {
      (record: BookedRecord(), outcome: CardOutcome.undone) => ChatResult.cancelled,
      (record: BookedRecord(), outcome: _) => ChatResult.booked,
      (record: ConfirmRecord(), outcome: null) => ChatResult.pending,
      (record: ConfirmRecord(), outcome: CardOutcome.declined) => null,
      (record: ConfirmRecord(), outcome: CardOutcome.done || CardOutcome.undone) => ChatResult.done,
      (record: ApplicationRecord(), outcome: CardOutcome.done) => ChatResult.submitted,
      (record: ApplicationRecord(), outcome: _) => ChatResult.unsubmitted,
      (record: DoneRecord(), outcome: CardOutcome.undone) => ChatResult.cancelled,
      (record: DoneRecord(:final action), outcome: _) => switch (ActionKind.values.byName(action)) {
          ActionKind.applicationSubmit => ChatResult.submitted,
          ActionKind.bookingCancel || ActionKind.taskCancel => ChatResult.cancelled,
          ActionKind.taskBooking || ActionKind.spaceBooking || ActionKind.visitorBook || ActionKind.activityJoin => ChatResult.booked,
          ActionKind.cardLoss ||
          ActionKind.agendaAdd ||
          ActionKind.agendaUpdate ||
          ActionKind.agendaComplete ||
          ActionKind.agendaRemove ||
          ActionKind.cardUnloss ||
          ActionKind.evaluationSubmit ||
          ActionKind.taskCreate ||
          ActionKind.taskUpdate ||
          ActionKind.externalTool ||
          ActionKind.appAction =>
            ChatResult.done,
        },
      (record: MailRecord(:final draft), outcome: _) => draft.sent ? ChatResult.done : null,
    };

/// 存着的一问一答。[user] 为空的是别处放进来的（[PostedEntry]）。
typedef Exchange = ({String chat, DateTime at, String? user, String answer});

/// 各段对话里的每一问，没有先后。
Future<List<Exchange>> exchangesIn(ChatStore store) async => [
      for (final chat in await store.all())
        for (final e in await store.log(chat.id))
          if (e is ChatTurnEntry)
            (chat: chat.id, at: e.at, user: e.question, answer: hideComponentTags(e.answer))
          else if (e is PostedEntry && e.text.isNotEmpty)
            (chat: chat.id, at: e.at, user: null, answer: hideComponentTags(e.text)),
    ];

abstract interface class ChatStore {
  /// 存着的各段对话，最近的在前。
  Future<List<ChatSummary>> all();

  Future<List<TaskLogEntry>> log(String id);
  Future<void> append(String id, TaskLogEntry entry);

  /// 一段对话附带的文件（回答里放过的图），按 [name] 存取；同名的已在就不再写。
  /// 与 [append] 按先后写：先写图，再写引用它的那条记录。
  Future<void> putFile(String id, String name, Uint8List bytes);
  Future<Uint8List?> file(String id, String name);

  /// 这段对话的工作区 /work 放在哪（见 `ChatWorkspace`），删对话时一起删。不存在磁盘上的
  /// 为空：工作区放在内存里。
  String? workDir(String id);

  /// 用户在这段对话里发来的文件（工作区的 /files）放在哪，删对话时一起删。不存在磁盘上的为空。
  String? filesDir(String id);

  Future<void> delete(String id);

  /// 删光（退出登录、用户在存储空间页删除）。
  Future<void> clear();

  /// 各段对话连同附带的文件占了多少字节，按编号。
  Future<Map<String, int>> sizes();
}

class MemoryChatStore implements ChatStore {
  final _logs = <String, List<TaskLogEntry>>{};
  final _files = <String, Map<String, Uint8List>>{};

  @override
  Future<void> putFile(String id, String name, Uint8List bytes) async => (_files[id] ??= {})[name] ??= bytes;

  @override
  Future<Uint8List?> file(String id, String name) async => _files[id]?[name];

  @override
  String? workDir(String id) => null;

  @override
  String? filesDir(String id) => null;

  @override
  Future<List<ChatSummary>> all() async => _sorted([for (final MapEntry(:key, :value) in _logs.entries) ?summarize(key, withoutRewound(value))]);

  @override
  Future<List<TaskLogEntry>> log(String id) async => withoutRewound([...?_logs[id]]);

  @override
  Future<void> append(String id, TaskLogEntry entry) async =>
      // 与存进文件一样过一遍 JSON：读回来的与文件里读出的一样。
      (_logs[id] ??= []).add(TaskLogEntry.fromJson(jsonDecode(jsonEncode(entry.toJson())) as Map<String, dynamic>));

  @override
  Future<void> delete(String id) async {
    _logs.remove(id);
    _files.remove(id);
  }

  @override
  Future<void> clear() async {
    _logs.clear();
    _files.clear();
  }

  @override
  Future<Map<String, int>> sizes() async => {
        for (final id in {..._logs.keys, ..._files.keys})
          id: (_logs[id] ?? const []).fold<int>(0, (s, e) => s + utf8.encode(jsonEncode(e.toJson())).length + 1) +
              (_files[id] ?? const {}).values.fold<int>(0, (s, b) => s + b.length),
      };
}

List<ChatSummary> _sorted(List<ChatSummary> all) => all..sort((a, b) => b.updated.compareTo(a.updated));

/// 存在应用数据目录下 `assistant/chats/`，一段对话一个 `<编号>.jsonl`，一行一条；附带的
/// 图放在 `<编号>.files/` 下。
class FileChatStore implements ChatStore {
  FileChatStore(this.directory);

  final Directory directory;

  Future<void> _tail = Future.value();

  /// 一个接一个：卡片上的改动与回答前后脚写，不交错。
  Future<T> _serial<T>(Future<T> Function() job) {
    final result = _tail.then((_) => job());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  File _file(String id) => File('${directory.path}/$id.jsonl');

  Directory _filesOf(String id) => Directory('${directory.path}/$id.files');

  @override
  String workDir(String id) => '${directory.path}/$id.work';

  @override
  String filesDir(String id) => '${_filesOf(id).path}/sent';

  /// 文件名只认字母、数字、下划线与点，免得记录里的名字指到目录外面去。
  File _attached(String id, String name) {
    if (!RegExp(r'^[A-Za-z0-9_.]+$').hasMatch(name) || name.startsWith('.')) throw ArgumentError.value(name, 'name');
    return File('${_filesOf(id).path}/$name');
  }

  Future<List<TaskLogEntry>> _read(File f) async {
    final entries = <TaskLogEntry>[];
    for (final line in await f.readAsLines()) {
      if (line.isEmpty) continue;
      try {
        entries.add(TaskLogEntry.fromJson(jsonDecode(line) as Map<String, dynamic>));
      } on Object catch (error) {
        // 写到一半被杀留下的残行跳过并记日志：不让单条损坏记录阻断整段对话或冷启动。
        developer.log('跳过损坏的对话记录行（${f.path}）：$error', name: 'chat_store');
      }
    }
    return withoutRewound(entries);
  }

  Future<List<File>> _files() async {
    if (!await directory.exists()) return const [];
    final out = <File>[];
    await for (final entry in directory.list()) {
      if (entry is File && entry.path.endsWith('.jsonl')) out.add(entry);
    }
    return out;
  }

  /// 算过的各行，按文件的长短与改动时刻认：记录只往后加，没变的不重读。对话攒了一年时整个读一遍要
  /// 好几百毫秒，而每次打开、另起一段都要列。
  final _summaries = <String, ({int size, DateTime modified, ChatSummary? summary})>{};

  @override
  Future<List<ChatSummary>> all() => _serial(() async {
        final files = await _files();
        final ids = <String>{};
        for (final f in files) {
          final id = f.uri.pathSegments.last.replaceFirst(RegExp(r'\.jsonl$'), '');
          ids.add(id);
          final FileStat(:size, :modified) = await f.stat();
          if (_summaries[id] case final known? when known.size == size && known.modified == modified) continue;
          _summaries[id] = (size: size, modified: modified, summary: summarize(id, await _read(f)));
        }
        _summaries.removeWhere((id, _) => !ids.contains(id));
        return _sorted([for (final s in _summaries.values) ?s.summary]);
      });

  @override
  Future<List<TaskLogEntry>> log(String id) => _serial(() async {
        final f = _file(id);
        return await f.exists() ? _read(f) : const <TaskLogEntry>[];
      });

  @override
  Future<void> append(String id, TaskLogEntry entry) => _serial(() async {
        await directory.create(recursive: true);
        await _file(id).writeAsString('${jsonEncode(entry.toJson())}\n', mode: FileMode.append, flush: true);
      });

  @override
  Future<void> putFile(String id, String name, Uint8List bytes) => _serial(() async {
        final f = _attached(id, name);
        if (await f.exists()) return;
        await f.parent.create(recursive: true);
        await f.writeAsBytes(bytes, flush: true);
      });

  @override
  Future<Uint8List?> file(String id, String name) => _serial(() async {
        final f = _attached(id, name);
        return await f.exists() ? f.readAsBytes() : null;
      });

  @override
  Future<void> delete(String id) => _serial(() async {
        final f = _file(id);
        if (await f.exists()) await f.delete();
        for (final dir in [_filesOf(id), Directory(workDir(id))]) {
          if (await dir.exists()) await dir.delete(recursive: true);
        }
      });

  @override
  Future<void> clear() => _serial(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });

  @override
  Future<Map<String, int>> sizes() => _serial(() async {
        final sizes = <String, int>{};
        if (!await directory.exists()) return sizes;
        // 一段对话的记录、图与文件、工作区，见 [_file]、[_filesOf]、[workDir]。
        final suffix = RegExp(r'\.(jsonl|files|work)$');
        await for (final entry in directory.list(followLinks: false)) {
          final id = entry.path.substring(directory.path.length + 1).replaceFirst(suffix, '');
          final files = entry is Directory ? entry.list(recursive: true, followLinks: false) : Stream.value(entry);
          await for (final f in files) {
            if (f is File) sizes[id] = (sizes[id] ?? 0) + await f.length();
          }
        }
        return sizes;
      });
}

/// 保存期限。
enum ChatKeep {
  forever(null),
  days90(90),
  days30(30);

  const ChatKeep(this.days);

  final int? days;
}

/// 超过保存期限的对话（按最后一条记录的时刻算），[except] 那段（正开着的）不算。
Future<List<String>> expiredChats(ChatStore store, ChatKeep keep, {required DateTime now, String? except}) async {
  final days = keep.days;
  if (days == null) return const [];
  final cutoff = now.subtract(Duration(days: days));
  return [
    for (final c in await store.all())
      if (c.id != except && c.updated.isBefore(cutoff)) c.id,
  ];
}

/// 删掉超过保存期限的对话，见 [expiredChats]。
Future<void> pruneChats(ChatStore store, TaskStore tasks, ChatKeep keep, {required DateTime now, String? except}) async =>
    deleteChats(store, tasks, await expiredChats(store, keep, now: now, except: except));

/// 删掉 [ids] 这几段，连同只在其中说到过的单独办的事：它们不在别处列出，留着就再也看不到、删不掉。
/// 正在办的先由 [halt] 停下。
Future<void> deleteChats(
  ChatStore store,
  TaskStore tasks,
  Iterable<String> ids, {
  Future<void> Function(String task)? halt,
}) async {
  if (ids.isEmpty) return;
  final spawned = [for (final t in await tasks.all()) if (t.spawned) t.id];
  Future<Set<String>> told(String chat) async {
    if (spawned.isEmpty) return const {};
    final log = jsonEncode([for (final e in await store.log(chat)) e.toJson()]);
    return {for (final id in spawned) if (log.contains(id)) id};
  }

  final gone = <String>{};
  for (final id in ids) {
    gone.addAll(await told(id));
    await store.delete(id);
  }
  if (gone.isEmpty) return;
  for (final c in await store.all()) {
    if (gone.isEmpty) return;
    gone.removeAll(await told(c.id));
  }
  for (final id in gone) {
    await halt?.call(id);
    await tasks.delete(id);
  }
}

/// 把以前「使用记忆」记下的问答存档（`assistant/conversations/`，一段一个 jsonl，每行
/// `{at, q, a}`）迁进对话记录：每问一条只有文字的 [ChatTurnEntry]。迁完删掉
/// 旧目录。只在旧目录还在时做。
Future<void> migrateOldConversations(Directory old, ChatStore store) async {
  if (!await old.exists()) return;
  await for (final entry in old.list()) {
    if (entry is! File || !entry.path.endsWith('.jsonl')) continue;
    final id = entry.uri.pathSegments.last.replaceFirst(RegExp(r'\.jsonl$'), '');
    for (final line in await entry.readAsLines()) {
      if (line.isEmpty) continue;
      try {
        final json = jsonDecode(line) as Map<String, dynamic>;
        await store.append(
          id,
          ChatTurnEntry(
            DateTime.parse(json['at'] as String),
            question: json['q'] as String,
            answer: json['a'] as String,
            steps: const [],
            cards: const [],
            status: ChatTurnStatus.done,
          ),
        );
      } on Object catch (error) {
        developer.log('跳过损坏的旧对话行（${entry.path}）：$error', name: 'chat_store');
      }
    }
  }
  await old.delete(recursive: true);
}

/// 各问此刻的卡：记下那一问时的，后来变了的换成最后一次重记的（[ChatCardsEntry]）。
Map<DateTime, List<CardSnapshot>> latestCards(List<TaskLogEntry> log) => {
      for (final e in log)
        if (e is ChatTurnEntry) e.at: e.cards else if (e is ChatCardsEntry) e.of: e.cards,
    };

/// 同上，连同卡怎么分组（[ChatTurnEntry.groups]）与那一问后来在卡片上做成的几步
/// （[ChatCardsEntry.acted]，没重记过的为空）。
Map<DateTime, ({List<CardSnapshot> cards, List<int>? groups, List<String>? acted})> latestCardState(
    List<TaskLogEntry> log) {
  final out = <DateTime, ({List<CardSnapshot> cards, List<int>? groups, List<String>? acted})>{};
  for (final e in log) {
    if (e is ChatTurnEntry) {
      out[e.at] = (cards: e.cards, groups: e.groups, acted: null);
    } else if (e is ChatCardsEntry) {
      out[e.of] = (cards: e.cards, groups: e.groups ?? out[e.of]?.groups, acted: e.acted ?? out[e.of]?.acted);
    }
  }
  return out;
}

/// 重开旧对话时发给模型的历史。存着消息的照原样接着发；从以前「使用记忆」的存档迁来
/// 的只有文字，一问一答连成用户与助手的几条。
List<ChatMessage> chatHistory(List<TaskLogEntry> log) {
  if (log.any((e) => e is TaskMessagesEntry || e is TaskCompactedEntry)) return taskHistory(log);
  return [
    for (final e in log)
      if (e is ChatTurnEntry) ...[ChatMessage.user(e.question), ChatMessage.assistant(hideComponentTags(e.answer))],
  ];
}
