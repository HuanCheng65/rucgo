// 写应用的制作会话：用假模型按剧本调工具，走一遍「列步骤 → 写 → 检查 → 改错 → 交付」与「问用户」。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/compaction.dart';
import 'package:rucgo/miniapp/builder/build_handoff.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/general/tile.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/builder/build_job.dart' show isWebCommand;
import 'package:rucgo/miniapp/builder/app_look.dart';
import 'package:rucgo/miniapp/builder/builder.dart';
import 'package:rucgo/miniapp/builder/session.dart';
import 'package:rucgo/plugins/agent_services.dart' show PromptParts, PromptSection;
import 'package:rucgo/miniapp/builder/tools.dart';
import 'package:rucgo/miniapp/studio/project.dart';
import 'package:rucgo/state/agent_thread.dart';
import 'package:rucgo/state/chat_log.dart';

/// 按剧本回话的模型：每次请求取下一段，记下收到的消息。
class _Script implements ChatModel {
  _Script(this.turns);

  final List<(String, List<(String, Map<String, Object?>)>)> turns;
  final requests = <List<ChatMessage>>[];
  final summaries = <String>[];
  var _n = 0;

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
      {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) async* {
    // 压缩时的摘要请求：不占剧本。
    if (messages.last.content.endsWith(buildHandoffPrompt)) {
      expect(toolChoice, 'none');
      summaries.add(messages.map((m) => m.content).join('\n'));
      yield const TextDelta('用户要做电费提醒。');
      yield const TurnEnd(toolCalls: [], finishReason: 'stop');
      return;
    }
    requests.add([...messages]);
    final (text, calls) = turns[_n++];
    if (text.isNotEmpty) yield TextDelta(text);
    yield TurnEnd(
      toolCalls: [
        for (final (i, (name, args)) in calls.indexed)
          ToolCall(id: 'c${_n}_$i', name: name, arguments: jsonEncode(args)),
      ],
      finishReason: calls.isEmpty ? 'stop' : 'tool_calls',
    );
  }
}

class _NoNotify implements CallerNotifier {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('试跑时发了真通知');
}

const _app = '''
import { stored } from 'rucgo';
import { Page, Section, Row, Button } from 'rucgo/ui';

const counter = stored('counter', { n: 0 });

export default function Home() {
  return (
    <Page title="计数器">
      <Section>
        <Row title="次数" value={`\${counter.n} 次`} />
      </Section>
      <Button onPress={() => counter.n++}>加一</Button>
    </Page>
  );
}
''';

