// 写应用的制作会话：用假模型按剧本调工具，走一遍「列步骤 → 写 → 检查 → 改错 → 交付」与「问用户」。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/general/tile.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/builder/builder.dart';
import 'package:rucgo/miniapp/builder/session.dart';
import 'package:rucgo/miniapp/builder/tools.dart';
import 'package:rucgo/miniapp/studio/project.dart';

/// 按剧本回话的模型：每次请求取下一段，记下收到的消息。
class _Script implements ChatModel {
  _Script(this.turns);

  final List<(String, List<(String, Map<String, Object?>)>)> turns;
  final requests = <List<ChatMessage>>[];
  var _n = 0;

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
      {required Future<void> cancelled, Object? toolChoice}) async* {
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
import { persisted } from 'rucgo';
import { Page, Section, Row, Button } from 'rucgo/ui';

const counter = persisted('counter', { n: 0 });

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

const _json = '{"id": "counter", "name": "计数器", "icon": "add", "description": "记录次数", "scopes": ["store"]}';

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

  Future<(AppBuilder, AppProject)> open(ChatModel model) async {
    final project = AppProject(Directory('${tmp.path}/apps/counter'));
    final b = await AppBuilder.open(
      assets: rootBundle,
      project: project,
      registry: registry,
      model: model,
      appId: 'counter',
    );
    addTearDown(b.dispose);
    return (b, project);
  }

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
        // 改错一处：找不到原文。
        ('edit', {
          'path': 'App.tsx',
          'edits': [
            {'oldText': '加 1', 'newText': '加一次'},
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
    expect(result('edit', 0), contains('找不到'));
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
    expect(first, contains('persisted'));
    expect(model.requests.first[1].content, contains('/app 现在是空的'));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('ask：停下等用户，回答作为结果交回', () async {
    final model = _Script([
      ('', [
        ('ask', {
          'question': '提醒的电量阈值设多少',
          'options': ['10 kWh', '20 kWh'],
        }),
        ('bash', {'command': 'ls'}),
      ]),
      ('好的，按 20 kWh。', []),
    ]);
    final (b, _) = await open(model);
    final first = await b.session.send('做个电费提醒', cancelled: Completer<void>().future).toList();
    final asked = first.whereType<BuildAsked>().single;
    expect(asked.question, '提醒的电量阈值设多少');
    expect(asked.options, ['10 kWh', '20 kWh']);
    expect(first.whereType<BuildStepStarted>(), isEmpty);

    final second = await b.session.send('20 kWh', cancelled: Completer<void>().future).toList();
    expect(second.whereType<BuildText>().map((e) => e.text).join(), contains('20 kWh'));
    final sent = model.requests.last;
    expect(sent.where((m) => m.role == ChatRole.tool).map((m) => m.content), containsAll(['用户回答：20 kWh', '未执行：先等用户回答上面的问题。']));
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

  test('app.json 核对', () {
    expect(BuildTools.appJsonProblems(_json, scopes: {'store'}), isEmpty);
    expect(BuildTools.appJsonProblems(_json, scopes: {'notify'}).single, contains('没有「store」'));
    expect(BuildTools.appJsonProblems('{"id": "A b"}').join(), allOf(contains('id 只能用'), contains('缺少 name')));
  });
}
