import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/ui/assistant/assistant_page.dart';
import 'package:rucgo/ui/mail/mail_prefs_page.dart';
import 'package:rucgo/ui/mail/mail_connect_page.dart';
import 'package:rucgo/ui/mail/mail_page.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

import '../support/fake_web.dart';
import '../agent/fake_data.dart';
import '../agent/scripted_model.dart';
import '../support/reminders.dart';
import '../voice/fake_voice.dart';
import 'fake_mail.dart';

/// 给了 MAIL_SHOTS（一个文件夹）就把各屏存成图，用来对照原型。
final _shots = Platform.environment['MAIL_SHOTS'];

Future<void> _loadFonts() async {
  if (_shots == null) return;
  Future<ByteData> file(String path) async => ByteData.sublistView(await File(path).readAsBytes());
  final root = Platform.environment['FLUTTER_ROOT']!;
  final cjk = Platform.environment['MAIL_SHOTS_FONT']!;
  for (final (family, path) in [
    ('Roboto', cjk),
    ('MaterialIcons', '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
    ('Manrope', 'assets/fonts/Manrope.ttf'),
  ]) {
    if (File(path).existsSync()) await (FontLoader(family)..addFont(file(path))).load();
  }
}

final _boundary = GlobalKey();

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final box = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$_shots/$name.png').writeAsBytes(data!.buffer.asUint8List());
  });
}

class _Config extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
        provider: LlmProvider.deepseek,
        llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
      );
}

class _Accounts extends MailAccountsNotifier {
  _Accounts(this.accounts);
  final List<MailAccount> accounts;

  @override
  Future<List<MailAccount>> build() async => accounts;
}

Future<ProviderContainer> _show(
  WidgetTester tester,
  Widget page, {
  ChatModel? model,
  FakeMailClient? client,
  List<MailAccount> accounts = const [rucMail],
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final mail = client ?? FakeMailClient();
  // 每问的时刻各不相同：对话记录按它认是哪一问。
  var ticks = 0;
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      chatStoreProvider.overrideWithValue(MemoryChatStore()),
      authLogProvider.overrideWithValue(MemoryAuthLog()),
      hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
      taskStoreProvider.overrideWithValue(MemoryTaskStore()),
      authSettingsProvider.overrideWith(FixedAuthSettings.new),
      checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
      preferencesProvider.overrideWithValue(MemoryPrefs()),
      assistantConfigProvider.overrideWith(_Config.new),
      voiceConfigProvider.overrideWith(() => FixedVoiceConfig(sameAsChat)),
      voiceRecorderProvider.overrideWithValue(FakeRecorder()),
      assistantDataProvider.overrideWithValue((_) => FakeData()),
      siteDirectoryProvider.overrideWith((ref) async => testDirectory),
      if (model != null) chatModelFactoryProvider.overrideWithValue((_) => model),
      assistantClockProvider.overrideWithValue(() => mailNow.add(Duration(seconds: ticks++))),
      mailClientProvider.overrideWithValue(mail),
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
        home: page,
      ),
    ),
  ));
  await _settle(tester);
  return ProviderScope.containerOf(tester.element(find.byWidget(page)));
}

