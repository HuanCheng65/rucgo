import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/model_usage.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/traffic.dart';
import 'package:rucgo/ui/settings/traffic_page.dart';

class _System implements SystemTraffic {
  @override
  Future<List<TrafficSpan>> since(DateTime since) async => [
    for (final (day, hour, sent, received, wifi, foreground) in const [
      (25, 8, 40, 12, false, true),
      (25, 10, 3, 90, true, true),
      (25, 10, 1, 2, false, false),
      (24, 20, 1, 6, true, false),
    ])
      TrafficSpan(
        from: DateTime(2026, 12, day, hour),
        to: DateTime(2026, 12, day, hour + 2),
        sent: sent << 20,
        received: received << 20,
        wifi: wifi,
        foreground: foreground,
      ),
  ];
}

class _Log implements TrafficLog {
  @override
  Future<Map<String, Map<TrafficUse, TrafficUsed>>> read() async => {
    '2026-12-25': {
      TrafficUse.picture: (sent: 0, received: 20 << 20),
      TrafficUse.model: (sent: 38 << 20, received: 9 << 20),
    },
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Usage implements ModelUsageLog {
  @override
  Future<List<UsageRecord>> month(DateTime month) async => [
    if (month.month == 12)
      for (final hour in [2, 3, 8])
        UsageRecord(
          at: DateTime(2026, 12, 25, hour),
          use: const ModelUse(ModelUseKind.chat),
          host: 'api.example.com',
          model: 'm',
          input: 2000,
          cached: 18000,
          output: 700,
        ),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('按天列出，点一天看网络与前后台、用途、时段', (tester) async {
    final shots = Platform.environment['SETTINGS_SHOTS'];
    if (shots != null) {
      await tester.runAsync(() async {
        for (final family in ['Roboto', 'MiSans']) {
          final font = FontLoader(family)
            ..addFont(File(Platform.environment['MAIL_SHOTS_FONT']!).readAsBytes().then((b) => ByteData.sublistView(b)));
          await font.load();
        }
      });
    }
    tester.view
      ..physicalSize = const Size(800, 2400)
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final boundary = GlobalKey();
    Future<void> shot(String name) async {
      if (shots == null) return;
      final box = boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final data = await (await box.toImage(pixelRatio: 2)).toByteData(format: ui.ImageByteFormat.png);
        await File('$shots/$name.png').writeAsBytes(data!.buffer.asUint8List());
      });
    }

    await tester.pumpWidget(RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('zh'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        theme: rucTheme(Brightness.light),
        home: TrafficPage(system: _System(), log: _Log(), usage: _Usage()),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('148 MB'), findsOneWidget);
    expect(find.text('移动数据 55.0 MB'), findsOneWidget);
    expect(tester.getTopLeft(find.text('12-25')).dy, lessThan(tester.getTopLeft(find.text('12-24')).dy));
    await shot('traffic');

    await tester.tap(find.text('12-25'));
    await tester.pumpAndSettle();
    expect(find.text('发送 40.0 MB，接收 12.0 MB'), findsOneWidget);
    expect(find.text('52.0 MB'), findsNWidgets(2), reason: '合计一处，时段一处');
    expect(find.text('模型服务'), findsOneWidget);
    expect(find.text('10:00–12:00'), findsNWidgets(2));
    expect(find.text('02:00–04:00'), findsOneWidget);
    expect(find.text('2 次'), findsOneWidget);
    await shot('traffic-day');
  });
}
