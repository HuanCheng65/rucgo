/// 过程的时间线：同样的查询并成一条、代码里调的写成它办的事、点开看教室号、思考与代码。
/// TRACE_SHOTS=目录 FLUTTER_ROOT=… 出截图。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/campus/session.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/citations.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/views.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/builtin/ally/ui/ally_item.dart' show showTrace;
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/reply_archive.dart';
import 'package:rucgo/ui/assistant/citation_views.dart' show CiteMark;
import 'package:rucgo/ui/assistant/step_timeline.dart';
import 'package:rucgo/ui/assistant/trace_groups.dart';

final _shots = Platform.environment['TRACE_SHOTS'];
final _today = DateUtils.dateOnly(DateTime.now());

ThoughtItem _thought(int seconds, String text) => ThoughtItem(text: text, started: _today, elapsed: Duration(seconds: seconds));

StepView _step(String id, StepTopic topic, {String name = 'x', String arguments = '{}', ToolOutput? output, Object? error, bool done = false}) =>
    StepView(
      call: ToolCall(id: id, name: name, arguments: arguments),
      topic: topic,
      retryable: true,
      writes: done,
      run: ToolRun(content: '', output: output, failure: error == null ? null : '没取到', error: error, done: done),
    );

const _code = '''
const out = {};
for (const period of [4, 5, 6, 7, 8]) {
  out[period] = await tools.classroom_free({building: '立德楼', period, date: '2026-12-25'});
}
return out;''';

Finding _rooms(String name, String time, List<String> rooms) =>
    Finding(name, note: time, kind: DataKind.classrooms, count: rooms.length, details: rooms);

StepView _period(int n, [Finding? found]) => _step(
      'c2~$n',
      ClassroomsTopic(_today, building: '立德楼', period: n),
      name: 'classroom_free',
      output: found == null ? null : ToolOutput(data: null, found: [found]),
      error: found == null ? const HttpException('x') : null,
    );

/// 先加载工具，再用一段代码连着查五个大节，最后一个没查到。
final _roomsTrace = <TraceItem>[
  _thought(4, 'User asks for empty classrooms at 立德楼 in the evening today. Need to find parameters via find_tools.'),
  _step('c1', const FindToolsTopic('空教室'), output: const ToolOutput(data: null, found: [Finding('classroom_free')])),
  _thought(2, 'Loop over the periods in run_code.'),
  _step('c2', const CodeTopic('查今晚空教室'), arguments: jsonEncode({'title': '查今晚空教室', 'code': _code}), output: const ToolOutput(data: null)),
  _period(4, _rooms('第四大节', '12:00–13:30', [for (var i = 0; i < 29; i++) '${201 + i}'])),
  _period(5, _rooms('第五大节', '16:00–17:30', ['304', '403', '502'])),
  _period(6, _rooms('第六大节', '18:00–19:30', ['304', '709', '712', '802', '810', '1015'])),
  _period(7, _rooms('第七大节', '19:40–21:10', const [])),
  _period(8),
  _thought(3, 'Evening = 第六大节 and 第七大节.'),
];

PageItem _page(String title) => PageItem(CampusPage(url: Uri.parse('https://x.ruc.edu.cn/${title.hashCode}'), title: title));

StepView _read(String id, String title) => _step(
      'r$id',
      CampusReadTopic(title),
      name: 'campus_read',
      output: ToolOutput(data: {'id': id}, items: {id: _page(title)}),
    );

final _webTrace = <TraceItem>[
  _thought(3, 'Search first.'),
  _step('s', const CampusSearchTopic('创新学分认定'), output: const ToolOutput(data: null, counts: {DataKind.notices: 8})),
  _read('n_1', '2026 年秋季学期创新学分认定通知'),
  _read('n_2', '创新学分认定办法（2025 年修订）'),
  _read('n_1', '2026 年秋季学期创新学分认定通知'),
  _step('r3', const CampusReadTopic('本科生成绩单自助打印说明'), name: 'campus_read', error: const HttpException('x')),
];

final _bookTrace = <TraceItem>[
  const NoteItem('我先看看周五有哪些研讨室。'),
  _step(
    'a',
    SpacesTopic(_today),
    output: const ToolOutput(data: null, found: [
      Finding('图书馆', kind: DataKind.spaces, count: 2, details: ['A302', 'A305']),
      Finding('立德公寓', kind: DataKind.spaces, count: 0),
    ]),
  ),
  _step('b', const FinanceTopic(), error: const ArchivedFailure('连不上 reserve.ruc.edu.cn · 连接超时')),
  _step('d', const SpaceBookTopic('A302'), output: const ToolOutput(data: null), done: true),
];

