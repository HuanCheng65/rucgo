import 'dart:convert';
import 'dart:io';

import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/reserve/reserve.dart';

/// 一张合成的表单定义（`get-formv` 的 `d`）：一个表格，按顺序放 [fields]。每项
/// 至少有 `key`、`type`，`data` 是控件设置（`attr.data`），`init` 是初值。
Map<String, dynamic> syntheticForm(List<Map<String, Object?>> fields, {int id = 1}) => {
      'id': id,
      'name': '样表',
      'form_version_id': 1,
      'table': jsonEncode({'layoutPluginSort': ['Table_1']}),
      'plugins': jsonEncode({
        'plugins': {
          'Table_1': {
            'key': 'Table_1', 'type': 'dTable', 'mobileshow': true, 'status': {'isshow': true},
            'attr': {'data': {'tableData': {'trs': [{'tds': [for (final f in fields) {'dataid': f['key']}]}]}}, 'style': {}},
          },
          for (final f in fields)
            f['key']! as String: {
              'mobileshow': true,
              'status': {'isshow': true, 'issave': true, 'required': f['required'] ?? false},
              'description': f['label'] ?? f['key'], 'data': f['init'], 'initdata': f['init'], 'lkey': 'Table_1',
              'attr': {'data': f['data'] ?? {}, 'style': {}},
              'key': f['key'], 'type': f['type'],
            },
        },
        'rtplugins': [],
      }),
    };

/// 时间栏的设置：按 [type] 选，可带起止联动等，其余取网页的默认。
Map<String, Object?> dateSettings({String type = 'date', String? bind, String? bindType, String? disableType, String beforeDays = ''}) => {
      'datetype': type,
      'defaulttime': 'notime',
      'editappro': true,
      'datarange': ['', ''],
      'thistimeBind': bind ?? '',
      'thistimeType': bindType ?? '',
      'isthistimeBind': bindType == 'end',
      'thistimeMin': '',
      'thistimeMax': '',
      'disableType': disableType ?? '',
      'beforeDays': beforeDays,
      'laterDays': '',
    };

/// 一张只有一个重复表的合成定义：两列「序号」（Input_1）与「内容」（Input_2），
/// 表头是两段文字。[setInfo] 是重复表的设置（`attr.setInfo`），[extra] 是另加的
/// 顶层控件（规则一类，不排进布局）。
Map<String, dynamic> syntheticRepeatForm(
  Map<String, Object?> setInfo, {
  int id = 1,
  Map<String, Map<String, Object?>> extra = const {},
}) {
  Map<String, Object?> column(String key, String type, String label, Object? data) => {
        'key': key, 'type': type, 'description': label, 'data': data, 'initdata': data, 'lkey': 'RepeatTable_1',
        'pkey': 'RepeatTable_1', 'mobileshow': type != 'dOneInput',
        'status': {'isshow': true, 'issave': true, 'readonly': key == 'Input_1'},
        'attr': {'data': type == 'dInput' ? {'value': '0'} : {}, 'style': {}},
      };
  return {
    'id': id,
    'name': '样表',
    'form_version_id': 1,
    'table': jsonEncode({'layoutPluginSort': ['Table_1']}),
    'plugins': jsonEncode({
      'plugins': {
        'Table_1': {
          'key': 'Table_1', 'type': 'dTable', 'mobileshow': true, 'status': {'isshow': true},
          'attr': {'data': {'tableData': {'trs': [{'tds': [{'dataid': 'RepeatTable_1'}]}]}}, 'style': {}},
        },
        'RepeatTable_1': {
          'key': 'RepeatTable_1', 'type': 'dRepeatTable', 'description': '经历', 'lkey': 'Table_1', 'mobileshow': true,
          'data': [], 'initdata': [], 'status': {'isshow': true, 'issave': true},
          'attr': {
            'data': {
              'tableData': {
                'trs': [
                  {'tds': [{'dataid': 'Text_1'}, {'dataid': 'Text_2'}]},
                  {'tds': [{'dataid': 'Input_1'}, {'dataid': 'Input_2'}]},
                ],
              },
            },
            'setInfo': setInfo,
            'style': {},
          },
        },
        ...extra,
      },
      'rtplugins': {
        'Text_1': column('Text_1', 'dOneInput', '单行文本', '序号'),
        'Text_2': column('Text_2', 'dOneInput', '单行文本', '内容'),
        'Input_1': column('Input_1', 'dInput', '序号', ''),
        'Input_2': column('Input_2', 'dInput', '内容', ''),
      },
    }),
  };
}

