// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/plugin_ui_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/js_plugin.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/state/plugins.dart' show demoTimetablePluginSource;
import 'package:rucgo/systems/graduate/course_tints.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/ui/timetable/timetable_page.dart';

Timetable _timetable() => Timetable.fromJson(
  timetableBody(asJsonObject(File('test/fixtures/timetable.json').readAsStringSync())),
  const Term(code: '20261', name: '2026-2027学年 第一学期'),
);

class _Rebuild extends StatefulWidget {
  const _Rebuild({super.key, required this.builder});

  final WidgetBuilder builder;

  @override
  State<_Rebuild> createState() => _RebuildState();
}

class _RebuildState extends State<_Rebuild> {
  void again() => setState(() {});

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

JsPlugin _plugin(JsHost host, String source, {String id = 'demo'}) =>
    JsPlugin(id: id, source: source, codecs: const {}, wraps: {agendaLesson.name}, host: host);

final _shots = Platform.environment['PLUGIN_SHOTS'];

Future<void> _fonts() async {
  Future<void> load(String family, String path) async {
    final f = File(path);
    if (!f.existsSync()) return;
    await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())))).load();
  }

  await load('Roboto', '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc');
  await load('Manrope', 'assets/fonts/Manrope.ttf');
  final sdk = Platform.environment['FLUTTER_ROOT'];
  if (sdk != null) await load('MaterialIcons', '$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
}

