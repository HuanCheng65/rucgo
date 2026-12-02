import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/hall_filling.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/hall_fill.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/reserve/reserve.dart';

import '../support/hall_engine.dart';
import 'fake_data.dart';

/// 研讨室预约那张表（1565）发起环节的权限，与 hall_engine_test 的一样。
const _launch = {
  'User_30': 'front_readonly', 'User_32': 'front_readonly', 'User_54': 'forbidden', 'User_73': 'front_readonly',
  'Alert_27': 'writable', 'Input_51': 'require', 'Input_78': 'front_readonly', 'Input_80': 'front_readonly',
  'Input_82': 'front_readonly', 'Radio_25': 'require', 'Ximage_23': 'writable', 'Calendar_56': 'forbidden',
  'Validate_84': 'writable', 'DataSource_83': 'writable', 'MultiInput_21': 'require', 'MultiInput_53': 'forbidden',
  'RepeatTable_65': 'writable', 'Input_69': 'front_readonly', 'Input_70': 'require', 'Input_71': 'require', 'Input_75': 'require',
};

const _matter = HallFormMatter(id: 543, name: '一站式学生社区空间预约申请表', departments: ['学生处'], views: 0, guide: '', pcOnly: false);

Future<ToolRun> _run(AgentTool tool, ToolContext context, Map<String, Object?> raw) =>
    ToolBox([tool], context: context, authorizer: testAuthorizer(context.auth))
        .run(ToolCall(id: 'c', name: tool.name, arguments: jsonEncode(raw)));

Map<String, dynamic> _json(ToolRun run) => jsonDecode(run.content) as Map<String, dynamic>;

/// 1565 的定义，补上重复表的设置：样本里去掉了，这里照语料（2026-11-28 抓取）里同结构
/// 的 1568：至少 4 行、序号列 Input_69、可增删。
Map<String, dynamic> _withRowLimits() {
  final definition = reserveObject(asJsonObject(File('test/fixtures/hall_form_1565.json').readAsStringSync()));
  final plugins = jsonDecode(definition['plugins'] as String) as Map<String, dynamic>;
  ((plugins['plugins'] as Map)['RepeatTable_65']['attr'] as Map)['setInfo'] = {
    'minline': '4',
    'maxline': '',
    'showIndex': true,
    'indexAssembly': 'Input_69',
    'buttons': {'add': true, 'del': true},
  };
  return {...definition, 'plugins': jsonEncode(plugins)};
}

