import 'dart:async';
import 'dart:typed_data';

import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/mail/mail_desk.dart';

/// 测试用的「现在」：2026-12-22 周二 09:30。
final mailNow = DateTime(2026, 12, 22, 9, 30);

const rucMail = MailAccount(
  id: 'ruc',
  kind: MailKind.ruc,
  address: 'zhangyu@ruc.edu.cn',
  code: 'Demo7kQ2xWm9',
  imapHost: 'imap',
  smtpHost: 'smtp',
);

const teacher = MailPerson('liteacher@ruc.edu.cn', '李老师');

MailMessage mailOf(
  int uid,
  String subject,
  DateTime at,
  List<String> body, {
  MailPerson from = teacher,
  String folder = 'INBOX',
  bool seen = true,
  List<MailAttachment> attachments = const [],
}) =>
    MailMessage(
      summary: MailSummary(
        account: 'ruc',
        folder: folder,
        uid: uid,
        subject: subject,
        from: from,
        date: at,
        messageId: '<m$uid@example.edu.cn>',
        seen: seen,
      ),
      text: body.join('\n'),
      attachments: attachments,
    );

final sampleMails = [
  mailOf(3, '本周组会改期', DateTime(2026, 12, 22, 8, 35), ['各位同学：', '本周组会改到周四 14:00，地点明德主楼 0512。', '不能参加的请提前告诉我。'], seen: false),
  mailOf(2, '开题初稿提交提醒', DateTime(2026, 12, 21, 20, 40), ['各位同学：', '开题报告初稿请在 12月22日 18:00 前以 PDF 发到我的邮箱。', '收到后我会在周末前给出修改意见。']),
  mailOf(1, '开题报告要求与时间安排', DateTime(2026, 12, 18, 9, 12), [
    '各位同学：',
    '开题报告正文 3000 字以上，需包含研究背景、研究方法和进度安排；参考文献不少于 15 篇，近三年的文献占一半。',
    '请使用学院统一模板，见附件。',
  ], attachments: const [MailAttachment(index: 0, name: '开题报告模板.docx', size: 49152)]),
  mailOf(4, '面试时间确认', DateTime(2026, 12, 21, 11, 20), ['你好：', '线上面试安排在 12月28日 10:00。'], from: const MailPerson('hr@example.com', '示例科技招聘')),
  mailOf(5, '去年的通知', DateTime(2026, 3, 1), ['旧邮件']),
];

class FakeMailClient implements MailClient {
  FakeMailClient([List<MailMessage>? mails]) : _first = mails ?? sampleMails;

  final List<MailMessage> _first;

  /// 移动以后在新文件夹里的。
  final arrived = <MailMessage>[];

  /// 编号不会重复：移走的旧编号在 [gone] 里。
  List<MailMessage> get mails => [..._first, ...arrived];
  List<MailFolder> folderList = const [MailFolder.inbox, MailFolder(path: '&g6xg-', name: '课程'), MailFolder(path: 'Ads', name: '广告邮件')];
  final sent = <OutgoingMail>[];

  /// 给了就在每次请求时抛它。
  MailFailure? failure;
  int calls = 0;

  /// 给了就等它完成才答复：看等待时界面怎么样。
  Completer<void>? hold;

  /// 只有某个邮箱出错。
  final failures = <String, MailFailure>{};

  void _enter([MailAccount? account]) {
    calls++;
    if (failures[account?.id] case final f?) throw f;
    if (failure case final f?) throw f;
  }

  @override
  Future<void> check(MailAccount account) async => _enter();

  @override
  Future<List<MailFolder>> folders(MailAccount account) async {
    _enter();
    return folderList;
  }

  @override
  Future<List<MailSummary>> list(MailAccount account, String folder, {DateTime? since, DateTime? until, int limit = 100}) async {
    _enter();
    return [
      for (final m in mails)
        if (m.summary.folder == folder && (until == null || m.summary.date.isBefore(until))) m.summary,
    ]..sort((a, b) => b.date.compareTo(a.date));
  }

  @override
  Future<List<MailSummary>> searchText(MailAccount account, String folder, String text,
      {DateTime? since, DateTime? until, int limit = 100}) async {
    _enter();
    return [for (final m in mails) if (m.summary.folder == folder && m.text.contains(text)) m.summary];
  }

  /// 改过标记、移动过的，按原来的键。
  final marks = <String, ({bool? seen, bool? flagged, bool? answered})>{};
  final gone = <String>{};
  final moved = <(String, String)>[];
  final drafts = <String, OutgoingMail>{};

  MailSummary _now(MailSummary m) => switch (marks[m.key]) {
        final k? => m.copyWith(seen: k.seen, flagged: k.flagged, answered: k.answered),
        null => m,
      };

