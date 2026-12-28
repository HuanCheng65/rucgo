/// 申请表里的证件号、银行账号：不发给模型，不明文落盘，照样能沿用。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/hall_filling.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/tasks/task_application.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/hall_fill.dart';
import 'package:rucgo/auth/session_cipher.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/hall/hall.dart';

import '../support/hall_engine.dart';
import '../support/hall_forms.dart';
import 'fake_data.dart';

const _matter = HallFormMatter(id: 543, name: '预约申请表', departments: ['学生处'], views: 0, guide: '', pcOnly: false);
const _bank = '6222000011112222333';
const _ids = ['110101200001010011', '110101200002020022'];

/// 把样本表里的一栏改名成银行卡号、一列改名成证件号。
Object? _relabel(Object? json, Map<String, String> names) => switch (json) {
      final Map m => {for (final e in m.entries) '${e.key}': _relabel(e.value, names)},
      final List l => [for (final e in l) _relabel(e, names)],
      final String s => names.entries.fold<String>(s, (text, e) => text.replaceAll(e.key, e.value)),
      _ => json,
    };

void main() {
  late HallForm form;
  late FakeData data;
  late MemoryHallHistory history;
  late ToolContext context;
  late HallFilling filling;
  late String table, name;
  const bank = '银行卡号', number = '证件号码';

  Future<HallFilling> start() async {
    final f = await HallFilling.start(_matter, data, reserveId: 42, auth: context.auth, history: history);
    addTearDown(f.release);
    return f;
  }

  setUp(() async {
    final plain = parseHallForm(form1565WithRowLimits(), form1565Launch) as HallForm;
    final phone = plain.blocks.whereType<HallFormField>().singleWhere((f) => f.key == 'Input_51').label!;
    final columns = plain.blocks.whereType<FormRepeat>().single.columns;
    final student = columns.singleWhere((c) => c.key == 'Input_71').label!;
    form = parseHallForm(
        (_relabel(form1565WithRowLimits(), {phone: bank, student: number})! as Map).cast<String, dynamic>(), form1565Launch) as HallForm;
    final repeat = form.blocks.whereType<FormRepeat>().single;
    table = repeat.label!;
    name = repeat.columns.singleWhere((c) => c.key == 'Input_70').label!;
    expect(repeat.columns.singleWhere((c) => c.key == 'Input_71').label, number);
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
    data = FakeData(
      onHallLaunch: (_) async => launch,
      onHallDraft: (l) async => HallDraft.start(await startTestEngine(), [form], {form.id: l.forms.single.prefill},
          appId: l.appId, env: const {'reserve_id': '42'}),
      onHallDataSource: (_, _) async => {
        'e': 0,
        'm': '操作成功',
        'd': {'list': {'name': '立德公寓 310', 'json_address': '立德公寓', 'time': '2026-12-11 19:00-21:00'}},
      },
    );
    history = MemoryHallHistory();
    await history.record(HallRecord(at: DateTime(2026, 11, 28, 20), matter: 543, fields: const {bank: _bank}, tables: {
      table: [
        {name: '王悦', number: _ids[0]},
        {name: '陈一凡', number: _ids[1]},
      ],
    }));
    context = ToolContext(data: data, refs: RefTable(), now: testNow, history: history);
    filling = await start();
    context.fillings.add(filling);
    context.refs.put('m', 'false:543', _matter);
  });

  Future<String> fill(Map<String, Object?> raw) async {
    final run = await ToolBox([const HallFillTool()], context: context, authorization: testAuthSession(context.auth))
        .run(ToolCall(id: 'c', name: 'hall_fill', arguments: jsonEncode({'matter': 'm_1', ...raw})));
    expect(run.failure, isNull, reason: run.content);
    return run.content;
  }

  List<String?> numbers(HallFilling f) {
    final t = f.tables.single;
    final column = t.repeat.columns.singleWhere((c) => c.label == number);
    return [for (final r in f.rowsOf(t)) ?f.cellText(column, r)];
  }

  void hidden(String text) {
    for (final secret in [_bank, ..._ids]) {
      expect(text, isNot(contains(secret)));
    }
  }

  test('沿用上次：号码填进表里，给模型的结果与提交说明里都没有', () async {
    hidden(await fill({}));
    final out = await fill({'reuse': 'last'});
    hidden(out);
    expect(out, contains('王悦'));
    expect(out, contains('已填（内容不提供，编号'));
    expect(filling.textOf(filling.fieldNamed(bank)), _bank);
    expect(numbers(filling), _ids);
    hidden(submitIntent(filling));
    expect(submitIntent(filling), contains('沿用 11月28日 那次'));
  });

  test('重写重复表：占位文字原样传回，号码留住；填进别的栏不行', () async {
    await fill({});
    await fill({'reuse': 'last'});
    final t = filling.tables.single;
    final column = t.repeat.columns.singleWhere((c) => c.label == number);
    final told = [for (final r in filling.rowsOf(t)) ?filling.cellTold(column, r)];
    hidden(await fill({
      'rows': {
        table: [
          {name: '陈一凡', number: told[1]},
          {name: '赵六', number: '110101200003030033'},
          {name: '王悦', number: told[0]},
          <String, Object?>{},
        ],
      },
    }));
    expect(numbers(filling), [_ids[1], '110101200003030033', _ids[0]]);

    final content = filling.fields.singleWhere((f) => f.field.key == 'MultiInput_21');
    final out = await fill({'fields': {content.id: told[0]}});
    hidden(out);
    expect(out, contains('不能填占位文字'));
    expect(filling.textOf(content), isNull);
  });

  test('提交说明：改了号码就变，注明用户说没说过', () async {
    final f = filling.fieldNamed(bank);
    await filling.fill(f, _bank);
    final before = submitIntent(filling, said: ['卡号是 6222 0000 1111 2222 333']);
    expect(before, contains('与用户说的一致'));
    expect(submitIntent(filling, said: ['卡号是 6222 0000 1111 2222 333']), before);
    await filling.fill(f, '6222000011112222444');
    final after = submitIntent(filling, said: ['卡号是 6222 0000 1111 2222 333']);
    expect(after, contains('用户没有说过这个号码'));
    expect(after, isNot(contains('2222444')));
    await filling.fill(f, '6222000011112222555');
    expect(submitIntent(filling), isNot(after));
  });

  test('记进对话的申请表里没有号码；沿用的重开后照样填回，手填的空着', () async {
    await fill({});
    await fill({'reuse': 'last'});
    final saved = jsonEncode(snapshotForm(filling));
    hidden(saved);
    final again = await start();
    expect(await fillFromTask(again, jsonDecode(saved) as Map<String, dynamic>), isEmpty);
    expect(again.textOf(again.fieldNamed(bank)), _bank);
    expect(numbers(again), _ids);

    await filling.fill(filling.fieldNamed(bank), '6222000011112222444');
    final typed = jsonEncode(snapshotForm(filling));
    expect(typed, isNot(contains('6222000011112222444')));
    final third = await start();
    await fillFromTask(third, jsonDecode(typed) as Map<String, dynamic>);
    expect(third.textOf(third.fieldNamed(bank)), isNull);
  });

  group('存在本机的记录', () {
    late Directory dir;
    late File file;
    final cipher = SessionCipher(SessionCipher.randomBytes(32));
    HallRecord record(int day) =>
        HallRecord(at: DateTime(2026, 12, day), matter: 543, fields: const {bank: _bank}, tables: const {});
    bool leaks() => dir.listSync().whereType<File>().any((f) => latin1.decode(f.readAsBytesSync()).contains(_bank));
    setUp(() {
      dir = Directory.systemTemp.createTempSync('hall_private');
      file = File('${dir.path}/hall_history.json');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('以前的明文换成密文，内容还在；写到一半留下的明文也删掉', () async {
      file.writeAsStringSync(jsonEncode([record(1).toJson()]));
      File('${file.path}.tmp').writeAsStringSync(jsonEncode([record(1).toJson()]));
      expect(leaks(), isTrue);
      final kept = FileHallHistory(file, cipher: () async => cipher);
      await kept.seal();
      expect(leaks(), isFalse);
      expect((await FileHallHistory(file, cipher: () async => cipher).of(543)).single.fields[bank], _bank);
    });

    test('取不到密钥：这次只留在内存里，不写明文；取到以后并进文件，不丢以前的', () async {
      SessionCipher? now = cipher;
      final kept = FileHallHistory(file, cipher: () async => now);
      await kept.record(record(1));
      now = null;
      await kept.record(record(2));
      expect([for (final r in await kept.of(543)) r.at.day], [2]);
      expect(leaks(), isFalse);
      now = cipher;
      await kept.record(record(3));
      expect([for (final r in await FileHallHistory(file, cipher: () async => cipher).of(543)) r.at.day], [3, 2, 1]);
    });

    test('读不懂的当作没交过', () async {
      file.writeAsStringSync('{坏的');
      expect(await FileHallHistory(file, cipher: () async => cipher).of(543), isEmpty);
    });
  });
}