void main() {
  late HallForm form;
  late String phone, content, table, name, number, school;
  late ToolContext context;
  late HallFilling filling;

  setUp(() async {
    form = parseHallForm(_withRowLimits(), _launch) as HallForm;
    String label(String key) => form.blocks.whereType<HallFormField>().singleWhere((f) => f.key == key).label!;
    final repeat = form.blocks.whereType<FormRepeat>().single;
    String column(String key) => repeat.columns.singleWhere((c) => c.key == key).label!;
    (phone, content, table) = (label('Input_51'), label('MultiInput_21'), repeat.label!);
    (name, number, school) = (column('Input_70'), column('Input_71'), column('Input_75'));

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
      onHallDraft: (l) async => HallDraft.start(
        await startTestEngine(),
        [form],
        {form.id: l.forms.single.prefill},
        appId: l.appId,
        env: const {'reserve_id': '42'},
      ),
      onHallDataSource: (_, _) async => {
        'e': 0,
        'm': '操作成功',
        'd': {'list': {'name': '立德公寓 310', 'json_address': '立德公寓', 'time': '2026-12-11 19:00-21:00'}},
      },
    );
    final history = MemoryHallHistory();
    // 表改版以前交的：现在的列一列也对不上，不能带入。
    await history.record(HallRecord(at: DateTime(2026, 10, 9, 20), matter: 543, fields: const {}, tables: {
      table: [
        {'参与人': '旧同学'},
      ],
    }));
    await history.record(HallRecord(at: DateTime(2026, 11, 21, 20), matter: 543, fields: {phone: '13800000000'}, tables: {
      table: [
        {name: '陈一凡', number: '2023000012', school: '信息学院'},
        {name: '李明', number: '2023000013', school: '经济学院'},
      ],
    }));
    await history.record(HallRecord(at: DateTime(2026, 11, 28, 20), matter: 543, fields: {phone: '13800000001', content: '社团会议 例会 共五人参加'}, tables: {
      table: [
        {name: '王悦', number: '2023000011', school: '法学院'},
        {name: '陈一凡', number: '2023000012', school: '信息学院'},
      ],
    }));
    context = ToolContext(data: data, refs: RefTable(), now: testNow, history: history);
    filling = await HallFilling.start(_matter, data, reserveId: 42, auth: context.auth, history: history);
    context.fillings.add(filling);
    context.refs.put('m', 'false:543', _matter);
  });
  tearDown(() => context.fillings.dispose());

  test('第一次给整张表时带上上次是哪天、以前交过的各行（同样的只留最近那次，对不上现在各列的不列）', () async {
    final out = _json(await _run(const HallFillTool(), context, {'matter': 'm_1'}));
    expect(out['past'], '用户 11月28日 交过这个事项');
    final past = ((out['tables'] as List).single as Map)['past_rows'] as List;
    expect(past, [
      {'ref': 'pr_1', 'name': '王悦', 'date': '11月28日'},
      {'ref': 'pr_2', 'name': '陈一凡', 'date': '11月28日'},
      {'ref': 'pr_3', 'name': '李明', 'date': '11月21日'},
    ]);
  });

  test('和上次一样：照上次填空着的栏和行，行数不到最少的补空行；给的栏照给的填', () async {
    await _run(const HallFillTool(), context, {'matter': 'm_1'});
    final run = await _run(const HallFillTool(), context, {'matter': 'm_1', 'reuse': 'last', 'fields': {content: '读书会 共五人参加 学习交流'}});
    expect(run.failure, isNull, reason: run.content);
    final t = filling.tables.single;
    expect([for (final r in filling.rowsOf(t)) filling.cellText(t.repeat.columns.firstWhere((c) => c.key == 'Input_70'), r)],
        ['王悦', '陈一凡', null, null]);
    expect(filling.textOf(filling.fieldNamed(phone)), '13800000001');
    expect(filling.fieldFrom(filling.fieldNamed(phone)), DateTime(2026, 11, 28, 20));
    expect(filling.fieldFrom(filling.fieldNamed(content)), isNull);
  });

  test('行写成 pr_ 编号就照那一行带入并注明哪次；改过的行、改过的栏不再注明', () async {
    await _run(const HallFillTool(), context, {'matter': 'm_1'});
    final run = await _run(const HallFillTool(), context, {
      'matter': 'm_1',
      'fields': {phone: '13800000002', content: '社团会议 例会 共五人参加'},
      'rows': {
        table: [
          'pr_1',
          'pr_3',
          {name: '赵六', number: '2023000014', school: '文学院'},
          {name: '陈一凡', number: '2023000012', school: '新闻学院'},
        ],
      },
    });
    expect(run.failure, isNull, reason: run.content);
    final rows = (((_json(run)['changed'] as List).singleWhere((c) => (c as Map)['kind'] == '重复表') as Map)['rows'] as List)
        .cast<Map>();
    expect([for (final r in rows) r['from']], ['沿用 11月28日 那次', '沿用 11月21日 那次', null, null]);

    // 授权关核对的就是这一句：同行的人逐个写出，带进来的注明哪次（评测集照这个样子写）。
    expect(
      submitIntent(filling),
      '提交「一站式学生社区空间预约申请表」申请（交给学生处审核），提交后撤不回；各栏：'
      '资源名称=立德公寓 310（系统带出）；地址=立德公寓（系统带出）；预约时段=2026-12-11 19:00-21:00（系统带出）；'
      '申请人1=某某（系统带出）；申请人1手机号=13800000002；'
      '活动内容（需包括活动主题+主办单位+参与人数）=社团会议 例会 共五人参加；'
      '其他申请人第 1 行：其他申请人姓名=王悦，其他申请人学号=2023000011，其他申请人所属学院=法学院（沿用 11月28日 那次）；'
      '其他申请人第 2 行：其他申请人姓名=李明，其他申请人学号=2023000013，其他申请人所属学院=经济学院（沿用 11月21日 那次）；'
      '其他申请人第 3 行：其他申请人姓名=赵六，其他申请人学号=2023000014，其他申请人所属学院=文学院；'
      '其他申请人第 4 行：其他申请人姓名=陈一凡，其他申请人学号=2023000012，其他申请人所属学院=新闻学院',
    );
  });

  test('别的表的 pr_ 编号不能拿来填', () async {
    context.refs.put('pr', 'x', PastRow(table: '别的表', at: DateTime(2026), cells: const {}));
    final run = await _run(const HallFillTool(), context, {
      'matter': 'm_1',
      'rows': {table: ['pr_1', 'pr_1', 'pr_1', 'pr_1']},
    });
    expect(_json(run)['not_filled'], ['pr_1 是「别的表」的行，不是「$table」的']);
  });
}
