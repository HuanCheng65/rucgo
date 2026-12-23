// 周课表（Canvas 的第一个例子）：画出一周的课，点课程打开详情，翻周。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/miniapp/app_view.dart';
import 'package:rucgo/miniapp/canvas.dart';

import 'example_apps.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];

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

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

String _ymd(DateTime d) => '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';

/// 今天在第 3 周。
Map<String, Object?> _timetable() {
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1) - 14);
  Map<String, Object?> m(int weekday, int from, int to, String start, String end, String room, List<int> weeks) =>
      {'weekday': weekday, 'fromPeriod': from, 'toPeriod': to, 'start': start, 'end': end, 'room': room, 'weeks': weeks};
  final all = [for (var w = 1; w <= 16; w++) w];
  Map<String, Object?> c(String name, String teachers, List<Map<String, Object?>> meetings) => {
        'code': name, 'name': name, 'className': '01', 'teachers': teachers, 'campus': '中关村校区', 'meetings': meetings,
      };
  return {
    'term': {'code': '2026-1', 'name': '2026–2027 学年秋季学期'},
    'firstMonday': _ymd(monday),
    'weeks': 16,
    'courses': [
      c('机器学习', '张老师', [m(1, 1, 2, '08:00', '09:35', '公共教学一楼 1201', all), m(3, 3, 4, '10:00', '11:35', '公共教学一楼 1201', all)]),
      c('分布式系统', '李老师', [m(2, 5, 7, '13:30', '15:55', '理工配楼 302', all)]),
      c('数据库系统概论', '王老师', [m(4, 1, 2, '08:00', '09:35', '中关村校区公共教学二楼 2304', [1, 2, 3, 5, 7])]),
      c('学术写作', '赵老师', [m(5, 8, 9, '16:00', '17:35', '明德主楼 0618', all)]),
      c('研究生英语', '陈老师', [m(1, 11, 13, '18:00', '20:25', '公共教学一楼 3101', [4, 5, 6])]),
      c('新时代中国特色社会主义理论与实践', '刘老师', [m(4, 6, 7, '14:20', '15:55', '公共教学二楼 2101', all)]),
    ],
  };
}

void main() {
  setUp(allowExamples);

  test('SVG 路径', () {
    final tri = parseSvgPath('M0 0 L10 0 L10 10 Z');
    expect(tri.contains(const Offset(8, 2)), isTrue);
    expect(tri.contains(const Offset(2, 8)), isFalse);
    final rel = parseSvgPath('m 0 0 h 10 v 10 h -10 z');
    expect(rel.getBounds(), const Rect.fromLTWH(0, 0, 10, 10));
    final arc = parseSvgPath('M 0 10 A 10 10 0 0 1 20 10');
    expect(arc.getBounds().top, closeTo(0, .5));
    // 认不出或缺数字的不抛错。
    expect(parseSvgPath('M 0 0 L 5').getBounds().isEmpty, isTrue);
    expect(parseSvgPath('hello').getBounds().isEmpty, isTrue);
  });

  for (final brightness in Brightness.values) {
    testWidgets('周课表（${brightness.name}）', (tester) async {
      await tester.runAsync(_fonts);
      tester.view.physicalSize = const Size(390 * 2, 1100 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final calls = <String>[];
      await tester.pumpWidget(RepaintBoundary(
        key: const ValueKey('shot'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: rucTheme(brightness),
          home: MiniAppView(
            title: weekApp.name,
            runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
            bundle: File(weekApp.bundlePath!).readAsStringSync(),
            capabilities: (name, args) async {
              calls.add(name);
              if (name.startsWith('academic.timetable.get')) return _timetable();
              return null;
            },
            onLog: (level, message) => debugPrint('[$level] $message'),
          ),
        ),
      ));
      await _settle(tester);
      expect(calls, contains(startsWith('academic.timetable.get')));
      expect(find.text('第 3 周'), findsOneWidget);
      expect(find.byType(MiniCanvas), findsOneWidget);
      await _shot(tester, 'week-${brightness.name}');

      // 点「分布式系统」那一格（周二第 5–7 节）：打开详情。
      final box = tester.getRect(find.byType(MiniCanvas));
      final col = (box.width - 36) / 5;
      await tester.tapAt(box.topLeft + Offset(36 + col * 1.5, 40 + 52 * 5));
      await _settle(tester);
      expect(find.text('第 5–7 节'), findsOneWidget);
      expect(find.text('理工配楼 302'), findsOneWidget);
      await _shot(tester, 'week-${brightness.name}-detail');
      await tester.pageBack();
      await _settle(tester);

      // 翻到第 4 周：数据库停课，晚上多了英语。
      await tester.tap(find.text('下一周'));
      await _settle(tester);
      expect(find.text('第 4 周'), findsOneWidget);
      await _shot(tester, 'week-${brightness.name}-next');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
