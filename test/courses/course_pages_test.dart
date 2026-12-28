import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart' show webvpnSystem;
import 'package:rucgo/net/http_client.dart' show SecondFactorRequired;
import 'package:rucgo/net/webvpn.dart';
import 'package:rucgo/courses/obe_match.dart';
import 'package:rucgo/state/obe.dart';
import 'package:rucgo/systems/obe/obe.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/repeat.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/handin/handin.dart';
import 'package:rucgo/handin/handin_book.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/capabilities/capability.dart' show CapabilityError;
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/miniapp/page_opener.dart' show openHomework;
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/plugins/points.dart' show AppPages;
import 'package:rucgo/state/agenda.dart';
import 'package:rucgo/state/assistant_config.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/handin.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/ui/courses/my_courses_page.dart';
import 'package:rucgo/ui/courses/obe_pages.dart';
import 'package:rucgo/ui/handin/handin_page.dart';

import '../mail/fake_mail.dart';
import '../support/fills.dart';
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

ObeFile _doc(int n) =>
    ObeFile(id: '$n', name: '$n.讲义.pdf', path: '/index/common/documentDownload.html', at: _in(-n, 21));

final _obe = [
  ObeCourseContent(
    course: const ObeCourse(id: '2026aaaa', name: 'DBMS 2026'),
    outline: (course: '', teacher: '张孝'),
    homeworks: [
      ObeHomework(
          id: '31',
          title: '大作业',
          text: '实现选择、投影和连接三类算子，比较不同算法的执行时间。\n提交实验报告和源代码。',
          due: _in(5, 22),
          at: _in(-3, 18),
          finished: false,
          files: [const ObeFile(id: '77', name: '大作业说明.pdf', path: '/index/common/homeworkDownload.html')]),
      ObeHomework(id: '30', title: '实验 3', text: '', due: _in(-9, 22), finished: false),
      ObeHomework(id: '29', title: '实验 2', text: '', due: _in(-20, 22), finished: true),
    ],
    documents: [for (var i = 1; i <= 7; i++) _doc(i)],
  ),
  ObeCourseContent(
    course: const ObeCourse(id: '2026bbbb', name: '微服务与区块链-2026'),
    homeworks: [ObeHomework(id: '40', title: '合约实验', text: '', due: _in(4, 22), finished: false)],
  ),
  // 往期的课。
  ObeCourseContent(
    course: const ObeCourse(id: '2026cccc', name: '程序设计 2026'),
    homeworks: [ObeHomework(id: '50', title: '往期作业', text: '', due: DateTime(2026, 4, 1), finished: false)],
  ),
];

/// 登录着的 OBE，只记退出了几次。
class _Obe extends ObeAccountNotifier {
  int signOuts = 0;

  @override
  Future<ObeAccount?> build() async => const ObeAccount(number: '2026000000');

  @override
  Future<void> signOut() async {
    signOuts++;
    state = const AsyncData(null);
  }
}

