import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/mail_draft.dart';
import 'package:rucgo/agent/mail_writer.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/workspace.dart';
import 'package:rucgo/agent/tools/mail.dart';
import 'package:rucgo/agent/tools/web_fetch.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/mail/mail_desk.dart';
import 'package:rucgo/ui/mail/mail_web.dart' show citedParagraphs;

import '../agent/fake_data.dart';
import '../agent/scripted_model.dart';
import 'fake_mail.dart';

void main() {
  group('查看范围', () {
    test('范围以外、不查看的发件人搜不到，拿着旧编号也读不了；用户自己能打开', () async {
      final client = FakeMailClient();
      var accounts = [rucMail];
      final desk = MailDesk(client: client, accounts: () => accounts, now: () => mailNow);
      var found = await desk.search();
      expect([for (final m in found.mails) m.uid], [3, 2, 4, 1], reason: '3 个月以前的那封不在内，新的在前');

      accounts = [
        rucMail.copyWith(blocked: const [MailPerson('HR@example.com')]),
      ];
      found = await desk.search();
      expect([for (final m in found.mails) m.uid], [3, 2, 1]);
      final interview = sampleMails.firstWhere((m) => m.summary.uid == 4).summary;
      await expectLater(desk.read(interview), throwsA(isA<MailRefused>()));
      expect((await desk.open(interview)).text, contains('线上面试'));

      accounts = [rucMail.copyWith(range: MailRange.month, folders: const [MailFolder(path: '&g6xg-', name: '课程')])];
      expect((await desk.search()).mails, isEmpty);
      await expectLater(desk.read(sampleMails.first.summary), throwsA(isA<MailRefused>()));
    });

    test('不让 Remi 查看的邮箱：搜不到，也读不了；用户自己能打开', () async {
      final desk = deskOf(FakeMailClient(), [rucMail.copyWith(remi: false)]);
      expect((await desk.search()).mails, isEmpty);
      final mail = (await deskOf(FakeMailClient(), const [rucMail]).search()).mails.first;
      await expectLater(desk.read(mail), throwsA(isA<MailRefused>()));
      expect((await desk.open(mail)).text, isNotEmpty);
    });

    test('关键词按标题与发件人，找得少再在正文里找；只看未读', () async {
      final desk = deskOf(FakeMailClient(), [rucMail]);
      expect([for (final m in (await desk.search(query: '李老师 开题')).mails) m.uid], [2, 1]);
      expect([for (final m in (await desk.search(query: '明德主楼')).mails) m.uid], [3]);
      expect([for (final m in (await desk.search(unreadOnly: true)).mails) m.uid], [3]);
    });

    test('授权码失效：记下来，之后不再去连', () async {
      final client = FakeMailClient()..failure = const MailAuthFailure();
      final expired = <String>[];
      final accounts = [rucMail];
      final desk = MailDesk(
        client: client,
        accounts: () => accounts,
        now: () => mailNow,
        onExpired: (a) {
          expired.add(a.id);
          accounts[0] = a.copyWith(expired: true);
        },
      );
      expect((await desk.search()).failed.values.single, isA<MailAuthFailure>());
      expect(expired, ['ruc']);
      final calls = client.calls;
      expect((await desk.search()).failed.values.single, isA<MailAuthFailure>());
      expect(client.calls, calls);
    });
  });

  group('工具', () {
    late FakeMailClient client;
    late ToolContext context;
    setUp(() {
      client = FakeMailClient();
      final desk = deskOf(client, [rucMail]);
      context = ToolContext(data: FakeData(), refs: RefTable(), now: mailNow, mail: desk, drafts: MailDrafts(desk));
    });
    Future<Map<String, Object?>> run(AgentTool tool, Map<String, Object?> args) async =>
        (await tool.run(ToolArgs(args), context)).data! as Map<String, Object?>;

    test('收到的附件带编号，按编号下载到 /files；之后不让 Remi 看这封时下载不了', () async {
      final tmp = Directory.systemTemp.createTempSync('received');
      addTearDown(() => tmp.deleteSync(recursive: true));
      var accounts = [rucMail];
      context = ToolContext(
        data: FakeData(),
        refs: RefTable(),
        now: mailNow,
        mail: MailDesk(client: client, accounts: () => accounts, now: () => mailNow),
        workspace: ChatWorkspace(shell: () async => '', filesDir: tmp.path),
      );
      final mail = sampleMails.firstWhere((m) => m.attachments.isNotEmpty).summary;
      final id = context.refs.put('l', mail.key, mail);
      final read = await run(const MailReadTool(), {'ids': [id]});
      final file = (((read['mails']! as List).single as Map)['attachments'] as List).single as Map;
      expect(file, {'id': 'f_1', 'name': '开题报告模板.docx'});

      final fetch = WebFetchTool(directory: testDirectory);
      accounts = [rucMail.copyWith(remi: false)];
      await expectLater(run(fetch, {'target': 'f_1'}), throwsA(isA<ToolUnavailable>()));
      expect(tmp.listSync(), isEmpty);
      accounts = [rucMail];
      expect((await run(fetch, {'target': 'f_1'}))['path'], '/files/开题报告模板.docx');
      expect(File('${tmp.path}/开题报告模板.docx').lengthSync(), 4);
    });

    test('附件填用户发来的文件；改正文时留着，再给就换掉，用户自己加的不动', () async {
      final tmp = Directory.systemTemp.createTempSync('sent');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('${tmp.path}/报告.docx').writeAsStringSync('报告');
      File('${tmp.path}/报告-2.docx').writeAsStringSync('改过的报告');
      final desk = deskOf(client, [rucMail]);
      context = ToolContext(
        data: FakeData(),
        refs: RefTable(),
        now: mailNow,
        mail: desk,
        drafts: MailDrafts(desk),
        workspace: ChatWorkspace(shell: () async => '', filesDir: tmp.path),
      );
      final tool = mailTools.singleWhere((t) => t.name == 'mail_draft');
      final made = await run(tool, {
        'to': ['li@example.edu.cn'],
        'subject': '实验报告',
        'body': '报告见附件。',
        'attachments': ['/files/报告.docx'],
      });
      expect(made['attachments'], ['报告.docx']);
      expect(made['attachment'], isNull);
      final id = made['draft'];
      context.refs.peek<MailDraft>('$id')!.files.add(const OutgoingFile(path: '/x/表.xlsx', name: '表.xlsx', size: 1));
      expect((await run(tool, {'draft': id, 'body': '李老师，报告见附件。'}))['attachments'], ['报告.docx', '表.xlsx']);
      expect((await run(tool, {'draft': id, 'attachments': ['/files/报告-2.docx']}))['attachments'], ['表.xlsx', '报告-2.docx']);
      await expectLater(run(tool, {'draft': id, 'attachments': ['/files/../a']}), throwsA(isA<ToolArgumentError>()));
    });

    test('没有能发送的工具', () {
      expect([for (final t in mailTools) t.name], ['mail_search', 'mail_read', 'mail_draft']);
    });

    test('搜索、读、回复起草、继续改同一份；用户改过以后先给现在的内容', () async {
      final found = await run(const MailSearchTool(), {'query': '组会'});
      final id = ((found['mails']! as List).single as Map)['id'] as String;
      expect(id, startsWith('n_'));
      final read = await run(const MailReadTool(), {'ids': [id]});
      expect(((read['mails']! as List).single as Map)['text'], contains('明德主楼 0512'));

      final out = await const MailDraftTool().run(ToolArgs({'mail': id, 'body': '李老师：\n\n您好。\n周四的组会我能参加。\n张宇'}), context);
      final card = out.cards.single as MailDraftCard;
      final draft = card.draft;
      expect(draft.to.single, teacher);
      expect(draft.subject, '回复：本周组会改期');
      expect(draft.body, '李老师：\n您好。\n周四的组会我能参加。\n张宇', reason: '段间空行去掉');
      expect(client.sent, isEmpty);

      final ref = (out.data! as Map)['draft'] as String;
      await run(const MailDraftTool(), {'draft': ref, 'body': '李老师：\n周四的组会我能参加。\n张宇'});
      expect(draft.version, 2);
      expect(card.version, 1);

      draft.edit('李老师：\n周四的组会我能到。\n张宇');
      final refused = await run(const MailDraftTool(), {'draft': ref, 'body': '覆盖'});
      expect(refused['body'], '李老师：\n周四的组会我能到。\n张宇');
      expect(draft.body, contains('我能到'));
      await run(const MailDraftTool(), {'draft': ref, 'body': '李老师：\n我能到。\n张宇'});
      expect(draft.body, '李老师：\n我能到。\n张宇');
    });

    test('新邮件要有像样的地址', () async {
      await expectLater(
        const MailDraftTool().run(ToolArgs({'to': ['李老师'], 'subject': 'x', 'body': 'y'}), context),
        throwsA(isA<ToolArgumentError>()),
      );
      final out = await const MailDraftTool()
          .run(ToolArgs({'to': ['李老师 <liteacher@ruc.edu.cn>'], 'subject': '请假', 'body': '李老师：\n想请半天假。'}), context);
      expect((out.cards.single as MailDraftCard).draft.to.single.name, '李老师');
    });
  });

  group('草稿', () {
    MailDraft make(FakeMailClient client) =>
        MailDrafts(deskOf(client, [rucMail])).create(account: 'ruc', original: sampleMails.first, body: '李老师：\n我能参加。');

    test('按发送后等 5 秒才发出；期间撤销就不发；发出后不能再改', () {
      fakeAsync((async) {
        final client = FakeMailClient();
        final draft = make(client);
        draft.send();
        async.elapse(const Duration(seconds: 4));
        expect((draft.state, draft.remaining), (MailDraftState.waiting, 1));
        draft.cancelSend();
        async.elapse(const Duration(minutes: 1));
        expect(client.sent, isEmpty);
        expect(draft.state, MailDraftState.editing);

        draft.send();
        async.elapse(const Duration(seconds: 5));
        expect(draft.state, MailDraftState.sent);
        final mail = client.sent.single;
        expect(mail.from.toString(), '张宇 <zhangyu@ruc.edu.cn>');
        expect(mail.inReplyTo, '<m3@example.edu.cn>');
        draft.edit('x');
        expect(draft.body, contains('我能参加'));
        draft.send();
        async.elapse(const Duration(seconds: 9));
        expect(client.sent, hasLength(1));
      });
    });

    test('没发成：回到起草，留着原因', () {
      fakeAsync((async) {
        final client = FakeMailClient()..failure = const MailRefused('太大');
        final draft = make(client)..send();
        async.elapse(const Duration(seconds: 6));
        expect(draft.state, MailDraftState.editing);
        expect(draft.failure, isA<MailRefused>());
      });
    });

    test('没有收件人或正文为空时按不下去；提到附件没加能看出来', () {
      final draft = make(FakeMailClient())..edit('  ');
      draft.send();
      expect(draft.state, MailDraftState.editing);
      draft.edit('初稿见附件。');
      expect(draft.missesFile, isTrue);
      draft.attach(const OutgoingFile(path: '/x', name: 'x.pdf', size: 1));
      expect(draft.missesFile, isFalse);
    });

    test('标出改动的句子；撤销回到之前；用户一改标记就清掉', () {
      final draft = make(FakeMailClient())..edit('李老师：\n您好。周四我能参加。\n张宇');
      const next = '李老师：\n您好。周四的组会能否改到 16:00？\n张宇';
      draft.revise(next);
      expect([for (final m in draft.marks) next.substring(m.start, m.end)], ['周四的组会能否改到 16:00？']);
      draft.undoRevision();
      expect(draft.body, contains('我能参加'));
      expect(draft.canUndo, isFalse);
      draft.revise(next);
      draft.edit('$next。');
      expect(draft.marks, isEmpty);
      expect(draft.canUndo, isFalse);
    });

    test('存进对话再还原：内容、往来与是否发出都在', () {
      final desk = deskOf(FakeMailClient(), [rucMail]);
      final draft = MailDrafts(desk).create(account: 'ruc', original: sampleMails.first, body: '好的。')..version = 2;
      final back = MailDrafts(desk).restore(MailDraftData.fromJson(MailDraftData.of(draft).toJson()));
      expect((back.id, back.version, back.body, back.subject), (draft.id, 2, '好的。', '回复：本周组会改期'));
      expect(back.original!.summary.messageId, '<m3@example.edu.cn>');
    });
  });

  group('写信页里让 Remi 改', () {
    Future<({String body, List<MailMark>? changed})> revise(String reply, {MailMark? selection}) => reviseMail(
          ScriptedModel([
            [TextDelta(reply), done],
          ]),
          body: '李老师：\n能否改到 16:00？\n张宇',
          instruction: '改改',
          now: mailNow,
          cancelled: Future.any([]),
          selection: selection,
        );

    test('选中一段只换那一段；删掉时不留空行；套着代码块的去掉', () async {
      final sentence = (start: 5, end: 16);
      expect('李老师：\n能否改到 16:00？\n张宇'.substring(5, 16), '能否改到 16:00？');
      final softer = await revise('不知是否方便改到 16:00？', selection: sentence);
      expect(softer.body, '李老师：\n不知是否方便改到 16:00？\n张宇');
      expect(softer.body.substring(softer.changed!.single.start, softer.changed!.single.end), '不知是否方便改到 16:00？');
      expect((await revise('[删除]', selection: sentence)).body, '李老师：\n张宇');
      expect((await revise('```\n李老师：\n\n好的。\n```')).body, '李老师：\n好的。');
    });
  });

  test('引用的句子对到邮件里的那一段', () {
    final paragraphs = sampleMails[2].text.split('\n');
    expect(citedParagraphs(paragraphs, ['正文不少于 3000 字，参考文献不少于 15 篇。']), {1});
    expect(citedParagraphs(paragraphs, ['要用学院的统一模板。']), {2});
    expect(citedParagraphs(paragraphs, ['明天有雨。']), isEmpty);
  });
}
