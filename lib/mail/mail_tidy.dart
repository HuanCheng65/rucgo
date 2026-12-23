/// 迷你应用整理过哪些邮件：每次整理记一份，用户可以据此撤销。
///
/// 一次一个文件，放在 `<支持目录>/capabilities/mail-tidy/`：前台、后台各写各的，不会互相盖掉。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

enum MailTidyKind {
  /// 移到「已删除」。
  trash,
  archive,

  /// 移到别的文件夹。
  move,

  /// 改已读、星标。
  mark,
}

/// 整理过的一封。[uid] 是整理前在 [folder] 里的编号。
@immutable
class TidiedMail {
  const TidiedMail({
    required this.account,
    required this.folder,
    required this.uid,
    required this.title,
    required this.from,
    required this.seen,
    required this.flagged,
    this.messageId,
    this.target,
    this.targetUid,
    this.restored = false,
  });

  factory TidiedMail.fromJson(Map<String, dynamic> j) => TidiedMail(
    account: j['account'] as String,
    folder: j['folder'] as String,
    uid: j['uid'] as int,
    title: j['title'] as String,
    from: j['from'] as String,
    seen: j['seen'] == true,
    flagged: j['flagged'] == true,
    messageId: j['messageId'] as String?,
    target: j['target'] as String?,
    targetUid: j['targetUid'] as int?,
    restored: j['restored'] == true,
  );

  final String account;
  final String folder;
  final int uid;
  final String title;

  /// 发件人的名字，没有写地址。
  final String from;

  /// 整理前的标记。
  final bool seen;
  final bool flagged;
  final String? messageId;

  /// 移到了哪个文件夹（路径）与在那边的编号。没有移动的、服务器没说编号的为空。
  final String? target;
  final int? targetUid;
  final bool restored;

  /// 认出是哪一封的键，与 `MailSummary.key` 同一个写法。
  String get key => '$account/$folder/$uid';

  TidiedMail get asRestored => TidiedMail(
    account: account,
    folder: folder,
    uid: uid,
    title: title,
    from: from,
    seen: seen,
    flagged: flagged,
    messageId: messageId,
    target: target,
    targetUid: targetUid,
    restored: true,
  );

  Map<String, Object?> toJson() => {
    'account': account,
    'folder': folder,
    'uid': uid,
    'title': title,
    'from': from,
    if (seen) 'seen': true,
    if (flagged) 'flagged': true,
    'messageId': ?messageId,
    'target': ?target,
    'targetUid': ?targetUid,
    if (restored) 'restored': true,
  };
}

/// 一次整理。
@immutable
class MailTidy {
  const MailTidy({
    required this.id,
    required this.app,
    required this.at,
    required this.kind,
    required this.mails,
    this.background = false,
    this.place,
    this.seen,
    this.flagged,
  });

  factory MailTidy.fromJson(String id, Map<String, dynamic> j) => MailTidy(
    id: id,
    app: j['app'] as String,
    at: DateTime.parse(j['at'] as String),
    kind: MailTidyKind.values.byName(j['kind'] as String),
    mails: [for (final m in j['mails'] as List) TidiedMail.fromJson((m as Map).cast<String, dynamic>())],
    background: j['background'] == true,
    place: j['place'] as String?,
    seen: j['seen'] as bool?,
    flagged: j['flagged'] as bool?,
  );

  final String id;

  /// 调用方编号，如 `app:cleaner`。
  final String app;
  final DateTime at;
  final MailTidyKind kind;
  final List<TidiedMail> mails;
  final bool background;

  /// 移到的文件夹叫什么。
  final String? place;

  /// 改成了什么标记，[MailTidyKind.mark] 时才有。
  final bool? seen;
  final bool? flagged;

  /// 还能恢复的。
  List<TidiedMail> get left => [for (final m in mails) if (!m.restored) m];

  MailTidy withMails(List<TidiedMail> mails) => MailTidy(
    id: id,
    app: app,
    at: at,
    kind: kind,
    mails: mails,
    background: background,
    place: place,
    seen: seen,
    flagged: flagged,
  );

  Map<String, Object?> toJson() => {
    'app': app,
    'at': at.toIso8601String(),
    'kind': kind.name,
    'mails': [for (final m in mails) m.toJson()],
    if (background) 'background': true,
    'place': ?place,
    'seen': ?seen,
    'flagged': ?flagged,
  };
}

class MailTidyStore {
  MailTidyStore(this._root, {DateTime Function()? now}) : now = now ?? DateTime.now;

  /// 能力层放数据的目录。
  final Future<Directory> Function() _root;
  final DateTime Function() now;

  /// 留多久、最多留几次。
  static const keep = Duration(days: 30);
  static const _most = 200;

  /// 界面这一侧存了、改了就加一。
  static final changes = ValueNotifier<int>(0);

  Future<Directory> _dir() async => Directory('${(await _root()).path}/mail-tidy');

  /// 全部，新的在前。过期的顺手删掉。
  Future<List<MailTidy>> all({String? app}) async {
    final dir = await _dir();
    if (!await dir.exists()) return const [];
    final cut = now().subtract(keep);
    final files = [
      await for (final f in dir.list())
        if (f is File && f.path.endsWith('.json')) f,
    ]..sort((a, b) => b.path.compareTo(a.path));
    final out = <MailTidy>[];
    for (final (i, f) in files.indexed) {
      try {
        final id = f.uri.pathSegments.last.replaceFirst(RegExp(r'\.json$'), '');
        final tidy = MailTidy.fromJson(id, jsonDecode(await f.readAsString()) as Map<String, dynamic>);
        if (i >= _most || tidy.at.isBefore(cut)) {
          await f.delete();
        } else if (app == null || tidy.app == app) {
          out.add(tidy);
        }
      } on Object catch (e) {
        debugPrint('读邮件整理记录失败：$e');
      }
    }
    return out;
  }

  Future<void> save(MailTidy tidy) async {
    final dir = await _dir();
    await dir.create(recursive: true);
    final temp = File('${dir.path}/${tidy.id}.tmp');
    await temp.writeAsString(jsonEncode(tidy.toJson()), flush: true);
    await temp.rename('${dir.path}/${tidy.id}.json');
    changes.value++;
  }

  Future<void> _queue = Future.value();

  /// 记下 [tidy] 里 [keys] 这几封恢复了。几封分开恢复时一个一个记，以盘上的为准。
  Future<MailTidy> restore(MailTidy tidy, Set<String> keys) {
    final run = _queue.then((_) async {
      final now = (await all(app: tidy.app)).where((t) => t.id == tidy.id).firstOrNull ?? tidy;
      final next = now.withMails([for (final m in now.mails) keys.contains(m.key) ? m.asRestored : m]);
      await save(next);
      return next;
    });
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  /// 应用删了，或（不给 [app] 时）退出登录。
  Future<void> clear({String? app}) async {
    final dir = await _dir();
    if (!await dir.exists()) return;
    if (app == null) {
      await dir.delete(recursive: true);
    } else {
      for (final t in await all(app: app)) {
        await File('${dir.path}/${t.id}.json').delete();
      }
    }
    changes.value++;
  }

  /// 用户恢复过的邮件的 Message-ID。应用不能自己再移走它们，后台也不当新邮件：恢复以后它们会带着新编号回到收件箱。
  Future<Set<String>> restored({String? app}) async => {
    for (final t in await all(app: app))
      if (t.kind != MailTidyKind.mark)
        for (final m in t.mails)
          if (m.restored) ?m.messageId,
  };
}