Future<void> _show(WidgetTester tester,
    {List<Handin>? works, FakeMailClient? mail, Brightness brightness = Brightness.light, ObeAccount? account, Object? obeError, _Obe? obe}) async {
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
      obe != null
          ? obeAccountProvider.overrideWith(() => obe)
          : obeAccountProvider.overrideWithBuild((ref, _) async => account),
      obeContentProvider.overrideWith((ref) async {
        if (obeError != null) throw obeError;
        return account == null ? const [] : _obe;
      }),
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
        builder: fillsHost,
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
      expect(find.text('课堂汇报材料'), findsNothing);
      await tester.tap(find.text('已完成 2 项'));
      await tester.pumpAndSettle();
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
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('添加').last);
    await tester.pumpAndSettle();
    expect(find.text('或直接输入'), findsNothing);
    expect(find.text('设置模型服务后，可将文字和图片整理为待办与日程。'), findsOneWidget);
  });

  for (final brightness in Brightness.values) {
    testWidgets('接了 OBE：作业与课件归到课表里的课（${brightness.name}）', (tester) async {
      await _show(tester, brightness: brightness, account: const ObeAccount(number: '2026000000', password: 'x'));
      final titles = ['实验 4 查询分析', '小组汇报材料', '合约实验', '大作业', '期末论文'];
      final ys = [for (final t in titles) tester.getTopLeft(find.text(t)).dy];
      expect(ys, [...ys]..sort());
      // 交了的、往期课的都不在这里。
      for (final t in ['实验 2', '往期作业', '程序设计 2026']) {
        expect(find.text(t), findsNothing);
      }
      // 截止了没说清的在下面单列，可以就地标为已交。
      expect(tester.getTopLeft(find.text('实验 3')).dy, greaterThan(ys.last));
      expect(find.text('已截止'), findsOneWidget);
      expect(find.text('标为已交'), findsOneWidget);
      await _shot(tester, 'obe-home-${brightness.name}');
      await tester.tap(find.text('标为已交'));
      await tester.pumpAndSettle();
      expect(find.text('已截止'), findsNothing);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(find.text('已截止'), findsOneWidget);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
      await tester.pumpAndSettle();
      // 对不上课表的单独一门。
      expect(find.text('微服务与区块链-2026'), findsWidgets);
      expect(find.text('已登录'), findsOneWidget);
      await _shot(tester, 'obe-platform-${brightness.name}');

      await tester.tap(find.text('周一 第 1–2 节、周三 第 9–10 节'));
      await tester.pumpAndSettle();
      expect(find.text('大作业'), findsOneWidget);
      expect(find.text('合约实验'), findsNothing);
      // 截止了没交的留着，说不准是不是组员交了；交了的收起来。
      expect(find.textContaining('已截止，未提交'), findsOneWidget);
      expect(find.text('实验 2'), findsNothing);
      expect(find.text('5.讲义.pdf'), findsOneWidget);
      expect(find.text('6.讲义.pdf'), findsNothing);
      await _shot(tester, 'obe-course-${brightness.name}');
      await tester.tap(find.text('标为已交'));
      await tester.pumpAndSettle();
      expect(find.text('实验 3'), findsNothing);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(find.text('实验 3'), findsOneWidget);
      await tester.tap(find.text('标为已交'));
      await tester.pumpAndSettle();
      // 等提示条收走。
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('已完成 2 项'));
      await tester.pumpAndSettle();
      expect(find.text('已标记'), findsOneWidget);
      expect(find.text('已提交'), findsOneWidget);
      await _shot(tester, 'obe-done-${brightness.name}');
      await tester.ensureVisible(find.text('全部 7 个'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部 7 个'));
      await tester.pumpAndSettle();
      expect(find.text('7.讲义.pdf'), findsOneWidget);

      await tester.ensureVisible(find.text('大作业'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('大作业'));
      await tester.pumpAndSettle();
      expect(find.textContaining('提交实验报告和源代码。'), findsOneWidget);
      expect(find.text('大作业说明.pdf'), findsOneWidget);
      expect(find.text('未提交').hitTestable(), findsOneWidget);
      expect(find.text('前往 OBE 提交'), findsOneWidget);
      await _shot(tester, 'obe-work-${brightness.name}');
      await tester.tap(find.text('标为已交').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('已标记').hitTestable(), findsOneWidget);
      expect(find.text('在 OBE 中查看'), findsOneWidget);
    });
  }

  const signedIn = ObeAccount(number: '2026000000', password: 'x');

  testWidgets('应用往作业、待办、课件里放东西', (tester) async {
    await installFills(tester);
    await _show(tester, account: signedIn);
    // 五项没交的，一项截止了的。
    await expectFills(tester, 'courses-home', n: 6);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
    await tester.pumpAndSettle();
    await tester.tap(find.text('周一 第 1–2 节、周三 第 9–10 节'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已完成 1 项'));
    await tester.pumpAndSettle();
    // 没交的两项、截止了的、交了的，与五个课件。
    await expectFills(tester, 'courses-obe', n: 9);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('周二 第 7–8 节'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已完成 2 项'));
    await tester.pumpAndSettle();
    // 没交的、交了的两项，与一件待办。
    await expectFills(tester, 'courses-handin', n: 4);
  });

  testWidgets('应用改作业、课件的名字，在作业的页面里加一行', (tester) async {
    await installFills(tester, source: '''
wrap('courses.homework@1', (h, Original) => globalThis.h(Original, { title: h.source + '｜' + h.course + '｜' + h.courseId + '｜' + h.done + '｜' + (h.text ?? '无') }));
wrap('courses.file@1', (f, Original) => h(Original, { name: f.course + f.name }));
wrap('courses.homework.detail@1', (x, Original) => h(Original, null, h('Row', { title: '计时', value: x.id + (x.text ? '有原文' : '') })));
''');
    await _show(tester, account: signedIn);
    expect(find.text('obe｜数据库系统｜数据库系统01班｜false｜无'), findsNWidgets(2));
    expect(find.text('handin｜传播学概论｜传播学概论01班｜false｜无'), findsOneWidget);
    // 课表里没有的课不给编号。
    expect(find.text('obe｜微服务与区块链-2026｜undefined｜false｜无'), findsOneWidget);
    await tester.tap(find.text('obe｜数据库系统｜数据库系统01班｜false｜无').first);
    await tester.pumpAndSettle();
    expect(find.text('大作业'), findsOneWidget);
    expect(find.text('obe:2026aaaa-31有原文'), findsOneWidget);
    await shotFills(tester, 'homework-page');
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
    await tester.pumpAndSettle();
    await tester.tap(find.text('周一 第 1–2 节、周三 第 9–10 节'));
    await tester.pumpAndSettle();
    expect(find.text('数据库系统1.讲义.pdf'), findsOneWidget);
  });

  testWidgets('应用换掉平台作业的整页', (tester) async {
    await installPage(tester, AppPages.homework, (work) => Scaffold(body: Text('我的${work.title}\n${work.text}')));
    await _show(tester, account: signedIn);
    await tester.tap(find.text('大作业'));
    await tester.pumpAndSettle();
    expect(find.textContaining('提交实验报告和源代码。'), findsOneWidget);
    expect(find.text('前往 OBE 提交'), findsNothing);
  });

  testWidgets('应用按编号打开一项作业；没有的报错', (tester) async {
    await _show(tester, account: signedIn);
    final context = tester.element(find.byType(MyCoursesPage));
    unawaited(openHomework(context, 'handin:hd_1'));
    await tester.pumpAndSettle();
    expect(find.byType(HandinPage), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    unawaited(openHomework(context, 'obe:2026aaaa-31'));
    await tester.pumpAndSettle();
    expect(find.byType(ObeHomeworkPage), findsOneWidget);
    for (final id in ['handin:none', 'td_1', null]) {
      await expectLater(openHomework(context, id), throwsA(isA<CapabilityError>()), reason: '$id');
    }
  });

  testWidgets('没登录 OBE：从「课程平台」去登录；没填不发请求', (tester) async {
    await _show(tester);
    await tester.tap(find.text('未登录'));
    await tester.pumpAndSettle();
    expect(find.text('登录 OBE'), findsOneWidget);
    await _shot(tester, 'obe-signin');
    await tester.enterText(find.byType(TextField).first, '2026000000');
    await tester.tap(find.text('登录'));
    await tester.pumpAndSettle();
    expect(find.text('请填写密码'), findsOneWidget);
  });

  testWidgets('登录 OBE：键盘上「下一步」到密码，按「完成」才登录；离开输入框不算', (tester) async {
    await _show(tester);
    await tester.tap(find.text('未登录'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '2026000000');
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField).last).focusNode!.hasFocus, isTrue);
    expect(find.text('请填写密码'), findsNothing);

    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pumpAndSettle();
    expect(find.text('请填写密码'), findsNothing);

    await tester.showKeyboard(find.byType(TextField).last);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('请填写密码'), findsOneWidget);
  });

  testWidgets('退出 OBE：先确认，退出后说一声', (tester) async {
    final obe = _Obe();
    await _show(tester, obe: obe);
    Future<void> open() async {
      final context = tester.element(find.byType(MyCoursesPage));
      unawaited(openObeAccount(context, const ObeAccount(number: '2026000000')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('退出登录'));
      await tester.pumpAndSettle();
    }

    await open();
    expect(find.text('将清除 OBE 的登录状态与已保存的密码，再次使用需重新登录。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(obe.signOuts, 0);

    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出登录').last);
    await tester.pumpAndSettle();
    expect(obe.signOuts, 1);
    expect(find.text('已退出 OBE'), findsOneWidget);
  });

  testWidgets('OBE 要重新登录、取不到，各有各的说法', (tester) async {
    await _show(tester,
        account: const ObeAccount(number: '2026000000', expired: true), obeError: const ObeSignInRequired());
    expect(find.text('需要重新登录'), findsOneWidget);
    expect(find.text('OBE 加载失败'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await _show(tester, account: const ObeAccount(number: '2026000000'), obeError: StateError('x'));
    expect(find.text('OBE 加载失败'), findsOneWidget);
    // 别的照常显示。
    expect(find.text('期末论文'), findsOneWidget);
  });

  testWidgets('在校外要先过学校的验证：说清楚，给去验证', (tester) async {
    await _show(tester,
        works: const [],
        account: const ObeAccount(number: '2026000000'),
        obeError: SecondFactorRequired(webvpnSystem, WebVpn.signIn, WebVpn.signIn));
    expect(find.text('在校外使用 OBE，需先完成统一身份认证'), findsOneWidget);
    expect(find.text('去验证'), findsOneWidget);
    // 没取到时不说没有作业。
    expect(find.text('暂无作业'), findsNothing);
    await _shot(tester, 'obe-gateway');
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
