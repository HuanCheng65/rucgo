/// 报修并进办事流程：hall_search 找得到，hall_fill 填，hall_submit 交（一律先给预览卡），
/// hall_status 查进度。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/repair_filling.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/hall_fill.dart';
import 'package:rucgo/agent/tools/hall_search.dart';
import 'package:rucgo/agent/tools/hall_status.dart';
import 'package:rucgo/systems/repair/repair.dart';

import 'fake_data.dart';

Map<String, dynamic> _json(ToolRun run) => jsonDecode(run.content) as Map<String, dynamic>;

RepairForm _form({bool photoRequired = false}) => RepairForm(
      id: 281,
      name: '校园网报修',
      description: '校园网故障报修',
      department: '信息技术中心',
      fields: [
        const RepairField(control: 'IDCode', type: RepairFieldType.identity, name: 'IDCode', label: '学工号', required: true),
        const RepairField(control: 'FullName', type: RepairFieldType.identity, name: 'FullName', label: '姓名', required: true),
        const RepairField(
          control: 'Radio',
          type: RepairFieldType.choice,
          name: 'Radio_1',
          label: '故障类型',
          required: true,
          options: [RepairOption(label: '无线网络', value: 'wifi'), RepairOption(label: '有线网络', value: 'wired')],
        ),
        const RepairField(control: 'Input', type: RepairFieldType.text, name: 'Input_1', label: '故障地点', required: true),
        const RepairField(control: 'TextArea', type: RepairFieldType.longText, name: 'TextArea_1', label: '故障描述', required: true),
        RepairField(control: 'UploadFiles', type: RepairFieldType.files, name: 'Files_1', label: '故障照片', required: photoRequired),
        const RepairField(control: 'MobilePhone', type: RepairFieldType.contact, name: 'mobilePhone', label: '手机', required: true),
      ],
    );

FakeData _data({required List<Map<String, Object>> sent, bool photoRequired = false}) => FakeData(matters: () async => const [])
  ..onRepairForm = ((kind) async => kind == RepairKind.network ? _form(photoRequired: photoRequired) : throw StateError('只有校园网'))
  ..onRepairIdentity = (() async => const RepairIdentity(idCode: '2023000001', fullName: '张三', contacts: {'mobilePhone': '13800001111'}))
  ..onRepairRoute = ((_) async => const RepairRoute(flowId: 't2', assignees: [RepairAssignee(type: 'user', code: 'u1', name: '王工')]))
  ..onSubmitRepair = ((kind, body) async => sent.add(body))
  ..onRepairTickets = (() async => [
        RepairTicket(
          kind: RepairKind.network,
          entityId: 'e1',
          processId: 'p1',
          formNo: 'NO1',
          state: RepairState.processing,
          created: DateTime(2026, 11, 29),
          webUrl: Uri.parse('https://my.ruc.edu.cn/'),
        ),
      ]);

ToolContext _context(FakeData data, AuthMode mode) =>
    ToolContext(data: data, refs: RefTable(), now: testNow, auth: MemoryAuthStore(AuthSettings(mode: mode)));

Future<ToolRun> _call(ToolContext context, AgentTool tool, Map<String, Object?> args) =>
    ToolBox([tool], context: context, authorization: testAuthSession(context.auth))
        .run(ToolCall(id: 'c', name: tool.name, arguments: jsonEncode(args)));

void main() {
  test('搜「报修」列出报修单；填写按栏目名、选项上的字，联系方式按个人信息预填；提交一律先给预览卡', () async {
    final sent = <Map<String, Object>>[];
    final context = _context(_data(sent: sent), AuthMode.all);
    final search = _json(await _call(context, const HallSearchTool(), {'query': '网络报修'}));
    final repair = (search['matters'] as List).single as Map<String, dynamic>;
    expect(repair['name'], '校园网报修');
    expect(repair['how'], contains('hall_fill'));
    final id = repair['id'] as String;

    final fill = await _call(context, const HallFillTool(), {
      'matter': id,
      'fields': {'故障类型': '无线网络', '故障地点': '品园三楼', '故障描述': '连不上 RUC-WiFi'},
    });
    final out = _json(fill);
    expect(out['missing'], isEmpty, reason: fill.content);
    expect([for (final f in out['fields'] as List) f['name']], ['故障类型', '故障地点', '故障描述', '手机']);
    expect((out['fields'] as List).last['value'], '13800001111');

    // 全部直接办理也先给预览卡：报修的提交接口还没在真实账号上走通过。
    final submit = await _call(context, const HallSubmitTool(), {'matter': id});
    expect(_json(submit)['waiting_for_user'], contains('提交报修'));
    expect(sent, isEmpty);
    final filling = (submit.output!.cards.single as RepairFillCard).filling;
    expect(filling.pending, isNotNull);
    await filling.submit();
    expect(sent.single['bizData'], {
      'IDCode': '2023000001',
      'FullName': '张三',
      'Radio_1': 'wifi',
      'Input_1': '品园三楼',
      'TextArea_1': '连不上 RUC-WiFi',
      'mobilePhone': '13800001111',
    });
    expect(filling.state, RepairFillState.submitted);
  });

  test('必填栏空着不交；不在选项里的值写进 not_filled；必填照片的表交给报修页', () async {
    final sent = <Map<String, Object>>[];
    final context = _context(_data(sent: sent), AuthMode.all);
    final id = ((_json(await _call(context, const HallSearchTool(), {'query': '报修'}))['matters'] as List).single as Map)['id'];
    final fill = _json(await _call(context, const HallFillTool(), {'matter': id, 'fields': {'故障类型': '断电'}}));
    expect(fill['not_filled'].single, contains('只能选：无线网络、有线网络'));
    final held = _json(await _call(context, const HallSubmitTool(), {'matter': id}));
    expect(held['missing'], ['故障类型', '故障地点', '故障描述']);
    expect(sent, isEmpty);

    final photo = _context(_data(sent: sent, photoRequired: true), AuthMode.all);
    final pid = ((_json(await _call(photo, const HallSearchTool(), {'query': '报修'}))['matters'] as List).single as Map)['id'];
    expect((await _call(photo, const HallFillTool(), {'matter': pid})).failure, contains('上传照片'));
  });

  test('hall_status 列出报修单的进度', () async {
    final context = _context(_data(sent: []), AuthMode.reversible);
    final out = _json(await _call(context, const HallStatusTool(), {}));
    expect(out['repairs'], [
      {'name': '校园网报修', 'status': '处理中', 'submitted': '2026-11-29'},
    ]);
  });
}
