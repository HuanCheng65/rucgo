/// 用户自己看的邮箱：把几个文件夹里的邮件合成往来、按天分段、认出哪些发出的还没有回音。
///
/// 都是对已经取到的信封做的整理，不联网，也不问模型。
library;

import 'package:flutter/foundation.dart';

import 'mail_account.dart';
import 'mail_client.dart';

/// 正在看哪里。[account] 为空是全部邮箱：按 [role] 把各家同一用途的文件夹放在一起。
@immutable
class MailPlace {
  const MailPlace({this.account, this.role = MailRole.inbox, this.path, this.starred = false});

  static const inbox = MailPlace();

  final String? account;
  final MailRole role;

  /// 用户自己建的文件夹才有，这时一定有 [account]。
  final String? path;

  /// 只看收件箱里加了星标的。
  final bool starred;

  MailPlace on(String? account) => MailPlace(account: account, role: path == null ? role : MailRole.inbox, starred: starred);

  /// 是不是在看 [folder]。
  bool covers(MailFolder folder) => path == null ? folder.role == role : folder.path == path;

  @override
  bool operator ==(Object other) =>
      other is MailPlace && other.account == account && other.role == role && other.path == path && other.starred == starred;

  @override
  int get hashCode => Object.hash(account, role, path, starred);
}

/// 一段往来。列表上只占一行。
@immutable
class MailThread {
  const MailThread({required this.latest, required this.mails});

  /// 当前文件夹里最新的一封，行上写它的内容。
  final MailSummary latest;

  /// 这段往来的全部，旧的在前，包括别的文件夹里的（自己发出的回复）。
  final List<MailSummary> mails;

  String get key => latest.key;

  /// 当前文件夹里的那几封：标记、移动、删除对它们做。
  List<MailSummary> get here => [for (final m in mails) if (m.folder == latest.folder && m.account == latest.account) m];

  bool get unread => here.any((m) => !m.seen);
  bool get flagged => here.any((m) => m.flagged);
  bool get hasFiles => here.any((m) => m.hasFiles);
}

/// 把 [mails] 合成往来，新的在前。[others] 是别的文件夹里的，只用来凑齐同一段往来，不单独成行。
///
/// 只认邮件头里的编号，不看主题：主题相同的通知往往是几件事。
List<MailThread> threadsOf(List<MailSummary> mails, {List<MailSummary> others = const []}) {
  final parent = <String, String>{};
  String root(String id) {
    var at = id;
    while (parent[at] != null && parent[at] != at) {
      at = parent[at]!;
    }
    return parent[id] = at;
  }

  // 同一封信在两个邮箱里各有一份，是两段往来。
  String node(MailSummary m) => '${m.account} ${m.messageId ?? m.key}';
  for (final m in [...mails, ...others]) {
    final own = node(m);
    parent.putIfAbsent(own, () => own);
    for (final r in m.references) {
      final other = '${m.account} $r';
      parent.putIfAbsent(other, () => other);
      parent[root(other)] = root(own);
    }
  }
  final groups = <String, Map<String, MailSummary>>{};
  final here = {for (final m in mails) m.key};
  for (final m in [...mails, ...others]) {
    // 发给自己的，收件箱与已发送里各一份，只算一封。
    groups.putIfAbsent(root(node(m)), () => {}).putIfAbsent(node(m), () => m);
  }
  return [
    for (final all in groups.values)
      if (([for (final m in all.values) if (here.contains(m.key)) m]..sort((a, b) => b.date.compareTo(a.date))).firstOrNull
          case final latest?)
        MailThread(latest: latest, mails: all.values.toList()..sort((a, b) => a.date.compareTo(b.date))),
  ]..sort((a, b) => b.latest.date.compareTo(a.latest.date));
}

/// 列表的一段。
enum MailDay { today, yesterday, earlier }

/// 一段里的几行。[folded] 是收成一行的订阅，放在最新一封所在的那一段末尾。
typedef MailSection = ({MailDay day, List<MailThread> threads, List<MailThread> folded});

