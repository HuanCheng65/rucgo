import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/hall/rule.dart';

/// 表达式都取自办事大厅真实表单里的显隐规则。
void main() {
  Object? Function(String) scope(Map<String, Object?> raw) => (key) => ruleValueOf(key, raw[key]);
  bool holds(String expr, Map<String, Object?> raw) => ruleHolds(parseRule(expr), scope(raw));

  test('单选取 value，与数字宽松相等', () {
    expect(holds('{p_Radio_34}==1', {'Radio_34': {'name': '是', 'value': '1'}}), isTrue);
    expect(holds('{p_Radio_34}==2', {'Radio_34': {'name': '是', 'value': '1'}}), isFalse);
    // 没选：网页把它当空串，空串与 0 宽松相等，与 1 不等。
    expect(holds('{p_Radio_34}==1', {}), isFalse);
    expect(holds('{p_Radio_34}!=1', {'Radio_34': <String, Object?>{}}), isTrue);
  });

  test('与或非、括号、比较', () {
    const e = '({p_Radio_51}==1&&{p_Input_210}<4)||({p_Radio_51}==2&&{p_Input_210}<2)';
    expect(holds(e, {'Radio_51': {'value': '1'}, 'Input_210': '3'}), isTrue);
    expect(holds(e, {'Radio_51': {'value': '2'}, 'Input_210': '3'}), isFalse);
    expect(holds("{p_User_31}=='香港生'||{p_User_31}=='澳门生'", {'User_31': '澳门生'}), isTrue);
  });

  test('复选取各项 value，includes 判断', () {
    final picked = {'Checkbox_241': [{'name': '甲', 'value': '2'}]};
    expect(holds("{p_Checkbox_241}.includes('1')||{p_Checkbox_241}.includes('2')", picked), isTrue);
    expect(holds("!{p_Checkbox_241}.includes('1')&&!{p_Checkbox_241}.includes('2')", picked), isFalse);
  });

  test('下拉 V2 取第一项的 value；没选时取下标出错，算不成立', () {
    expect(holds('{p_SelectV2_179}[0].value==1', {'SelectV2_179': [{'name': '是', 'value': '1'}]}), isTrue);
    expect(holds('{p_SelectV2_179}[0].value==1', {'SelectV2_179': <Object?>[]}), isFalse);
    expect(holds('{p_SelectV2_179}[0].value==1', {}), isFalse);
  });

  test('把 && 写成 & 的那条照样按 JavaScript 算', () {
    expect(holds('{p_Radio_120}==1&{p_Radio_201}==1', {'Radio_120': {'value': '1'}, 'Radio_201': {'value': '1'}}), isTrue);
    expect(holds('{p_Radio_120}==1&{p_Radio_201}==1', {'Radio_120': {'value': '1'}, 'Radio_201': {'value': '2'}}), isFalse);
  });

  test('与 null 比较', () {
    expect(holds('{p_Input_91}==null', {}), isTrue);
    expect(holds('{p_Input_91}!=null', {'Input_91': ''}), isTrue);
  });

  test('自定义函数与内置函数不支持', () {
    expect(() => parseRule(r'$selfFunction({p_A_1})'), throwsA(isA<RuleUnsupported>()));
    expect(() => parseRule('{f_selectIsExistenceValue}({p_SelectV2_230},"其他")'), throwsA(isA<RuleUnsupported>()));
  });

  test('显隐：默认隐藏，条件成立时显示并必填；后面的条件覆盖前面的', () {
    final rule = ShowHideRule.parse('ShowHide_35', {
      'controls': [
        {'conkey': '0', 'setInfo': {'isShow': 0, 'isEmpty': 1, 'plugins': ['Radio_25']}},
        {'conkey': '1', 'setInfo': {'isShow': 1, 'plugins': ['Radio_25'], 'isRequired': 1}},
        {'conkey': '2', 'setInfo': []},
      ],
      'conditions': {
        '0': {'name': '默认', 'expression': 'true'},
        '1': {'name': '是', 'expression': '{p_Radio_34}==1'},
        '2': {'name': '否', 'expression': '{p_Radio_34}==2'},
      },
    });
    expect(rule.reads, {'Radio_34'});

    final hidden = <String, FieldEffect>{};
    rule.apply(scope({}), hidden);
    // 没写 isRequired：网页按「否」处理（只有 2 表示不改）。
    expect((hidden['Radio_25']!.show, hidden['Radio_25']!.required, hidden['Radio_25']!.clear), (false, false, true));

    final shown = <String, FieldEffect>{};
    rule.apply(scope({'Radio_34': {'value': '1'}}), shown);
    expect((shown['Radio_25']!.show, shown['Radio_25']!.required), (true, true));
  });
}
