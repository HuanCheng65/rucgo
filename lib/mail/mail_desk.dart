/// Remi 与写信页用邮箱的唯一入口：按用户设的文件夹、时间范围与不查看的发件人把关。
///
/// 限制做在这里、不写在给模型的说明里：范围以外的邮件从源头就拿不到。
library;

import 'dart:math';
import 'dart:typed_data';

import 'mail_account.dart';
import 'mail_client.dart';

/// 一次查找的结果。[failed] 是没查成的邮箱与原因，其余的照常给出。
typedef MailFound = ({List<MailSummary> mails, Map<MailAccount, MailFailure> failed});

class MailDesk {
  MailDesk({
    required this.client,
    required this._accounts,
    required this.now,
    this.onExpired,
    this.userName,
  });

  final MailClient client;
  final List<MailAccount> Function() _accounts;
  final DateTime Function() now;

  /// 服务器拒绝了授权码：记下来，设置里提示更新。
  final void Function(MailAccount account)? onExpired;

  /// 用户的姓名，署名与发件人名称用。取不到为空。
  final Future<String?> Function()? userName;

  List<MailAccount> get accounts => _accounts();

  /// Remi 能查看的邮箱。
  List<MailAccount> get readable => [for (final a in accounts) if (a.remi) a];

  /// 按编号找邮箱。已经移除的为空。
  MailAccount? account(String id) => accounts.where((a) => a.id == id).firstOrNull;

  /// 服务器拒绝授权码时顺带记下；已知失效的不再去连。
  Future<T> _with<T>(MailAccount account, Future<T> Function() work) async {
    if (account.expired) throw const MailAuthFailure();
    try {
      return await work();
    } on MailAuthFailure {
      onExpired?.call(account);
      rethrow;
    }
  }

  static bool _hits(MailSummary m, List<String> terms) {
    final text = '${m.subject}\n${m.from.name}\n${m.from.address}'.toLowerCase();
    return terms.every(text.contains);
  }

  /// 查邮件，新的在前。[query] 按标题、发件人找，找得少时再让服务器在正文里找；为空时列最近
  /// 的。[mailbox] 只查这一个邮箱。[until] 不含当天。
  Future<MailFound> search({
    String query = '',
    String? mailbox,
    DateTime? since,
    DateTime? until,
    bool unreadOnly = false,
    int limit = 20,
  }) async {
    final terms = [for (final t in query.toLowerCase().split(RegExp(r'\s+'))) if (t.isNotEmpty) t];
    final failed = <MailAccount, MailFailure>{};
    final found = <String, MailSummary>{};
    await Future.wait([
      for (final a in readable)
        if (mailbox == null || a.id == mailbox)
          () async {
            final earliest = a.range.since(now());
            final from = earliest == null || (since != null && since.isAfter(earliest)) ? since : earliest;
            bool visible(MailSummary m) =>
                !a.blocks(m.from) && (!unreadOnly || !m.seen) && (from == null || !m.date.isBefore(from));
            try {
              await _with(a, () async {
                for (final folder in a.folders) {
                  final listed = await client.list(a, folder.path, since: from, until: until, limit: 500);
                  final hits = [for (final m in listed) if (visible(m) && _hits(m, terms)) m];
                  found.addEntries(hits.map((m) => MapEntry(m.key, m)));
                  if (terms.isEmpty || hits.length >= 5) continue;
                  final longest = terms.reduce((x, y) => y.length > x.length ? y : x);
                  for (final m in await client.searchText(a, folder.path, longest, since: from, until: until, limit: 30)) {
                    if (visible(m)) found[m.key] = m;
                  }
                }
              });
            } on MailFailure catch (failure) {
              failed[a] = failure;
            }
          }(),
    ]);
    final mails = found.values.toList()..sort((a, b) => b.date.compareTo(a.date));
    return (mails: mails.sublist(0, min(limit, mails.length)), failed: failed);
  }

  /// 读一封。范围改过以后，之前查到的编号也要再过一遍限制。
  Future<MailMessage> read(MailSummary mail) async {
    final a = _readable(mail);
    return _with(a, () => client.read(a, mail));
  }

  /// 给 Remi 下载附件，限制同 [read]。
  Future<Uint8List> attachment(MailSummary mail, MailAttachment attachment) async {
    final a = _readable(mail);
    return _with(a, () => client.download(a, mail, attachment));
  }

  MailAccount _readable(MailSummary mail) {
    final a = account(mail.account);
    if (a == null) throw const MailRefused('这个邮箱已经移除');
    final earliest = a.range.since(now());
    if (!a.remi || !a.folders.any((f) => f.path == mail.folder) || a.blocks(mail.from) || (earliest != null && mail.date.isBefore(earliest))) {
      throw const MailRefused('用户设置了不查看这封邮件');
    }
    return a;
  }

  /// 用户自己点开一封：不受给 Remi 设的范围限制。
  Future<MailMessage> open(MailSummary mail) async {
    final a = account(mail.account);
    if (a == null) throw const MailRefused('这个邮箱已经移除');
    return _with(a, () => client.read(a, mail));
  }

  /// 用户自己点开附件。
  Future<Uint8List> download(MailSummary mail, MailAttachment attachment) async {
    final a = account(mail.account);
    if (a == null) throw const MailRefused('这个邮箱已经移除');
    return _with(a, () => client.download(a, mail, attachment));
  }

  /// 用户自己在邮箱里做的事：不受给 Remi 设的范围限制。
  Future<T> own<T>(String accountId, Future<T> Function(MailAccount account, MailClient client) work) async {
    final a = account(accountId);
    if (a == null) throw const MailRefused('这个邮箱已经移除');
    return _with(a, () => work(a, client));
  }

  Future<void> send(MailAccount account, OutgoingMail mail) => _with(account, () => client.send(account, mail));
}
