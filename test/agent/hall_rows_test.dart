import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/hall_filling.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/hall_fill.dart' show submitIntent;
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/hall/hall.dart';

import '../support/hall_engine.dart';
import '../support/hall_forms.dart';
import 'fake_data.dart';

const _matter = HallFormMatter(id: 543, name: '一站式学生社区空间预约申请表', departments: ['学生处'], views: 0, guide: '', pcOnly: false);

/// 研讨室预约那张表（1565）：「其他申请人」至少 4 行，[maxRows] 为空即不限。
Future<HallFilling> _start({String maxRows = '', HallHistory? history}) async {
  final form = parseHallForm(form1565WithRowLimits(maxRows: maxRows), form1565Launch) as HallForm;
  final launch = HallLaunch(
    appId: 543,
    name: _matter.name,
    forms: [HallLaunchForm(form: form, prefill: const {'User_30': '某某'})],
    submitText: '',
    successText: '',
    departId: 1,
    entry: Uri.parse('https://service.ruc.edu.cn/v2/matter/m_start?id=543'),
    reserveId: 42,
  );
  final data = FakeData(
    onHallLaunch: (_) async => launch,
    onHallDraft: (l) async => HallDraft.start(await startTestEngine(), [form], {form.id: l.forms.single.prefill},
        appId: l.appId, env: const {'reserve_id': '42'}),
    onHallDataSource: (_, _) async => {
      'e': 0,
      'm': '操作成功',
      'd': {'list': {'name': '立德公寓 310', 'json_address': '立德公寓', 'time': '2026-12-11 19:00-21:00'}},
    },
  );
  final filling = await HallFilling.start(_matter, data,
      reserveId: 42, auth: ToolContext(data: data, refs: RefTable(), now: testNow).auth, history: history ?? MemoryHallHistory());
  addTearDown(filling.release);
  return filling;
}

HallFormField _column(HallFilling f, String key) => f.tables.single.repeat.columns.singleWhere((c) => c.key == key);

/// 在 [filling] 上照卡片的做法添一行：先要一个空位，再逐列写。
Future<int> _add(HallFilling filling, String name, {String number = '2023000001', String school = '信息学院'}) async {
  final t = filling.tables.single;
  final at = await filling.openRow(t);
  await filling.setCell(t, at, _column(filling, 'Input_70'), name);
  await filling.setCell(t, at, _column(filling, 'Input_71'), number);
  await filling.setCell(t, at, _column(filling, 'Input_75'), school);
  return at;
}

void main() {
  test('至少 4 行：先填按最少行数补出的空行，够了再往后添；只剩 4 行时不能删', () async {
    final filling = await _start();
    final t = filling.tables.single;
    // 草稿按最少行数补出 4 个空行，但一行都没填。
    expect(filling.rowsOf(t), hasLength(4));
    expect(filling.filledRows(t), isEmpty);
    expect(filling.rowsNeeded(t), 4);
    expect(filling.canAddRow(t), isTrue);
    expect(filling.canRemoveRow(t), isFalse);

    for (final (i, name) in ['甲', '乙', '丙', '丁'].indexed) {
      expect(await _add(filling, name), i);
    }
    expect(filling.rowsNeeded(t), 0);
    expect(filling.canRemoveRow(t), isFalse);
    expect(() => filling.removeRow(t, 0), throwsStateError);

    // 空行用完了：添在末尾。
    expect(await _add(filling, '戊'), 4);
    expect(filling.rowsOf(t), hasLength(5));
    expect(filling.canRemoveRow(t), isTrue);
    await filling.removeRow(t, 1);
    expect([for (final r in filling.rowsOf(t)) filling.rowName(t, r)], ['甲', '丙', '丁', '戊']);
    expect(filling.canRemoveRow(t), isFalse);
  });

  test('最多 5 行：到了不能再添', () async {
    final filling = await _start(maxRows: '5');
    final t = filling.tables.single;
    for (final name in ['甲', '乙', '丙', '丁']) {
      await _add(filling, name);
    }
    expect(filling.canAddRow(t), isTrue);
    await _add(filling, '戊');
    expect(filling.canAddRow(t), isFalse);
    expect(() => filling.openRow(t), throwsStateError);
  });

  test('一行缺的必填列按列名列出；行名取第一个填了的列', () async {
    final filling = await _start();
    final t = filling.tables.single;
    final at = await filling.openRow(t);
    await filling.setCell(t, at, _column(filling, 'Input_70'), '王悦');
    expect(filling.rowName(t, filling.rowsOf(t)[at]), '王悦');
    expect(filling.rowGaps(t, at), [_column(filling, 'Input_71').label, _column(filling, 'Input_75').label]);
    expect(filling.filledRows(t), [at]);
    expect(filling.rowsNeeded(t), 3);
  });

  test('从「往次填写」带入的一行注明哪次；带入后改过一格就不再注明；放弃时整表换回原样', () async {
    final history = MemoryHallHistory();
    final filling0 = await _start();
    final t0 = filling0.tables.single;
    String label(String key) => _column(filling0, key).label!;
    await history.record(HallRecord(at: DateTime(2026, 11, 28, 20), matter: 543, fields: const {}, tables: {
      t0.label: [
        {label('Input_70'): '王悦', label('Input_71'): '2023000011', label('Input_75'): '法学院'},
      ],
    }));

    final filling = await _start(history: history);
    final t = filling.tables.single;
    final past = filling.pastRows(t).single;
    final before = [for (final r in filling.rowsOf(t)) {...r}];
    final at = await filling.openRow(t);
    final taken = await filling.takePastRow(t, at, past);
    expect(taken.problems, isEmpty);
    filling.markRowFrom(t, at, past, taken.key);
    expect(filling.rowFrom(t, filling.rowsOf(t)[at]), DateTime(2026, 11, 28, 20));
    expect(filling.hasRow(t, past), isTrue);
    expect(filling.hasRow(t, past, except: at), isFalse);

    await filling.setCell(t, at, _column(filling, 'Input_75'), '新闻学院');
    expect(filling.rowFrom(t, filling.rowsOf(t)[at]), isNull);

    await filling.restoreRows(t, before);
    expect(filling.filledRows(t), isEmpty);
  });

  test('转网页填写：从预约转来的表带上同一个预约号', () async {
    final filling = await _start();
    expect(filling.webEntry.toString(), 'https://service.ruc.edu.cn/v2/matter/m_start?id=543&reserve_id=42');
  });

  test('用户在卡片上填的栏和行，核对时注明；之后被改成别的就不再注明', () async {
    final filling = await _start();
    final t = filling.tables.single;
    final phone = filling.fields.singleWhere((f) => f.field.key == 'Input_51');
    await filling.fill(phone, '13800000000');
    filling.markFieldByUser(phone);
    final at = await _add(filling, '赵六', number: '2023000014', school: '文学院');
    filling.markRowByUser(t, at);
    expect(submitIntent(filling), contains('=13800000000（用户在卡片上填写）'));
    expect(submitIntent(filling), contains('其他申请人所属学院=文学院（用户在卡片上填写）'));

    await filling.fill(phone, '13800000001');
    await filling.setCell(t, at, _column(filling, 'Input_75'), '新闻学院');
    expect(submitIntent(filling), isNot(contains('用户在卡片上填写')));
  });
}
