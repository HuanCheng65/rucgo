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

  test('翻收件箱：正文开头、附件、订阅标记、往来，标记与移动', () async {
    final before = await client.browse(_account, 'INBOX', limit: 100);
    MailSummary of(MailSlice s, String subject) => s.mails.firstWhere((m) => m.subject == subject);
    expect(of(before, '开题初稿提交提醒').preview, startsWith('各位同学： 请在 18:00 前 提交'));
    expect(of(before, '开题报告要求与时间安排').preview, startsWith('各位同学： 正文 3000 字以上'));
    expect(of(before, '开题报告要求与时间安排').hasFiles, isTrue);
    expect(of(before, '开题初稿提交提醒').hasFiles, isFalse);
    expect((await client.browse(_account, 'INBOX', limit: 1)).more, isTrue);

    final folders = await client.folders(_account);
    expect(folders.firstWhere((f) => f.name == 'Sent').role, MailRole.sent);
    expect(folders.firstWhere((f) => f.name == 'Drafts').role, MailRole.drafts);
    expect(folders.firstWhere((f) => f.name == 'Trash').role, MailRole.trash);

    // 借草稿箱造两封：一封有版式、一封转走。
    final id = '<draft-${DateTime.now().microsecondsSinceEpoch}@example.edu.cn>';
    OutgoingMail draft(String text) => OutgoingMail(
          from: const MailPerson('me@example.edu.cn', '张宇'),
          to: const [MailPerson('li@example.edu.cn', '李老师')],
          bcc: const [MailPerson('b@example.edu.cn')],
          subject: '草稿 $id',
          text: text,
          messageId: id,
        );
    await client.keepDraft(_account, 'Drafts', id, draft('第一版'));
    await client.keepDraft(_account, 'Drafts', id, draft('第二版'));
    var kept = [for (final m in (await client.browse(_account, 'Drafts')).mails) if (m.messageId == id) m];
    expect(kept.map((m) => m.preview), ['第二版']);
    expect((await client.read(_account, kept.single)).bcc.single.address, 'b@example.edu.cn');

    final uid = kept.single.uid;
    await client.mark(_account, 'Drafts', [uid], seen: false, flagged: true);
    kept = [for (final m in (await client.browse(_account, 'Drafts', flagged: true)).mails) if (m.uid == uid) m];
    expect(kept.single.flagged, isTrue);
    expect(kept.single.seen, isFalse);
    expect([for (final m in (await client.browse(_account, 'Drafts', text: '第二版')).mails) m.uid], contains(uid));

    await client.move(_account, 'Drafts', [uid], 'Trash');
    expect([for (final m in (await client.browse(_account, 'Drafts')).mails) m.uid], isNot(contains(uid)));
    final trashed = (await client.browse(_account, 'Trash')).mails.firstWhere((m) => m.messageId == id);
    await client.erase(_account, 'Trash', [trashed.uid]);
    expect([for (final m in (await client.browse(_account, 'Trash')).mails) m.messageId], isNot(contains(id)));

    await client.keepDraft(_account, 'Drafts', id, draft('第三版'));
    await client.keepDraft(_account, 'Drafts', id, null);
    expect([for (final m in (await client.browse(_account, 'Drafts')).mails) m.messageId], isNot(contains(id)));
  }, skip: skip);

  test('订阅、往来与有版式的正文', () async {
    final all = (await client.browse(_account, 'INBOX', limit: 100)).mails;
    final weekly = all.firstWhere((m) => m.subject == '每周推荐');
    expect(weekly.bulk, isTrue);
    expect(weekly.references, ['<a@x>', '<b@x>']);
    expect(weekly.preview, '本周推荐阅读');
    final read = await client.read(_account, weekly);
    expect(read.html, contains('src="data:image/png;base64,'));
    expect(read.html, isNot(contains('cid:')));
    expect(all.firstWhere((m) => m.subject == '编码').preview, '中文正文，用的是国标码');
  }, skip: skip);
}