void main() {
  late Kernel kernel;
  late JsHost host;
  final timetable = _timetable();
  final tints = const CourseTints.empty().reconcile([
    for (final course in timetable.courses) course.classCode,
  ], slotCount: CoursePalette.count);

  setUp(() {
    kernel = Kernel();
    host = JsHost();
  });
  tearDown(() => host.dispose());

  Future<void> pump(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        builder: (context, child) => RepaintBoundary(
          key: const ValueKey('shot'),
          child: PluginHost(kernel: kernel, child: child!),
        ),
        home: Scaffold(body: SingleChildScrollView(child: page)),
      ),
    );
    await tester.pumpAndSettle();
  }

  Widget grid() => TimetableGrid(
    timetable: timetable,
    tints: tints,
    notes: const CalendarNotes.empty(),
    week: 1,
    onWeek: (_) {},
    onTap: (_) {},
  );

  final early = [
    for (final m in [for (var d = 1; d <= 7; d++) ...timetable.on(week: 1, weekday: d)])
      if (m.fromPeriod <= 2) m,
  ];

  testWidgets('装上插件：早八的课块多一个标签，撤掉就回原样', (tester) async {
    await pump(tester, grid());
    expect(find.text('早八'), findsNothing);
    expect(early, isNotEmpty);

    final plugin = _plugin(host, demoTimetablePluginSource);
    await tester.runAsync(() => kernel.install(plugin));
    await tester.pumpAndSettle();
    expect(find.text('早八'), findsNWidgets(early.length));
    // 原来的课块还在（Original 画成原生组件）。
    expect(find.text(timetable.courseOf(early.first).courseName), findsWidgets);

    await tester.runAsync(() => kernel.uninstall(plugin.id));
    await tester.pumpAndSettle();
    expect(find.text('早八'), findsNothing);
  });

  testWidgets('插件出错：这一块画原样，连着 3 次就停用', (tester) async {
    await pump(tester, grid());
    final plugin = _plugin(host, "wrap('agenda.lesson@1', (p, Original) => { throw new Error('坏了'); })");
    await tester.runAsync(() => kernel.install(plugin));
    await tester.pumpAndSettle();
    expect(find.text(timetable.courseOf(early.first).courseName), findsWidgets);
    expect(kernel.isActive(plugin.id), isFalse);
  });

  testWidgets('偶尔出错：中间画好过就重新数，不停用；别处画好不抵这一处的错', (tester) async {
    final plugin = _plugin(host, '''
wrap('agenda.lesson@1', (p, Original) => { if (p.name.startsWith('坏')) throw new Error('坏了'); return h(Original); });''');
    await tester.runAsync(() => kernel.install(plugin));
    Future<void> show(String name) => pump(
      tester,
      PluginWrap(
        point: agendaLesson,
        data: LessonProps(name: name, room: '', teachers: '', weekday: 1, fromPeriod: 1, toPeriod: 2),
        child: Text(name),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await show('坏$i');
      await show('好$i');
    }
    expect(kernel.isActive(plugin.id), isTrue);
    for (var i = 0; i < Kernel.maxConsecutiveErrors; i++) {
      expect(kernel.isActive(plugin.id), isTrue);
      kernel.reportSuccess(plugin, at: 'agenda.event@1');
      await show('坏了$i');
    }
    await tester.pumpAndSettle();
    expect(kernel.isActive(plugin.id), isFalse);
  });

  testWidgets('两个应用往同一处放：依次排开，各改各的都在；什么都没加的不占位置', (tester) async {
    await tester.runAsync(() async {
      await kernel.install(_plugin(host, "wrap('agenda.lesson@1', (l, O) => h(O, { name: '改名' }, h('Original.BelowInfo', null, h('Text', { text: '甲' }))))", id: 'a'));
      await kernel.install(_plugin(host, "wrap('agenda.lesson@1', (l, O) => h(O, { dimmed: true }, h('Original.BelowInfo', null, h('Text', { text: '乙' + l.name })), h('Original.AfterTitle', null, false)))", id: 'b'));
    });
    await pump(tester, grid());
    final first = find.text('甲').first, second = find.text('乙改名').first;
    expect(find.text('甲').evaluate().length, find.text('乙改名').evaluate().length);
    expect(tester.getTopLeft(second).dy, greaterThan(tester.getTopLeft(first).dy));
    expect(find.text('改名'), findsWidgets);
    final item = tester.widget<PluginWrap<LessonProps>>(find.ancestor(of: first, matching: find.byType(PluginWrap<LessonProps>)).first);
    expect(item.point, agendaLesson);
    expect(find.byType(Badge), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('build 耗时：没插件 / 装了插件（第一次算）/ 装了插件（记住的结果）', (tester) async {
    final key = GlobalKey<_RebuildState>();
    await pump(tester, _Rebuild(key: key, builder: (_) => grid()));

    Future<int> rebuild(int n) async {
      final sw = Stopwatch()..start();
      for (var i = 0; i < n; i++) {
        key.currentState!.again();
        await tester.pump();
      }
      return sw.elapsedMicroseconds ~/ n;
    }

    await rebuild(20);
    final none = await rebuild(100);
    final plugin = _plugin(host, demoTimetablePluginSource);
    await tester.runAsync(() => kernel.install(plugin));
    final sw = Stopwatch()..start();
    await tester.pump();
    final first = sw.elapsedMicroseconds;
    await rebuild(20);
    final hit = await rebuild(100);
    final blocks = [for (var d = 1; d <= 7; d++) ...timetable.on(week: 1, weekday: d)].length;
    // ignore: avoid_print
    print('周网格 $blocks 块课：重建一次 没插件 $none µs；装上后第一次 $first µs；之后（记住的结果） $hit µs');
  });

  testWidgets('build 耗时：100 个包装点', (tester) async {
    final key = GlobalKey<_RebuildState>();
    var round = 0;
    var vary = false;
    List<LessonProps> items() => [
      for (var i = 0; i < 100; i++)
        LessonProps(
          name: '课$i',
          room: vary ? '教$i-${round++}' : '教$i',
          teachers: '',
          weekday: i % 7 + 1,
          fromPeriod: i % 6 + 1,
          toPeriod: i % 6 + 2,
        ),
    ];
    await pump(
      tester,
      _Rebuild(
        key: key,
        builder: (_) => Column(
          children: [
            for (final p in items())
              SizedBox(
                height: 60,
                child: PluginWrap(point: agendaLesson, data: p, child: Text(p.name)),
              ),
          ],
        ),
      ),
    );
    Future<int> rebuild(int n) async {
      final sw = Stopwatch()..start();
      for (var i = 0; i < n; i++) {
        key.currentState!.again();
        await tester.pump();
      }
      return sw.elapsedMicroseconds ~/ n;
    }

    await rebuild(30);
    final none = await rebuild(200);
    // 读教室：数据一变就得重新调 JS。
    const roomBadge =
        "wrap('agenda.lesson@1', (p, Original) => h('Stack', { dir: 'column', gap: 'xs' }, h(Original, { flex: 1 }), h('Badge', { text: p.room })))";
    final rooms = _plugin(host, roomBadge);
    await tester.runAsync(() => kernel.install(rooms));
    final sw = Stopwatch()..start();
    await tester.pump();
    final first = sw.elapsedMicroseconds;
    await rebuild(30);
    final hit = await rebuild(200);
    vary = true;
    await rebuild(30);
    final miss = await rebuild(100);
    // ignore: avoid_print
    print('100 个包装点重建一次：没插件 $none µs；装上后第一次 $first µs；记住的结果 $hit µs；数据每次都变（100 次 JS）$miss µs');
    // 机器忙时本线程可能连着超时被挪到后台，这里只量不断言。
  });

  testWidgets('截图', (tester) async {
    if (_shots == null) return;
    await _fonts();
    Future<void> shot(String name) async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$_shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
      });
    }

    final day = early.first.weekday;
    Widget dayView() => TimetableDayView(
      timetable: timetable,
      tints: tints,
      notes: const CalendarNotes.empty(),
      week: 1,
      weekday: day,
      onWeekday: (_) {},
      onTap: (_) {},
    );
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    for (final (name, page) in [('grid', grid), ('day', dayView)]) {
      await pump(tester, page());
      await shot('$name-before');
      final plugin = _plugin(host, demoTimetablePluginSource, id: 'demo-$name');
      await tester.runAsync(() => kernel.install(plugin));
      await tester.pumpAndSettle();
      await shot('$name-after');
      await tester.runAsync(() => kernel.uninstall(plugin.id));
    }
  });
}
