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
  FakeMailClient([List<MailMessage>? mails]) : mails = mails ?? sampleMails;

  final List<MailMessage> mails;
  final sent = <OutgoingMail>[];

  /// 给了就在每次请求时抛它。
  MailFailure? failure;
  int calls = 0;

  void _enter() {
    calls++;
    if (failure case final f?) throw f;
  }

  @override
  Future<void> check(MailAccount account) async => _enter();

  @override
  Future<List<MailFolder>> folders(MailAccount account) async {
    _enter();
    return const [MailFolder.inbox, MailFolder(path: '&g6xg-', name: '课程'), MailFolder(path: 'Ads', name: '广告邮件')];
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

  @override
  Future<MailMessage> read(MailAccount account, MailSummary mail) async {
    _enter();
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