/// 仿 545「课程信息」的只读重复表：行由系统带出，「序号」「课程名称」只读，
/// 「课程信息勾选」可勾（只有一个名字空白的选项）。
Map<String, dynamic> courseTableForm({int id = 1}) {
  final definition = syntheticRepeatForm({'buttons': {'add': true, 'del': true}}, id: id);
  final plugins = jsonDecode(definition['plugins'] as String) as Map<String, dynamic>;
  final table = plugins['plugins']['RepeatTable_1'] as Map<String, dynamic>;
  table['description'] = '课程信息';
  table['status'] = {'isshow': true, 'issave': true, 'readonly': true};
  final trs = table['attr']['data']['tableData']['trs'] as List;
  (trs[0]['tds'] as List).add({'dataid': 'Text_3'});
  (trs[1]['tds'] as List).add({'dataid': 'Checkbox_3'});
  final rt = plugins['rtplugins'] as Map<String, dynamic>;
  rt['Input_2'] = {...rt['Input_2'], 'description': '课程名称', 'status': {'isshow': true, 'issave': true, 'readonly': true}};
  rt['Text_3'] = {...rt['Text_2'], 'key': 'Text_3', 'data': '勾选'};
  rt['Checkbox_3'] = {
    'key': 'Checkbox_3', 'type': 'dCheckbox', 'description': '课程信息勾选', 'data': [], 'initdata': [],
    'lkey': 'RepeatTable_1', 'pkey': 'RepeatTable_1', 'mobileshow': true,
    'status': {'isshow': true, 'issave': true, 'readonly': false},
    'attr': {'data': {'options': [{'name': '  ', 'value': '1', 'default': 0}]}, 'style': {}},
  };
  definition['plugins'] = jsonEncode(plugins);
  return definition;
}

/// 研讨室预约那张表（1565）发起环节的权限，与 hall_engine_test 的一样。
const form1565Launch = {
  'User_30': 'front_readonly', 'User_32': 'front_readonly', 'User_54': 'forbidden', 'User_73': 'front_readonly',
  'Alert_27': 'writable', 'Input_51': 'require', 'Input_78': 'front_readonly', 'Input_80': 'front_readonly',
  'Input_82': 'front_readonly', 'Radio_25': 'require', 'Ximage_23': 'writable', 'Calendar_56': 'forbidden',
  'Validate_84': 'writable', 'DataSource_83': 'writable', 'MultiInput_21': 'require', 'MultiInput_53': 'forbidden',
  'RepeatTable_65': 'writable', 'Input_69': 'front_readonly', 'Input_70': 'require', 'Input_71': 'require', 'Input_75': 'require',
};

/// 1565 的定义，补上重复表的设置：样本里去掉了，这里照语料（2026-11-28 抓取）里同结构
/// 的 1568：至少 4 行、序号列 Input_69、可增删。[maxRows] 为空即不限。
Map<String, dynamic> form1565WithRowLimits({String maxRows = ''}) {
  final definition = reserveObject(asJsonObject(File('test/fixtures/hall_form_1565.json').readAsStringSync()));
  final plugins = jsonDecode(definition['plugins'] as String) as Map<String, dynamic>;
  ((plugins['plugins'] as Map)['RepeatTable_65']['attr'] as Map)['setInfo'] = {
    'minline': '4',
    'maxline': maxRows,
    'showIndex': true,
    'indexAssembly': 'Input_69',
    'buttons': {'add': true, 'del': true},
  };
  return {...definition, 'plugins': jsonEncode(plugins)};
}
