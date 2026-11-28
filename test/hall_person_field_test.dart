import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/ui/hall/hall_person_field.dart';

/// 人员搜索：存值照网页，面板按停顿后的关键词搜。
void main() {
  const search = PersonSearch(show: 1, readShow: [], fields: ['number']);
  final row = <String, dynamic>{'id': 42, 'name': '某老师', 'number': '20000001', 'identity_id': 2, 'college': '某学院'};

  test('选中一行存成 uid、姓名、学院、工号与显示名，与网页点选的结果一致', () {
    expect(personValue(search, row), {
      'uid': 42,
      'name': '某老师',
      'college': '某学院',
      'number': '20000001',
      'read_show_name': '某老师',
    });
  });

  test('readShow 设了别的字段：一并存下，显示名按顺序用空格连起来', () {
    const s = PersonSearch(show: 2, readShow: ['name', 'number'], fields: ['name', 'number']);
    final v = personValue(s, row);
    expect(v['read_show_name'], '某老师 20000001');
    expect(s.shownFields, ['name', 'number']);
  });

  testWidgets('点开输入工号，停半秒后搜；点一行就选中', (tester) async {
    final asked = <String>[];
    Object? value = emptyPersonValue;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => HallPersonEditor(
            field: const HallFormField(
              key: 'UserSearch_1',
              kind: FieldKind.person,
              label: '审批人',
              access: FieldAccess.required,
              person: search,
            ),
            value: value,
            search: (keyword) async {
              asked.add(keyword);
              return [row];
            },
            onChanged: (v) => setState(() => value = v),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('搜索并选择'));
    await tester.pumpAndSettle();
    expect(find.text('请输入工号'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '2000');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(find.byType(TextField), '20000001');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    // 中间那次输入没等满半秒，不搜。
    expect(asked, ['20000001']);
    await tester.tap(find.textContaining('某老师'));
    await tester.pumpAndSettle();
    expect((value as Map)['uid'], 42);
    expect(find.textContaining('某学院'), findsOneWidget);
  });
}
