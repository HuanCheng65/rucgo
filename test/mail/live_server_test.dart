// 连真的 IMAP / SMTP 服务器走一遍收发。默认跳过：要先在本机起好测试服务器（自签名证书），
// 再给环境变量 MAIL_TEST=1 运行。服务器里的邮件与账号见各断言。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/mail/enough_mail_client.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';

const _account = MailAccount(
  id: 'a',
  kind: MailKind.other,
  address: 'me@example.edu.cn',
  code: 'code123',
  imapHost: '127.0.0.1',
  smtpHost: '127.0.0.1',
);

void main() {
  final skip = Platform.environment['MAIL_TEST'] == null ? '没有本机测试服务器' : null;
  late EnoughMailClient client;
  setUp(() => client = EnoughMailClient(imapPort: 19993, smtpPort: 19465, onBadCertificate: (_) => true));
  tearDown(() => client.disconnectAll());

  test('登录：对的能用，错的报授权码不正确，连不上报连不上', () async {
    await client.check(_account);
    await expectLater(client.check(_account.copyWith(code: 'wrong')), throwsA(isA<MailAuthFailure>()));
    final closed = EnoughMailClient(imapPort: 1, smtpPort: 1);
    await expectLater(closed.check(_account), throwsA(isA<MailUnreachable>()));
    // 证书不对就不连。
    final strict = EnoughMailClient(imapPort: 19993, smtpPort: 19465);
    await expectLater(strict.check(_account), throwsA(isA<MailUnreachable>()));
  }, skip: skip);

  test('文件夹、列表、正文、附件', () async {
    final folders = await client.folders(_account);
    expect(folders.first.isInbox, isTrue);
    expect(folders.map((f) => f.name), containsAll(['课程', 'Sent']));

    final since = DateTime.now().subtract(const Duration(days: 90));
    final list = await client.list(_account, 'INBOX', since: since);
    expect(list.map((m) => m.subject).take(3), ['开题初稿提交提醒', '很大的附件', '开题报告要求与时间安排']);
    expect(list.map((m) => m.subject), isNot(contains('半年前')));
    expect(await client.list(_account, 'INBOX', limit: 1), hasLength(1));
    expect(list.first.from, const MailPerson('li@example.edu.cn', '李老师'));
    expect(list.first.from.name, '李老师');
    expect(list[1].replyTo, const MailPerson('reply@example.edu.cn'));
    expect((await client.list(_account, '课程')).single.subject, '作业布置');

    final html = await client.read(_account, list.first);
    expect(html.text, '各位同学：\n请在 18:00 前 提交。提交入口（https://example.com/a）\n- PDF');
    final plain = await client.read(_account, list[2]);
    expect(plain.text, '各位同学：\n正文 3000 字以上。\n请使用模板，见附件。');
    expect(plain.attachments.single.name, '开题报告模板.docx');
    expect(plain.attachments.single.size, closeTo(49152, 100));
    expect(await client.download(_account, list[2], plain.attachments.single), hasLength(49152));

    final big = await client.read(_account, list[1]);
    expect(big.text, '大附件在后面');
    expect(big.attachments.single.name, '大文件.bin');
    expect(await client.download(_account, list[1], big.attachments.single), hasLength(256 * 14000));

    final hits = await client.searchText(_account, 'INBOX', '3000 字', since: since);
    expect(hits.map((m) => m.subject), contains('开题报告要求与时间安排'));
  }, skip: skip);

  test('发送：带附件、接在原来的往来后面，存进已发送且只有一份', () async {
    final file = File('${Directory.systemTemp.path}/初稿.pdf')..writeAsBytesSync([1, 2, 3]);
    final subject = '回复：开题初稿 ${DateTime.now().millisecondsSinceEpoch}';
    await client.send(
      _account,
      OutgoingMail(
        from: const MailPerson('me@example.edu.cn', '张宇'),
        to: const [MailPerson('li@example.edu.cn', '李老师')],
        cc: const [MailPerson('w@example.edu.cn')],
        subject: subject,
        text: '李老师好：\n附件是初稿。',
        files: [OutgoingFile(path: file.path, name: '初稿.pdf', size: 3)],
        inReplyTo: '<1@x>',
        references: const ['<0@x>'],
      ),
    );
    await Future<void>.delayed(const Duration(seconds: 5));
    final sent = (await client.list(_account, 'Sent')).where((m) => m.subject == subject).toList();
    expect(sent, hasLength(1));
    final read = await client.read(_account, sent.single);
    expect(read.text, '李老师好：\n附件是初稿。');
    expect(read.attachments.single.name, '初稿.pdf');
    expect(read.references, ['<0@x>', '<1@x>']);
    expect(sent.single.to.single.name, '李老师');
    expect(sent.single.cc.single.address, 'w@example.edu.cn');
  }, skip: skip);
}
