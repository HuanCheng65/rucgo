import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/hall/engine.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/reserve/reserve.dart';

import 'support/hall_engine.dart';
import 'support/hall_forms.dart';

Map<String, dynamic> _d(String name) =>
    reserveObject(asJsonObject(File('test/fixtures/$name.json').readAsStringSync()));

String _missing(String label) => '请填写$label';
String _missingInRow(int row, String label) => '请填写第 $row 行的$label';
String _short(String label, int n) => '$label至少 $n 字';
String _long(String label, int n) => '$label最多 $n 字';

Future<List<String>> _problems(HallDraft d) async => [
      for (final p in await d.problems(missing: _missing, missingInRow: _missingInRow, tooShort: _short, tooLong: _long))
        p.message
    ];

void main() {
  mountTests();

  test('引擎能跑：moment、拼音（带网页的首字母大写）', () async {
    final engine = await startTestEngine();
    addTearDown(engine.dispose);
    // 借一张表起引擎，再直接问工具函数。
    final form = parseHallForm(_d('hall_form_1589'), const {}) as HallForm;
    final draft = await HallDraft.start(engine, [form], const {}, appId: 1);
    expect(draft.violations, isEmpty);
  });

  group('引擎在后台 isolate 里', () {
    HallForm input() =>
        parseHallForm(syntheticForm([{'key': 'Input_1', 'type': 'dInput', 'init': '', 'data': {'value': '0'}}]), const {})
            as HallForm;

    test('连着改同一栏：算完之前显示最后键入的，旧结果晚到不会把它改回去', () async {
      final f = input();
      final draft = await HallDraft.start(await startTestEngine(), [f], const {}, appId: 1);
      addTearDown(draft.dispose);
      final typing = [for (final text in ['a', 'ab', 'abc']) draft.set(f, 'Input_1', text)];
      expect(draft.valueOf(f, 'Input_1'), 'abc');
      await typing.first;
      expect(draft.valueOf(f, 'Input_1'), 'abc');
      await Future.wait(typing);
      expect(draft.valueOf(f, 'Input_1'), 'abc');
      expect((await draft.payload())[1]!['Input_1'], 'abc');
    });

    test('脚本加载失败：照原样抛 HallEngineError', () async {
      final good = testEngineSources();
      await expectLater(
        HallEngine.spawn(HallEngineSources(moment: good.moment, pinyin: good.pinyin, engine: 'function (')),
        throwsA(isA<HallEngineError>().having((e) => e.message, 'message', contains('form_engine'))),
      );
    });

    test('调用里抛的错带回来，排在后面的照常执行', () async {
      final f = input();
      final engine = await startTestEngine();
      addTearDown(engine.dispose);
      await engine.load([f.engineSpec(1, const {})]);
      // 没有这张表：替身里抛错。
      final failing = engine.set(999, 'Input_1', 'x');
      final next = engine.set(f.id, 'Input_1', 'y');
      await expectLater(failing, throwsA(isA<HallEngineError>()));
      expect((await next).forms[f.id]!['Input_1']!.data, 'y');
    });

    test('关掉以后不能再调', () async {
      final engine = await startTestEngine();
      engine.dispose();
      expect(() => engine.check(), throwsStateError);
    });
  });

  group('调宿申请（1589）：显隐规则交给引擎执行', () {
    late HallDraft draft;
    late HallForm form;
    setUp(() async {
      form = parseHallForm(_d('hall_form_1589'), const {}) as HallForm;
      draft = await HallDraft.start(await startTestEngine(), [form], const {}, appId: 1);
    });
    tearDown(() => draft.dispose());

    test('选了互调才显示互调人；改成调宿至空床位，互调人藏起并清空', () async {
      expect(draft.visible(form, 'UserSearch_146'), isFalse);
      await draft.set(form, 'Radio_135', {'name': '互调', 'value': '1'});
      expect(draft.visible(form, 'UserSearch_146'), isTrue);
      expect(draft.visible(form, 'Radio_153'), isFalse);
      await draft.set(form, 'UserSearch_146', {'uid': '9', 'name': '某同学', 'read_show_name': ''});

      await draft.set(form, 'Radio_135', {'name': '调宿至空床位', 'value': '2'});
      expect(draft.visible(form, 'UserSearch_146'), isFalse);
      expect(draft.visible(form, 'Radio_153'), isTrue);
      expect((draft.valueOf(form, 'UserSearch_146') as Map)['uid'], '');
      expect(draft.violations, isEmpty);
    });

    test('启动时把要取的数据源算出来（参数取自各栏的值）', () async {
      final requests = draft.takeDataSources();
      expect(requests.map((r) => r.key), containsAll(['DataSource_176', 'DataSource_177']));
      final fields = requests.firstWhere((r) => r.key == 'DataSource_177').formFields();
      expect(fields['id'], '73');
      expect(fields['component'], 'DataSource_177');
      expect(fields['params[pluginKey]'], 'DataSource_177');
      expect(fields.containsKey('params[number]'), isTrue);
    });
  });

  group('研讨室预约（1565），发起环节的权限', () {
    const launch = {
      'User_30': 'front_readonly', 'User_32': 'front_readonly', 'User_54': 'forbidden', 'User_73': 'front_readonly',
      'Alert_27': 'writable', 'Input_51': 'require', 'Input_78': 'front_readonly', 'Input_80': 'front_readonly',
      'Input_82': 'front_readonly', 'Radio_25': 'require', 'Ximage_23': 'writable', 'Calendar_56': 'forbidden',
      'Validate_84': 'writable', 'DataSource_83': 'writable', 'MultiInput_21': 'require', 'MultiInput_53': 'forbidden',
      'RepeatTable_65': 'writable', 'Input_69': 'front_readonly', 'Input_70': 'require', 'Input_71': 'require', 'Input_75': 'require',
    };
    late HallDraft draft;
    late HallForm form;
    setUp(() async {
      form = parseHallForm(_d('hall_form_1565'), launch) as HallForm;
      draft = await HallDraft.start(await startTestEngine(), [form], {form.id: {'User_30': '某某', 'User_54': '审批人'}},
          appId: 1, env: const {'reserve_id': '42'});
    });
    tearDown(() => draft.dispose());

    test('数据源按预约号取；取回来的资源名称、地址、时段填进对应各栏', () async {
      final request = draft.takeDataSources().single;
      expect(request.key, 'DataSource_83');
      expect(request.formFields()['params[id]'], '42');
      await draft.applyDataSource(request, {
        'e': 0,
        'm': '操作成功',
        'd': {'list': {'name': '团体活动室-某公寓101', 'json_address': '某社区', 'time': '2026-12-01 12:00-13:00'}},
      });
      expect(draft.valueOf(form, 'Input_78'), '团体活动室-某公寓101');
      expect(draft.valueOf(form, 'Input_82'), '2026-12-01 12:00-13:00');
      // 数据源控件自己的值是整个返回，网页也把它一起提交。
      expect(((await draft.payload())[form.id]!['DataSource_83'] as Map)['list'], isNotNull);
    });

    test('没有预约号：取不成，算违规（这张表要从预约进来）', () async {
      final alone = await HallDraft.start(await startTestEngine(), [form], const {}, appId: 1);
      addTearDown(alone.dispose);
      expect(alone.violations, ['数据源要预约号（须从预约进入）']);
      expect(alone.takeDataSources(), isEmpty);
    });

    test('提交的键照 issave：不保存的不带，规则控件带', () async {
      final keys = (await draft.payload())[form.id]!.keys;
      expect(keys, containsAll(['Input_51', 'Radio_25', 'Validate_84', 'DataSource_83', 'RepeatTable_65', 'Alert_27']));
      expect(keys, isNot(contains('User_54')));
      expect(keys, isNot(contains('Calendar_56')));
      // 不保存的栏也有值（规则读得到），只是不提交。
      expect(draft.valueOf(form, 'User_54'), '审批人');
    });

    test('提交前检查：必填、验证规则、字数，照网页', () async {
      expect(await _problems(draft), containsAll(['请填写申请人1手机号', '请填写本人承诺', '资源名称、地址、预约时段不能为空！']));
      await draft.set(form, 'Input_51', '13800000000');
      await draft.set(form, 'Radio_25', {'name': '确认', 'value': '1'});
      await draft.set(form, 'MultiInput_21', '社团排练');
      await draft.set(form, 'Input_78', '团体活动室');
      await draft.set(form, 'Input_80', '某社区');
      await draft.set(form, 'Input_82', '2026-12-01 12:00-13:00');
      // 活动内容至少 10 字（字母按 rulesLength 折算，这里全是汉字）。
      expect(await _problems(draft), ['活动内容（需包括活动主题+主办单位+参与人数）至少 10 字']);
      await draft.set(form, 'MultiInput_21', '某社团 节目排练 共十人参加');
      expect(await _problems(draft), isEmpty);

      await draft.set(form, 'RepeatTable_65', [{'Input_69': '', 'Input_70': '同学甲', 'Input_71': '', 'Input_75': '某学院'}]);
      expect(await _problems(draft), ['请填写第 1 行的其他申请人学号']);
    });
  });
}

