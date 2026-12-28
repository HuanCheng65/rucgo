import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/handin/handin.dart';
import 'package:rucgo/handin/handin_book.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/plugins/points.dart' show AppPages;
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/handin.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/ui/handin/handin_page.dart';

import '../support/fills.dart';
import '../mail/fake_mail.dart';
import 'samples.dart';

/// 给了 HANDIN_SHOTS（一个文件夹）就把各屏存成图，用来对照原型。
final _shots = Platform.environment['HANDIN_SHOTS'];

final _boundary = GlobalKey();
late Directory _dir;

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

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final box = _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$_shots/$name.png').writeAsBytes(data!.buffer.asUint8List());
  });
}

final class _Picked extends PlatformFile {
  _Picked(this._path);
  final String _path;

  @override
  String get name => _path.split('/').last;
  @override
  Uri get uri => Uri.file(_path);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Picker extends FilePickerPlatform {
  /// 下一次选到的文件，相对 [_dir]。
  String next = '';

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async =>
      _Picked('${_dir.path}/$next');
}

class _Accounts extends MailAccountsNotifier {
  _Accounts(this.accounts);
  final List<MailAccount> accounts;

  @override
  Future<List<MailAccount>> build() async => accounts;
}

Future<void> _settle(WidgetTester tester, [int ms = 800]) async {
  for (var i = 0; i < ms ~/ 50; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    // 选文件时是真的读盘，接在它后面的存盘也要真的时间才往下走。
    if (i % 4 == 3) await tester.runAsync(() async {});
  }
}

const _qq = MailAccount(
  id: 'qq',
  kind: MailKind.qq,
  address: 'zhangyu@example.com',
  code: 'Demo',
  imapHost: 'imap',
  smtpHost: 'smtp',
);

typedef _Env = ({ProviderContainer container, FakeMailClient mail, _Picker picker, MemoryHandinStore store});

Future<_Env> _show(
  WidgetTester tester,
  Handin handin, {
  List<Handin> others = const [],
  List<MailAccount> accounts = const [rucMail],
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 20 * 3);
  addTearDown(tester.view.reset);
  final mail = FakeMailClient();
  final picker = _Picker();
  FilePickerPlatform.instance = picker;
  final store = MemoryHandinStore([...others, handin].fold(const HandinBook(nextId: 10), (b, h) => b.put(h)));
  final navigator = GlobalKey<NavigatorState>();
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      handinStoreProvider.overrideWithValue(store),
      accountProvider.overrideWith((ref) async => const Account(currentCode: '2024200001', identities: [
            Identity(code: '2024200001', name: '张宇', category: '学生', alumni: false, orgCode: '1', orgName: '新闻学院'),
          ])),
      assistantClockProvider.overrideWithValue(() => mailNow),
      mailClientProvider.overrideWithValue(mail),
      mailAccountsProvider.overrideWith(() => _Accounts(accounts)),
      mailDeskProvider.overrideWith((ref) => deskOf(mail, accounts)),
    ],
    child: RepaintBoundary(
      key: _boundary,
      child: MaterialApp(
        navigatorKey: navigator,
        debugShowCheckedModeBanner: false,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(brightness),
        builder: fillsHost,
        home: const Scaffold(body: Text('待办')),
      ),
    ),
  ));
  await _settle(tester);
  unawaited(HandinPage.openOn(navigator.currentState!, handin.id));
  await _settle(tester);
  return (
    container: ProviderScope.containerOf(tester.element(find.byType(HandinPage))),
    mail: mail,
    picker: picker,
    store: store,
  );
}

/// 点 [what] 选文件：读大小是真的读盘。
Future<void> _choose(WidgetTester tester, _Env env, Finder what, String name) async {
  env.picker.next = name;
  await tester.runAsync(() async {
    await tester.tap(what);
    await Future<void>.delayed(const Duration(milliseconds: 100));
  });
  await _settle(tester);
}

/// 名目 [label] 那一行的输入框。
Finder _field(String label) => find.descendant(
      of: find.ancestor(of: find.text(label), matching: find.byType(Row)).first,
      matching: find.byType(TextField),
    );

Future<void> _type(WidgetTester tester, String label, String text) async {
  await tester.ensureVisible(_field(label));
  await tester.enterText(_field(label), text);
  await _settle(tester, 300);
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await _settle(tester);
}

