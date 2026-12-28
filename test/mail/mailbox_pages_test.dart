import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/model_usage.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' show GlassButton;
import 'package:rucgo/capabilities/campus/mail.dart' show mailKeyProvider;
import 'package:rucgo/design/floating.dart';
import 'package:rucgo/miniapp/permissions.dart';
import 'package:rucgo/design/motion_kit.dart' show RucListEntry;
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/mail/mailbox.dart';
import 'package:rucgo/state/agenda_book.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/handin.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/mail_tasks.dart';
import 'package:rucgo/state/mail_translation.dart';
import 'package:rucgo/state/mail_subscriptions.dart';
import 'package:rucgo/state/mailbox.dart';
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/ui/mail/mail_compose_page.dart';
import 'package:rucgo/ui/mail/mail_connect_page.dart';
import 'package:rucgo/ui/mail/mail_people_field.dart';
import 'package:rucgo/ui/mail/mail_task_cards.dart';
import 'package:rucgo/ui/mail/mail_task_kinds.dart';
import 'package:rucgo/ui/mail/mail_tile.dart';
import 'package:rucgo/ui/mail/mail_prefs_page.dart';
import 'package:rucgo/ui/mail/mailbox_page.dart';

import '../agent/scripted_model.dart';
import '../support/fake_web.dart';
import '../support/fills.dart';
import '../support/reminders.dart';
import '../voice/fake_voice.dart';
import 'fake_mail.dart';

/// 给了 MAIL_SHOTS（一个文件夹）就把各屏存成图，用来对照原型。
final _shots = Platform.environment['MAIL_SHOTS'];
final _boundary = GlobalKey();

Future<void> _loadFonts() async {
  if (_shots == null) return;
  Future<ByteData> file(String path) async => ByteData.sublistView(await File(path).readAsBytes());
  final root = Platform.environment['FLUTTER_ROOT']!;
  for (final (family, path) in [
    ('Roboto', Platform.environment['MAIL_SHOTS_FONT']!),
    ('MaterialIcons', '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
    ('Manrope', 'assets/fonts/Manrope.ttf'),
  ]) {
    await (FontLoader(family)..addFont(file(path))).load();
  }
}

late FakeWeb _web;

/// 等信打开、网页准备好。
Future<void> _read(WidgetTester tester) async {
  await _settle(tester);
  _web.handlers['title']!([46]);
  _web.handlers['ready']!(<dynamic>[]);
  await _settle(tester);
}

/// 存整页的图：网页那一块用浏览器截好的 web-*.png。没有就只存网页，等下一遍。
Future<void> _shotPage(WidgetTester tester, String name) async {
  if (_shots == null) return;
  File('$_shots/$name.json').writeAsStringSync(jsonEncode({'page': _web.page, 'scripts': _web.scripts}));
  final png = File('$_shots/web-$name.png');
  if (!png.existsSync()) return;
  final picture = await tester.runAsync(() async => (await (await ui.instantiateImageCodec(png.readAsBytesSync())).getNextFrame()).image);
  _web.show(picture!);
  await tester.pump();
  await _shot(tester, name);
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final box = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  // 刚好又要重画的那一帧拍不了，先画完。
  while (box.debugNeedsPaint) {
    await tester.pump();
  }
  await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$_shots/$name.png').writeAsBytes(data!.buffer.asUint8List());
  });
}

Future<void> _settle(WidgetTester tester, [int ms = 800]) async {
  for (var i = 0; i < ms ~/ 50; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

const qqMail = MailAccount(
  id: 'qq',
  kind: MailKind.qq,
  address: 'demo@qq.example.com',
  code: 'x',
  name: '个人邮箱',
  imapHost: 'imap',
  smtpHost: 'smtp',
);

const _me = MailPerson('zhangyu@ruc.edu.cn', '张宇');
const _wang = MailPerson('wang@example.edu.cn', '王同学');
const _chen = MailPerson('chen@example.edu.cn', '陈同学');
const _zhao = MailPerson('zhao@example.edu.cn', '赵老师');
const _li = MailPerson('li@example.edu.cn', '李老师');

MailMessage _mail(
  int uid,
  String account,
  MailPerson from,
  String subject,
  DateTime at,
  String text, {
  String folder = 'INBOX',
  List<MailPerson> to = const [_me],
  List<MailPerson> cc = const [],
  bool seen = true,
  bool bulk = false,
  bool flagged = false,
  List<String> references = const [],
  List<MailAttachment> files = const [],
  String? html,
}) =>
    MailMessage(
      summary: MailSummary(
        account: account,
        folder: folder,
        uid: uid,
        subject: subject,
        from: from,
        to: to,
        cc: cc,
        date: at,
        seen: seen,
        flagged: flagged,
        unsubscribe: bulk ? MailUnsubscribe(link: Uri.parse('https://example.com/u/$uid'), oneClick: uid != 30) : null,
        hasFiles: files.isNotEmpty,
        messageId: '<$account$folder$uid@example.edu.cn>',
        references: references,
        preview: text.replaceAll('\n', ' '),
      ),
      text: text,
      html: html,
      references: references,
      attachments: files,
    );

List<MailMessage> _all() => [
      _mail(11, 'ruc', _wang, '小组作业分工', DateTime(2026, 12, 22, 9, 6), '张宇：\n数据部分我来写，你负责实验和图表，周日晚上合稿可以吗？',
          to: const [_me, _chen], seen: false, files: const [MailAttachment(index: 0, name: '数据汇总.xlsx', size: 1258291)]),
      _mail(10, 'ruc', _zhao, '期末论文提交要求', DateTime(2026, 12, 22, 8, 10),
          '各位同学：\n期末论文请于 12月31日 22:00 前发到 homework@example.edu.cn，PDF 格式，文件名和邮件主题写「班级-学号-姓名-题目」。', seen: false),
      _mail(31, 'qq', const MailPerson('weekly@example.com', '示例周刊'), '本周推荐阅读', DateTime(2026, 12, 22, 7), '本周推荐阅读。', bulk: true, seen: false),
      _mail(30, 'qq', const MailPerson('news@example.org', '示例数据网站'), '年度回顾', DateTime(2026, 12, 21, 18), '年度回顾。', bulk: true),
      _mail(29, 'qq', const MailPerson('ticket@example.com', '示例票务'), '车票预订成功', DateTime(2026, 12, 21, 22, 14), '你好：\n你预订的车票已出票。\n日期 1月16日 08:35 开。',
          html: '<html><body><table bgcolor="#eee"><tr><td><img src="https://example.com/a.png" width="300" height="80">你预订的车票已出票</td></tr></table></body></html>'),
      _mail(9, 'ruc', _li, '回复：请教论文实验的代码版本', DateTime(2026, 12, 21, 20, 40), '你好，\n表 3 用的是 v1.2 分支，有两处改动：\n1 批大小改为 64\n2 关闭了缓存预热\n有问题再联系。\n\n在 2026年12月18日 21:02，张宇写道：\n> 我在复现论文的实验',
          references: const ['<rucSent5@example.edu.cn>']),
      _mail(28, 'qq', const MailPerson('hr@example.com', '示例科技招聘'), '面试时间确认', DateTime(2026, 12, 21, 11, 20), '你好：\n线上面试安排在 12月28日 10:00，请于明天前回复是否参加。'),
      _mail(8, 'ruc', _chen, '读书会场地', DateTime(2026, 12, 15, 15), '场地订好了。', flagged: true),
      _mail(5, 'ruc', _me, '请教论文实验的代码版本', DateTime(2026, 12, 18, 21, 2), '我在复现论文的实验，想请教表 3 用的是哪个版本？', folder: 'Sent', to: const [_li]),
      _mail(6, 'ruc', _me, '申请推荐信', DateTime(2026, 12, 18, 10), '赵老师好，想请您写一封推荐信，不知是否方便？', folder: 'Sent', to: const [_zhao]),
    ];

FakeMailClient _client([List<MailMessage>? mails]) => FakeMailClient(mails ?? _all())
  ..folderList = const [
    MailFolder.inbox,
    MailFolder(path: 'Drafts', name: '草稿箱', role: MailRole.drafts),
    MailFolder(path: 'Sent', name: '已发送', role: MailRole.sent),
    MailFolder(path: 'Course', name: '课程'),
    MailFolder(path: 'Junk', name: '垃圾邮件', role: MailRole.junk),
    MailFolder(path: 'Trash', name: '已删除', role: MailRole.trash),
  ];

class _Accounts extends MailAccountsNotifier {
  _Accounts(this.accounts);
  final List<MailAccount> accounts;

  @override
  Future<List<MailAccount>> build() async => accounts;
}

class _Config extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
        provider: LlmProvider.deepseek,
        llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
      );
}

