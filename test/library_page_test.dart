import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/design/components.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/library.dart';
import 'package:rucgo/systems/library/library.dart';
import 'package:rucgo/systems/library/library_repository.dart';
import 'package:rucgo/ui/library/library_history_page.dart';
import 'package:rucgo/ui/library/library_page.dart';
import 'package:rucgo/ui/library/library_search_page.dart';

import 'support/sign_in.dart';
import 'support/reminders.dart';

/// 给了目录就把各屏存成图片：`--dart-define=shots=/tmp/x`。`font` 是一份中文字体。
const _shots = String.fromEnvironment('shots');
const _font = String.fromEnvironment('font');

final _today = () {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day);
}();

DateTime _in(int days) => DateTime(_today.year, _today.month, _today.day + days);

LibraryLoan _loan(String id, String title, int days, {int period = 56, int renewals = 0}) => LibraryLoan(
      loanId: id,
      recordId: id,
      title: title,
      rawTitle: title,
      author: '作者',
      borrowed: _in(days - period),
      due: _in(days),
      renewals: renewals,
    );

const _book = LibraryBook(
  recordId: 'zs',
  title: '置身事内',
  subtitle: '中国政府与经济发展',
  author: '兰小欢',
  publisher: '上海人民出版社',
  year: '2021',
  isbn: '978-7-208-17133-6',
  pages: '330 页',
  price: '65.00',
  subject: '行政管理部门',
  classNo: 'D630.1',
  summary: '从地方政府的收支、土地、投资和债务讲起，说明政府如何参与经济运行，再用这些机制解释城市化、工业化、房价、'
      '地区差异、债务风险和国际贸易等宏观现象。全书语言通俗，结合理论与现实说明中国经济的运行方式，适合没有经济学基础的读者。',
);

LibraryCopy _copy(String campus, String area, CopyState state, {String shelf = '', DateTime? due}) =>
    LibraryCopy(campus: campus, area: area, shelf: shelf, callNo: 'D630.1/635', state: state, due: due);

class _Library implements LibraryRepository {
  List<LibraryLoan> borrowed = [
    _loan('zs', '置身事内', 1, period: 14),
    _loan('ml', '机器学习', 15),
    _loan('xf', '张明楷刑法学讲义', 29, renewals: 1),
    _loan('wl', '万历十五年（增补本）', 47),
  ];
  Object? loansError;
  Object? renewError;
  int renewals = 0;
  final signIn = SignInDone();

  /// 给了就等它完成，第二页才失败。
  Completer<void>? pageTwo;
  final searched = <(String, LibraryCampus?, int)>[];

  @override
  Future<LibraryLoans> loans() async {
    if (loansError case final error?) throw error;
    return LibraryLoans(loans: borrowed, remaining: 30 - borrowed.length);
  }

  @override
  Future<void> renew(LibraryLoan loan) async {
    renewals++;
    if (renewError case final error?) {
      if (error is SessionExpired) signIn.expect = signIn.count == 0;
      throw error;
    }
    borrowed = [
      for (final l in borrowed)
        if (l.loanId == loan.loanId) _loan(l.loanId, l.title, 14, period: 14, renewals: 1) else l,
    ];
  }

  @override
  Future<LibraryFound> search(String keyword, {LibraryCampus? campus, int page = 1}) async {
    searched.add((keyword, campus, page));
    if (page > 1 && pageTwo != null) {
      final waiting = pageTwo!;
      pageTwo = null;
      await waiting.future;
      throw const SocketException('没网');
    }
    if (keyword == '没有') return const LibraryFound(books: [], next: null);
    return LibraryFound(
      books: page > 1
          ? const [LibraryBook(recordId: 'p2', title: '第二页的书')]
          : const [_book, LibraryBook(recordId: 'lib', title: '乡土中国', author: '费孝通', publisher: '重庆出版社', year: '2025')],
      next: page > 1 ? null : 2,
    );
  }

  @override
  Future<List<LibraryCopy>> copies(String recordId) async => switch (recordId) {
        'zs' => [
            _copy('中关村校区', '中文新书区', CopyState.lent, due: _in(75)),
            _copy('中关村校区', '中文库本区', CopyState.reference, shelf: '三层中文库本1区12排13架'),
            _copy('中关村校区', '中文图书区', CopyState.available, shelf: '二层中文图书4区20排10架'),
            _copy('中关村校区', '中文图书区', CopyState.available, shelf: '二层中文图书4区20排10架'),
            _copy('苏州校区', '中文图书区', CopyState.available),
          ],
        'lib' => [_copy('中关村校区', '中文库本区', CopyState.reference)],
        _ => const [],
      };

  @override
  Future<LibraryBook> detail(LibraryBook known) async => known.recordId == 'zs' ? _book : known;

