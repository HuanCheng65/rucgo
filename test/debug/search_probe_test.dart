import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/debug/search_probe_page.dart';
import 'package:rucgo/design/theme.dart';

void main() {
  testWidgets('测试页能打开', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: rucTheme(Brightness.light), home: const SearchProbePage()));
    expect(find.text('测试 合并搜索'), findsOneWidget);
    expect(find.text('测试 必应'), findsOneWidget);
  });
}
