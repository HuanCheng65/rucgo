// 已装迷你应用公开的数据和动作：find_tools 现查，run_code 里调；动作按声明的后果过授权关。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/code_mode.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/mini_app_tools.dart';
import 'package:rucgo/capabilities/general/exports.dart' show AppActionFailed;

import 'fake_data.dart';

Map<String, Map<String, Object?>> _exports(String file) =>
    (jsonDecode(File('test/fixtures/miniapps/$file.manifest.json').readAsStringSync())['exports'] as Map<String, Object?>)
        .cast<String, Map<String, Object?>>();

class _Apps {
  final installed = <AppExports>[
    (id: 'parcels', name: '取快递', exports: _exports('parcels')),
  ];
  final views = <String, Map<String, Object?>>{
    'parcels': {
      'waiting': [
        {'code': '3-2-1008', 'station': '东区驿站', 'deadline': '2026-12-14T00:00:00.000Z'},
      ],
    },
  };
  final ran = <(String, String, Object?)>[];
  var known = true;
  Object? result;
  String? fails;

  late final source = MiniAppSource(
    apps: () async => installed,
    views: (id) async => views[id] ?? const {},
    run: (id, name, input) async {
      ran.add((id, name, input));
      if (fails case final why?) throw AppActionFailed(why);
      return (known: known, result: result);
    },
  );
}

Future<String> _runtime() async => File('assets/miniapp/runtime.js').readAsStringSync();

ToolBox _box(_Apps apps, {AuthMode mode = AuthMode.reversible}) => ToolBox(
      const [],
      context: contextWith(FakeData()),
      authorization: testAuthSession(MemoryAuthStore(AuthSettings(mode: mode))),
      codeRuntime: _runtime,
      apps: apps.source,
    );

Future<Map<String, Object?>> _call(ToolBox box, String name, [Map<String, Object?> args = const {}]) async =>
    jsonDecode((await box.run(ToolCall(id: 'c1', name: name, arguments: jsonEncode(args)))).content)
        as Map<String, Object?>;

void main() {
  test('清单里的形状换成 JSON Schema 和 TypeScript', () {
    final type = _exports('parcels')['waiting']!['type'];
    expect(schemaToTs(type), '{code: string, station?: string, deadline?: string /* ISO 时间 */}[]');
    expect(schemaToJson(type), {
      'type': 'array',
      'items': {
        'type': 'object',
        'properties': {
          'code': {'type': 'string'},
          'station': {'type': 'string'},
          'deadline': {'type': 'string', 'description': 'ISO 时间，如 2026-12-12T08:00:00+08:00'},
        },
        'required': ['code'],
      },
    });
    expect(schemaToJson({'string': '取件码'}), {'type': 'string', 'description': '取件码'});
    expect(schemaToTs({'list': {'string': '日期'}}), 'Array<string /* 日期 */>');
  });

  test('工具列表不随应用变；find_tools 现查已装的应用', () async {
    final apps = _Apps();
    final box = _box(apps);
    final before = jsonEncode([for (final s in box.specs) s.toJson()]);
    expect([for (final s in box.specs) s.name], [runCodeName, findToolsName]);

    final found = await _call(box, findToolsName, {'query': '快递'});
    final tools = found['tools'] as List;
    expect([for (final t in tools) t['name']], containsAll(['app_parcels_waiting', 'app_parcels_markPicked']));
    final view = tools.firstWhere((t) => t['name'] == 'app_parcels_waiting');
    expect(view['returns'], contains('code: string'));
    final action = tools.firstWhere((t) => t['name'] == 'app_parcels_markPicked');
    expect(action['parameters'], {
      'type': 'object',
      'properties': {
        'input': {'type': 'string', 'description': '取件码'},
      },
      'required': ['input'],
    });

    apps.installed.add((id: 'studyrooms', name: '研讨间', exports: _exports('studyrooms')));
    expect(jsonEncode([for (final s in box.specs) s.toJson()]), before);
    final again = await _call(box, findToolsName, {'query': '研讨间'});
    expect([for (final t in again['tools'] as List) t['name']], contains('app_studyrooms_watching'));
  });

  test('run_code 里读数据、调动作；local 的动作按授权设置直接交给应用', () async {
    final apps = _Apps();
    final box = _box(apps);
    final steps = <StepTopic>[];
    final run = await box.run(
      ToolCall(
        id: 'c1',
        name: runCodeName,
        arguments: jsonEncode({
          'title': '标记已取',
          'code': '''
const { value } = await tools.app_parcels_waiting();
for (const p of value) await tools.app_parcels_markPicked({ input: p.code });
return value.length;
''',
        }),
      ),
      steps: (call, topic, run) => run == null ? steps.add(topic) : null,
    );
    expect(jsonDecode(run.content)['result'], 1);
    expect(apps.ran, [('parcels', 'markPicked', '3-2-1008')]);
    expect([for (final t in steps.whereType<AppTopic>()) (t.app, t.what, t.action)], [
      ('取快递', '待取快递', false),
      ('取快递', '将快递标为已取', true),
    ]);
  });

  test('改别处的动作（write）在「能撤销的直接办」下放待确认卡片', () async {
    final apps = _Apps();
    apps.installed[0].exports['markPicked']!['consequence'] = 'write';
    final out = await _call(_box(apps), 'app_parcels_markPicked', {'input': '3-2-1008'});
    expect(out['done'], false);
    expect(out['waiting_for_user'], isNotNull);
    expect(apps.ran, isEmpty);
  });

  test('动作的结果、做不成的原因都交给模型；以前做的应用只说交给了它', () async {
    final apps = _Apps()..result = {'left': 2};
    final box = _box(apps);
    Future<Map<String, Object?>> pick() => _call(box, 'app_parcels_markPicked', {'input': '3-2-1008'});
    expect(await pick(), {'done': true, 'result': {'left': 2}});
    apps.fails = '没有这件快递';
    expect(await pick(), {'done': false, 'error': '没有这件快递'});
    apps
      ..fails = null
      ..result = null
      ..known = false;
    expect((await pick())['note'], contains('以应用里显示的为准'));
  });

  test('应用还没交过数据时说明一句', () async {
    final apps = _Apps()..views.clear();
    final out = await _call(_box(apps), 'app_parcels_waiting');
    expect(out['value'], isNull);
    expect(out['note'], contains('还没有交过'));
  });
}