/// 页面上有一直在动的东西（Remi、光标），不能用 pumpAndSettle。
Future<void> _settle(WidgetTester tester, [int ms = 800]) async {
  for (var i = 0; i < ms ~/ 50; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _say(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.testTextInput.receiveAction(TextInputAction.send);
  await _settle(tester, 1600);
}

final _page = AssistantPage(nav: TodayNav(openCard: () {}, openTimetable: () {}));

const _first = '李老师：\n您好，我是张宇。\n周四 14:00 的组会我有计算机网络课，请问组会能否改到 16:00 以后？\n如果时间不便调整，我会提前请假，会后补看记录。\n张宇';
const _second = '李老师：\n您好。周四 14:00 我有计算机网络课，请问组会能否改到 16:00 以后？\n张宇';

ScriptedModel _chat() => ScriptedModel([
      [calls([('c1', 'mail_search', {'query': '组会'})])],
      [calls([('c2', 'mail_read', {'ids': ['n_1']})])],
      [
        const TextDelta('本周组会改到**周四 14:00**，地点明德主楼 0512。[n_1]\n不能参加的要提前告诉李老师。[n_1]'),
        done,
      ],
      [calls([('c3', 'mail_draft', {'mail': 'n_1', 'body': _first})])],
      [const TextDelta('写好了，请核对时间。\n<list refs="dr_1"/>'), done],
      [calls([('c4', 'mail_draft', {'draft': 'dr_1', 'body': _second})])],
      [const TextDelta('改短了。\n<list refs="dr_1"/>'), done],
    ]);

void main() {
  setUpAll(_loadFonts);

  for (final brightness in Brightness.values) {
    final dark = brightness == Brightness.dark ? '-dark' : '';
    testWidgets('对话：查邮件、标来源、起草、改同一份、发送前可撤销$dark', (tester) async {
      final client = FakeMailClient();
      final container = await _show(tester, _page, model: _chat(), client: client, brightness: brightness);
      await _say(tester, '组会改到什么时候了');
      expect(find.textContaining('明德主楼 0512'), findsOneWidget);
      await _shot(tester, 'chat1$dark');
      await _say(tester, '帮我回信，周四有课，问能不能改晚一点');
      expect(find.text('回复 李老师'), findsOneWidget);
      expect(find.text('编辑'), findsOneWidget);
      expect(find.text('让 Remi 修改，或问别的'), findsOneWidget);
      await _shot(tester, 'chat2$dark');
      await _say(tester, '短一点');
      expect(find.text('草稿已更新到最新版本'), findsOneWidget);
      expect(find.text('发送'), findsOneWidget, reason: '只有最新的那张能发');
      await _shot(tester, 'chat3$dark');

      await tester.tap(find.text('发送'));
      await _settle(tester);
      expect(find.text('5 秒后发出'), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await _settle(tester);
      expect(client.sent, isEmpty);
      await tester.tap(find.text('发送'));
      await _settle(tester, 1600);
      await _shot(tester, 'waiting$dark');
      await _settle(tester, 5000);
      expect(client.sent.single.text, _second);
      expect(find.text('已发送'), findsOneWidget);
      await _shot(tester, 'sent$dark');

      final chat = container.read(assistantChatProvider.notifier);
      final id = chat.conversation!;
      chat.reset();
      await _settle(tester);
      await chat.openChat(id, l10n: lookupL10n(const Locale('zh')), mainCampus: '中关村');
      await _settle(tester);
      await _shot(tester, 'reopened$dark');
      expect(find.text('已发送'), findsOneWidget, reason: '重开后仍是发出的样子，不能再发一遍');
      expect(find.text('发送'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
    });

    testWidgets('写信页：回复、起草、选中一句再改、撤销修改、缺附件提醒、发出$dark', (tester) async {
      final client = FakeMailClient();
      final model = ScriptedModel([
        [const TextDelta(_first), done],
        [const TextDelta('不知组会是否方便改到 16:00 以后？'), done],
      ]);
      final web = FakeWeb()..install();
      await _show(
        tester,
        MailPage(mail: sampleMails.first.summary, quotes: const ['组会改到周四 14:00，地点明德主楼 0512。']),
        model: model,
        client: client,
        brightness: brightness,
      );
      web.handlers['ready']!(<dynamic>[]);
      await _settle(tester);
      expect(web.document.querySelectorAll('mark').single.text, contains('明德主楼'), reason: '标出回答说的那一段');
      await tester.tap(find.text('回复'));
      await _settle(tester);
      expect(find.text('起草回复'), findsOneWidget);
      await _shot(tester, 'compose-empty$dark');
      await tester.tap(find.text('起草回复'));
      await _settle(tester);
      final body = tester.widgetList<TextField>(find.byType(TextField)).firstWhere((f) => f.controller!.text == _first).controller!;
      expect(find.text('更短一些'), findsOneWidget);

      await tester.tap(find.byWidgetPredicate((w) => w is TextField && w.controller == body));
      await _settle(tester);
      const sentence = '请问组会能否改到 16:00 以后？';
      final at = _first.indexOf(sentence);
      body.selection = TextSelection(baseOffset: at, extentOffset: at + sentence.length);
      await _settle(tester);
      expect(find.text('语气更委婉'), findsOneWidget);
      await _shot(tester, 'compose-select$dark');
      await tester.tap(find.text('语气更委婉'));
      await _settle(tester);
      expect(body.text, _first.replaceFirst(sentence, '不知组会是否方便改到 16:00 以后？'));
      expect(find.text('已修改'), findsOneWidget);
      await _shot(tester, 'compose-changed$dark');
      await tester.tap(find.text('撤销'));
      await _settle(tester);
      expect(body.text, _first);

      await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.controller == body), '李老师：\n初稿见附件。');
      await _settle(tester);
      await tester.tap(find.text('发送'));
      await _settle(tester);
      expect(find.text('未添加附件'), findsOneWidget);
      await _shot(tester, 'nofile$dark');
      await tester.tap(find.text('仍然发送'));
      await _settle(tester);
      expect(find.text('5 秒后发出'), findsOneWidget);
      await _shot(tester, 'snack$dark');
      await tester.tap(find.text('撤销'));
      await _settle(tester);
      expect(body.text, '李老师：\n初稿见附件。');
      expect(client.sent, isEmpty);
      expect(find.text('主题'), findsOneWidget, reason: '撤销后回到写信页');
      await tester.tap(find.text('发送'));
      await _settle(tester);
      await tester.tap(find.text('仍然发送'));
      await _settle(tester, 6500);
      expect(client.sent.single.subject, '回复：本周组会改期');
      expect(find.text('已发送'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
    });

    testWidgets('设置里的邮箱$dark', (tester) async {
      await _show(tester, const MailPrefsPage(), brightness: brightness);
      expect(find.text('zhangyu@ruc.edu.cn'), findsOneWidget);
      await _shot(tester, 'tools$dark');
      await tester.tap(find.text('添加邮箱'));
      await _settle(tester);
      await _shot(tester, 'kinds$dark');
      await tester.pumpWidget(const SizedBox());
      await _show(tester, const MailConnectPage(kind: MailKind.ruc), brightness: brightness);
      await _shot(tester, 'connect$dark');
      await tester.pumpWidget(const SizedBox());
      await _show(tester, const MailPrefsPage(), brightness: brightness);
      await tester.tap(find.text('zhangyu@ruc.edu.cn'));
      await _settle(tester);
      await _shot(tester, 'account$dark');
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
    });
  }

  testWidgets('其他邮箱：服务器地址跟着邮箱地址填好，自己改过的不动', (tester) async {
    await _show(tester, const MailConnectPage(kind: MailKind.other));
    TextEditingController field(int i) => tester.widget<TextField>(find.byType(TextField).at(i)).controller!;
    await tester.enterText(find.byType(TextField).at(0), 'zhang');
    await _settle(tester);
    expect(field(2).text, isEmpty, reason: '域名还没填');
    await tester.enterText(find.byType(TextField).at(0), 'zhang@example.edu.cn');
    await _settle(tester);
    expect((field(2).text, field(3).text), ('imap.example.edu.cn', 'smtp.example.edu.cn'));
    await tester.enterText(find.byType(TextField).at(2), 'mail.example.edu.cn');
    await tester.enterText(find.byType(TextField).at(0), 'zhang@foxmail.com');
    await _settle(tester);
    expect((field(2).text, field(3).text), ('mail.example.edu.cn', 'smtp.qq.com'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('接邮箱：键盘上的按钮先去下一格，最后一格直接连接', (tester) async {
    await _show(tester, const MailConnectPage(kind: MailKind.ruc));
    await tester.enterText(find.byType(TextField).at(0), 'zhangyu');
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await _settle(tester);
    expect(tester.widget<TextField>(find.byType(TextField).at(1)).focusNode!.hasFocus, isTrue);
    expect(find.text('请填写授权码'), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(find.text('请填写授权码'), findsOneWidget, reason: '最后一格按完成就是连接');
    await tester.pumpWidget(const SizedBox());
  });

  test('常见邮箱的服务器地址', () {
    expect(guessMailHosts('a@ruc.edu.cn'), (imap: 'imaphz.qiye.163.com', smtp: 'smtphz.qiye.163.com'));
    expect(guessMailHosts('a@Gmail.com'), (imap: 'imap.gmail.com', smtp: 'smtp.gmail.com'));
    expect(guessMailHosts('a@icloud.com'), (imap: 'imap.mail.me.com', smtp: 'smtp.mail.me.com'));
    expect(guessMailHosts('a@gmail'), isNull);
    expect(guessMailHosts('gmail.com'), isNull);
  });

  testWidgets('没接邮箱时模型拿不到邮箱的工具', (tester) async {
    final model = ScriptedModel([
      [const TextDelta('好。'), done],
      [const TextDelta('好。'), done],
    ]);
    await _show(tester, _page, model: model, accounts: const []);
    await _say(tester, '看看邮件');
    expect(model.toolNames.first.where((n) => n.startsWith('mail_')), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('打不开邮件：说明原因，可以重试', (tester) async {
    final web = FakeWeb()..install();
    final client = FakeMailClient()..failure = const MailUnreachable('imap.example.com');
    await _show(tester, MailPage(mail: sampleMails.first.summary), client: client);
    web.handlers['ready']!(<dynamic>[]);
    expect(web.text, contains('无法连接 imap.example.com'));
    client.failure = null;
    web.tap('重试');
    await _settle(tester);
    expect(web.text, contains('明德主楼'));
    await tester.pumpWidget(const SizedBox());
  });
}