/// 网页控件挂载时对值的规整，2026-11-28 与网页 getSaveFormData 对照得来。
void mountTests() {
  HallForm form(List<Map<String, Object?>> fields) => parseHallForm({
        'id': 1,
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
                'mobileshow': true, 'status': {'isshow': true, 'issave': true, 'required': f['required'] ?? false},
                'description': f['key'], 'data': f['init'], 'initdata': f['init'], 'lkey': 'Table_1',
                'attr': {'data': f['data'], 'style': {}},
                'key': f['key'], 'type': f['type'],
              },
          },
          'rtplugins': [],
        }),
      }, const {}) as HallForm;

  test('时间栏：默认当前时间的填上 moment 写法，不带默认的空着写成空串', () async {
    HallDraft.now = () => DateTime(2026, 11, 28, 21, 44, 4);
    addTearDown(() => HallDraft.now = DateTime.now);
    final f = form([
      {'key': 'Calendar_1', 'type': 'dCalendar', 'init': null, 'data': {'datetype': 'date', 'defaulttime': 'thistime'}},
      {'key': 'Calendar_2', 'type': 'dCalendar', 'init': null, 'data': {'datetype': 'date', 'defaulttime': 'notime'}},
    ]);
    final draft = await HallDraft.start(await startTestEngine(), [f], const {}, appId: 1);
    addTearDown(draft.dispose);
    final values = (await draft.payload())[1]!;
    expect(values['Calendar_1'], startsWith('2026-11-28T21:44:04+'));
    expect(values['Calendar_2'], '');
  });

  test('必填单选有默认项的预先选上；没有默认项的保持原样', () async {
    final f = form([
      {'key': 'Radio_1', 'type': 'dRadio', 'init': [], 'required': true, 'data': {'options': [{'name': '甲', 'value': '1', 'default': 0}, {'name': '乙', 'value': '2', 'default': 1}]}},
      {'key': 'Radio_2', 'type': 'dRadio', 'init': [], 'required': true, 'data': {'options': [{'name': '甲', 'value': '1', 'default': 0}]}},
    ]);
    final draft = await HallDraft.start(await startTestEngine(), [f], const {}, appId: 1);
    addTearDown(draft.dispose);
    final values = (await draft.payload())[1]!;
    expect(values['Radio_1'], {'name': '乙', 'value': '2'});
    expect(values['Radio_2'], <Object?>[]);
  });

  group('重复表：照网页补首行、写行号', () {
    HallForm form(Map<String, Object?> setInfo) => parseHallForm(syntheticRepeatForm(setInfo), const {}) as HallForm;
    const numbered = {'showIndex': true, 'indexAssembly': 'Input_1', 'initAddOne': true, 'maxline': '2', 'buttons': {'add': true, 'del': true}};

    test('打开就有一行，行号是数字 1；增删后重新编号；删光补回一行', () async {
      final f = form(numbered);
      final draft = await HallDraft.start(await startTestEngine(), [f], const {}, appId: 1);
      addTearDown(draft.dispose);
      expect(draft.valueOf(f, 'RepeatTable_1'), [{'Input_1': 1, 'Input_2': ''}]);
      await draft.set(f, 'RepeatTable_1', [
        {'Input_1': 1, 'Input_2': '甲'},
        {'Input_1': '', 'Input_2': '乙'},
      ]);
      expect(draft.valueOf(f, 'RepeatTable_1'), [{'Input_1': 1, 'Input_2': '甲'}, {'Input_1': 2, 'Input_2': '乙'}]);
      await draft.set(f, 'RepeatTable_1', [{'Input_1': 2, 'Input_2': '乙'}]);
      expect(draft.valueOf(f, 'RepeatTable_1'), [{'Input_1': 1, 'Input_2': '乙'}]);
      await draft.set(f, 'RepeatTable_1', <Object?>[]);
      expect(draft.valueOf(f, 'RepeatTable_1'), [{'Input_1': 1, 'Input_2': ''}]);
    });

    test('设置读得出：行号列、最多两行、新行取各列的初值', () async {
      final repeat = form(numbered).blocks.whereType<FormRepeat>().single;
      expect(repeat.numberColumn, 'Input_1');
      expect(repeat.maxRows, 2);
      expect(repeat.blankRow, {'Input_1': '', 'Input_2': ''});
    });

    test('至少几行：打开就补齐并编号', () async {
      final f = form(const {'showIndex': true, 'indexAssembly': 'Input_1', 'initAddOne': true, 'minline': '3'});
      final draft = await HallDraft.start(await startTestEngine(), [f], const {}, appId: 1);
      addTearDown(draft.dispose);
      expect([for (final r in draft.valueOf(f, 'RepeatTable_1') as List) (r as Map)['Input_1']], [1, 2, 3]);
      expect(f.blocks.whereType<FormRepeat>().single.minRows, 3);
    });

    test('没开这两项的：不补行、不编号', () async {
      final f = form(const {'showIndex': false, 'indexAssembly': '', 'initAddOne': false});
      final draft = await HallDraft.start(await startTestEngine(), [f], const {}, appId: 1);
      addTearDown(draft.dispose);
      expect(draft.valueOf(f, 'RepeatTable_1'), <Object?>[]);
    });
  });

  test('条件提示框：条件从不成立变成成立时弹一次，按钮照设置', () async {
    final f = parseHallForm(syntheticForm([
      {'key': 'Radio_1', 'type': 'dRadio', 'init': [], 'data': {'options': [{'name': '已关注', 'value': '1'}, {'name': '未关注', 'value': '2'}]}},
      {
        'key': 'Alert_1', 'type': 'dAlert', 'data': {
          'type': 4, 'defaultOrApi': '2', 'condition': '{p_Radio_1}==2', 'errorType': 'warning',
          'keyval': {'{p_Radio_1}': {'key': 'Radio_1', 'type': 'plugin', 'evalVar': '_this.keyVal.Radio_1Data'}},
          'alertTitle': '温馨提示', 'alertContent': '请先关注', 'btn': '已关注', 'closeBtn': '退出申请',
        },
      },
    ]), const {}) as HallForm;
    final draft = await HallDraft.start(await startTestEngine(), [f], const {}, appId: 1);
    addTearDown(draft.dispose);
    expect(draft.takeAlerts(), isEmpty);
    await draft.set(f, 'Radio_1', {'name': '未关注', 'value': '2'});
    final alert = draft.takeAlerts().single;
    expect((alert.title, alert.content, alert.proceed, alert.exit), ('温馨提示', '请先关注', '已关注', '退出申请'));
    expect(alert.canProceed && alert.canExit, isTrue);
    // 仍是未关注：不再弹。
    await draft.set(f, 'Radio_1', {'name': '未关注', 'value': '2'});
    expect(draft.takeAlerts(), isEmpty);
    await draft.set(f, 'Radio_1', {'name': '已关注', 'value': '1'});
    await draft.set(f, 'Radio_1', {'name': '未关注', 'value': '2'});
    expect(draft.takeAlerts(), hasLength(1));
  });

  test('运算：两个日期都选了才算，算出数照网页写成 {value, type}；日期再改跟着重算', () async {
    Map<String, Object?> plugin(String key) => {'key': key, 'type': 'plugin', 'evalVar': '_this.keyVal.${key}Data'};
    final f = parseHallForm(syntheticForm([
      {'key': 'Calendar_1', 'type': 'dCalendar', 'init': '', 'data': dateSettings()},
      {'key': 'Calendar_2', 'type': 'dCalendar', 'init': '', 'data': dateSettings()},
      {
        'key': 'Count_1', 'type': 'dCount', 'init': {'type': 0, 'value': ''}, 'data': {
          'type': 'nrtablecount', 'bind': '', 'rule': '{f_dateDayMinus}({p_Calendar_1},{p_Calendar_2})+1',
          'keyval': {
            '{f_dateDayMinus}': {'key': 'dateDayMinus', 'type': 'func', 'evalMethod': '_this.dateDayMinus'},
            '{p_Calendar_1}': plugin('Calendar_1'),
            '{p_Calendar_2}': plugin('Calendar_2'),
          },
        },
      },
    ]), const {}) as HallForm;
    final draft = await HallDraft.start(await startTestEngine(), [f], const {}, appId: 1);
    addTearDown(draft.dispose);
    expect(draft.valueOf(f, 'Count_1'), {'type': 0, 'value': ''});
    await draft.set(f, 'Calendar_1', '2026-11-30T16:00:00.000Z');
    expect(draft.valueOf(f, 'Count_1'), {'type': 0, 'value': ''});
    await draft.set(f, 'Calendar_2', '2026-12-09T16:00:00.000Z');
    expect(draft.valueOf(f, 'Count_1'), {'type': 0, 'value': 10});
    await draft.set(f, 'Calendar_2', '2026-12-04T16:00:00.000Z');
    expect(draft.valueOf(f, 'Count_1'), {'type': 0, 'value': 5});
    expect(draft.violations, isEmpty);
  });

  test('逐行取的数据源：按行组参数，只为变了的行取，回来填进那一行', () async {
    final f = parseHallForm(syntheticRepeatForm(const {'showIndex': false, 'initAddOne': false}, extra: {
      'DataSource_1': {
        'key': 'DataSource_1', 'type': 'dDataSource', 'description': '数据源', 'lkey': '', 'mobileshow': false,
        'data': {'list': []}, 'initdata': {'list': []}, 'status': {'isshow': true, 'issave': true},
        'attr': {
          'data': {
            'type': 2, 'sourceid': 9, 'activeType': 1, 'selectRetable': 'RepeatTable_1', 'resultKey': 'setrplugin',
            'onlyRefresh': 1, 'runStatus': [], 'targetColumn': 1, 'sourceConfig': {},
            'conditions': [
              {'key': 'kw', 'type': 1, 'value': 'Input_2', 'isTrigger': 0},
              {'key': 'kind', 'type': 0, 'value': 'accommodation', 'isTrigger': 0},
            ],
            'mapConfig': {'Input_1': {'key': 'one', 'targetColumn': ''}},
          },
          'style': {},
        },
      },
    }), const {}) as HallForm;
    final draft = await HallDraft.start(await startTestEngine(), [f], const {}, appId: 1);
    addTearDown(draft.dispose);
    expect(draft.takeDataSources(), isEmpty);

    await draft.set(f, 'RepeatTable_1', [{'Input_1': '', 'Input_2': '甲'}]);
    final first = draft.takeDataSources().single;
    final fields = first.formFields();
    expect((fields['params[kw]'], fields['params[kind]'], fields['params[rRetableRowNum]']), ('甲', 'accommodation', '0'));
    await draft.applyDataSource(first, {'e': 0, 'm': '', 'd': {'list': {'one': '结果甲'}}});
    expect(draft.valueOf(f, 'RepeatTable_1'), [{'Input_1': '结果甲', 'Input_2': '甲'}]);

    // 加一行：只取新的那行。
    await draft.set(f, 'RepeatTable_1', [{'Input_1': '结果甲', 'Input_2': '甲'}, {'Input_1': '', 'Input_2': '乙'}]);
    final second = draft.takeDataSources().single;
    expect(second.formFields()['params[rRetableRowNum]'], '1');
    await draft.applyDataSource(second, {'e': 0, 'm': '', 'd': {'list': {'one': '结果乙'}}});
    expect((draft.valueOf(f, 'RepeatTable_1') as List)[1], {'Input_1': '结果乙', 'Input_2': '乙'});

    // 删一行：不取。
    await draft.set(f, 'RepeatTable_1', [{'Input_1': '结果乙', 'Input_2': '乙'}]);
    expect(draft.takeDataSources(), isEmpty);
    expect(draft.violations, isEmpty);
  });

  test('引用由服务端预填：给了就显示；显示着却空着的，转网页', () async {
    final f = parseHallForm(syntheticForm([
      {'key': 'Quote_1', 'type': 'dQuote', 'label': '姓名', 'init': '', 'data': {'rule': '{form9.User_1}', 'type': 'string'}},
    ]), const {}) as HallForm;
    final filled = await HallDraft.start(await startTestEngine(), [f], {1: {'Quote_1': '某某'}}, appId: 1);
    addTearDown(filled.dispose);
    expect(filled.valueOf(f, 'Quote_1'), '某某');
    expect(filled.violations, isEmpty);
    final empty = await HallDraft.start(await startTestEngine(), [f], const {}, appId: 1);
    addTearDown(empty.dispose);
    expect(empty.violations, ['空着的引用 Quote_1']);
  });

  test('数据源把一组行填进重复表：每行取各列初值，再按 childrens 写入；空结果是没有行', () async {
    final f = parseHallForm(syntheticRepeatForm(const {'showIndex': false, 'initAddOne': false}, extra: {
      'DataSource_1': {
        'key': 'DataSource_1', 'type': 'dDataSource', 'description': '数据源', 'lkey': '', 'mobileshow': false,
        'data': {'list': []}, 'initdata': {'list': []}, 'status': {'isshow': true, 'issave': true},
        'attr': {
          'data': {
            'type': 1, 'sourceid': 9, 'activeType': 0, 'resultKey': 'setplugin', 'onlyRefresh': 1, 'runStatus': [],
            'targetColumn': 1, 'sourceConfig': {}, 'conditions': [],
            'mapConfig': {
              'RepeatTable_1': {'key': 'courses', 'targetColumn': '', 'childrens': {'Input_2': {'key': 'name', 'targetColumn': ''}}},
            },
          },
          'style': {},
        },
      },
    }), const {}) as HallForm;
    final draft = await HallDraft.start(await startTestEngine(), [f], const {}, appId: 1);
    addTearDown(draft.dispose);
    final request = draft.takeDataSources().single;
    await draft.applyDataSource(request, {
      'e': 0, 'm': '', 'd': {
        'list': {'courses': [{'name': '甲'}, {'name': '乙'}]},
      },
    });
    expect(draft.valueOf(f, 'RepeatTable_1'), [{'Input_1': '', 'Input_2': '甲'}, {'Input_1': '', 'Input_2': '乙'}]);
    // 这个账号实测返回的就是空数组：取不到键，网页写成没有行。
    await draft.applyDataSource(request, {'e': 0, 'm': '', 'd': {'list': <Object?>[]}});
    expect(draft.valueOf(f, 'RepeatTable_1'), <Object?>[]);
    expect(draft.violations, isEmpty);
  });
}
