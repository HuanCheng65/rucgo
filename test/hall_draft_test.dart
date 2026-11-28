import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/reserve/reserve.dart';

Map<String, dynamic> _d(String name) =>
    reserveObject(asJsonObject(File('test/fixtures/$name.json').readAsStringSync()));

String _missing(String label) => '请填写$label';
String _missingInRow(int row, String label) => '请填写第 $row 行的$label';
String _short(String label, int n) => '$label至少 $n 字';
String _long(String label, int n) => '$label最多 $n 字';

void main() {
  _mountTests();

  group('研讨室预约（1565），发起环节的权限', () {
    final launch = {
      'User_30': 'front_readonly', 'User_32': 'front_readonly', 'User_54': 'forbidden', 'User_73': 'front_readonly',
      'Alert_27': 'writable', 'Input_51': 'require', 'Input_78': 'front_readonly', 'Input_80': 'front_readonly',
      'Input_82': 'front_readonly', 'Radio_25': 'require', 'Ximage_23': 'writable', 'Calendar_56': 'forbidden',
      'Validate_84': 'writable', 'DataSource_83': 'writable', 'MultiInput_21': 'require', 'MultiInput_53': 'forbidden',
      'RepeatTable_65': 'writable', 'Input_69': 'front_readonly', 'Input_70': 'require', 'Input_71': 'require', 'Input_75': 'require',
    };
    final form = parseHallForm(_d('hall_form_1565'), launch) as HallForm;

    test('发起环节有数据源、可填的重复表带只读序号列、上传图片，暂不能原生填', () {
      expect(form.fillBlockers, containsAll(['数据源', '重复表里的只读列', '上传图片']));
    });

    test('提交的键：不保存的（forbidden）不带，规则控件带；须知弹窗认得', () {
      expect(form.saved, containsAll(['Input_51', 'Radio_25', 'Validate_84', 'DataSource_83', 'RepeatTable_65', 'Alert_27']));
      expect(form.saved, isNot(contains('User_54')));
      expect(form.saved, isNot(contains('Calendar_56')));
      // 重复表的列在重复表的值里，不单独提交。
      expect(form.saved, isNot(contains('Input_70')));
      expect(form.notices.single.title, '社区成长空间预约和使用须知');
      expect(form.notices.single.countdown, 10);
    });

    test('预填值进来；必填没填、验证规则成立都拦下', () {
      final draft = HallDraft([form], {form.id: {'User_30': '某某', 'User_54': '审批人'}});
      expect(draft.valueOf(form, 'User_30'), '某某');
      // 不保存的栏也有值（规则读得到），只是不提交。
      expect(draft.valueOf(form, 'User_54'), '审批人');
      expect(draft.payload()[form.id]!.containsKey('User_54'), isFalse);

      final problems = draft.problems(missing: _missing, missingInRow: _missingInRow, tooShort: _short, tooLong: _long);
      expect(problems.map((p) => p.message), containsAll(['请填写申请人1手机号', '请填写本人承诺', '资源名称、地址、预约时段不能为空！']));

      draft
        ..set(form, 'Input_51', '13800000000')
        ..set(form, 'Radio_25', {'name': '确认', 'value': '1'})
        ..set(form, 'MultiInput_21', '社团排练')
        ..set(form, 'Input_78', '团体活动室')
        ..set(form, 'Input_80', '某社区')
        ..set(form, 'Input_82', '2026-12-01 12:00-13:00');
      // 活动内容要求至少 10 字。
      expect(draft.problems(missing: _missing, missingInRow: _missingInRow, tooShort: _short, tooLong: _long).map((p) => p.message),
          ['活动内容（需包括活动主题+主办单位+参与人数）至少 10 字']);
      draft.set(form, 'MultiInput_21', '某社团 节目排练 共十人参加');
      expect(draft.problems(missing: _missing, missingInRow: _missingInRow, tooShort: _short, tooLong: _long), isEmpty);

      // 加了一行其他申请人却没填，按行指出。
      draft.set(form, 'RepeatTable_65', [{'Input_69': '', 'Input_70': '同学甲', 'Input_71': '', 'Input_75': '某学院'}]);
      expect(draft.problems(missing: _missing, missingInRow: _missingInRow, tooShort: _short, tooLong: _long).map((p) => p.message), ['请填写第 1 行的其他申请人学号']);
      expect(draft.payload()[form.id]!['Radio_25'], {'name': '确认', 'value': '1'});
    });
  });

  group('调宿申请（1589）', () {
    final form = parseHallForm(_d('hall_form_1589'), const {}) as HallForm;

    test('选了互调才显示互调人；改回去，互调人隐藏并清空', () {
      final draft = HallDraft([form], const {});
      expect(draft.visible(form, 'UserSearch_146'), isFalse);

      draft.set(form, 'Radio_135', {'name': '互调', 'value': '1'});
      expect(draft.visible(form, 'UserSearch_146'), isTrue);
      draft.set(form, 'UserSearch_146', {'uid': '9', 'name': '某同学', 'read_show_name': ''});

      draft.set(form, 'Radio_135', {'name': '调宿至空床位', 'value': '2'});
      expect(draft.visible(form, 'UserSearch_146'), isFalse);
      expect((draft.valueOf(form, 'UserSearch_146') as Map)['uid'], '');
    });
  });
}