const _json = '{"id": "counter", "name": "计数器", "icon": "add", "description": "记录次数", "api": 2, "scopes": ["store"]}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late CapabilityRegistry registry;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('builder');
    registry = CapabilityRegistry([
      ...storeCapabilities(CallerStores(() async => tmp)),
      ...notifyCapabilities(_NoNotify()),
      ...tileCapabilities(TileStore(() async => tmp)),
    ]);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<(AppBuilder, AppProject)> open(ChatModel model, {int? window, Map<String, Map<String, Object?>> apps = const {}}) async {
    final project = AppProject(Directory('${tmp.path}/apps/counter'));
    final b = await AppBuilder.open(
      assets: rootBundle,
      project: project,
      registry: registry,
      model: model,
      appId: 'counter',
      apps: apps,
      window: window == null ? null : () async => window,
    );
    addTearDown(b.dispose);
    return (b, project);
  }

  test('做应用的系统提示按标签分段：拼回来一字不差，怎么回报接在身份后面', () {
    final text = File('assets/miniapp/builder-prompt.md').readAsStringSync();
    final parts = PromptParts(system: promptSections(text), tools: const []);
    expect(parts.system.length, greaterThan(3));
    expect(parts.systemText, text);
    final reporting = parts.insertAfter('role', const PromptSection('agent', '<agent>\n</agent>\n\n')).systemText;
    expect(reporting.replaceFirst('<agent>\n</agent>\n\n', ''), text);
    expect(reporting, startsWith('${parts.system.first.text}<agent>'));
  });

  test('列步骤、写、检查、改错、交付', () async {
    final model = _Script([
      ('我先列一下步骤。', [
        ('todo', {
          'items': [
            {'text': '写首页', 'status': 'in_progress'},
            {'text': '检查', 'status': 'pending'},
          ],
        }),
      ]),
      ('', [
        ('read', {'path': '/docs/capabilities.md'}),
        ('write', {'path': 'App.tsx', 'content': _app}),
      ]),
      // 没写 app.json 就交：被退回。
      ('', [
        ('finish', {'summary': '做好了'}),
      ]),
      ('', [
        ('write', {'path': '/app/app.json', 'content': _json}),
        // 改错一处：打错一个字，找不到原文，指出文件里最像的那行。
        ('edit', {
          'path': 'App.tsx',
          'edits': [
            {'oldText': 'title="计算器"', 'newText': 'title="计"'},
          ],
        }),
      ]),
      ('', [
        ('edit', {
          'path': 'App.tsx',
          'edits': [
            {'oldText': '>加一<', 'newText': '>记一次<'},
            {'oldText': 'title="计数器"', 'newText': 'title="计数"'},
          ],
        }),
        ('bash', {'command': 'rucgo check'}),
      ]),
      ('', [
        ('todo', {
          'items': [
            {'text': '写首页', 'status': 'done'},
            {'text': '检查', 'status': 'done'},
          ],
        }),
        ('finish', {'summary': '做好了计数器，点「记一次」加一。'}),
      ]),
    ]);
    final (b, project) = await open(model);
    final events = await b.session.send(AppBuilder.opening('做一个计数器', {}), cancelled: Completer<void>().future).toList();

    String result(String tool, int nth) => events
        .whereType<BuildStepFinished>()
        .where((e) => events.whereType<BuildStepStarted>().firstWhere((s) => s.id == e.id).tool == tool)
        .elementAt(nth)
        .result
        .text;

    expect(events.whereType<BuildTodos>().last.items.every((t) => t.done), isTrue);
    expect(result('read', 0), contains('store.get@1'));
    expect(result('write', 0), contains('已新建 App.tsx'));
    expect(result('finish', 0), contains('缺少 app.json'));
    expect(result('edit', 0), allOf(contains('找不到'), contains('title="计数器"'), contains('文件第')));
    expect(result('edit', 1), contains('已改 App.tsx 的 2 处'));
    expect(result('bash', 0), contains('检查通过'));
    expect(result('bash', 0), contains('Button「记一次」'));
    final delivered = events.whereType<BuildDelivered>().single;
    expect(delivered.version, 1);
    expect(events.last, isA<BuildIdle>());

    final draft = await project.draft();
    expect(draft['App.tsx'], contains('title="计数"'));
    expect((await project.versions()).single.note, contains('计数器'));

    // 系统提示词整场不变，在最前面。
    final first = model.requests.first.first.content;
    expect(model.requests.every((r) => r.first.content == first), isTrue);
    expect(first, contains('<sdk_index>'));
    expect(first, contains('stored'));
    expect(model.requests.first[1].content, contains('/app 现在是空的'));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('ask_user：单独一轮时停下等用户，回答作为结果交回；和别的调用放一起照常报错', () async {
    const ask = {
      'question': '提醒的电量阈值设多少',
      'options': ['10 kWh', '20 kWh'],
    };
    final model = _Script([
      ('', [('ask_user', ask), ('bash', {'command': 'ls'})]),
      ('', [('ask_user', ask)]),
      ('好的，按 20 kWh。', []),
    ]);
    final (b, _) = await open(model);
    final first = await b.session.send('做个电费提醒', cancelled: Completer<void>().future).toList();
    final asked = first.whereType<BuildAsked>().single;
    expect(asked.question, '提醒的电量阈值设多少');
    expect(asked.options, ['10 kWh', '20 kWh']);
    // 第一轮：ask_user 报错给模型，ls 照常执行。
    expect(first.whereType<BuildStepStarted>().map((e) => e.tool), ['ask_user', 'bash']);
    expect(model.requests[1].where((m) => m.role == ChatRole.tool).first.content, contains('ask_user 要单独调用'));

    final second = await b.session.send('20 kWh', cancelled: Completer<void>().future).toList();
    expect(second.whereType<BuildText>().map((e) => e.text).join(), contains('20 kWh'));
    expect(model.requests.last.last.content, '用户回答：20 kWh');
  });

  test('以前存下、停在 ask 上的制作：下一句话仍当作回答', () {
    final thread = AgentThread(now: DateTime.now)
      ..restore([
        MessagesCommitted(DateTime(2026, 12, 1), [
          ChatMessage.assistant('', toolCalls: const [ToolCall(id: 'a1', name: 'ask', arguments: '{}')]),
        ]),
      ]);
    expect(BuildSession.pendingAsk(thread), 'a1');
  });

  test('历史超过预算：整段压成摘要，补上现状与这一问的原话接着做', () async {
    const rounds = 13;
    final model = _Script([
      for (var i = 0; i < rounds; i++) ('', [('bash', {'command': 'cat /sdk/rucgo.ts && echo $i'})]),
      ('做完了。', []),
    ]);
    final (b, _) = await open(model, window: 64000);
    final events = await b.session.send('做个电费提醒', cancelled: Completer<void>().future).toList();
    expect(events.whereType<BuildCompacted>(), isNotEmpty);
    expect(events.last, isA<BuildIdle>());
    expect((events.last as BuildIdle).error, isNull);
    // 第一次压缩时原文里有用户的要求。
    expect(model.summaries.first, contains('做个电费提醒'));
    final history = b.session.history;
    expect(history[1].role, ChatRole.user);
    expect(history[1].content, '做个电费提醒');
    expect(history[2].content, startsWith('<handoff>\n用户要做电费提醒。'));
    expect(history[2].content, contains('<current_state>'));
    expect(history.length, lessThan(rounds * 2));
    // 压缩少而大：一次腾出一大块，不是每轮都压。
    expect(events.whereType<BuildCompacted>().length, lessThan(rounds ~/ 2));
    expect(history.last.content, '做完了。');
  });

  test('压缩后补回最近改过的文件；压完一轮就又满、连着几次：停下报错', () async {
    const rounds = 16;
    final model = _Script([
      for (var i = 0; i < rounds; i++)
        ('', [('write', {'path': 'big$i.txt', 'content': 'x' * 200000})]),
      ('', [('write', {'path': 'App.tsx', 'content': _app})]),
      ('做完了。', []),
    ]);
    final (b, _) = await open(model, window: 64000);
    final events = await b.session.send('做个电费提醒', cancelled: Completer<void>().future).toList();
    final compactions = events.whereType<BuildCompacted>().toList();
    expect(compactions.length, greaterThanOrEqualTo(maxRapidCompactions));
    expect(model.requests.length, lessThan(rounds));
    expect((events.last as BuildIdle).error, contains('压缩后很快又超长'));
    // 太长的文件不附内容，只给路径。
    expect(b.session.history[2].content, contains('最近改过、太长没附上的：/app/big'));
  });

  test('压缩后补回最近改过的文件内容', () async {
    final model = _Script([
      ('', [('write', {'path': 'App.tsx', 'content': _app})]),
      for (var i = 0; i < 13; i++) ('', [('bash', {'command': 'cat /sdk/rucgo.ts && echo $i'})]),
      ('做完了。', []),
    ]);
    final (b, _) = await open(model, window: 64000);
    final events = await b.session.send('做个计数器', cancelled: Completer<void>().future).toList();
    expect(events.whereType<BuildCompacted>(), isNotEmpty);
    expect(b.session.history[2].content, contains('<file path="/app/App.tsx">\n$_app\n</file>'));
  });

  test('附图：图跟着这句话一起发给模型', () async {
    final model = _Script([('看到了。', [])]);
    final (b, _) = await open(model);
    const url = 'data:image/png;base64,iVBORw0KGgo=';
    await b.session.send('照这个做', cancelled: Completer<void>().future, pictures: [url]).toList();
    final said = model.requests.single.last;
    expect(said.images, 1);
    expect(said.content, contains('照这个做'));
  });

  test('引入别的应用：类型检查按它的对外接口查，权限认 app:<id>', () async {
    final parcels = (jsonDecode(File('test/fixtures/miniapps/parcels.manifest.json').readAsStringSync()) as Map)['exports']
        as Map<String, Object?>;
    final (b, _) = await open(_Script([]), apps: {'parcels': parcels});
    final tools = b.session.tools;
    final typings = await tools.run(BuildTools.bashName, {'command': 'cat /sdk/apps.d.ts'});
    expect(typings.text, contains("declare module 'app:parcels'"));
    expect(typings.text, contains('export const waiting: {'));
    expect(typings.text, contains('station?: string | null;'));
    expect(typings.text, contains('export const markPicked: (input: string) => Promise<void>;'));

    await tools.run(BuildTools.writeName, {
      'path': 'app.json',
      'content': '{"id": "counter", "name": "快递数", "icon": "add", "description": "待取快递数", "api": 2, "permissions": {"apps": "统计待取快递"}, "scopes": ["app:parcels"]}',
    });
    const app = '''
import { waiting, markPicked } from 'app:parcels';
import { Page, Section, Row } from 'rucgo/ui';

export default function Home() {
  const first: number = waiting[0]?.code;
  markPicked(1);
  return (
    <Page title="快递数">
      <Section>
        <Row title="待取" value={`\${waiting.length} 件 \${first}`} />
      </Section>
    </Page>
  );
}
''';
    await tools.run(BuildTools.writeName, {'path': 'App.tsx', 'content': app});
    final bad = await tools.run(BuildTools.bashName, {'command': 'rucgo check'});
    expect(bad.ok, isFalse);
    expect(bad.text, contains("Type 'string' is not assignable to type 'number'"));
    expect(bad.text, contains("'number' is not assignable to parameter of type 'string'"));
    expect(bad.text, isNot(contains("Cannot find module 'app:parcels'")));

    await tools.run(BuildTools.writeName, {
      'path': 'App.tsx',
      'content': app.replaceFirst('const first: number', 'const first').replaceFirst('markPicked(1)', "markPicked('1')"),
    });
    final good = await tools.run(BuildTools.bashName, {'command': 'rucgo check'});
    expect(good.text, isNot(contains('error')));
    expect(
      BuildTools.appJsonProblems('{"id": "counter", "name": "快递数", "description": "x", "api": 2, "permissions": {"apps": "统计待取快递"}, "scopes": ["app:parcels"]}',
          scopes: tools.scopes),
      isEmpty,
    );
  });

  test('read 截断后提示用 offset 接着读；只读目录不能写', () async {
    final (b, _) = await open(_Script([]));
    final tools = b.session.tools;
    final r = await tools.run(BuildTools.readName, {'path': '/sdk/rucgo.ts', 'limit': 5});
    expect(r.text, contains('用 offset=6 接着读'));
    final w = await tools.run(BuildTools.writeName, {'path': '/sdk/rucgo.ts', 'content': 'x'});
    expect(w.ok, isFalse);
    expect(w.text, contains('只读'));
    final bad = await tools.run(BuildTools.writeName, {'path': '../x.ts', 'content': 'x'});
    expect(bad.ok, isFalse);
  });

  test('清单久不更新时提醒；文件没改不出新版本', () async {
    final (b, project) = await open(_Script([]));
    final tools = b.session.tools;
    await tools.run(BuildTools.todoName, {
      'items': [
        {'text': '写首页', 'status': 'in_progress'},
        {'text': '检查', 'status': 'pending'},
      ],
    });
    final reads = [for (var i = 0; i < BuildTools.todoNudgeAfter; i++) await tools.run(BuildTools.readName, {'path': '/sdk/ui.ts', 'limit': 1})];
    expect(reads.take(BuildTools.todoNudgeAfter - 1).any((r) => r.text.contains('<system_reminder>')), isFalse);
    expect(reads.last.text, allOf(contains('<system_reminder>'), contains('「写首页」')));
    // 提醒过后重新计数；更新清单也重新计数。
    expect((await tools.run(BuildTools.readName, {'path': '/sdk/ui.ts', 'limit': 1})).text, isNot(contains('<system_reminder>')));

    await tools.run(BuildTools.writeName, {'path': 'App.tsx', 'content': _app});
    await tools.run(BuildTools.writeName, {'path': 'app.json', 'content': _json});
    final first = await tools.run(BuildTools.finishName, {'summary': '做好了'});
    expect(first.finished?.number, 1);
    final again = await tools.run(BuildTools.finishName, {'summary': '没改，只是回答'});
    expect(again.ok, isFalse);
    expect(again.text, contains('不生成新版本'));
    expect(await project.versions(), hasLength(1));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('过程行：bash 有说明就显示说明的第一行', () {
    expect(BuildSession.stepTitle('bash', {'command': 'grep -n Ring /sdk/ui.ts', 'description': '查 Ring 组件的参数'}), '查 Ring 组件的参数');
    expect(BuildSession.stepTitle('bash', {'command': 'ls', 'description': '列出文件\n然后看看'}), '列出文件');
    expect(BuildSession.stepTitle('bash', {'command': 'ls /app'}), '运行 ls /app');
    expect(BuildSession.stepTitle('bash', {'command': 'rucgo check', 'description': '检查'}), '检查并试画首页');
  });

  test('过程行：浏览器命令说做了什么，打开时写网站', () {
    expect(BuildSession.stepTitle('bash', {'command': 'rucgo web open https://jw.ruc.edu.cn/home'}), '打开 jw.ruc.edu.cn');
    expect(BuildSession.stepTitle('bash', {'command': 'rucgo web click @e3', 'description': '点登录'}), '点击网页元素');
    expect(BuildSession.stepTitle('bash', {'command': "rucgo web open 'https://opac.ruc.edu.cn/#/search'"}), '打开 opac.ruc.edu.cn');
    expect(BuildSession.stepTitle('bash', {'command': 'rucgo web snapshot'}), '读取网页');
    expect(isWebCommand('bash', {'command': '  rucgo web net'}), isTrue);
    expect(isWebCommand('bash', {'command': 'rucgo run'}), isFalse);
    expect(isWebCommand('read', {'path': 'rucgo web'}), isFalse);
  });

  test('app.json 核对', () {
    expect(BuildTools.appJsonProblems(_json, scopes: {'store'}), isEmpty);
    expect(BuildTools.appJsonProblems(_json, scopes: {'notify'}).single, contains('没有「store」'));
    expect(BuildTools.appJsonProblems('{"id": "A b"}').join(), allOf(contains('id 只能用'), contains('缺少 name')));
    String withScopes(String scopes) => '{"id": "web", "name": "网", "description": "x", "api": 2, "permissions": {"school": "查成绩"}, "scopes": [$scopes]}';
    expect(BuildTools.appJsonProblems(withScopes('"net:api.example.com", "net:*.example.com", "school:jw.ruc.edu.cn"'), scopes: {}),
        isEmpty);
    expect(BuildTools.appJsonProblems(withScopes('"net:https://api.example.com/x"'), scopes: {}).single, contains('只写主机名'));
    expect(BuildTools.appJsonProblems(withScopes('"school:*.ruc.edu.cn"'), scopes: {}).single, contains('具体主机'));
  });

  test('添加时只列不另外问的：网站并成一行，用到时问的不在里面', () {
    final lines = scopeLines({'notify', 'net:api.example.com', 'net:*.example.com', 'school:jw.ruc.edu.cn', 'school:xw.ruc.edu.cn'});
    expect([for (final (_, text) in lines) text], [
      '访问网站：example.com 的子网站、api.example.com',
    ]);
  });
}
