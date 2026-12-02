import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/reserve/reserve.dart';

import '../support/hall_engine.dart';

/// 研讨室预约那张表（1565）发起环节的权限，与 hall_engine_test 的一样。
const _launch = {
  'User_30': 'front_readonly', 'User_32': 'front_readonly', 'User_54': 'forbidden', 'User_73': 'front_readonly',
  'Alert_27': 'writable', 'Input_51': 'require', 'Input_78': 'front_readonly', 'Input_80': 'front_readonly',
  'Input_82': 'front_readonly', 'Radio_25': 'require', 'Ximage_23': 'writable', 'Calendar_56': 'forbidden',
  'Validate_84': 'writable', 'DataSource_83': 'writable', 'MultiInput_21': 'require', 'MultiInput_53': 'forbidden',
  'RepeatTable_65': 'writable', 'Input_69': 'front_readonly', 'Input_70': 'require', 'Input_71': 'require', 'Input_75': 'require',
};

HallRecord _record(int matter, DateTime at, String phone) =>
    HallRecord(at: at, matter: matter, fields: {'联系电话': phone}, tables: const {});

void main() {
  test('记下交上去的研讨室申请：可填的各栏与填了的各行；系统带出的、本人承诺、序号、空行不记', () async {
    final form = parseHallForm(
        reserveObject(asJsonObject(File('test/fixtures/hall_form_1565.json').readAsStringSync())), _launch) as HallForm;
    final draft = await HallDraft.start(await startTestEngine(), [form], {form.id: {'User_30': '某某'}},
        appId: 1, env: const {'reserve_id': '42'});
    addTearDown(draft.dispose);
    await draft.set(form, 'Input_51', '13800000000');
    await draft.set(form, 'MultiInput_21', '某社团 节目排练 共十人参加');
    await draft.set(form, 'Radio_25', {'name': '确认', 'value': '1'});
    await draft.set(form, 'Input_78', '团体活动室');
    await draft.set(form, 'RepeatTable_65', [
      {'Input_69': '', 'Input_70': '同学甲', 'Input_71': '2023000001', 'Input_75': '信息学院'},
      {'Input_69': '', 'Input_70': '同学乙', 'Input_71': '', 'Input_75': ''},
      // 按最少行数补出来、还没填的行。
      {'Input_69': '', 'Input_70': '', 'Input_71': '', 'Input_75': ''},
      {'Input_69': '', 'Input_70': '', 'Input_71': '', 'Input_75': ''},
    ]);

    final record = recordOf(draft, matter: 543, at: DateTime(2026, 12, 2, 20));
    final applicant = form.blocks.whereType<HallFormField>().singleWhere((f) => f.key == 'Input_51').label!;
    final content = form.blocks.whereType<HallFormField>().singleWhere((f) => f.key == 'MultiInput_21').label!;
    final table = form.blocks.whereType<FormRepeat>().single;
    String column(String key) => table.columns.singleWhere((c) => c.key == key).label!;
    expect(record.fields, {applicant: '13800000000', content: '某社团 节目排练 共十人参加'});
    expect(record.tables, {
      table.label: [
        {column('Input_70'): '同学甲', column('Input_71'): '2023000001', column('Input_75'): '信息学院'},
        {column('Input_70'): '同学乙'},
      ],
    });
    // 落盘再读回来一样。
    expect(HallRecord.fromJson(record.toJson()).toJson(), record.toJson());
  });

  test('按事项取，新的在前；每个事项只留最近十次；退出时清空', () async {
    final dir = await Directory.systemTemp.createTemp('hall_history');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/assistant/hall_history.json');
    final history = FileHallHistory(file);
    expect(await history.of(543), isEmpty);
    await history.record(_record(546, DateTime(2026, 11, 1), '13900000000'));
    for (var day = 1; day <= 12; day++) {
      await history.record(_record(543, DateTime(2026, 11, day), '1380000${day.toString().padLeft(4, '0')}'));
    }
    // 另起一份读同一个文件：记录在盘上。
    final again = FileHallHistory(file);
    final kept = await again.of(543);
    expect([for (final r in kept) r.at.day], [12, 11, 10, 9, 8, 7, 6, 5, 4, 3]);
    expect([for (final r in await again.of(546)) r.fields['联系电话']], ['13900000000']);

    await again.clear();
    expect(await file.exists(), isFalse);
    expect(await again.of(543), isEmpty);
  });
}