void _mountTests() {
  // 网页控件挂载时对值的规整，2026-11-28 与网页 getSaveFormData 对照得来。
  HallForm form(List<Map<String, Object?>> fields) => parseHallForm({
        'id': 1,
        'name': '样表',
        'table': jsonEncode({'layoutPluginSort': ['Table_1']}),
        'plugins': jsonEncode({
          'plugins': {
            'Table_1': {
              'key': 'Table_1', 'type': 'dTable', 'mobileshow': true, 'status': {'isshow': true},
              'attr': {'data': {'tableData': {'trs': [{'tds': [for (final f in fields) {'dataid': f['key']}]}]}}, 'style': {}},
            },
            for (final f in fields)
              f['key']! as String: {
                'mobileshow': true, 'status': {'isshow': true, 'required': f['required'] ?? false},
                'description': f['key'], 'initdata': f['init'], 'lkey': 'Table_1',
                'attr': {'data': f['data'], 'style': {}},
                ...f,
              },
          },
          'rtplugins': [],
        }),
      }, const {}) as HallForm;

  test('时间栏：默认当前时间的填上 moment 写法，不带默认的空着写成空串', () {
    HallDraft.now = () => DateTime(2026, 11, 28, 21, 44, 4);
    addTearDown(() => HallDraft.now = DateTime.now);
    final f = form([
      {'key': 'Calendar_1', 'type': 'dCalendar', 'init': null, 'data': {'datetype': 'date', 'defaulttime': 'thistime'}},
      {'key': 'Calendar_2', 'type': 'dCalendar', 'init': null, 'data': {'datetype': 'date', 'defaulttime': 'notime'}},
    ]);
    final values = HallDraft([f], const {}).payload()[1]!;
    expect(values['Calendar_1'], startsWith('2026-11-28T21:44:04+'));
    expect(values['Calendar_2'], '');
  });

  test('必填单选有默认项的预先选上；没有默认项的保持原样', () {
    final f = form([
      {'key': 'Radio_1', 'type': 'dRadio', 'init': [], 'required': true, 'data': {'options': [{'name': '甲', 'value': '1', 'default': 0}, {'name': '乙', 'value': '2', 'default': 1}]}},
      {'key': 'Radio_2', 'type': 'dRadio', 'init': [], 'required': true, 'data': {'options': [{'name': '甲', 'value': '1', 'default': 0}]}},
    ]);
    final values = HallDraft([f], const {}).payload()[1]!;
    expect(values['Radio_1'], {'name': '乙', 'value': '2'});
    expect(values['Radio_2'], <Object?>[]);
  });
}