  @override
  Future<LibraryBookNotes> notes(LibraryBook book) async => book.recordId == 'zs'
      ? const LibraryBookNotes(contents: ['前言 从了解现状开始', '上篇 微观机制', '第一章 地方政府的权力与事务', '第二章 财税与政府行为', '第三章 政府投融资与债务'])
      : LibraryBookNotes.none;

  @override
  Future<LibraryReturned> history({int page = 1}) async => LibraryReturned(total: 3, loans: [
        for (final (title, from, to) in [
          ('经济学原理', DateTime(2026, 11, 3), DateTime(2026, 11, 28)),
          ('万历十五年（增补本）', DateTime(2026, 9, 14), DateTime(2026, 10, 30)),
          ('乡土中国', DateTime(2026, 9, 8), DateTime(2026, 10, 12)),
        ])
          LibraryLoan(loanId: title, recordId: title, title: title, borrowed: from, returned: to),
      ]);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不该用到 ${invocation.memberName}');
}

Future<void> _loadFonts() async {
  Future<void> load(String family, String path) =>
      (FontLoader(family)..addFont(Future.value(ByteData.sublistView(File(path).readAsBytesSync())))).load();
  await load('Roboto', _font);
  await load('Manrope', 'assets/fonts/Manrope.ttf');
  await load('MaterialIcons',
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
}

void main() {
  late _Library library;
  late MemoryPrefs prefs;

  Future<void> show(WidgetTester tester, Widget page, {Brightness brightness = Brightness.light}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    if (_shots.isNotEmpty) await _loadFonts();
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        preferencesProvider.overrideWithValue(prefs),
        libraryRepositoryProvider.overrideWithValue(library),
        reminderSchedulerProvider.overrideWithValue(ReminderScheduler(
          port: FakeNotifications(),
          settings: ReminderSettings(prefs),
          locale: () => const Locale('zh'),
        )),
      ],
      child: RepaintBoundary(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          theme: rucTheme(brightness),
          navigatorObservers: [library.signIn],
          home: page,
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (_shots.isEmpty) return;
    await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byType(RepaintBoundary).first);
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  String day(int days) => '${_in(days).month}月${_in(days).day}日';

  setUp(() {
    library = _Library();
    prefs = MemoryPrefs();
  });

  testWidgets('在借：剩几天、哪天应还，续借过的不再能续；打开过就记下用过图书馆', (tester) async {
    await show(tester, const LibraryPage());
    expect(find.text('在借 4 本'), findsOneWidget);
    expect(find.text('还可借 26 本'), findsOneWidget);
    expect(find.text('${day(1)}应还'), findsOneWidget);
    expect(find.text('续借'), findsNWidgets(3));
    expect(find.text('已续借'), findsOneWidget);
    expect(prefs.values[LibraryKeys.used], isTrue);
    await shot(tester, 'home');
  });

  testWidgets('续借：确认框写明新旧日期，续完按重取到的日期说', (tester) async {
    await show(tester, const LibraryPage());
    await tester.tap(find.text('续借').first);
    await tester.pumpAndSettle();
    expect(find.text('《置身事内》的应还日期从今天重新计算，每本可续借 1 次。'), findsOneWidget);
    expect(find.text(day(1)), findsOneWidget);
    expect(find.text(day(14)), findsOneWidget);
    await shot(tester, 'renew');
    await tester.tap(find.text('续借').last);
    // 一路转圈到淡成「已续借」，途中不变回能点的「续借」。
    var spun = false;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final row = find.ancestor(of: find.text('置身事内'), matching: find.byType(RucGroupedItem));
      final spinning = find.descendant(of: row, matching: find.byType(CircularProgressIndicator)).evaluate().isNotEmpty;
      final offered = find.descendant(of: row, matching: find.text('续借')).evaluate().isNotEmpty;
      if (spun && !spinning) expect(offered, isFalse);
      spun |= spinning;
    }
    await tester.pumpAndSettle();
    expect(find.text('已续借至 ${day(14)}'), findsOneWidget);
    expect(find.text('已续借'), findsNWidgets(2));
    await shot(tester, 'renewed');
  });

  testWidgets('续借被拒：说图书馆给的原因', (tester) async {
    library.renewError = LibraryRefused('该书已有读者预约');
    await show(tester, const LibraryPage());
    await tester.tap(find.text('续借').at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('续借').last);
    await tester.pumpAndSettle();
    expect(find.text('无法续借'), findsOneWidget);
    expect(find.text('该书已有读者预约'), findsOneWidget);
    await shot(tester, 'fail');
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    expect(find.text('续借'), findsNWidgets(3));
  });

  testWidgets('没登录：检索的入口还在', (tester) async {
    library.loansError = SessionExpired(librarySystem, librarySystem.probe, librarySystem.probe);
    await show(tester, const LibraryPage());
    expect(find.text('书名、作者或 ISBN'), findsOneWidget);
    expect(find.textContaining('登录'), findsWidgets);
    await shot(tester, 'signin');
  });

  testWidgets('逾期与今天到期', (tester) async {
    library.borrowed = [_loan('a', '乡土中国', -2), _loan('b', '机器学习', 0)];
    await show(tester, const LibraryPage());
    expect(find.text('${day(-2)}应还，已逾期'), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('续借'), findsOneWidget, reason: '逾期的不能续');
    await shot(tester, 'overdue');
  });

  testWidgets('检索：记住搜过的，写可借几本，换校区重搜，自动往后取；清除可以撤销', (tester) async {
    await show(tester, const LibrarySearchPage());
    await tester.enterText(find.byType(TextField), '置身事内');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('置身事内：中国政府与经济发展'), findsOneWidget);
    expect(find.text('可借 3 本'), findsOneWidget);
    expect(find.text('馆内阅览'), findsOneWidget);
    await shot(tester, 'results');

    // 快翻到底时自己取下一页，不用点。
    expect(find.text('第二页的书'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);

    await tester.tap(find.text('苏州'));
    await tester.pumpAndSettle();
    expect(library.searched, contains(('置身事内', LibraryCampus.suzhou, 1)));
    expect(find.text('可借 1 本'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(find.text('最近搜索'), findsOneWidget);
    expect(prefs.values[LibraryKeys.searches], ['置身事内']);
    await shot(tester, 'recent');
    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();
    expect(find.text('最近搜索'), findsNothing);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(prefs.values[LibraryKeys.searches], ['置身事内']);

    await tester.enterText(find.byType(TextField), '没有');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('无匹配的图书'), findsOneWidget);
  });

  testWidgets('翻页途中换了词：旧词的失败不算到新词头上', (tester) async {
    final waiting = library.pageTwo = Completer();
    await show(tester, const LibrarySearchPage());
    Future<void> search(String word) async {
      await tester.enterText(find.byType(TextField), word);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await search('旧词');
    expect(library.searched.last, ('旧词', null, 2));
    await search('新词');
    waiting.complete();
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsNothing);
    expect(find.textContaining('加载更多失败'), findsNothing);
    // 新词接着自己往后取。
    expect(library.searched.last, ('新词', null, 2));
    expect(find.text('第二页的书'), findsOneWidget);
  });

  testWidgets('续借时登录一直过期：只登录一次，照失败说明', (tester) async {
    library.renewError = SessionExpired(portalSystem, Uri(), Uri());
    await show(tester, const LibraryPage());
    await tester.tap(find.text('续借').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('续借').last);
    await tester.pumpAndSettle();
    expect((library.signIn.count, library.renewals), (1, 2));
    expect(find.textContaining('登录已过期'), findsOneWidget);
  });

  testWidgets('从在借点进详情：应还、简介、馆藏、目录、图书信息', (tester) async {
    await show(tester, const LibraryPage());
    await tester.tap(find.text('置身事内'));
    await tester.pumpAndSettle();
    expect(find.text('中国政府与经济发展'), findsOneWidget);
    expect(find.text('上海人民出版社，2021'), findsOneWidget);
    expect(find.text('中关村校区 中文图书区'), findsOneWidget);
    expect(find.text('可借 2 本'), findsOneWidget);
    await shot(tester, 'detail');
    await tester.tap(find.text('展开').first);
    await tester.pumpAndSettle();
    await tester.dragUntilVisible(find.text('在豆瓣中查看'), find.byType(Scrollable).last, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(find.text('第三章 政府投融资与债务'), findsNothing);
    expect(find.text('978-7-208-17133-6'), findsOneWidget);
    await shot(tester, 'detail-end');
    await tester.tap(find.text('展开'));
    await tester.pumpAndSettle();
    expect(find.text('第三章 政府投融资与债务'), findsOneWidget);
  });

  testWidgets('借阅历史按归还的月份分组', (tester) async {
    await show(tester, const LibraryHistoryPage());
    expect(find.text('2026年11月'), findsOneWidget);
    expect(find.text('2026年10月'), findsOneWidget);
    expect(find.text('11月3日 至 11月28日'), findsOneWidget);
    await shot(tester, 'history');
  });

  testWidgets('深色', (tester) async {
    await show(tester, const LibraryPage(), brightness: Brightness.dark);
    await shot(tester, 'home-dark');
    await tester.tap(find.text('置身事内'));
    await tester.pumpAndSettle();
    await shot(tester, 'detail-dark');
  }, skip: _shots.isEmpty);
}
