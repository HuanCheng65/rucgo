import 'dart:convert';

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
