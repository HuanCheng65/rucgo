// 随时刻变的磁贴：now('day') 到第二天请 App 叫醒；Text 的 time 交给界面自己走。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/engine.dart';
import 'package:rucgo/miniapp/studio/sandbox.dart';
import 'package:rucgo/miniapp/studio/studio.dart';
import 'package:rucgo/workspace/workspace.dart';
import 'package:rucgo/miniapp/time_text.dart';

const _app = r'''
import { tile, now } from 'rucgo';
import { Tile, Text } from 'rucgo/ui';

const exam = new Date(Date.now() + 3 * 86400e3);

tile(() => {
  const today = now('day');
  const urgent = +exam - +today < 7 * 86400e3;
  return (
    <Tile level={urgent ? 'urgent' : 'calm'}>
      <Text time={exam} format="countdown" />
    </Tile>
  );
});

export default function Home() {
  return null;
}
''';

void main() {
  group('时刻文字', () {
    final now = DateTime(2026, 12, 12, 10, 30);
    test('countdown：按日历天数算，当天按小时、分钟，过了写 past', () {
      expect(miniTimeText(DateTime(2026, 12, 14, 8), now, 'countdown'), '还有 2 天');
      expect(miniTimeText(DateTime(2026, 12, 12, 13), now, 'countdown'), '还有 2 小时');
      expect(miniTimeText(DateTime(2026, 12, 12, 10, 50), now, 'countdown'), '还有 20 分钟');
      expect(miniTimeText(DateTime(2026, 12, 12, 9), now, 'countdown', past: '已开考'), '已开考');
    });
    test('relative、time、date', () {
      expect(miniTimeText(DateTime(2026, 12, 12, 10, 27), now, 'relative'), '3 分钟前');
      expect(miniTimeText(DateTime(2026, 12, 11, 20, 5), now, 'relative'), '昨天 20:05');
      expect(miniTimeText(DateTime(2026, 12, 13, 8), now, 'relative'), '明天 08:00');
      expect(miniTimeText(DateTime(2026, 12, 20, 8), now, 'relative'), '12月20日 08:00');
      expect(miniTimeText(DateTime(2026, 12, 20, 8), now, 'time'), '08:00');
      expect(miniTimeText(DateTime(2026, 12, 20, 8), now, 'date'), '12月20日');
    });
    testWidgets('到下一分钟自己重画', (tester) async {
      var clock = DateTime(2026, 12, 12, 10, 58, 30);
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: MiniTimeText(at: DateTime(2026, 12, 12, 11), now: () => clock, builder: Text.new),
      ));
      expect(find.text('不到 1 分钟'), findsNothing);
      expect(find.text('还有 1 分钟'), findsOneWidget);
      clock = DateTime(2026, 12, 12, 10, 59, 30);
      await tester.pump(const Duration(seconds: 31));
      expect(find.text('不到 1 分钟'), findsOneWidget);
    });
  });

  test('磁贴里用了 now(\'day\')：请 App 到明天零点叫醒；Text 的 time 原样交出', () async {
    final calls = <(String, Object?)>[];
    final studio = await MiniStudio.start(
      shell: File('assets/miniapp/shell.js').readAsStringSync(),
      runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
      sandbox: StudioSandbox(CapabilityRegistry(const []), appId: 'exams'),
      app: MemoryMount('/app', {'App.tsx': _app, 'app.json': jsonEncode({'id': 'exams', 'name': '考试', 'scopes': ['tile']})}),
      sdk: (jsonDecode(File('assets/miniapp/sdk.json').readAsStringSync()) as Map).cast<String, String>(),
      docs: const {},
    );
    final compiled = await studio.compile();
    studio.dispose();
    expect(compiled['ok'], isTrue, reason: '$compiled');

    final host = await MiniAppHost.start(
      runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
      bundle: compiled['code']! as String,
      capabilities: (name, args) async {
        calls.add((name, args));
        return null;
      },
      mount: false,
    );
    await host.whenIdle();
    host.dispose();

    final wake = calls.where((c) => c.$1 == 'clock.wake@1').single.$2! as Map;
    final now = DateTime.now();
    expect(DateTime.parse(wake['at']! as String).toLocal(), DateTime(now.year, now.month, now.day + 1));
    final tile = calls.lastWhere((c) => c.$1 == 'tile.publish@1').$2! as Map;
    final text = jsonEncode(tile);
    expect(text, contains('"format":"countdown"'));
    expect(text, contains('"level":"urgent"'));
  });
}
