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
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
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
  testWidgets('能力入口与「全部服务」都在，后者写着可办几项', (tester) async {
    await _show(tester);
    final apps = await _Portal().serviceApps();
    final allowed = apps.where((app) => app.allowed).length;

    for (final name in ['课程与成绩', '预约', '办事', '财务', '校园生活', '全部服务']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    expect(find.text('$allowed'), findsOneWidget);
  });

  testWidgets('搜索把清单筛下来', (tester) async {
    await _show(tester);

    await tester.enterText(find.byType(TextField), '图书馆');
    await tester.pump();

    expect(find.text('预约'), findsNothing);
    expect(find.textContaining('图书馆'), findsWidgets);
  });
}
