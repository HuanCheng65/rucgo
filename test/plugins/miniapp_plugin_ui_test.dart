// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/miniapp_plugin_ui_test.dart
//
// 迷你应用「早八」装进内核后的课表：界面线程那份画标签和提醒，点「不再提醒」交给后台那份，
// 存了数据后界面跟着变。PLUGIN_SHOTS=目录 出截图。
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

import 'dart:convert';

import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/points.dart';

import '../miniapp/example_apps.dart';

import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/miniapp/engine.dart';
import 'package:rucgo/plugins/miniapp_plugin.dart';
import 'package:rucgo/state/plugins.dart' show miniAppHookCodecs;
import 'package:rucgo/systems/graduate/course_tints.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/ui/timetable/timetable_page.dart';

Timetable _timetable() => Timetable.fromJson(
  timetableBody(asJsonObject(File('test/fixtures/timetable.json').readAsStringSync())),
  const Term(code: '20261', name: '2026-2027学年 第一学期'),
);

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
  setUp(allowExamples);

  final timetable = _timetable();
  final tints = const CourseTints.empty().reconcile([
    for (final course in timetable.courses) course.classCode,
  ], slotCount: CoursePalette.count);
  final runtime = File('assets/miniapp/runtime.js').readAsStringSync();
  final bundle = File('test/fixtures/miniapps/early.js').readAsStringSync();
  final manifest =
      jsonDecode(File('test/fixtures/miniapps/early.manifest.json').readAsStringSync()) as Map<String, Object?>;
  final early = [
    for (final m in [for (var d = 1; d <= 7; d++) ...timetable.on(week: 1, weekday: d)])
      if (m.fromPeriod <= 2) m,
  ];

  testWidgets('点「不再提醒」：后台那份存下，界面这份跟着去掉提醒和标签', (tester) async {
    final kernel = Kernel();
    final host = JsHost();
    var store = <String, Object?>{};
    late MiniAppHost background;
    await tester.runAsync(() async {
      background = await MiniAppHost.start(
        runtime: runtime,
        bundle: bundle,
        mount: false,
        capabilities: (name, args) async {
          final a = (args as Map?)?.cast<String, Object?>() ?? const {};
          if (name == 'store.get@1') return store[a['key']];
          if (name == 'store.set@1') {
            store = {...store, a['key']! as String: a['value']};
            CallerStores.changes.add((earlyApp.caller, store));
          }
          return null;
        },
      );
      await background.whenIdle();
      await kernel.install(
        MiniAppPlugin(
          app: earlyApp,
          manifest: manifest,
          code: () async => (runtime, bundle),
          snapshot: () async => store,
          host: host,
          points: miniAppWrapPoints,
          codecs: miniAppHookCodecs,
          send: (action) async => background.action(action),
        ),
      );
    });
    addTearDown(() {
      background.dispose();
      host.dispose();
    });

    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    if (_shots != null) await _fonts();
    Future<void> show(Widget page) async {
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

    Future<void> shot(String name) async {
      if (_shots == null) return;
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$_shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
      });
    }

    Widget grid() => TimetableGrid(
      timetable: timetable,
      tints: tints,
      notes: const CalendarNotes.empty(),
      week: 1,
      onWeek: (_) {},
      onTap: (_) {},
    );
    final first = early.first;
    Widget day() => TimetableDayView(
      timetable: timetable,
      tints: tints,
      notes: const CalendarNotes.empty(),
      week: 1,
      weekday: first.weekday,
      onWeekday: (_) {},
      onTap: (_) {},
    );

    await show(grid());
    expect(find.text('早八'), findsNWidgets(early.length));
    await shot('app-grid');

    await show(day());
    final todays = early.where((m) => m.weekday == first.weekday).length;
    expect(find.text('不再提醒'), findsNWidgets(todays));
    await shot('app-day-before');

    await tester.tap(find.text('不再提醒').first);
    await tester.runAsync(() async {
      await background.whenIdle();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    final name = timetable.courseOf(first).courseName;
    expect(store['quiet'], {
      'names': [name],
    });
    final left = early.where((m) => m.weekday == first.weekday && timetable.courseOf(m).courseName != name).length;
    expect(find.text('不再提醒'), findsNWidgets(left));
    await shot('app-day-after');

    await show(grid());
    final leftInGrid = early.where((m) => timetable.courseOf(m).courseName != name).length;
    expect(find.text('早八'), findsNWidgets(leftInGrid));
  });
}
