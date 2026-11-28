import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/ui/hall/hall_date_field.dart';

/// 按年、按月选：存成那年（那月）第一天本地零点的 UTC 写法，与网页的 Date 一样。
void main() {
  Future<Object?> pickIn(WidgetTester tester, DateMode mode, String cell) async {
    Object? value;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(
        body: HallDateEditor(
          field: HallFormField(
            key: 'Calendar_1',
            kind: FieldKind.date,
            label: '获奖年份',
            access: FieldAccess.required,
            date: DatePick(mode: mode),
          ),
          value: '',
          onChanged: (v) => value = v,
        ),
      ),
    ));
    await tester.tap(find.text('请选择'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(cell));
    await tester.pumpAndSettle();
    return value;
  }

  testWidgets('按年', (tester) async {
    final year = DateTime.now().year;
    expect(await pickIn(tester, DateMode.year, '$year'), DateTime(year).toUtc().toIso8601String());
  });

  testWidgets('按月', (tester) async {
    final year = DateTime.now().year;
    expect(await pickIn(tester, DateMode.month, '3 月'), DateTime(year, 3).toUtc().toIso8601String());
  });
}
