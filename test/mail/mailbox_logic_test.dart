import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:rucgo/background/mail_watch.dart';
import 'package:rucgo/l10n/l10n_zh.dart';
import 'package:rucgo/mail/enough_mail_client.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/mail/mail_text.dart';
import 'package:rucgo/mail/mailbox.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/mail_subscriptions.dart';
import 'package:rucgo/state/mailbox.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/ui/mail/mail_html.dart';

import '../support/reminders.dart';
import '../voice/fake_voice.dart';
import 'fake_mail.dart';

MailSummary _mail(
  int uid, {
  String folder = 'INBOX',
  String subject = '通知',
  MailPerson from = teacher,
  List<MailPerson> to = const [],
  List<MailPerson> cc = const [],
  DateTime? date,
  List<String> references = const [],
  bool bulk = false,
  bool flagged = false,
  bool seen = true,
}) =>
    MailSummary(
      account: 'ruc',
      folder: folder,
      uid: uid,
      subject: subject,
      from: from,
      to: to,
      cc: cc,
      date: date ?? mailNow.subtract(Duration(hours: 100 - uid)),
      messageId: '<$folder$uid>',
      references: references,
      unsubscribe: bulk ? MailUnsubscribe(link: Uri.parse('https://example.com/u'), oneClick: true) : null,
      flagged: flagged,
      seen: seen,
    );

const _me = MailPerson('zhangyu@ruc.edu.cn', '张宇');
const _friend = MailPerson('wang@example.edu.cn', '王同学');

class _Accounts extends MailAccountsNotifier {
  @override
  Future<List<MailAccount>> build() async => const [rucMail];
}

