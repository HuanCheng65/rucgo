/// 替迷你应用整理邮件，与把整理过的恢复回去。每次整理都先在服务器上做完再记下，记录见 mail/mail_tidy.dart。
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../events/event_log.dart';
import '../mail/mail_account.dart';
import '../mail/mail_client.dart';
import '../mail/mail_desk.dart';
import '../mail/mail_tidy.dart';
import 'mail.dart';
import 'mailbox.dart';

/// 前台、后台、管理页读写的是同一处。
final mailTidyStore = MailTidyStore(() async => Directory('${(await getApplicationSupportDirectory()).path}/capabilities'));

final mailTidyStoreProvider = Provider<MailTidyStore>((ref) => mailTidyStore, name: 'mailTidyStore');

/// 退出登录时用。测试里没有本机目录，默认什么也不做，正式运行时由 `services.dart` 换成 [forgetAppMail]。
final forgetAppMailProvider = Provider<Future<void> Function()>((ref) => () async {}, name: 'forgetAppMail');

Future<void> forgetAppMail() async {
  await mailTidyStore.clear();
  await appEventLog.removeWhere(EventKinds.mail, (_) => true);
}

/// 恢复的结果：[missing] 是找不到了的（用户自己动过，或邮箱清空了「已删除」）。
typedef MailRestored = ({MailTidy tidy, int missing});

final mailTidierProvider = Provider<MailTidier>(
  (ref) => MailTidier(ref.watch(mailDeskProvider), ref.watch(mailTidyStoreProvider), touched: (account, paths) async {
    // 邮件页开过才有列表要跟着变。
    if (ref.read(mailboxProvider.exists)) await ref.read(mailboxProvider.notifier).reread(account, paths);
  }),
  name: 'mailTidier',
);

class MailTidier {
  MailTidier(this._desk, this.store, {this.touched});

  final MailDesk _desk;
  final MailTidyStore store;

  /// [account] 的这几个文件夹（路径）里的邮件变了。
  final Future<void> Function(String account, Set<String> paths)? touched;

  static final _random = Random();

  /// 按时间排得出先后，同一刻的两份也不会重名。
  String _newId(DateTime at) => '${at.millisecondsSinceEpoch}-${_random.nextInt(1 << 32).toRadixString(36)}';

  static Map<(String, String), List<T>> _group<T>(Iterable<T> all, (String, String) Function(T) of) {
    final map = <(String, String), List<T>>{};
    for (final x in all) {
      (map[of(x)] ??= []).add(x);
    }
    return map;
  }

  /// 移走：[trash] 移到「已删除」，[archive] 移到「归档」，没有这个文件夹的邮箱先建一个；[move] 移到 [folder]。
  Future<MailTidy> move(String app, List<MailSummary> mails, MailTidyKind kind,
      {String? folder, bool background = false}) async {
    final done = <TidiedMail>[];
    String? place;
    try {
      for (final MapEntry(key: (account, from), value: part) in _group(mails, (m) => (m.account, m.folder)).entries) {
        final (target, placed) = await _desk.own(account, (a, client) async {
          final all = await client.folders(a);
          final target = switch (kind) {
            MailTidyKind.trash =>
              all.where((f) => f.role == MailRole.trash).firstOrNull ?? await client.createFolder(a, '已删除'),
            MailTidyKind.archive => all.where((f) => f.isArchive).firstOrNull ?? await client.createFolder(a, '归档'),
            _ => all.where((f) => f.path == folder).firstOrNull ?? (throw const MailRefused('没有这个文件夹')),
          };
          return (target, await client.move(a, from, [for (final m in part) m.uid], target.path));
        });
        place = target.name;
        for (final m in part) {
          done.add(_tidied(m, target: target.path, targetUid: placed[m.uid]));
        }
        await touched?.call(account, {from, target.path});
      }
    } on MailFailure {
      // 几个邮箱里后面的没做成，前面做完的也要记下。
      if (done.isNotEmpty) await _save(app, kind, done, background, place: place);
      rethrow;
    }
    return _save(app, kind, done, background, place: place);
  }

