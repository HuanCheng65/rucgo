import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/reserve/reserve.dart';

/// 研讨室预约那张表（1565）的定义，2026-11-28 抓取，去掉了样式与创建人；填写值是
/// 照真实形状编的。
Map<String, dynamic> _d(String name) =>
    reserveObject(asJsonObject(File('test/fixtures/$name.json').readAsStringSync()));

Map<String, dynamic> get _definition => _d('hall_form_1565');
Map<String, dynamic> get _deal => _d('hall_deal_data');

HallForm _parse(Map<String, dynamic> auth) => parseHallForm(_definition, auth) as HallForm;

void main() {
  final readAuth = (_deal['auth'] as Map)['1565'] as Map<String, dynamic>;
  final values = (_deal['data'] as Map)['1565'] as Map<String, dynamic>;

  test('按布局顺序逐格排：资源信息、申请人、其他申请人、活动内容，承诺文字紧跟承诺', () {
    final form = _parse(readAuth);
    final labels = [
      for (final b in form.blocks)
        switch (b) {
          HallFormField(:final label) => label,
          FormRepeat(:final label) => '[$label]',
          FormNote(:final text) => '「${text.substring(0, 6)}」',
        },
    ];
    expect(labels, [
      '资源名称', '地址', '预约时段', '申请人1', '学号1', '申请人1-所属学院', '申请人1手机号',
      '[其他申请人]', '活动内容（需包括活动主题+主办单位+参与人数）', '上传活动材料', '本人承诺',
      '「【承诺文字】」', '审批内容', '审批人姓名', '审批时间',
    ]);
    final repeat = form.blocks.whereType<FormRepeat>().single;
    expect(repeat.columns.map((c) => c.label), ['其他申请人序号', '其他申请人姓名', '其他申请人学号', '其他申请人所属学院']);
  });

  test('发起环节的权限：审批人那几栏不显示，手机号必填，资源信息只读', () {
    final launch = {
      for (final k in readAuth.keys) k: 'writable',
      'User_54': 'forbidden', 'Calendar_56': 'forbidden', 'MultiInput_53': 'forbidden',
      'Input_51': 'require', 'Input_78': 'front_readonly',
    };
    final fields = {for (final f in _parse(launch).blocks.whereType<HallFormField>()) f.key: f};
    expect(fields.keys, isNot(contains('User_54')));
    expect(fields['Input_51']!.access, FieldAccess.required);
    expect(fields['Input_78']!.access, FieldAccess.readonly);
  });

  test('没见过的权限值、控件、显隐规则都让整张表不认', () {
    expect(parseHallForm(_definition, {...readAuth, 'Input_51': 'mystery'}), isA<HallFormUnsupported>());

    final plugins = jsonDecode(_definition['plugins'] as String) as Map<String, dynamic>;
    (plugins['plugins'] as Map)['Input_51']['type'] = 'dSelectV2';
    final changed = {..._definition, 'plugins': jsonEncode(plugins)};
    final result = parseHallForm(changed, readAuth) as HallFormUnsupported;
    expect(result.reasons.single, contains('dSelectV2'));
  });

  test('填写值：文字、单选、日期、空图片、重复表里的数字序号', () {
    final fields = {for (final f in _parse(readAuth).blocks.whereType<HallFormField>()) f.key: f};
    expect(formValueText(fields['Input_82']!, values['Input_82']), '2026-11-14 12:00-13:00,13:00-14:00');
    expect(formValueText(fields['Radio_25']!, values['Radio_25']), '确认');
    expect(formValueText(fields['Calendar_56']!, values['Calendar_56']), '2026-11-11');
    expect(formValueText(fields['Ximage_23']!, values['Ximage_23']), isNull);
    expect(formValueText(fields['MultiInput_53']!, values['MultiInput_53']), isNull);
    final repeat = _parse(readAuth).blocks.whereType<FormRepeat>().single;
    expect(formValueText(repeat.columns.first, 1), '1');
    expect(() => formValueText(fields['Ximage_23']!, [{'url': 'x'}]), throwsFormatException);
  });
}
