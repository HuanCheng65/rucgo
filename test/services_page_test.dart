import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/systems/portal/service_app.dart';
import 'package:rucgo/ui/services/services_page.dart';

/// 服务页用真实的服务清单渲染一遍：手机宽度下不溢出，入口与可办项数摆出来，搜索
/// 能把清单筛下来。

class _Portal implements PortalRepository {
  @override
  Future<List<ServiceApp>> serviceApps() async => parseServiceApps(asJsonObject(
      File('test/fixtures/service_apps.json').readAsStringSync()));

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('服务页不该用到 ${invocation.memberName}');
}

Future<void> _show(WidgetTester tester) async {
  // 高一些：这里清点的是整页有哪些东西，列表按需建行，屏幕外的取不到。
  tester.view.physicalSize = const Size(390 * 3, 1100 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [portalRepositoryProvider.overrideWithValue(_Portal())],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: const Scaffold(body: ServicesPage()),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('上半按组列原生功能，下半是学校服务的分类与全部', (tester) async {
    await _show(tester);
    final apps = await _Portal().serviceApps();
    final allowed = apps.where((app) => app.allowed).length;

    for (final name in ['学业', '空间', '成绩', '空闲教室', '办事大厅', '我的申请', '预约空间',
        '我的预约', '电费', '用水码', '通知公告', '学校服务', '课程', '预约', '财务']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    // 「办事」「生活」既是应用的组名，也是学校服务的分类。
    expect(find.text('办事'), findsNWidgets(2));
    expect(find.text('生活'), findsNWidgets(2));
    expect(find.text('全部 $allowed'), findsOneWidget);
  });

  testWidgets('搜索先列名字对得上的应用', (tester) async {
    await _show(tester);

    await tester.enterText(find.byType(TextField), '电费');
    await tester.pump();

    expect(find.text('应用'), findsOneWidget);
    // 只认应用名：find.text 也会算上搜索框里那两个字。
    expect(find.byWidgetPredicate((w) => w is Text && w.data == '电费'), findsOneWidget);
  });

  testWidgets('搜索把清单筛下来', (tester) async {
    await _show(tester);

    await tester.enterText(find.byType(TextField), '图书馆');
    await tester.pump();

    expect(find.text('预约'), findsNothing);
    expect(find.textContaining('图书馆'), findsWidgets);
  });
}