  /// 改标记。[mails] 里已经是这样的不动。
  Future<MailTidy?> mark(String app, List<MailSummary> mails, {bool? seen, bool? flagged, bool background = false}) async {
    final changed = [
      for (final m in mails)
        if ((seen != null && m.seen != seen) || (flagged != null && m.flagged != flagged)) m,
    ];
    if (changed.isEmpty) return null;
    final done = <TidiedMail>[];
    try {
      for (final MapEntry(key: (account, folder), value: part) in _group(changed, (m) => (m.account, m.folder)).entries) {
        await _desk.own(account, (a, client) => client.mark(a, folder, [for (final m in part) m.uid], seen: seen, flagged: flagged));
        done.addAll(part.map(_tidied));
        await touched?.call(account, {folder});
      }
    } on MailFailure {
      if (done.isNotEmpty) await _save(app, MailTidyKind.mark, done, background, seen: seen, flagged: flagged);
      rethrow;
    }
    return _save(app, MailTidyKind.mark, done, background, seen: seen, flagged: flagged);
  }

  Future<MailTidy> _save(String app, MailTidyKind kind, List<TidiedMail> mails, bool background,
      {String? place, bool? seen, bool? flagged}) async {
    final at = store.now();
    final tidy = MailTidy(
      id: _newId(at),
      app: app,
      at: at,
      kind: kind,
      mails: mails,
      background: background,
      place: place,
      seen: seen,
      flagged: flagged,
    );
    await store.save(tidy);
    return tidy;
  }

  static TidiedMail _tidied(MailSummary m, {String? target, int? targetUid}) => TidiedMail(
    account: m.account,
    folder: m.folder,
    uid: m.uid,
    title: m.subject,
    from: m.from.label,
    seen: m.seen,
    flagged: m.flagged,
    messageId: m.messageId,
    target: target,
    targetUid: targetUid,
  );

  /// 恢复 [tidy] 里的 [mails]（不给就是还没恢复的全部）：移回原来的文件夹，或改回原来的标记。
  Future<MailRestored> restore(MailTidy tidy, {List<TidiedMail>? mails}) async {
    final wanted = [for (final m in mails ?? tidy.left) if (!m.restored) m];
    final back = <TidiedMail>{};
    try {
      for (final MapEntry(key: (account, folder), value: part)
          in _group(wanted, (m) => (m.account, m.target ?? m.folder)).entries) {
        await _desk.own(account, (a, client) async {
          // 编号对得上、还是那一封的直接用，否则按 Message-ID 找。
          final guess = {for (final m in part) m: tidy.kind == MailTidyKind.mark ? m.uid : m.targetUid};
          final there = {for (final s in await client.pick(a, folder, [...guess.values.nonNulls])) s.uid: s};
          final found = <TidiedMail, int>{};
          for (final m in part) {
            final uid = guess[m];
            if (uid != null && there[uid] != null && there[uid]!.messageId == m.messageId) {
              found[m] = uid;
            } else if (m.messageId case final id?) {
              if (await client.locate(a, folder, id) case [final at, ...]) found[m] = at;
            }
          }
          if (tidy.kind == MailTidyKind.mark) {
            final seen = tidy.seen, flagged = tidy.flagged;
            for (final group in _group(found.keys, (m) => ('${m.seen}', '${m.flagged}')).values) {
              await client.mark(a, folder, [for (final m in group) found[m]!],
                  seen: seen == null ? null : group.first.seen, flagged: flagged == null ? null : group.first.flagged);
              back.addAll(group);
            }
          } else {
            for (final MapEntry(key: (_, home), value: group) in _group(found.keys, (m) => (account, m.folder)).entries) {
              await client.move(a, folder, [for (final m in group) found[m]!], home);
              back.addAll(group);
            }
          }
        });
        await touched?.call(account, {folder, for (final m in part) m.folder});
      }
    } finally {
      if (back.isNotEmpty) tidy = await store.restore(tidy, {for (final m in back) m.key});
    }
    return (tidy: tidy, missing: wanted.length - back.length);
  }
}