void main() {
  setUpAll(() async {
    if (_shots == null) return;
    Future<ByteData> read(String path) => File(path).readAsBytes().then(ByteData.sublistView);
    for (final family in ['Roboto', 'Manrope', 'monospace']) {
      await (FontLoader(family)..addFont(read(Platform.environment['SHOTS_FONT']!))).load();
    }
    await (FontLoader('MaterialIcons')..addFont(
          read('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
        ))
        .load();
  });

  Future<void> open(WidgetTester tester, List<TraceItem> trace, {Brightness brightness = Brightness.light, String said = ''}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final known = {for (final s in trace.whereType<StepView>()) ...?s.run?.output?.items};
    await tester.pumpWidget(RepaintBoundary(
      key: const Key('shot'),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(brightness),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showTrace(
                  context,
                  ReplyTurn(trace: trace, status: ReplyStatus.done, elapsed: const Duration(seconds: 18)),
                  citations: Citations.of('认定办法[n_1]，另见[n_2]', (id) => known[id]),
                  said: said,
                ),
                child: const Text('看'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('看'));
    await tester.pumpAndSettle();
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (_shots == null) return;
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final bytes = await image.toByteData(format: ImageByteFormat.png);
      await File('$_shots/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  testWidgets('一段代码查五个大节：写成一件事，一行一节，点开看教室号', (tester) async {
    await open(tester, _roomsTrace);
    expect(find.text('18 秒'), findsOneWidget);
    expect(find.text('思考 4 秒'), findsOneWidget);
    expect(find.text('加载工具：查空闲教室'), findsOneWidget);
    expect(find.text('立德楼今天的空教室'), findsOneWidget);
    expect(find.text('查今晚空教室'), findsNothing);
    expect(find.text('29 间'), findsOneWidget);
    expect(find.text('没有空闲'), findsOneWidget);
    expect(find.text('第八大节'), findsOneWidget);
    expect(find.text('没有查到'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(find.textContaining('User asks'), findsNothing);
    await shot(tester, 't1-rooms');

    await tester.tap(find.text('6 间'));
    await tester.pumpAndSettle();
    expect(find.text('1015'), findsOneWidget);
    await shot(tester, 't2-open');
    await tester.tap(find.text('6 间'));
    await tester.tap(find.text('思考 4 秒'));
    await tester.pumpAndSettle();
    expect(find.text('1015'), findsNothing);
    expect(find.textContaining('User asks'), findsOneWidget);
    await shot(tester, 't3-thought');
    await tester.tap(find.text('思考 4 秒'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('代码'));
    await tester.tap(find.text('代码'));
    await tester.pumpAndSettle();
    expect(find.textContaining('tools.classroom_free'), findsOneWidget);
    await shot(tester, 't4-code');
    expect(tester.takeException(), isNull);
  });

  testWidgets('读过的网页一行一个，同一页只列一次，带来源号', (tester) async {
    await open(tester, _webTrace);
    expect(find.text('读了 2 个网页'), findsOneWidget);
    expect(find.text('2026 年秋季学期创新学分认定通知'), findsOneWidget);
    expect(find.byType(CiteMark), findsNWidgets(2));
    expect(find.text('没有读到'), findsOneWidget);
    await shot(tester, 't5-web');
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('办成的是勾，整件没查到的写原因（${brightness.name}）', (tester) async {
      await open(tester, _bookTrace, brightness: brightness);
      expect(find.text('2 处'), findsOneWidget);
      expect(find.text('连不上 reserve.ruc.edu.cn · 连接超时'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_outline_rounded), findsOneWidget);
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
      await shot(tester, 't6-book-${brightness.name}');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('直接写的字与发出的重复时不列', (tester) async {
    await open(tester, _bookTrace, said: '我先看看周五有哪些研讨室。');
    expect(find.textContaining('我先看看'), findsNothing);
  });

  testWidgets('普通对话里给「重试」：没查到的几步各重取一次', (tester) async {
    final again = <String>[];
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(body: SingleChildScrollView(child: StepTimeline(trace: _roomsTrace, onRetry: again.add))),
    ));
    await tester.tap(find.text('重试'));
    expect(again, ['c2~8']);
  });

  test('代码里调了几种工具：一种一组，都在这段代码下面', () {
    final entries = traceEntries([
      _step('c', const CodeTopic('安排周五')),
      _step('c~1', const GradesTopic()),
      _step('c~2', const FinanceTopic()),
      _step('c~3', const GradesTopic()),
    ]);
    final work = entries.single as WorkEntry;
    expect([for (final g in work.groups) g.steps.length], [2, 1]);
  });

  test('结果行与办成没有，记进对话记录再读回都在', () {
    final trace = [_period(4, _rooms('第四大节', '12:00–13:30', ['203'])), _bookTrace.last];
    final json = archiveReply(
      ReplyTurn(trace: trace, status: ReplyStatus.done),
      l10n: lookupL10n(const Locale('zh')),
      cards: const [],
      putImage: (_, _) {},
    );
    final back = restoreReply(jsonDecode(jsonEncode(json)) as Map<String, dynamic>, cards: const [], images: const {})!;
    final found = back.steps.first.run!.output!.found.single;
    expect((found.label, found.note, found.count, found.details.single), ('第四大节', '12:00–13:30', 1, '203'));
    expect((back.steps.first.topic as ClassroomsTopic).building, '立德楼');
    expect([for (final s in back.steps) s.run!.done], [false, true]);
  });
}