void main() {
  group('往来', () {
    test('按编号合并，自己发出的凑进来但不单独成行；主题相同的不合并', () {
      final threads = threadsOf(
        [_mail(3, references: ['<Sent2>', '<INBOX1>']), _mail(1), _mail(4)],
        others: [_mail(2, folder: 'Sent', from: _me, references: ['<INBOX1>']), _mail(9, folder: 'Sent', from: _me)],
      );
      expect([for (final t in threads) [for (final m in t.mails) m.uid]], [
        [4],
        [1, 2, 3],
      ]);
      expect([for (final m in threads.last.here) m.uid], [1, 3]);
    });

    test('分段与订阅：收成一行，加了星标的留在原处', () {
      List<MailThread> of(List<MailSummary> m) => threadsOf(m);
      final yesterday = DateTime(2026, 12, 21, 23, 59);
      final sections = sectionsOf(
        of([
          _mail(1, date: DateTime(2026, 12, 22), bulk: true),
          _mail(2, date: yesterday, bulk: true),
          _mail(3, date: yesterday, bulk: true, flagged: true),
          _mail(4, date: DateTime(2026, 12, 20, 23)),
        ]),
        mailNow,
        fold: (m) => m.bulk,
      );
      expect([for (final s in sections) (s.day, s.threads.length, s.folded.length)], [
        (MailDay.today, 0, 2),
        (MailDay.yesterday, 1, 0),
        (MailDay.earlier, 1, 0),
      ]);
    });

    test('有没有回音：回过的、问了事三天没回的；交作业和刚发的不说', () {
      MailSummary sent(String subject, int days) =>
          _mail(1, folder: 'Sent', from: _me, to: const [teacher], subject: subject, date: mailNow.subtract(Duration(days: days)));
      expect(echoOf(sent('请问何时答辩', 4), [_mail(2, references: ['<Sent1>'])], mailNow), isA<MailAnswered>());
      expect((echoOf(sent('请问何时答辩', 4), const [], mailNow)! as MailWaiting).days, 4);
      expect(echoOf(sent('请问何时答辩', 1), const [], mailNow), isNull);
      expect(echoOf(sent('第三次作业', 4), const [], mailNow), isNull);
    });

    test('联系人：写过信的在前，自己、订阅、系统来信不算', () {
      final people = contactsOf([
        _mail(1, from: _friend),
        _mail(2, folder: 'Sent', from: _me, to: const [teacher]),
        _mail(3, from: const MailPerson('news@example.com', '周刊'), bulk: true),
        _mail(4, from: const MailPerson('no-reply@example.com', '系统')),
      ], const [rucMail]);
      expect([for (final p in people) p.name], ['李老师', '王同学']);
    });

    test('回复全部不带自己，也不重复；转发的主题只加一次', () {
      final all = replyAllTargets(_mail(1, to: const [_me, _friend], cc: const [teacher, _friend]), const [rucMail], teacher);
      expect(all.to, [teacher, _friend]);
      expect(all.cc, isEmpty);
      expect(forwardSubject('安排'), '转发：安排');
      expect(forwardSubject('Fwd: 安排'), 'Fwd: 安排');
    });
  });

  test('列表上的正文开头：去掉网址与分隔线', () {
    String of(String text, {bool html = false}) =>
        EnoughMailClient.openingOf(Uint8List.fromList(utf8.encode(text)), charset: 'utf-8', html: html);
    expect(of('https://list.example.com/a?u=1&id=2\n\nWe have news.'), 'We have news.');
    expect(of('** 7 days left (https://example.com/x)\n------------\nHello'), '7 days left Hello');
    expect(of('报名见 https://example.com/form，周五截止。'), '报名见，周五截止。');
    expect(of('成绩 3*4 - 2，见附件 a_b.pdf'), '成绩 3*4 - 2，见附件 a_b.pdf');
    expect(of('https://example.com/only'), '');
  });

  test('订阅存下再读，打开时就认得出', () {
    final mail = MailSummary.fromJson((jsonDecode(jsonEncode(_mail(1, bulk: true).toJson())) as Map).cast<String, dynamic>());
    expect(mail.bulk, isTrue);
  });

  group('订阅', () {
    test('只认写了退订办法的；两种地址都给时取加密的；折行的也读得出', () {
      expect(MailUnsubscribe.parse(null, null), isNull);
      expect(MailUnsubscribe.parse('<ftp://example.com/x>', null), isNull);
      final u = MailUnsubscribe.parse(
          '<http://example.com/u>, <https://example.com/u?a=1&\r\n b=2>, <mailto:leave+7@example.com?subject=off>', 'List-Unsubscribe=One-Click')!;
      expect(u.link.toString(), 'https://example.com/u?a=1&b=2');
      expect(u.oneClick, isTrue);
      expect(u.mail.toString(), 'mailto:leave+7@example.com?subject=off');
      final back = MailUnsubscribe.fromJson(u.toJson());
      expect((back.link, back.oneClick, back.mail), (u.link, u.oneClick, u.mail));
      expect(MailUnsubscribe.parse('<http://example.com/u>', 'List-Unsubscribe=One-Click')!.oneClick, isFalse, reason: '一键退订要加密连接');
      expect(UnsubscribeWay.of(MailUnsubscribe.parse('<https://example.com/u>, <mailto:a@example.com>', null)!), UnsubscribeWay.mail);
      expect(UnsubscribeWay.of(MailUnsubscribe.parse('<https://example.com/u>', null)!), UnsubscribeWay.web);
    });

    test('发退订邮件：照对方规定的主题写，只发给那一个地址；记下已退订', () async {
      final client = FakeMailClient();
      final c = ProviderContainer(overrides: [
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        assistantClockProvider.overrideWithValue(() => mailNow),
        mailDeskProvider.overrideWith((ref) => deskOf(client, const [rucMail])),
      ]);
      addTearDown(c.dispose);
      final mail = MailSummary(
        account: 'ruc',
        folder: 'INBOX',
        uid: 1,
        subject: '周刊',
        from: const MailPerson('News@example.com', '周刊'),
        date: mailNow,
        unsubscribe: MailUnsubscribe.parse('<mailto:leave+7@example.com?cc=other@example.com&subject=off%20list+7>', null),
      );
      await c.read(mailSubscriptionsProvider).leave(mail);
      final sent = client.sent.single;
      expect([for (final p in sent.to) p.address], ['leave+7@example.com']);
      expect(sent.cc, isEmpty);
      expect(sent.subject, 'off list+7');
      expect(sent.from.address, rucMail.address);
      final prefs = MailPrefs.decode(c.read(mailPrefsProvider).encode());
      expect(prefs.left['ruc news@example.com'], mailNow);

      c.read(mailSubscriptionsProvider).keep(mail.from);
      expect(c.read(mailPrefsProvider).subscribed(mail), isFalse);
      c.read(mailSubscriptionsProvider).keep(mail.from, on: false);
      expect(c.read(mailPrefsProvider).subscribed(mail), isTrue);
    });

    test('一键退订：发规定的内容；对方报错、让跳转都算没成', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      var status = 202;
      final asked = <String>[];
      server.listen((r) async {
        asked.add('${r.method} ${r.headers.contentType?.mimeType} ${await utf8.decodeStream(r)}');
        r.response.statusCode = status;
        if (status == 302) r.response.headers.set('location', '/login');
        await r.response.close();
      });
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final post = c.read(unsubscribePostProvider);
      final uri = Uri.parse('http://127.0.0.1:${server.port}/u');
      await post(uri);
      expect(asked.single, 'POST application/x-www-form-urlencoded List-Unsubscribe=One-Click');
      for (final bad in [302, 500]) {
        status = bad;
        await expectLater(post(uri), throwsA(isA<UnsubscribeFailure>().having((e) => e.status, 'status', bad)));
      }
      expect(asked, hasLength(3), reason: '不跟着跳转');
    });
  });

  group('正文', () {
    test('引用的往来分开；穿插着答的不收', () {
      final split = splitQuoted('好的。\n\n---- 原始邮件 ----\n发件人：李老师\n请查收');
      expect(split.text, '好的。');
      expect(split.quoted, contains('请查收'));
      expect(splitQuoted('你好\n> 周四可以吗\n可以').quoted, isEmpty);
      expect(splitQuoted('> 全是引用').quoted, isEmpty);
    });

    test('按原样显示前去掉脚本、内嵌页面和记录打开次数的小图，样式留着', () {
      final out = cleanHtml('<head><style>p{color:red}</style><meta http-equiv="refresh" content="0;url=https://example.com"></head>'
          '<body><script>x()</script><iframe src="https://example.com"></iframe>'
          '<img src="https://example.com/t.gif" width="1" height="1"><img src="https://example.com/a.png"><p>正文</p></body>');
      expect(out, contains('正文'));
      expect(out, contains('p{color:red}'));
      expect(out, contains('a.png'));
      for (final gone in ['x()', '<iframe', 't.gif', 'refresh']) {
        expect(out, isNot(contains(gone)));
      }
    });
  });

  group('用户写的草稿', () {
    const drafts = MailFolder(path: 'Drafts', name: '草稿箱', role: MailRole.drafts);
    late FakeMailClient client;
    late MemorySecrets secrets;

    ProviderContainer open() {
      final c = ProviderContainer(overrides: [
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        secretStoreProvider.overrideWithValue(secrets),
        assistantClockProvider.overrideWithValue(() => mailNow),
        mailClientProvider.overrideWithValue(client),
        mailAccountsProvider.overrideWith(_Accounts.new),
        mailDeskProvider.overrideWith((ref) => deskOf(client, const [rucMail])),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    setUp(() {
      client = FakeMailClient()..folderList = [MailFolder.inbox, drafts];
      secrets = MemorySecrets();
    });

    test('写了就存进草稿箱，重开 App 从草稿箱打开还是那一份；删掉两处都没有', () async {
      final first = open().read(replyDraftsProvider);
      final draft = await first.compose(to: const [teacher]);
      draft.settle();
      await pumpEventQueue();
      expect(client.drafts, isEmpty, reason: '什么也没写');
      draft
        ..setSubject('请假')
        ..edit('周四请假一次。')
        ..settle();
      await pumpEventQueue();
      expect(client.drafts.keys.single, draft.messageId);

      final again = open().read(replyDraftsProvider);
      final reopened = await again.reopen(MailSummary(
        account: 'ruc',
        folder: 'Drafts',
        uid: 1,
        subject: '请假',
        from: _me,
        date: mailNow,
        messageId: draft.messageId,
      ));
      expect(reopened.body, '周四请假一次。');
      expect(reopened.to, const [teacher]);
      await again.discard(reopened);
      expect(client.drafts, isEmpty);
      expect(await secrets.read(MailKeys.drafts), '{}');
    });

    test('应用版本读出来以后，草稿手里的邮箱仍然有效', () async {
      final version = Completer<PackageInfo>();
      final c = ProviderContainer(overrides: [
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        secretStoreProvider.overrideWithValue(secrets),
        assistantClockProvider.overrideWithValue(() => mailNow),
        mailAccountsProvider.overrideWith(_Accounts.new),
        appVersionProvider.overrideWith((ref) => version.future),
      ]);
      addTearDown(c.dispose);
      await c.read(mailAccountsProvider.future);
      final drafts = c.read(replyDraftsProvider);
      c.listen(appVersionProvider, (_, _) {});
      version.complete(PackageInfo(appName: 'RUCGo', packageName: 'x', version: '1.0.0', buildNumber: '1'));
      await pumpEventQueue();
      c.read(mailDeskProvider);
      final reply = await drafts.of(sampleMails.first);
      expect(reply.to, const [teacher]);
    });

    test('转发：主题加上「转发」，收件人空着', () async {
      final draft = await open().read(replyDraftsProvider).forward(sampleMails[1], const []);
      expect(draft.subject, '转发：开题初稿提交提醒');
      expect(draft.to, isEmpty);
    });

    test('退出登录：邮箱、草稿、存下的邮件和设置都删掉', () async {
      final prefs = MemoryPrefs();
      final store = MemoryMailStore();
      await secrets.write(MailKeys.accounts, '[]');
      await secrets.write(MailKeys.drafts, '{}');
      await store.write('ruc/INBOX', const []);
      await prefs.setString(MailboxKeys.prefs, const MailPrefs(todo: true).encode());
      await forgetMail(secrets, store, prefs);
      expect(await secrets.read(MailKeys.accounts), isNull);
      expect(await secrets.read(MailKeys.drafts), isNull);
      expect(store.all, isEmpty);
      expect(prefs.getString(MailboxKeys.prefs), isNull);
    });
  });

  test('看邮件不清掉别的网页的登录，也不用混合合成', () {
    for (final zoom in [true, false]) {
      final s = mailWebSettings(zoom: zoom);
      expect(s.incognito, isNot(true), reason: '安卓上 incognito 会清掉整个应用的网页 Cookie');
      expect(s.useHybridComposition, isFalse);
      expect(s.javaScriptEnabled, isFalse);
    }
  });

  group('新邮件通知', () {
    late MemoryPrefs prefs;
    late FakeNotifications port;
    final mails = <MailMessage>[];
    late FakeMailClient client;
    Future<void> watch() =>
        watchMail(client: client, accounts: const [rucMail], preferences: prefs, port: port, l10n: L10nZh());
    MailMessage message(MailSummary m) => MailMessage(summary: m, text: '正文');

    setUp(() {
      prefs = MemoryPrefs();
      port = FakeNotifications();
      mails
        ..clear()
        ..add(message(_mail(1, seen: false)));
      client = FakeMailClient(mails);
    });

    test('第一次只记位置；之后只通知新的、没读过的、不是订阅的，每封一次', () async {
      await watch();
      expect(port.mails, isEmpty);
      mails.addAll([
        message(_mail(2, seen: false, subject: '组会改期')),
        message(_mail(3)),
        message(_mail(4, seen: false, bulk: true)),
      ]);
      await watch();
      expect(port.mails.single.title, '李老师');
      expect(port.mails.single.body, contains('组会改期'));
      await watch();
      expect(port.mails, hasLength(1));
    });

    test('一次来了很多封，合成一条', () async {
      await watch();
      mails.addAll([for (var i = 2; i < 7; i++) message(_mail(i, seen: false))]);
      await watch();
      expect(port.mails, hasLength(1));
      expect(port.mails.single.title, contains('5'));
    });

    test('连不上时位置不动，下次补上；关掉就不看', () async {
      await watch();
      mails.add(message(_mail(2, seen: false)));
      client.failure = const MailAuthFailure();
      await watch();
      expect(port.mails, isEmpty);
      client.failure = null;
      await watch();
      expect(port.mails, hasLength(1));

      await prefs.setString(MailboxKeys.prefs, const MailPrefs(notify: {'ruc': false}).encode());
      final calls = client.calls;
      await watch();
      expect(client.calls, calls);
      expect(jsonDecode(prefs.getString(MailboxKeys.notified)!), isEmpty);
    });
  });
}