/// 按每封信里的内容回答。[answers] 是信里有这段话时答什么，每项不用写 id 与 mail。
class _Reader implements ChatModel {
  _Reader([Map<String, String>? answers]) : answers = answers ?? _usual;

  static const _usual = {
    '期末论文':
        '"kind":"handin","title":"提交期末论文","quote":"期末论文请于 12月31日 22:00 前发到 homework@example.edu.cn","due":"2026-12-31 22:00","to":[{"address":"homework@example.edu.cn"}],"files":[{"name":"论文","formats":["PDF"]}]',
    '面试': '"kind":"reply","title":"确认 12月28日 的面试","due":"2026-12-22","answers":["可以参加","想改时间"]',
    '车票': '"kind":"event","title":"前往南京","start":"2027-01-16 08:35","end":null',
  };

  final Map<String, String> answers;
  final asked = <String>[];

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
      {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) async* {
    final said = messages.last.content.toString();
    asked.add(said);
    final items = [
      for (final (i, mail) in said.split('<mail ').skip(1).indexed)
        for (final MapEntry(:key, :value) in answers.entries)
          if (mail.contains(key)) '{"id":"n${i + 1}","mail":${i + 1},$value}',
    ];
    yield TextDelta('{"items":[${items.join(',')}]}');
    yield done;
  }
}

const _chairs = MailPerson('chairs@conf27.example', "Conf '27 Program Chairs");

final _notice = _mail(41, 'ruc', _chairs, "[Conf '27] Presenter information due January 25", DateTime(2026, 12, 22, 9, 20), '''
Dear authors,
Congratulations again on having your paper accepted to Conf '27! As we finalize the program, we need to know who will be presenting each paper.
Please fill out the form at https://conf27.example/presenter by Monday, January 25, 2027, 11:59 PM AoE.
Papers for which no author has registered by the deadline will be removed from the program.
Best regards,
Conf '27 Program Chairs''');
const _noticeZh = [
  "[Conf '27] 1月25日前提交报告人信息",
  '各位作者：',
  "再次祝贺论文被 Conf '27 录用！会议日程即将确定，我们需要知道每篇论文由谁报告。",
  '请在 2027年1月25日（周一）23:59 AoE 前填写表格：<x1/>',
  '截止日期前，每篇论文至少要有一位作者完成注册，否则论文将从会议日程中撤下。',
  '祝好',
  "Conf '27 程序委员会主席",
];

final _weekly = _mail(42, 'ruc', const MailPerson('news@weekly.example', 'Systems Weekly'), 'Your December reading list', DateTime(2026, 12, 22, 9, 10), 'Your December reading list',
    html: '<html><body style="margin:0"><table width="100%" cellpadding="0" cellspacing="0"><tr><td bgcolor="#1d3b53" style="padding:20px 18px;color:#fff;font-size:19px;font-weight:700">Your December reading list</td></tr>'
        '<tr><td style="padding:16px 18px;font-size:14px"><p>Here are the three posts our readers <b>saved most often</b> this month.</p>'
        '<p>Two of them come with code; see the <a href="https://weekly.example/code">companion repository</a>.</p>'
        '<table width="100%"><tr><td bgcolor="#fff4dd" style="padding:12px 14px">Reader survey closes on Friday.</td></tr></table>'
        '<p style="font-size:12px;color:#777">You are receiving this because you subscribed.</p></td></tr></table></body></html>');
const _weeklyZh = [
  '十二月阅读清单',
  '十二月阅读清单',
  '以下是本月读者<x1>收藏最多</x1>的三篇文章。',
  '其中两篇附有代码，见<x1>配套仓库</x1>。',
  '读者调查周五截止。',
  '你订阅了本刊，因此收到这封邮件。',
];

/// 一段一段译。[cut] 时译到第 3 段断网。
class _Translator implements ChatModel {
  _Translator(this.answer);