/// 按天分段。[fold] 时订阅收在一起，不分在各天里。
List<MailSection> sectionsOf(List<MailThread> threads, DateTime now, {bool fold = false}) {
  final today = DateTime(now.year, now.month, now.day);
  final yesterday = DateTime(now.year, now.month, now.day - 1);
  MailDay dayOf(MailThread t) => !t.latest.date.isBefore(today)
      ? MailDay.today
      : !t.latest.date.isBefore(yesterday)
          ? MailDay.yesterday
          : MailDay.earlier;
  // 只有一封时收起来没有意义。加了星标的是用户自己挑出来的，不收。
  final bulk = [if (fold) for (final t in threads) if (t.latest.bulk && !t.flagged) t];
  final folded = bulk.length < 2 ? const <MailThread>[] : bulk;
  final hidden = {for (final t in folded) t.key};
  return [
    for (final day in MailDay.values)
      if ((
        day: day,
        threads: [for (final t in threads) if (!hidden.contains(t.key) && dayOf(t) == day) t],
        folded: folded.isNotEmpty && dayOf(folded.first) == day ? folded : const <MailThread>[],
      )
          case final section when section.threads.isNotEmpty || section.folded.isNotEmpty)
        section,
  ];
}

/// 发出的一封有没有回音。
sealed class MailEcho {
  const MailEcho();
}

class MailAnswered extends MailEcho {
  const MailAnswered();
}

/// 等了几天还没有回复。
class MailWaiting extends MailEcho {
  const MailWaiting(this.days);
  final int days;
}

final _asks = RegExp(r'[?？]|请问|能否|是否|可否|方便|麻烦您?|望?回复|盼复|确认|想请');

/// [mail] 是用户发出的一封，[received] 是收到的。问了事情、过了 3 天没有回音的才说没回复：交作业、
/// 道谢这些本来就不等回信。
MailEcho? echoOf(MailSummary mail, List<MailSummary> received, DateTime now) {
  final id = mail.messageId;
  if (id == null) return null;
  if (received.any((m) => m.account == mail.account && m.references.contains(id))) return const MailAnswered();
  final days = now.difference(mail.date).inDays;
  if (days < 3 || days > 30 || mail.to.length != 1) return null;
  return _asks.hasMatch('${mail.subject} ${mail.preview}') ? MailWaiting(days) : null;
}

/// 写过信的人，常来往的在前：发出过的算得重，订阅与系统来信不算。
List<MailPerson> contactsOf(Iterable<MailSummary> mails, Iterable<MailAccount> accounts) {
  final weight = <String, int>{};
  final people = <String, MailPerson>{};
  void count(MailPerson p, int w) {
    final key = p.address.toLowerCase();
    if (key.isEmpty || accounts.any((a) => p.same(a.address))) return;
    weight[key] = (weight[key] ?? 0) + w;
    if (people[key] == null || (people[key]!.name.isEmpty && p.name.isNotEmpty)) people[key] = p;
  }

  final noReply = RegExp(r'no-?reply|donotreply|notification|postmaster|mailer-daemon', caseSensitive: false);
  for (final m in mails) {
    if (accounts.any((a) => m.from.same(a.address))) {
      for (final p in [...m.to, ...m.cc]) {
        count(p, 3);
      }
    } else if (!m.bulk && !noReply.hasMatch(m.from.address)) {
      count(m.from, 1);
    }
  }
  return people.values.toList()
    ..sort((a, b) => weight[b.address.toLowerCase()]!.compareTo(weight[a.address.toLowerCase()]!));
}

/// 与用户打的字对得上的。
bool matchesPerson(MailPerson p, String typed) {
  final q = typed.trim().toLowerCase();
  return q.isNotEmpty && (p.name.toLowerCase().contains(q) || p.address.toLowerCase().contains(q));
}

/// 回复全部时的收件人与抄送：去掉用户自己的几个地址。
({List<MailPerson> to, List<MailPerson> cc}) replyAllTargets(MailSummary mail, Iterable<MailAccount> accounts, MailPerson target) {
  final seen = <MailPerson>{target};
  List<MailPerson> rest(List<MailPerson> all) =>
      [for (final p in all) if (!accounts.any((a) => p.same(a.address)) && seen.add(p)) p];
  final to = rest(mail.to);
  return (to: [target, ...to], cc: rest(mail.cc));
}

/// 转发的主题与正文。
String forwardSubject(String subject) =>
    RegExp(r'^\s*(fwd?|转发)\s*[:：]', caseSensitive: false).hasMatch(subject) ? subject : '转发：$subject';
