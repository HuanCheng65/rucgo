import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/ui/hall/hall_place_fields.dart';

/// 地区、国家：存值照网页（2026-11-29 在「毕业生办理档案转出」上选省市区核对）。
void main() {
  // 接口里 children 有时是数组、有时是以序号为键的对象；北京下面直接是区。
  final regions = [
    RegionNode.fromJson({
      'label': '北京市', 'value': '110000',
      'children': [{'label': '东城区', 'value': '110101'}],
    }),
    RegionNode.fromJson({
      'label': '河北省', 'value': '130000',
      'children': {
        '0': {'label': '石家庄市', 'value': '130100', 'children': [{'label': '长安区', 'value': '130102'}]},
      },
    }),
    RegionNode.fromJson({'label': '香港特别行政区', 'value': '810000'}),
  ];
  const empty = {
    'area': {'label': '', 'value': ''}, 'city': {'label': '', 'value': ''}, 'address': '', 'details': '',
    'province': {'label': '', 'value': ''},
  };

  test('选到区县：各级与 / 连起来的地址', () {
    final hb = regions[1];
    expect(
      regionValue(empty, province: hb, city: hb.children.single, area: hb.children.single.children.single, details: ''),
      {
        'area': {'label': '长安区', 'value': '130102'},
        'city': {'label': '石家庄市', 'value': '130100'},
        'address': '河北省/石家庄市/长安区',
        'details': '',
        'province': {'label': '河北省', 'value': '130000'},
      },
    );
  });

  test('直辖市：城市一级就是区，区县空着', () {
    final bj = regions[0];
    final v = regionValue(empty, province: bj, city: bj.children.single, area: null, details: '');
    expect(v['address'], '北京市/东城区');
    expect(v['area'], {'label': '', 'value': ''});
  });

  Object? value;
  Future<Object?> pick(WidgetTester tester, HallFormField field, List<String> taps) async {
    value = null;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        hallRegionsProvider.overrideWith((ref) async => regions),
        hallCountriesProvider.overrideWith((ref) async => [
              {'id': 156, 'name': '中国'},
              {'id': 392, 'name': '日本'},
              {'id': 410, 'name': '韩国'},
            ]),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: Scaffold(
          body: field.kind == FieldKind.region
              ? HallRegionEditor(field: field, value: empty, onChanged: (v) => value = v)
              : HallCountryEditor(field: field, value: const [], onChanged: (v) => value = v),
        ),
      ),
    ));
    await tester.tap(find.text('请选择'));
    await tester.pumpAndSettle();
    for (final label in taps) {
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }
    return value;
  }

  testWidgets('选到区县的设置：省、市、区点完就选好', (tester) async {
    final v = await pick(
      tester,
      const HallFormField(
        key: 'Region_1', kind: FieldKind.region, label: '生源所在地', access: FieldAccess.required, initial: empty,
        region: RegionPick(levels: 3, requireFull: true, hidden: {}),
      ),
      ['河北省', '石家庄市', '长安区'],
    );
    expect((v! as Map)['address'], '河北省/石家庄市/长安区');
  });

  testWidgets('要详细地址的设置：没有下一级就去填详细地址；隐藏的省份不列出', (tester) async {
    final v = await pick(
      tester,
      const HallFormField(
        key: 'Region_2', kind: FieldKind.region, label: '目的地', access: FieldAccess.editable, initial: empty,
        region: RegionPick(levels: 4, requireFull: false, hidden: {'810000'}),
      ),
      ['北京市', '东城区'],
    );
    expect(v, isNull);
    expect(find.text('香港特别行政区'), findsNothing);
    await tester.enterText(find.byType(TextField), '某街道 1 号');
    await tester.tap(find.text('完成').last);
    await tester.pumpAndSettle();
    expect((value! as Map)['address'], '北京市/东城区/某街道 1 号');
    expect((value! as Map)['details'], '某街道 1 号');
  });

  testWidgets('国家单选：点一个就选中，存成只有一项的数组；隐藏的国家不列出', (tester) async {
    final v = await pick(
      tester,
      const HallFormField(
        key: 'CountryV2_1', kind: FieldKind.country, label: '目的地', access: FieldAccess.editable,
        country: CountryPick(multiple: false, hidden: {156}),
      ),
      ['日本'],
    );
    expect(v, [{'id': 392, 'name': '日本'}]);
  });

  testWidgets('国家多选：打勾后完成，按列表顺序存', (tester) async {
    final v = await pick(
      tester,
      const HallFormField(
        key: 'CountryV2_2', kind: FieldKind.country, label: '访问国家', access: FieldAccess.required,
        country: CountryPick(multiple: true, hidden: {156}),
      ),
      ['韩国', '日本', '完成'],
    );
    expect(v, [{'id': 392, 'name': '日本'}, {'id': 410, 'name': '韩国'}]);
  });
}