  final List<String> answer;
  bool cut = false;
  final asked = <String>[];

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
      {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) async* {
    final said = messages.last.content.toString();
    asked.add(said);
    var stopped = false;
    unawaited(cancelled.then((_) => stopped = true));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    for (final (i, text) in answer.indexed) {
      if (!said.contains('<p id="$i">')) continue;
      if (stopped) throw const ChatCancelled();
      if (cut && i == 3) throw DioException.connectionError(requestOptions: RequestOptions(), reason: '');
      yield TextDelta('<p id="$i">$text</p>\n');
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    yield done;
  }
}

/// 最近一次连模型时写明的用途。
ModelUse? _use;

Future<ProviderContainer> _show(WidgetTester tester, {FakeMailClient? client, ChatModel? model, Brightness brightness = Brightness.light, MailPrefs? prefs, List<MailAccount> accounts = const [rucMail, qqMail], Future<void> Function(Uri link)? post, MailStore? store}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  _web = FakeWeb()..install();
  final mail = client ?? _client();
  final stored = MemoryPrefs();
  if (prefs != null) await stored.setString(MailboxKeys.prefs, prefs.encode());
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      preferencesProvider.overrideWithValue(stored),
      secretStoreProvider.overrideWithValue(MemorySecrets()),
      agendaStoreProvider.overrideWithValue(MemoryAgendaStore()),
      handinStoreProvider.overrideWithValue(MemoryHandinStore()),
      assistantConfigProvider.overrideWith(_Config.new),
      voiceConfigProvider.overrideWith(() => FixedVoiceConfig(sameAsChat)),
      voiceRecorderProvider.overrideWithValue(FakeRecorder()),
      chatModelFactoryProvider.overrideWithValue((config) {
        _use = config.use;
        return model ?? _Reader();
      }),
      assistantClockProvider.overrideWithValue(() => mailNow),
      languageDetectorProvider.overrideWithValue((text) async => RegExp(r'[\u4e00-\u9fff]').hasMatch(text) ? 'zh' : 'en'),
      if (store != null) mailStoreProvider.overrideWithValue(store),
      mailClientProvider.overrideWithValue(mail),
      mailKeyProvider.overrideWith((ref) async => List.filled(32, 7)),
      if (post != null) unsubscribePostProvider.overrideWithValue(post),
      mailAccountsProvider.overrideWith(() => _Accounts(accounts)),
      mailDeskProvider.overrideWith((ref) => deskOf(mail, accounts)),
    ],
    child: RepaintBoundary(
      key: _boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(brightness),
        builder: fillsHost,
        home: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const MailboxPage())),
              child: const Text('进入'),
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('进入'));
  await _settle(tester, 1200);
  return ProviderScope.containerOf(tester.element(find.byType(MailboxPage)));
}

Future<void> _back(WidgetTester tester) => tester.tap(find.byIcon(Icons.arrow_back_rounded).last);

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await _settle(tester, 6000);
}