void main() {
  setUpAll(() async {
    await _loadFonts();
    _dir = await Directory.systemTemp.createTemp('handin');
    for (final (name, size) in [
      ('论文终稿3.pdf', 2202009),
      ('论文终稿3.docx', 1468006),
      ('汇报final.pptx', 9017753),
      ('讲稿.docx', 49152),
      ('报名表.docx', 63488),
      ('成绩单.pdf', 430080),
    ]) {
      await File('${_dir.path}/$name').writeAsBytes(Uint8List(size));
    }
  });
  tearDownAll(() => _dir.delete(recursive: true));

  for (final brightness in Brightness.values) {
    final dark = brightness == Brightness.dark ? '-dark' : '';
    testWidgets('交论文：选文件、填题目、名称跟着变、撤销、发出、留下记录$dark', (tester) async {
      final env = await _show(tester, paper, brightness: brightness);
      expect(find.text('传播学概论，12月31日 22:00 截止'), findsOneWidget);
      expect(find.text('PDF'), findsOneWidget);
      await _shot(tester, 'empty$dark');

      await tester.tap(find.text('发送'));
      await _settle(tester);
      expect(find.text('还差 论文、班级、题目'), findsOneWidget);
      expect(env.mail.sent, isEmpty);
      await _shot(tester, 'missing$dark');

      await _choose(tester, env, find.text('论文'), '论文终稿3.pdf');
      await _type(tester, '班级', '1班');
      await _type(tester, '题目', '短视频与社区认同');
      tester.testTextInput.hide();
      FocusManager.instance.primaryFocus?.unfocus();
      await _settle(tester);
      const name = '1班-2024200001-张宇-短视频与社区认同';
      expect(find.text('$name.pdf'), findsOneWidget);
      expect(find.text('2.1 MB，原名 论文终稿3.pdf'), findsOneWidget);
      expect(find.text('文件名和主题符合要求'), findsOneWidget);
      expect(find.textContaining('还差'), findsNothing);
      await _shot(tester, 'paper$dark');
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -500));
      await _settle(tester);
      await _shot(tester, 'paper-end$dark');

      await tester.tap(find.text('发送'));
      await _settle(tester, 300);
      expect(find.text('5 秒后发出，点按撤销'), findsOneWidget);
      await _shot(tester, 'waiting$dark');
      await tester.tap(find.text('5 秒后发出，点按撤销'));
      await _settle(tester, 6000);
      expect(env.mail.sent, isEmpty);

      await tester.tap(find.text('发送'));
      await _settle(tester, 7000);
      final sent = env.mail.sent.single;
      expect(sent.subject, name);
      expect(sent.files.single.name, '$name.pdf');
      expect(sent.to.single.address, 'homework@example.edu.cn');
      expect(find.text('已发送'), findsOneWidget);
      expect(find.text('12月22日 09:30'), findsOneWidget);
      expect(env.store.book.handins['hd_1']!.done, isTrue);
      await _shot(tester, 'sent$dark');

      await tester.ensureVisible(find.text('重新提交'));
      await tester.tap(find.text('重新提交'));
      await _settle(tester);
      expect(find.text('$name.pdf'), findsOneWidget, reason: '上次填的还在');
      await _end(tester);
    });
  }

  testWidgets('小组 PPT：两位老师、抄送、两个文件，看原文', (tester) async {
    final env = await _show(tester, ppt);
    await _choose(tester, env, find.text('PPT'), '汇报final.pptx');
    await _choose(tester, env, find.text('讲稿'), '讲稿.docx');
    await _type(tester, '组号', '3');
    await _type(tester, '选题', '县城青年的社交方式');
    await _type(tester, '组员', '张宇、王同学、陈同学');
    FocusManager.instance.primaryFocus?.unfocus();
    await _settle(tester);
    expect(find.text('2 个文件已选齐'), findsOneWidget);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 900));
    await _settle(tester);
    await _shot(tester, 'ppt');
    await tester.tap(find.text('要求原文'));
    await _settle(tester);
    expect(find.textContaining('各组组长注意'), findsOneWidget);
    await _shot(tester, 'quote');
    await tester.tap(find.text('发送'));
    await _settle(tester, 7000);
    final sent = env.mail.sent.single;
    expect([for (final f in sent.files) f.name], ['第3组-县城青年的社交方式.pptx', '第3组-讲稿.docx']);
    expect(sent.cc, hasLength(2));
    expect(sent.text, contains('组员：张宇、王同学、陈同学'));
    await _shot(tester, 'ppt-sent');
    await _end(tester);
  });

  testWidgets('格式不符提醒但能发，点文件可改名、移除', (tester) async {
    final env = await _show(tester, paper);
    await _choose(tester, env, find.text('论文'), '论文终稿3.docx');
    expect(find.text('要求 PDF 格式'), findsOneWidget);
    await _type(tester, '班级', '1班');
    await _type(tester, '题目', '短视频');
    FocusManager.instance.primaryFocus?.unfocus();
    await _settle(tester);
    expect(find.text('文件格式符合要求'), findsNothing);
    await _shot(tester, 'warn');
    await tester.ensureVisible(find.text('1班-2024200001-张宇-短视频.docx'));
    await tester.tap(find.text('1班-2024200001-张宇-短视频.docx'));
    await _settle(tester);
    await _shot(tester, 'file');
    await tester.enterText(find.byType(TextField).last, '终稿');
    await tester.tap(find.text('完成'));
    await _settle(tester);
    expect(find.text('终稿.docx'), findsOneWidget);
    await tester.tap(find.text('终稿.docx'));
    await _settle(tester);
    await tester.tap(find.text('移除文件'));
    // 旧的淡出、空位淡入，途中两个都在。
    var both = false;
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      both |= find.text('终稿.docx').evaluate().isNotEmpty && find.text('论文').evaluate().isNotEmpty;
    }
    expect(both, isTrue);
    await _settle(tester);
    expect(find.text('终稿.docx'), findsNothing);
    expect(find.text('要求 PDF 格式'), findsNothing);
    expect(find.text('论文'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('报名表：没有课程，差一个文件时问过再发；填过的手机号下次记得', (tester) async {
    final old = Handin(
      id: 'hd_5',
      title: '旧的',
      need: const HandinNeed(),
      fill: const HandinFill(values: {'手机号': '13800000000'}),
    );
    final env = await _show(tester, form, others: [old]);
    expect(find.text('12月28日 截止'), findsOneWidget);
    expect(find.text('13800000000'), findsOneWidget);
    await _choose(tester, env, find.text('报名表'), '报名表.docx');
    await _shot(tester, 'form');
    await tester.tap(find.text('发送'));
    await _settle(tester);
    expect(find.text('尚未选择成绩单。'), findsOneWidget);
    await _shot(tester, 'few');
    await tester.tap(find.text('仍然发送'));
    await _settle(tester, 7000);
    expect(env.mail.sent.single.files.single.name, '报名表.docx');
    expect(env.mail.sent.single.text, contains('手机号：13800000000'));
    await _end(tester);
  });

  testWidgets('倒数时离开：提示条接着说，照样发出并留下记录', (tester) async {
    final env = await _show(tester, form.copyWith(fill: const HandinFill(values: {'手机号': '1'})));
    await _choose(tester, env, find.text('报名表'), '报名表.docx');
    await _choose(tester, env, find.text('成绩单'), '成绩单.pdf');
    await tester.tap(find.text('发送'));
    await _settle(tester, 300);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 900), warnIfMissed: false);
    await _settle(tester, 300);
    await tester.tap(find.byTooltip('返回'));
    await _settle(tester);
    expect(find.text('撤销'), findsOneWidget);
    await _settle(tester, 6000);
    expect(env.mail.sent, hasLength(1));
    expect(env.store.book.handins['hd_3']!.done, isTrue);
    await _end(tester);
  });

  testWidgets('没发成写明原因，内容还在，可以再发', (tester) async {
    final env = await _show(tester, form.copyWith(fill: const HandinFill(values: {'手机号': '1'})));
    await _choose(tester, env, find.text('报名表'), '报名表.docx');
    await _choose(tester, env, find.text('成绩单'), '成绩单.pdf');
    env.mail.failure = const MailRefused('附件过大');
    await tester.tap(find.text('发送'));
    await _settle(tester, 7000);
    expect(find.textContaining('未发出'), findsOneWidget);
    expect(env.store.book.handins['hd_3']!.done, isFalse);
    await _shot(tester, 'failed');
    env.mail.failure = null;
    await tester.tap(find.text('发送'));
    await _settle(tester, 7000);
    expect(find.text('已发送'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('没有接邮箱时先添加；两个邮箱时可选发件的', (tester) async {
    await _show(tester, paper, accounts: const []);
    expect(find.text('添加邮箱'), findsOneWidget);
    expect(find.text('发件人'), findsNothing);
    await _end(tester);

    await _show(tester, paper, accounts: const [_qq, rucMail]);
    expect(find.text('人大邮箱'), findsOneWidget, reason: '默认用学校的');
    await _shot(tester, 'two-accounts');
    await tester.tap(find.text('人大邮箱'));
    await _settle(tester);
    await tester.tap(find.text('QQ 邮箱').last);
    await _settle(tester);
    expect(find.text('人大邮箱'), findsNothing);
    await _end(tester);
  });

  testWidgets('删除可以撤销，填了一半的留着', (tester) async {
    final env = await _show(tester, paper);
    await _type(tester, '题目', '写了一半');
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 900));
    await _settle(tester);
    await tester.tap(find.byTooltip('删除'));
    await _settle(tester);
    expect(env.store.book.handins, isEmpty);
    await tester.tap(find.text('撤销'));
    await _settle(tester);
    expect(env.store.book.handins['hd_1']!.fill.values['题目'], '写了一半');
    await _end(tester);
  });

  testWidgets('应用在提交页里加一行，交之前、交过以后都在；整页换掉', (tester) async {
    await installFills(tester, source: '''
wrap('courses.homework.detail@1', (x, Original) => h(Original, null, h('Row', { title: '计时', value: String(x.done) })));
''');
    await _show(tester, paper);
    await tester.scrollUntilVisible(find.text('计时'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('false'), findsOneWidget);
    await shotFills(tester, 'handin-page');
    await _end(tester);

    await _show(tester, paper.copyWith(records: [
      HandinRecord(at: mailNow, account: 'ruc', to: const [], subject: 'x', files: const []),
    ]));
    expect(find.text('重新提交'), findsOneWidget);
    expect(find.text('true'), findsOneWidget);
    await shotFills(tester, 'handin-sent');
    await _end(tester);

    await installPage(tester, AppPages.handin, (work) => Scaffold(body: Text('我的提交页，${work.course!.title}')));
    await _show(tester, paper);
    expect(find.text('我的提交页，传播学概论'), findsOneWidget);
    expect(find.text('发送'), findsNothing);
    await _end(tester);
  });
}