  @override
  Future<MailSlice> browse(MailAccount account, String folder,
      {int limit = 50, bool flagged = false, bool unseen = false, String? to, DateTime? since, String? text}) async {
    _enter(account);
    if (hold case final hold?) await hold.future;
    final all = [
      for (final m in mails)
        if (m.summary.account == account.id && m.summary.folder == folder && !gone.contains(m.summary.key))
          if (text == null || '${m.summary.subject}${m.summary.from}${m.text}'.contains(text))
            if (_now(m.summary) case final s
                when (!flagged || s.flagged) &&
                    (!unseen || !s.seen) &&
                    (to == null || s.to.any((p) => p.same(to))) &&
                    (since == null || !s.date.isBefore(since)))
              s,
    ]..sort((a, b) => b.date.compareTo(a.date));
    return (mails: all.take(limit).toList(), more: all.length > limit);
  }

  @override
  Future<void> mark(MailAccount account, String folder, List<int> uids, {bool? seen, bool? flagged, bool? answered}) async {
    _enter();
    for (final u in uids) {
      final key = '${account.id}/$folder/$u';
      final old = marks[key];
      marks[key] = (seen: seen ?? old?.seen, flagged: flagged ?? old?.flagged, answered: answered ?? old?.answered);
    }
  }

  /// 移过去的那份：真的放进目标文件夹，编号换新的。
  var _nextUid = 1000;

  /// 服务器不答复新编号。
  bool silentMove = false;

  @override
  Future<Map<int, int>> move(MailAccount account, String folder, List<int> uids, String target) async {
    _enter(account);
    final placed = <int, int>{};
    for (final u in uids) {
      final key = '${account.id}/$folder/$u';
      gone.add(key);
      moved.add((key, target));
      final old = mails.where((m) => m.summary.key == key).firstOrNull;
      if (old == null) continue;
      final s = _now(old.summary), uid = placed[u] = _nextUid++;
      arrived.add(MailMessage(
        summary: MailSummary(
          account: s.account,
          folder: target,
          uid: uid,
          subject: s.subject,
          from: s.from,
          date: s.date,
          messageId: s.messageId,
          seen: s.seen,
          flagged: s.flagged,
          unsubscribe: s.unsubscribe,
        ),
        text: old.text,
        attachments: old.attachments,
      ));
    }
    return silentMove ? const {} : placed;
  }

  @override
  Future<List<MailSummary>> pick(MailAccount account, String folder, List<int> uids) async {
    _enter(account);
    return [
      for (final m in mails)
        if (m.summary.account == account.id && m.summary.folder == folder && uids.contains(m.summary.uid) && !gone.contains(m.summary.key))
          _now(m.summary),
    ];
  }

  @override
  Future<List<int>> locate(MailAccount account, String folder, String messageId) async {
    _enter(account);
    return [
      for (final m in mails)
        if (m.summary.account == account.id && m.summary.folder == folder && m.summary.messageId == messageId && !gone.contains(m.summary.key))
          m.summary.uid,
    ];
  }

  @override
  Future<MailFolder> createFolder(MailAccount account, String name) async {
    _enter(account);
    if (refuseFolders) throw MailRefused('邮箱服务器不允许新建文件夹「$name」');
    final folder = MailFolder(path: name, name: name, role: MailRole.guess(name, name));
    folderList = [...folderList, folder];
    return folder;
  }

  bool refuseFolders = false;

  @override
  Future<void> erase(MailAccount account, String folder, List<int> uids) async {
    _enter();
    gone.addAll([for (final u in uids) '${account.id}/$folder/$u']);
  }

  @override
  Future<void> keepDraft(MailAccount account, String folder, String messageId, OutgoingMail? mail) async {
    _enter();
    if (mail == null) {
      drafts.remove(messageId);
    } else {
      drafts[messageId] = mail;
    }
  }

  @override
  Future<MailMessage> read(MailAccount account, MailSummary mail) async {
    _enter();
    if (hold case final hold?) await hold.future;
    return mails.firstWhere((m) => m.summary.key == mail.key);
  }

  @override
  Future<Uint8List> download(MailAccount account, MailSummary mail, MailAttachment attachment) async {
    _enter();
    return Uint8List(4);
  }

  @override
  Future<void> send(MailAccount account, OutgoingMail mail) async {
    _enter();
    sent.add(mail);
  }
}

MailDesk deskOf(MailClient client, List<MailAccount> accounts, {void Function(MailAccount)? onExpired}) => MailDesk(
      client: client,
      accounts: () => accounts,
      now: () => mailNow,
      onExpired: onExpired,
      userName: () async => '张宇',
    );