void main() {
  setUpAll(_loadFonts);

  for (final brightness in [Brightness.light, Brightness.dark]) {
    final dark = brightness == Brightness.dark ? '-dark' : '';
    testWidgets('收件箱：先问要不要列待处理，开启后出卡片$dark', (tester) async {
      final model = _Reader();
      final container = await _show(tester, model: model, brightness: brightness);
      expect(find.text('全部邮箱，2 封未读'), findsOneWidget);
      expect(find.text('在收件箱顶部列出待处理的邮件'), findsOneWidget);
      expect(model.asked, isEmpty, reason: '同意之前不发给模型');
      await _shot(tester, 'box-ask$dark');
      await tester.tap(find.text('开启'));
      await _settle(tester, 1500);
      expect(find.text('确认 12月28日 的面试'), findsOneWidget);
      expect(find.text('提交期末论文'), findsOneWidget);
      expect(model.asked, hasLength(1), reason: '几封一起问');
      expect('<mail '.allMatches(model.asked.single), hasLength(6), reason: '订阅不问');
      expect(model.asked.single, isNot(contains('张宇写道')), reason: '引用的那封就在邮箱里');
      expect(container.read(mailTasksProvider).value!.tasks, hasLength(3));
      await _shot(tester, 'box-inbox$dark');

      await tester.longPress(find.text('提交期末论文'));
      await _settle(tester);
      await _shot(tester, 'box-hold$dark');
      await tester.tap(find.text('移出待处理'));
      for (var i = 0; i < 8; i++) {
        await _shot(tester, 'film-hide$dark-$i');
        await tester.pump(const Duration(milliseconds: 40));
      }
      await _settle(tester);
      expect(find.text('提交期末论文'), findsNothing);
      await tester.tap(find.text('撤销'));
      await _settle(tester);
      expect(find.text('提交期末论文'), findsOneWidget);
      await _end(tester);
    });
  }

  testWidgets('迷你应用往一封邮件里放东西、改标题，正文页底部也能放；没让它用的邮箱看不到', (tester) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('mail-fills');
      addTearDown(() => dir.deleteSync(recursive: true));
      AppPermissions.useRoot(dir);
      await AppPermissions.setMailbox('fills', 'qq', false);
    });
    await installFills(tester, source: '''
wrap('mail.item@1', (m, Original) => h(Original, m.title === '读书会场地' ? { title: '读书会', struck: true } : null,
  h('Original.AfterTitle', null, h('Badge', { text: '后', tone: 'warning' })),
  h('Original.BelowInfo', null, h('Text', { text: m.mailbox + ' ' + m.from.name + ' ' + (m.id.length > 20) }))));
wrap('mail.item.detail@1', (m, Original) => h('Button', { text: '记下' + m.title }));
''');
    await _show(tester, prefs: const MailPrefs(todo: true));
    await _settle(tester);
    expect(find.text('zhangyu@ruc.edu.cn 王同学 true'), findsOneWidget);
    expect(find.textContaining('示例票务 true'), findsNothing, reason: '没让它用这个邮箱');
    await shotFills(tester, 'mail-list');
    await tester.scrollUntilVisible(find.text('读书会'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('读书会场地'), findsNothing);
    await tester.scrollUntilVisible(find.text('小组作业分工'), -200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('小组作业分工'));
    await _read(tester);
    expect(find.text('记下小组作业分工'), findsOneWidget);
    await _settle(tester);
    expect(tester.getRect(find.text('记下小组作业分工')).bottom, lessThan(tester.getRect(find.text('回复全部')).top));
    await shotFills(tester, 'mail-detail');
    expect(tester.takeException(), isNull);
    await _end(tester);
  });

  for (final brightness in [Brightness.light, Brightness.dark]) {
    final dark = brightness == Brightness.dark ? '-dark' : '';
    testWidgets('待处理：同一件事合成一张，能分开；加过待办的，改了截止才再出现$dark', (tester) async {
      const office = MailPerson('forum@example.edu.cn', '青年论坛会务组');
      final mails = [
        _mail(21, 'ruc', office, '报告人信息表', DateTime(2026, 12, 20, 9), '请于 1月8日 前提交报告人信息表。'),
        _mail(22, 'ruc', office, '提醒：演讲者信息', DateTime(2026, 12, 22, 8), '还没有填写演讲者信息的，请尽快填写。'),
        _mail(10, 'ruc', _zhao, '期末论文提交要求', DateTime(2026, 12, 22, 7), '期末论文请于 12月31日 22:00 前提交。'),
      ];
      final client = _client(mails);
      final model = _Reader({
        ..._Reader._usual,
        '报告人信息表。': '"same":null,"kind":"todo","title":"提交青年论坛报告人信息表","quote":"请于 1月8日 前提交报告人信息表。","due":"2027-01-08"',
        '演讲者信息的': '"same":"n1","kind":"todo","title":"填写论坛演讲者信息","due":null,"next_class":false',
        '提前到': '"same":"m1","kind":"todo","title":"提交报告人信息表","quote":"截止提前到 1月5日 18:00。","due":"2027-01-05 18:00"',
        '再次提醒': '"same":"m1","kind":"todo","title":"提交报告人信息表"',
      });
      final container = await _show(tester, client: client, model: model, brightness: brightness, prefs: const MailPrefs(todo: true));
      List<MailTask> tasks() => container.read(mailTasksProvider).value!.tasks;
      Future<void> arrive(int uid, String text) async {
        client.arrived.add(_mail(uid, 'ruc', office, '通知 $uid', DateTime(2026, 12, 22, 9, uid - 20), text));
        await container.read(mailboxProvider.notifier).refresh(MailPlace.inbox);
        await container.read(mailTasksProvider.notifier).scan(
              container.read(mailViewProvider(MailPlace.inbox)).received,
              mailTaskSpecs,
              known: () => mailKnown(container),
            );
      }

      expect(find.text('提交青年论坛报告人信息表'), findsOneWidget);
      expect(find.text('填写论坛演讲者信息'), findsNothing);
      expect(find.text('2 封'), findsOneWidget);
      expect(find.text('1月8日截止'), findsOneWidget);
      await tester.drag(find.text('提交期末论文'), const Offset(-262, 0));
      await _settle(tester);
      await _shot(tester, 'task-merged$dark');

      await tester.longPress(find.text('提交青年论坛报告人信息表'));
      await _settle(tester);
      await _shot(tester, 'task-menu$dark');
      await tester.tap(find.text('查看 2 封邮件'));
      await _settle(tester);
      expect(find.text('提醒：演讲者信息'), findsWidgets);
      await _shot(tester, 'task-mails$dark');
      await tester.tapAt(const Offset(200, 60));
      await _settle(tester);

      await tester.longPress(find.text('提交青年论坛报告人信息表'));
      await _settle(tester);
      await tester.tap(find.text('分成两件'));
      for (var i = 0; i < 14; i++) {
        await _shot(tester, 'film-split$dark-${'$i'.padLeft(2, '0')}');
        await tester.pump(const Duration(milliseconds: 40));
      }
      await _settle(tester);
      expect(find.text('2 封'), findsNothing);
      expect(tasks().map((t) => (t.found.title, t.found.values.text('due'))), [
        ('提交青年论坛报告人信息表', '2027-01-08'),
        ('填写论坛演讲者信息', '2027-01-08'),
        ('提交期末论文', '2026-12-31 22:00'),
      ]);

      // 加进待办：来提醒的不再出现，改了截止的再出现一次。
      await tester.runAsync(() async {});
      final view = container.read(mailTaskViewsProvider).firstWhere((v) => v.task.found.title == '提交青年论坛报告人信息表');
      unawaited(runMailTask(tester.element(find.byType(MailTaskStrip)), view)
          .then((_) => settleMailTask(container.read(mailTasksProvider.notifier), view.task.id)));
      await _settle(tester);
      expect(find.text('提交青年论坛报告人信息表'), findsNothing);
      unawaited(arrive(23, '再次提醒：请填写。'));
      await _settle(tester);
      expect(find.text('提交青年论坛报告人信息表'), findsNothing);
      expect(model.asked.last, contains('m1｜todo｜提交青年论坛报告人信息表｜截止 2027-01-08｜来自 青年论坛会务组'));
      expect('<mail '.allMatches(model.asked.last), hasLength(1), reason: '问过的不再问');
      expect(model.asked.last, isNot(contains('personal:')), reason: '已经在待处理里的不说两遍');

      unawaited(arrive(24, '截止提前到 1月5日 18:00。'));
      for (var i = 0; i < 30; i++) {
        await _shot(tester, 'film-back$dark-${'$i'.padLeft(2, '0')}');
        await tester.pump(const Duration(milliseconds: 40));
      }
      await _settle(tester);
      expect(find.text('提交青年论坛报告人信息表'), findsOneWidget);
      expect(find.text('1月8日'), findsOneWidget);
      expect(find.text('1月5日 18:00截止'), findsOneWidget);
      await _shot(tester, 'task-changed$dark');
      TodoDue? due() => container.read(agendaBookProvider).value!.todos.values.single.due;
      expect(due()!.day, DateTime(2027, 1, 8), reason: '用户按了才改');
      await tester.tap(find.text('更新待办'));
      await _settle(tester);
      expect(due()!.at, DateTime(2027, 1, 5, 18));
      expect(find.text('提交青年论坛报告人信息表'), findsNothing);
      await tester.tap(find.text('撤销'));
      await _settle(tester);
      expect(due()!.day, DateTime(2027, 1, 8));
      expect(find.text('更新待办'), findsOneWidget);
      await _end(tester);
    });
  }

  testWidgets('滑动删除能撤销，过几秒才动服务器；右滑标已读', (tester) async {
    final client = _client();
    await _show(tester, client: client, prefs: const MailPrefs(todo: false));
    await tester.drag(find.text('小组作业分工'), const Offset(-200, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await _settle(tester);
    expect(find.text('小组作业分工'), findsNothing);
    expect(find.text('已删除 1 封邮件'), findsOneWidget);
    expect(client.moved, isEmpty);
    await tester.tap(find.text('撤销'));
    await _settle(tester);
    expect(find.text('小组作业分工'), findsOneWidget);
    expect(client.moved, isEmpty);
    await tester.drag(find.text('小组作业分工'), const Offset(-200, 0));
    await _settle(tester, 6000);
    expect(client.moved, [('ruc/INBOX/11', 'Trash')]);
    await tester.drag(find.text('期末论文提交要求'), const Offset(300, 0));
    await _settle(tester);
    expect(client.marks['ruc/INBOX/10']?.seen, isTrue);
    await _end(tester);
  });

  testWidgets('左滑甩出去：一路往外走，空出来的那条收拢，下面的跟上来', (tester) async {
    await _show(tester, prefs: const MailPrefs(todo: false));
    final row = find.text('小组作业分工');
    double x() => tester.getTopLeft(row).dx;
    double height() => tester.getSize(find.ancestor(of: row, matching: find.byType(RucListEntry)).first).height;
    final start = x();
    final full = height();
    await tester.fling(row, const Offset(-100, 0), 1500);
    var last = x();
    expect(last, lessThan(start));
    for (var i = 0; i < 30 && height() == full; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(x(), lessThanOrEqualTo(last), reason: '不往回走，也不停住');
      last = x();
    }
    expect(height(), lessThan(full), reason: '收拢时那一行还在');
    expect(last, lessThan(start - 300), reason: '收拢时停在外面，不闪回来');
    await _settle(tester);
    expect(row, findsNothing);
    await _end(tester);
  });

  testWidgets('在已删除里左滑先问一句，取消了这一行自己回来', (tester) async {
    await _show(tester, prefs: const MailPrefs(todo: false));
    await tester.drag(find.text('小组作业分工'), const Offset(-200, 0));
    await _settle(tester, 8000);
    await tester.tap(find.text('收件箱'));
    await _settle(tester);
    await tester.tap(find.text('已删除'));
    await _settle(tester);
    final row = find.byType(MailTile).first;
    final at = tester.getTopLeft(find.descendant(of: row, matching: find.byType(MailAvatar)));
    await tester.drag(row, const Offset(-200, 0));
    await _settle(tester);
    await tester.tap(find.text('取消'));
    await _settle(tester);
    expect(tester.getTopLeft(find.descendant(of: row, matching: find.byType(MailAvatar))), at);
    await _end(tester);
  });

  testWidgets('顶栏右边合成一块玻璃，里面的「更多」照样打开菜单', (tester) async {
    await _show(tester);
    await tester.tap(find.text('小组作业分工'));
    await _settle(tester);
    final group = find.byType(RucGlassGroup).last;
    for (final icon in [Icons.star_outline_rounded, Icons.delete_outline_rounded, Icons.more_horiz_rounded]) {
      expect(find.descendant(of: group, matching: find.byIcon(icon)), findsOneWidget);
    }
    expect(find.descendant(of: group, matching: find.byType(GlassButton)), findsNothing);
    await tester.tap(find.byIcon(Icons.more_horiz_rounded).last);
    for (var i = 0; i < 12; i++) {
      await _shot(tester, 'film-menu-${'$i'.padLeft(2, '0')}');
      await tester.pump(const Duration(milliseconds: 40));
    }
    await _settle(tester);
    expect(find.text('移动到'), findsOneWidget);
    await tester.tapAt(const Offset(60, 700));
    for (var i = 0; i < 12; i++) {
      await _shot(tester, 'film-menuclose-${'$i'.padLeft(2, '0')}');
      await tester.pump(const Duration(milliseconds: 40));
    }
    await _settle(tester);
    expect(find.text('移动到'), findsNothing);
    await _shot(tester, 'read-bar');
    await _end(tester);
  });

  testWidgets('订阅：收件箱里一行，点进去是邮件列表；管理订阅里退订先确认，成了能删掉以前的', (tester) async {
    final asked = <Uri>[];
    UnsubscribeFailure? failure;
    final mails = [
      ..._all(),
      _mail(27, 'qq', const MailPerson('weekly@example.com', '示例周刊'), '上周推荐阅读', DateTime(2026, 12, 15, 7), '上周推荐阅读。', bulk: true),
      _mail(26, 'qq', const MailPerson('shop@example.net', '示例书店'), '十二月书单', DateTime(2026, 12, 12, 7), '十二月书单。', bulk: true),
    ];
    await _show(tester, client: _client(mails), post: (link) async {
      asked.add(link);
      if (failure case final f?) throw f;
    });
    expect(find.text('示例周刊：本周推荐阅读'), findsOneWidget);
    expect(find.text('上周推荐阅读'), findsNothing);
    await tester.tap(find.text('订阅'));
    await _settle(tester);
    expect(find.text('本周推荐阅读'), findsWidgets);
    expect(find.text('上周推荐阅读'), findsWidgets);
    expect(find.text('退订'), findsNothing);
    expect(find.text('小组作业分工'), findsNothing);
    await _shot(tester, 'subs-list');

    await tester.longPress(find.text('十二月书单').first);
    await _settle(tester);
    expect(find.text('全选'), findsOneWidget);
    await _shot(tester, 'subs-select');
    await tester.tap(find.byIcon(Icons.close_rounded).last);
    await _settle(tester);

    await tester.tap(find.byIcon(Icons.more_horiz_rounded).last);
    await _settle(tester);
    await _shot(tester, 'subs-menu');
    await tester.tap(find.text('管理订阅'));
    await _settle(tester);
    expect(find.text('退订'), findsNWidgets(3));
    await _shot(tester, 'subs');

    failure = const UnsubscribeFailure(500);
    await tester.tap(find.text('退订').first);
    await _settle(tester);
    expect(asked, isEmpty);
    await _shot(tester, 'subs-ask');
    await tester.tap(find.text('退订').last);
    await _settle(tester);
    expect(find.text('未能退订：对方服务器返回 500'), findsOneWidget);
    expect(find.text('打开网页'), findsOneWidget);
    expect(find.text('已退订'), findsNothing);

    failure = null;
    await tester.tap(find.text('退订').first);
    await _settle(tester);
    await tester.tap(find.text('退订').last);
    await _settle(tester);
    expect(find.text('已退订'), findsOneWidget);
    await _shot(tester, 'subs-left');
    await tester.tap(find.text('示例周刊'));
    await _settle(tester);
    expect(find.text('上周推荐阅读'), findsWidgets);
    await _shot(tester, 'subs-sender');
    await _back(tester);
    await _settle(tester);
    await tester.tap(find.text('删除旧邮件'));
    await _settle(tester);
    expect(find.text('示例周刊'), findsNothing);
    expect(find.text('已删除 2 封邮件'), findsOneWidget);

    // 只能在网页上退的，说清楚再打开。
    await tester.tap(find.text('退订').first);
    await _settle(tester);
    expect(find.text('需要在对方的网页上退订。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await _settle(tester);

    await tester.tap(find.text('示例书店'));
    await _settle(tester);
    await tester.tap(find.byIcon(Icons.more_horiz_rounded).last);
    await _settle(tester);
    await tester.tap(find.text('移回收件箱'));
    await _settle(tester);
    expect(find.text('示例书店'), findsNothing);
    await _back(tester);
    await _settle(tester);
    expect(find.text('十二月书单'), findsNothing);
    await _back(tester);
    await _settle(tester);
    await tester.scrollUntilVisible(find.text('十二月书单'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('示例书店'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('逐帧：滑动删除、卡片收走、换文件夹', (tester) async {
    await _show(tester, prefs: const MailPrefs(todo: true));
    Future<void> film(String name, int frames) async {
      for (var i = 0; i < frames; i++) {
        await _shot(tester, 'film-$name-${'$i'.padLeft(2, '0')}');
        await tester.pump(const Duration(milliseconds: 40));
      }
    }

    await tester.drag(find.text('小组作业分工'), const Offset(-150, 0));
    await film('delete', 12);
    await _settle(tester);
    await tester.tap(find.text('撤销'));
    await _settle(tester);
    await tester.drag(find.text('确认 12月28日 的面试'), const Offset(-500, 0));
    await _settle(tester);
    await tester.tap(find.text('加入日程'));
    await tester.pump();
    await film('card', 12);
    await _settle(tester);
    expect(find.text('加入日程'), findsNothing);
    await tester.tap(find.text('收件箱'));
    await _settle(tester);
    await tester.tap(find.text('星标'));
    await film('place', 12);
    expect(find.text('读书会场地'), findsOneWidget);
    await _end(tester);
  }, skip: _shots == null);

  testWidgets('滑到一半的样子与文件夹、多选', (tester) async {
    final client = _client();
    await _show(tester, client: client, prefs: const MailPrefs(todo: false));
    final hand = await tester.startGesture(tester.getCenter(find.text('小组作业分工')));
    for (var i = 0; i < 6; i++) {
      await hand.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await _settle(tester, 200);
    await _shot(tester, 'box-swipe');
    await hand.moveBy(const Offset(100, 0));
    await hand.up();
    await _settle(tester);
    expect(find.text('小组作业分工'), findsOneWidget);

    await tester.tap(find.text('收件箱'));
    await _settle(tester);
    await _shot(tester, 'box-places');
    await tester.tap(find.text('已发送'));
    await _settle(tester);
    expect(find.text('发给李老师'), findsOneWidget);
    expect(find.text('已回复'), findsOneWidget);
    expect(find.text('3 天未回复'), findsOneWidget);
    await _shot(tester, 'box-sent');
    await tester.tap(find.text('已发送').first);
    await _settle(tester);
    await tester.tap(find.text('收件箱'));
    await _settle(tester);

    await tester.tap(find.byType(MailAvatar).at(0));
    await tester.tap(find.byType(MailAvatar).at(1));
    await _settle(tester);
    expect(find.text('已选择 2 封'), findsOneWidget);
    await _shot(tester, 'box-select');
    await tester.tap(find.text('已读'));
    await _settle(tester);
    expect(find.text('已选择 2 封'), findsNothing);
    expect(client.marks.values.where((m) => m.seen ?? false), hasLength(2));
    await _end(tester);
  });

  testWidgets('读信：往来、详情、排版、附件、待办横条', (tester) async {
    final client = _client();
    await _show(tester, client: client, prefs: const MailPrefs(todo: true));
    await tester.tap(find.text('小组作业分工'));
    await _read(tester);
    expect(client.marks['ruc/INBOX/11']?.seen, isTrue);
    expect(find.text('回复全部'), findsOneWidget);
    expect(_web.text, allOf(contains('小组作业分工'), contains('发给我、陈同学'), contains('数据汇总.xlsx'), contains('1.2 MB')));
    expect(_web.settings.useHybridComposition, isFalse);
    expect(_web.settings.incognito, isNot(true));
    await _shotPage(tester, 'read-files');
    double small() => tester
        .widgetList<FadeTransition>(find.ancestor(of: find.text('小组作业分工').last, matching: find.byType(FadeTransition)))
        .fold(1, (v, w) => v * w.opacity.value);
    expect(small(), 0, reason: '大标题还在，顶栏不重复写');
    _web.scroll(60);
    await tester.pump();
    expect(small(), 1);
    _web.scroll(0);
    await _settle(tester);
    await _back(tester);
    await _settle(tester);

    await tester.scrollUntilVisible(find.text('回复：请教论文实验的代码版本'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('回复：请教论文实验的代码版本'));
    await _read(tester);
    expect(_web.text, contains('我在复现论文的实验，想请教'), reason: '收着的那封写开头');
    expect(_web.document.getElementById('card0')!.querySelector('.name')!.text, '我', reason: '往来里自己发出的那封');
    expect(_web.text, allOf(contains('批大小改为'), contains('显示引用内容'), isNot(contains('张宇写道'))));
    expect(find.text('回复全部'), findsNothing);
    await _shotPage(tester, 'read-thread');
    _web.tap('请教');
    await _settle(tester);
    expect(_web.document.querySelectorAll('.card.open'), hasLength(2));
    expect(_web.document.getElementById('body0')!.text, contains('表 3 用的是哪个版本'));
    await _back(tester);
    await _settle(tester);

    await tester.tap(find.text('车票预订成功').last);
    await _read(tester);
    final html = _web.document.querySelector('.mail')!.attributes['data-html']!;
    expect(html, allOf(contains('你预订的车票已出票'), contains("default-src 'none'")));
    expect(_web.text, contains('加入日程'));
    await _shotPage(tester, 'read-ticket');
    _web.tap('加入日程');
    await _settle(tester);
    expect(find.text('已加入日程'), findsOneWidget);
    expect(_web.text, isNot(contains('加入日程')), reason: '办完收走');
    await _end(tester);
  });

  testWidgets('写信：回复全部、补全联系人、抄送密送、签名、转发', (tester) async {
    final client = _client();
    final container = await _show(tester, client: client, prefs: const MailPrefs(todo: false, signature: '张宇\n信息学院'));
    await tester.tap(find.text('小组作业分工'));
    await _settle(tester);
    await tester.tap(find.text('回复全部'));
    await _settle(tester);
    expect(find.text('王同学'), findsWidgets);
    expect(find.text('陈同学'), findsOneWidget);
    await _shot(tester, 'write-all');
    await _back(tester);
    await _settle(tester);
    await _back(tester);
    await _settle(tester);

    await tester.tap(find.text('写邮件'));
    await _settle(tester);
    final to = find.descendant(of: find.byType(MailPeopleField).first, matching: find.byType(TextField));
    await tester.enterText(to, '\u200b同');
    await _settle(tester);
    await _shot(tester, 'write-suggest');
    await tester.tap(find.text('chen@example.edu.cn'));
    await _settle(tester);
    expect(find.text('陈同学'), findsOneWidget);
    await tester.tap(find.text('抄送'));
    await _settle(tester);
    final bcc = find.descendant(of: find.byType(MailPeopleField).at(2), matching: find.byType(TextField));
    await tester.enterText(bcc, '\u200bsecret@example.com');
    await _settle(tester);
    await _shot(tester, 'write-more');
    await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.minLines == 3), '周日见。');
    await _settle(tester);
    await tester.tap(find.text('发送'));
    await _settle(tester, 6500);
    final sent = client.sent.single;
    expect(sent.to.single.address, 'chen@example.edu.cn');
    expect(sent.bcc.single.address, 'secret@example.com');
    expect(sent.text, '周日见。\n\n张宇\n信息学院');
    expect(sent.messageId, isNotNull);
    expect(container.read(mailContactsProvider), isNotEmpty);
    await _end(tester);
  });

  testWidgets('没发就离开：存成草稿，两处都有，能删掉', (tester) async {
    final client = _client();
    await _show(tester, client: client, prefs: const MailPrefs(todo: false));
    await tester.tap(find.text('写邮件'));
    await _settle(tester);
    await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.minLines == 5), '写了一半');
    await _back(tester);
    await _settle(tester);
    expect(find.text('已保存到草稿'), findsOneWidget);
    expect(client.drafts.values.single.text, '写了一半');
    await tester.tap(find.text('删除草稿'));
    await _settle(tester);
    expect(client.drafts, isEmpty);
    await _end(tester);
  });

  testWidgets('搜索与设置', (tester) async {
    await _show(tester, prefs: const MailPrefs(todo: false, signature: '张宇\n信息学院'));
    await tester.tap(find.byIcon(Icons.search_rounded));
    await _settle(tester);
    await tester.enterText(find.byType(TextField), '论文');
    await _settle(tester, 1200);
    expect(find.text('3 封邮件'), findsOneWidget);
    await _shot(tester, 'search');
    await tester.tap(find.text('未读'));
    await _settle(tester);
    expect(find.text('1 封邮件'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '没有的');
    await _settle(tester, 1200);
    expect(find.text('没有找到邮件'), findsOneWidget);
    await _back(tester);
    await _settle(tester);
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await _settle(tester);
    await _shot(tester, 'box-menu');
    await tester.tap(find.text('邮箱设置'));
    await _settle(tester);
    await _shot(tester, 'prefs');
    await _end(tester);
  });

  testWidgets('连不上与授权码失效：说明是哪个邮箱，其余照常', (tester) async {
    final client = _client()..failures['qq'] = const MailAuthFailure();
    await _show(tester, client: client, prefs: const MailPrefs(todo: false));
    expect(find.text('个人邮箱：授权码已失效'), findsOneWidget);
    expect(find.text('小组作业分工'), findsOneWidget);
    await _shot(tester, 'box-failed');
    await _end(tester);
  });

  testWidgets('授权码失效：直接到更新授权码那一页', (tester) async {
    final client = _client()..failures['qq'] = const MailAuthFailure();
    await _show(tester, client: client, prefs: const MailPrefs(todo: false));
    await tester.tap(find.text('更新授权码'));
    await _settle(tester);
    expect(tester.widget<MailConnectPage>(find.byType(MailConnectPage)).account?.id, 'qq');
    await _end(tester);
  });

  testWidgets('连不上：过一会儿自己再取，原因一直写着，取到了自己收走', (tester) async {
    final client = _client()..failures['qq'] = const MailUnreachable('imap.qq.com');
    await _show(tester, client: client, prefs: const MailPrefs(todo: false));
    expect(find.text('个人邮箱：无法连接 imap.qq.com'), findsOneWidget);
    expect(find.text('面试时间确认'), findsNothing);
    final before = client.calls;
    await _settle(tester, 6000);
    expect(client.calls, greaterThan(before), reason: '没人点「重试」也在试');
    expect(find.text('个人邮箱：无法连接 imap.qq.com'), findsOneWidget);
    client.failures.clear();
    await _settle(tester, 16000);
    expect(find.text('个人邮箱：无法连接 imap.qq.com'), findsNothing);
    expect(find.text('面试时间确认'), findsOneWidget);
    final settled = client.calls;
    await _settle(tester, 40000);
    expect(client.calls, settled, reason: '取到了就不再试');
    await _end(tester);
  });

  testWidgets('全部标为已读：说一声标了几封，撤销只变回原来没读过的', (tester) async {
    final client = _client();
    await _show(tester, client: client, prefs: const MailPrefs(todo: false));
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await _settle(tester);
    await tester.tap(find.text('全部标为已读'));
    await _settle(tester);
    expect(find.text('已将 3 封邮件标为已读'), findsOneWidget);
    expect(client.marks['ruc/INBOX/11']?.seen, isTrue);
    await tester.tap(find.text('撤销'));
    await _settle(tester);
    expect(
      {for (final MapEntry(:key, :value) in client.marks.entries) if (value.seen == false) key},
      {'ruc/INBOX/11', 'ruc/INBOX/10', 'qq/INBOX/31'},
      reason: '本来就读过的不动',
    );
    await _end(tester);
  });

  testWidgets('没发出去：提示条上能回去接着编辑', (tester) async {
    final client = _client();
    await _show(tester, client: client, prefs: const MailPrefs(todo: false));
    await tester.tap(find.text('小组作业分工'));
    await _read(tester);
    await tester.tap(find.text('回复'));
    await _settle(tester);
    await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.minLines == 5), '可以。');
    await _settle(tester);
    client.failure = const MailUnreachable('smtp.example.com');
    await tester.tap(find.text('发送'));
    await _settle(tester, 6500);
    expect(find.text('未发出：无法连接 smtp.example.com'), findsOneWidget);
    client.failure = null;
    await tester.tap(find.text('编辑'));
    await _settle(tester);
    expect(find.text('可以。'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('打开别处写的草稿：等的时候说一声，连点几下只开一页', (tester) async {
    final client = _client([
      ..._all(),
      _mail(50, 'ruc', _me, '寒假安排', DateTime(2026, 12, 21, 9), '写到一半', folder: 'Drafts', to: const [_li]),
    ]);
    await _show(tester, client: client, prefs: const MailPrefs(todo: false));
    await tester.tap(find.text('收件箱').first);
    await _settle(tester);
    await tester.tap(find.text('草稿').last);
    await _settle(tester);
    client.hold = Completer<void>();
    await tester.tap(find.text('寒假安排'));
    await _settle(tester, 500);
    expect(find.text('正在打开草稿'), findsOneWidget);
    await tester.tap(find.text('寒假安排'));
    await tester.pump();
    client.hold!.complete();
    client.hold = null;
    await _settle(tester);
    expect(find.text('正在打开草稿'), findsNothing);
    expect(find.byType(MailComposePage, skipOffstage: false), findsOneWidget);
    await _end(tester);
  });

  testWidgets('读信页退订：等的时候说一声，退过的不能再点', (tester) async {
    final posted = Completer<void>();
    await _show(tester, prefs: const MailPrefs(todo: false, fold: false), post: (_) => posted.future);
    await tester.tap(find.text('本周推荐阅读'));
    await _read(tester);
    await tester.tap(find.byIcon(Icons.more_horiz_rounded).last);
    await _settle(tester);
    await tester.tap(find.text('退订'));
    await _settle(tester);
    await tester.tap(find.text('退订').last);
    await _settle(tester);
    expect(find.text('正在退订'), findsOneWidget);
    posted.complete();
    await _settle(tester);
    expect(find.text('正在退订'), findsNothing);
    expect(find.text('已退订「示例周刊」'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.more_horiz_rounded).last);
    await _settle(tester);
    expect(find.text('退订'), findsNothing);
    expect(find.text('已退订'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('搜索：只选了筛选也让服务器找更早的；有附件的说明只找了较近的', (tester) async {
    final client = _client([
      ..._all(),
      for (var i = 0; i < 120; i++) _mail(1000 + i, 'ruc', _li, '例行通知$i', DateTime(2026, 11, 1).subtract(Duration(days: i)), '正文'),
      _mail(2000, 'ruc', _li, '很早的一封', DateTime(2026, 3, 1), '正文', seen: false),
    ]);
    await _show(tester, client: client, prefs: const MailPrefs(todo: false));
    await tester.tap(find.byIcon(Icons.search_rounded));
    await _settle(tester);
    await tester.tap(find.text('未读'));
    await _settle(tester, 1200);
    expect(find.text('很早的一封'), findsOneWidget, reason: '手机上没有，服务器上有');
    expect(find.text('4 封邮件'), findsOneWidget);
    expect(find.text('仅列出较近的邮件，可输入更具体的关键词'), findsNothing);
    await tester.tap(find.text('未读').first);
    await tester.tap(find.text('有附件'));
    await _settle(tester, 1200);
    expect(find.text('1 封邮件'), findsOneWidget);
    expect(find.text('仅列出较近的邮件，可输入更具体的关键词'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('搜索时连不上：自己再试，连上了直接出结果', (tester) async {
    final client = _client();
    await _show(tester, client: client, prefs: const MailPrefs(todo: false));
    await tester.tap(find.byIcon(Icons.search_rounded));
    await _settle(tester);
    client.failure = const MailUnreachable('imap.example.com');
    await tester.enterText(find.byType(TextField), '合稿');
    await _settle(tester, 1200);
    expect(find.text('无法连接 imap.example.com'), findsOneWidget);
    client.failure = null;
    await _settle(tester, 6000);
    expect(find.text('无法连接 imap.example.com'), findsNothing);
    await _end(tester);
  });

  for (final brightness in Brightness.values) {
    final dark = brightness == Brightness.dark ? '-dark' : '';
    testWidgets('翻译：逐段出现，译文、对照、原文，再打开直接显示$dark', (tester) async {
      final model = _Translator(_noticeZh);
      final store = MemoryMailStore();
      Future<void> show() => _show(tester, client: _client([_notice]), model: model, store: store, brightness: brightness, prefs: const MailPrefs(todo: false));
      await show();
      await tester.tap(find.text(_notice.summary.subject));
      await _read(tester);
      expect(_web.text, contains('翻译'));
      expect(model.asked, isEmpty, reason: '没点之前不发给模型');
      await _shotPage(tester, 'translate-before$dark');

      _web.tap('翻译');
      await _settle(tester, 700);
      expect(_web.text, allOf(contains('译文'), contains('各位作者'), contains('Papers for which')));
      await _shotPage(tester, 'translate-running$dark');
      await _settle(tester, 2500);
      expect(_web.text, allOf(contains('否则论文将从会议日程中撤下'), isNot(contains('Papers for which'))));
      expect(_web.document.querySelector('h1')!.text, _noticeZh.first);
      expect(_web.document.querySelector('a')!.attributes['href'], 'https://conf27.example/presenter');
      expect(model.asked.single, allOf(contains('发件人：Conf'), contains('<p id="3">Please fill out the form at <x1/> by')));
      await _shotPage(tester, 'translate-done$dark');

      _web.tap('对照');
      await _settle(tester);
      expect(_web.text, allOf(contains('各位作者'), contains('Dear authors')));
      await _shotPage(tester, 'translate-both$dark');
      _web.tap('原文');
      await _settle(tester);
      expect(_web.text, isNot(contains('各位作者')));
      expect(_web.document.querySelector('h1')!.text, _notice.summary.subject);
      _web.tap('译文');
      await _settle(tester);

      await tester.tap(find.byIcon(Icons.more_horiz_rounded).last);
      await _settle(tester);
      expect(find.text('重新翻译'), findsOneWidget);
      expect(_use, const ModelUse(ModelUseKind.translate));
      await _shotPage(tester, 'translate-menu$dark');
      await tester.tapAt(const Offset(20, 400));
      await _settle(tester);
      expect(model.asked, hasLength(1), reason: '切换不再问模型');
      await _end(tester);

      await show();
      await tester.tap(find.text(_notice.summary.subject));
      await _read(tester);
      expect(_web.text, contains('各位作者'));
      expect(model.asked, hasLength(1), reason: '译文存在本机');
      await _end(tester);
    });

    testWidgets('翻译有版式的信；断网时留着译好的，接着译$dark', (tester) async {
      final model = _Translator(_weeklyZh)..cut = true;
      await _show(tester, client: _client([_weekly]), model: model, brightness: brightness, prefs: const MailPrefs(todo: false));
      await tester.tap(find.text(_weekly.summary.subject).first);
      await _read(tester);
      _web.tap('翻译');
      await _settle(tester, 2000);
      expect(_web.text, allOf(contains('无法连接模型服务'), contains('继续翻译')));
      await _shotPage(tester, 'translate-cut$dark');
      model.cut = false;
      _web.tap('继续翻译');
      await _settle(tester, 2000);
      expect(_web.text, isNot(contains('无法连接模型服务')));
      expect(model.asked.last, allOf(contains('<p id="3">'), isNot(contains('<p id="2">'))));
      await _shotPage(tester, 'translate-styled$dark');
      _web.tap('对照');
      await _settle(tester);
      await _shotPage(tester, 'translate-styled-both$dark');
      await _end(tester);
    });
  }

  testWidgets('中文邮件不给翻译；自动翻译只译外文，跳过不让 Remi 查看的发件人', (tester) async {
    final model = _Translator(_noticeZh);
    await _show(tester, client: _client([..._all(), _notice]), model: model, prefs: const MailPrefs(todo: false, translate: true));
    await tester.tap(find.text('期末论文提交要求'));
    await _read(tester);
    expect(_web.text, isNot(contains('翻译')));
    expect(model.asked, isEmpty);
    await _back(tester);
    await _settle(tester);
    await tester.tap(find.text(_notice.summary.subject));
    await _read(tester);
    await _settle(tester, 2500);
    expect(_web.text, contains('各位作者'));
    await _end(tester);

    await _show(tester,
        client: _client([_notice]), model: model, accounts: [rucMail.copyWith(blocked: [_chairs])], prefs: const MailPrefs(todo: false, translate: true));
    await tester.tap(find.text(_notice.summary.subject));
    await _read(tester);
    await _settle(tester, 2500);
    expect(model.asked, hasLength(1));
    expect(_web.text, contains('翻译'), reason: '自己点仍可以');
    await _end(tester);
  });

  testWidgets('译到一半离开，译好的留着，下次接着译', (tester) async {
    final model = _Translator(_noticeZh);
    await _show(tester, client: _client([_notice]), model: model, prefs: const MailPrefs(todo: false));
    await tester.tap(find.text(_notice.summary.subject));
    await _read(tester);
    _web.tap('翻译');
    await _settle(tester, 800);
    await _back(tester);
    await _settle(tester, 2000);
    await tester.tap(find.text(_notice.summary.subject));
    await _read(tester);
    await _settle(tester, 2500);
    expect(model.asked, hasLength(2));
    expect(model.asked.last, isNot(contains('<p id="0">')));
    expect(_web.text, contains('祝好'));
    await _end(tester);
  });

  testWidgets('设置：自动翻译默认关，开了记下', (tester) async {
    final container = await _show(tester, prefs: const MailPrefs(todo: false));
    unawaited(MailPrefsPage.open(tester.element(find.byType(MailboxPage))));
    await _settle(tester);
    await tester.scrollUntilVisible(find.text('自动翻译外文邮件'), 200, scrollable: find.byType(Scrollable).last);
    await _settle(tester);
    expect(container.read(mailPrefsProvider).translate, isFalse);
    await tester.tap(find.text('自动翻译外文邮件'));
    await _settle(tester);
    expect(container.read(mailPrefsProvider).translate, isTrue);
    expect(MailPrefs.decode(container.read(mailPrefsProvider).encode()).translate, isTrue);
    await _shot(tester, 'translate-settings');
    await _end(tester);
  });
}
