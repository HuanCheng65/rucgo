import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/repeat.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/handin/handin.dart';
import 'package:rucgo/handin/handin_book.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/state/agenda.dart';
import 'package:rucgo/state/assistant_config.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/handin.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/ui/courses/my_courses_page.dart';

import '../mail/fake_mail.dart';
import '../support/reminders.dart';
import '../voice/fake_voice.dart' show MemorySecrets;
import 'samples.dart';

/// 给了 COURSE_SHOTS（一个文件夹）就把各屏存成图，用来对照原型。
final _shots = Platform.environment['COURSE_SHOTS'];
final _boundary = GlobalKey();

Future<void> _loadFonts() async {
  if (_shots == null) return;
  Future<ByteData> file(String path) async => ByteData.sublistView(await File(path).readAsBytes());
  final root = Platform.environment['FLUTTER_ROOT']!;
  for (final (family, path) in [
    ('Roboto', Platform.environment['MAIL_SHOTS_FONT'] ?? '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc'),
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

final _today = dateOf(DateTime.now());
DateTime _in(int days, int hour) => _today.add(Duration(days: days, hours: hour));

AgendaLink _course(String name) => AgendaLink(to: courseId('${name}01班'), title: name);
const _homework = HandinNeed(to: [MailPerson('homework@example.edu.cn')]);

HandinRecord _record(DateTime at, String file) => HandinRecord(
    at: at, account: 'ruc', to: const [MailPerson('homework@example.edu.cn')], subject: file, files: [(name: file, size: 2048)]);

final _works = [
  Handin(id: 'hd_1', title: '期末论文', course: _course('传播学概论'), need: _homework, due: TodoDue.at(_in(9, 22))),
  Handin(id: 'hd_2', title: '小组汇报材料', course: _course('社会调查方法'), need: _homework, due: TodoDue.at(_in(3, 18))),
  Handin(id: 'hd_3', title: '实验 4 查询分析', course: _course('数据库系统'), need: _homework, due: TodoDue.at(_in(1, 22))),
  Handin(id: 'hd_4', title: '创新项目报名', need: _homework, due: TodoDue.day(_in(6, 0))),
  Handin(
      id: 'hd_5',
      title: '课堂汇报材料',
      course: _course('传播学概论'),
      need: _homework,
      records: [_record(_in(-57, 20), '汇报.pptx')]),
  Handin(
      id: 'hd_6',
      title: '第 2 次作业',
      course: _course('传播学概论'),
      need: _homework,
      records: [_record(_in(-74, 22), '作业.docx')]),
];

Future<void> _show(WidgetTester tester,
    {List<Handin>? works, FakeMailClient? mail, Brightness brightness = Brightness.light}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final client = mail ??
      FakeMailClient([
        mailOf(1, '期中论文评语', _in(-32, 9), const ['见附件'], from: const MailPerson('liu@example.edu.cn', '刘敏')),
        mailOf(2, '调查数据使用说明', _in(-19, 9), const [''], from: const MailPerson('zhao@example.edu.cn', '赵清')),
      ]);
  final timetable = sampleTimetable();
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      preferencesProvider.overrideWithValue(MemoryPrefs()),
      secretStoreProvider.overrideWithValue(MemorySecrets()),
      storedTermProvider.overrideWith((ref) async => (timetable: timetable, notes: null)),
      handinStoreProvider.overrideWithValue(
          MemoryHandinStore(HandinBook(handins: {for (final h in works ?? _works) h.id: h}))),
      mailAccountsProvider.overrideWithBuild((ref, _) async => const [rucMail]),
      mailDeskProvider.overrideWithValue(deskOf(client, const [rucMail])),
      agendaAheadProvider.overrideWith((ref) async => const []),
      agendaTodosProvider.overrideWithValue(AgendaTodos(open: [
        AgendaTodo(
            id: 'td_1',
            title: '填写课程反馈问卷',
            source: AgendaSource.personal,
            about: [_course('传播学概论')],
            due: TodoDue.day(_in(2, 0))),
        const AgendaTodo(id: 'td_2', title: '归还借阅的图书', source: AgendaSource.personal),
      ], done: const [], sources: const [])),
    ],
    child: RepaintBoundary(
      key: _boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(brightness),
        home: const MyCoursesPage(),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(_loadFonts);

  for (final brightness in Brightness.values) {
    testWidgets('我的课程与一门课（${brightness.name}）', (tester) async {
      await _show(tester, brightness: brightness);
      // 截止早的在前；没有课程的不在这里。
      final titles = ['实验 4 查询分析', '小组汇报材料', '期末论文'];
      final ys = [for (final t in titles) tester.getTopLeft(find.text(t)).dy];
      expect(ys, [...ys]..sort());
      expect(find.text('创新项目报名'), findsNothing);
      expect(find.text('明天'), findsOneWidget);
      expect(find.text('1 项作业'), findsNWidgets(3));
      expect(find.text('周二 第 7–8 节'), findsOneWidget);
      await _shot(tester, 'home-${brightness.name}');

      await tester.tap(find.text('周二 第 7–8 节'));
      await tester.pumpAndSettle();
      expect(find.text('周二 第 7–8 节，明德新闻楼 0302'), findsOneWidget);
      expect(find.text('期末论文'), findsOneWidget);
      expect(find.text('小组汇报材料'), findsNothing);
      expect(find.text('填写课程反馈问卷'), findsOneWidget);
      expect(find.text('归还借阅的图书'), findsNothing);
      expect(find.text('课堂汇报材料'), findsOneWidget);
      expect(find.text('期中论文评语'), findsOneWidget);
      expect(find.text('调查数据使用说明'), findsNothing);
      await _shot(tester, 'course-${brightness.name}');
    });
  }

  testWidgets('没有作业时说没有；添加面板有四种来路', (tester) async {
    await _show(tester, works: const []);
    expect(find.text('暂无作业'), findsOneWidget);
    await tester.tap(find.byTooltip('添加'));
    await tester.pumpAndSettle();
    for (final label in ['粘贴', '相册', '拍照', '或直接输入']) {
      expect(find.text(label), findsOneWidget);
    }
    await _shot(tester, 'add');

    // 输入的文字和粘贴的一样，交给识别：没设置模型时，核对面板说要先设置。
    await tester.enterText(find.byType(TextField), '周五交实验报告');
    await tester.pump();
    await tester.tap(find.byTooltip('添加').last);
    await tester.pumpAndSettle();
    expect(find.text('或直接输入'), findsNothing);
    expect(find.text('设置模型服务后，可将文字和图片整理为待办与日程。'), findsOneWidget);
  });

  testWidgets('邮箱连不上：说哪一个，可以重试', (tester) async {
    final mail = FakeMailClient([
      mailOf(1, '期中论文评语', _in(-32, 9), const ['见附件'], from: const MailPerson('liu@example.edu.cn', '刘敏')),
    ])
      ..failure = const MailUnreachable('imap', '');
    await _show(tester, mail: mail);
    await tester.tap(find.text('周二 第 7–8 节'));
    await tester.pumpAndSettle();
    expect(find.text('人大邮箱的邮件加载失败'), findsOneWidget);
    mail.failure = null;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('期中论文评语'), findsOneWidget);
    expect(find.textContaining('加载失败'), findsNothing);
  });
}
