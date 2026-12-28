// 一次制作从头到尾：交付、添加、再改、更新、恢复旧版本、删除。模型是按剧本回话的假模型。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/general/tile.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/builder/builder.dart';
import 'package:rucgo/miniapp/builder/build_job.dart';
import 'package:rucgo/miniapp/manage/app_care.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/miniapp/user_apps.dart';

/// 按剧本回话的模型：每次请求取下一段，记下收到的消息。
class _Script implements ChatModel {
  _Script(this.turns);

  final List<(String, List<(String, Map<String, Object?>)>)> turns;
  final requests = <List<ChatMessage>>[];
  var _n = 0;

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
      {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) async* {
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

/// 一上来就拒绝（Key 不对）。
class _Refusing implements ChatModel {
  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
          {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) =>
      Stream.error(const LlmError('bad key', status: 401));
}

/// 剧本放完以后的那一回合一直不回来，直到 [until]。
class _Hang implements ChatModel {
  _Hang(this.script, this.until);

  final _Script script;
  final Future<void> until;
  var calls = 0;

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
      {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) async* {
    calls++;
    if (calls <= script.turns.length) {
      yield* script.stream(messages, tools, cancelled: cancelled, toolChoice: toolChoice, format: format);
      return;
    }
    await Future.any([until, cancelled]);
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
    tmp = Directory.systemTemp.createTempSync('buildjob');
    UserApps.useRoot(Directory('${tmp.path}/miniapps'));
    registry = CapabilityRegistry([
      ...storeCapabilities(CallerStores(() async => Directory('${tmp.path}/stores'))),
      ...notifyCapabilities(_NoNotify()),
      ...tileCapabilities(TileStore(() async => tmp)),
    ]);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('交付、添加、修改后更新、恢复旧版本、删除', () async {
    final model = _Script([
      ('', [
        ('write', {'path': 'App.tsx', 'content': _app}),
        ('write', {'path': 'app.json', 'content': _json}),
        ('bash', {'command': 'rucgo check'}),
      ]),
      ('', [
        ('finish', {'summary': '计数器'}),
      ]),
      // 第二句话：改按钮的字。
      ('', [
        ('edit', {
          'path': 'App.tsx',
          'edits': [
            {'oldText': '>加一<', 'newText': '>记一次<'},
          ],
        }),
        ('finish', {'summary': '按钮改为「记一次」'}),
      ]),
    ]);
    AppBuilder? opened;
    final jobs = BuildJobs(registry, (project, appId, thread) async {
      final b = await AppBuilder.open(thread: thread, assets: rootBundle, project: project, registry: registry, model: model, appId: appId);
      addTearDown(b.dispose);
      return opened = b;
    });
    final job = await jobs.create(hint: '计数');
    expect(job.name, '计数');
    expect(job.phase, BuildPhase.idle);

    await job.send('做一个计数器');
    expect(job.error, isNull);
    expect(job.delivered, 1);
    expect(job.phase, BuildPhase.ready);
    expect(job.name, '计数器');
    expect(job.previewBundle, isNotNull);
    expect(job.items.whereType<BuildStep>().map((s) => s.tool), ['write', 'write', 'bash', 'finish']);

    final plan = await job.plan();
    expect(plan.permissions.scopes, {'store'});
    expect(plan.runsInBackground, isFalse);
    final app = await job.install(plan);
    expect(app.id, 'counter');
    expect(app.version, 1);
    expect(job.phase, BuildPhase.installed);
    expect(await File(app.bundlePath!).readAsString(), plan.bundle);

    // 从磁盘读回来是同一个。
    await UserApps.load();
    expect(UserApps.installed.single.name, '计数器');
    expect(UserApps.byProject(job.projectName)?.id, 'counter');

    await job.send('按钮改成记一次');
    expect(job.delivered, 2);
    expect(job.phase, BuildPhase.ready);
    // 第一句之后的话不再附文件清单。
    expect(model.requests.last.where((m) => m.role == ChatRole.user).last.content, '按钮改成记一次');
    final second = await job.install(await job.plan());
    expect(second.version, 2);
    expect(await File(second.bundlePath!).readAsString(), contains('记一次'));

    expect(await job.project.unsaved, isFalse);
    await job.project.write('App.tsx', '$_app\n// 改到一半');
    expect(await job.project.unsaved, isTrue, reason: '哪一版都没有这份');
    await job.restore(1);
    expect(await job.project.unsaved, isFalse, reason: '草稿就是第 1 版');
    expect(await job.project.dirty, isTrue);
    expect(UserApps.byId('counter')!.version, 1);
    expect(await File(second.bundlePath!).readAsString(), isNot(contains('记一次')));
    expect((await job.project.draft())['App.tsx'], contains('>加一<'));
    expect(opened, isNotNull);

    // 存过的数据随应用一起删。
    final caller = _Caller(UserApps.byId('counter')!.caller);
    await registry.call('store.set', {'key': 'k', 'value': 1}, caller);
    await deleteUserApp(registry, UserApps.byId('counter')!);
    expect(UserApps.installed, isEmpty);
    expect(await registry.call('store.keys', const {}, caller), isEmpty);
    expect(await Directory('${tmp.path}/miniapps/projects/${job.projectName}').exists(), isFalse);
  });

  test('对话存在项目里：重开 App 后界面和模型的上下文都接得上，制作中的列表里有它', () async {
    final model = _Script([
      ('', [
        ('write', {'path': 'App.tsx', 'content': _app}),
        ('write', {'path': 'app.json', 'content': _json}),
      ]),
      ('先问一下', [
        ('ask_user', {'question': '按钮写什么？', 'options': ['加一', '记一次']}),
      ]),
      // 重开以后：用户回答。
      ('好的', const []),
    ]);
    BuildJobs jobs() => BuildJobs(registry, (project, appId, thread) async {
          final b = await AppBuilder.open(thread: thread, assets: rootBundle, project: project, registry: registry, model: model, appId: appId);
          addTearDown(b.dispose);
          return b;
        });

    final first = await jobs().create(hint: '计数');
    await first.send('做一个计数器');
    expect(first.asked?.question, '按钮写什么？');
    final shown = first.items.length;
    first.dispose();

    // 「重开 App」：新的一份制作表，从磁盘读回来。
    final drafts = await UserApps.drafts();
    expect([for (final d in drafts) (d.project, d.name)], [(first.projectName, '计数器')]);
    final job = await jobs().open(first.projectName);
    expect(job.items, hasLength(shown));
    expect((job.items.first as BuildSaid).text, '做一个计数器');
    expect(job.items.whereType<BuildStep>().map((s) => s.tool), ['write', 'write']);
    expect(job.items.whereType<BuildStep>().first.result?.ok, isTrue);
    expect(job.asked?.question, '按钮写什么？');

    await job.send('记一次');
    expect(job.error, isNull);
    // 接着之前的上下文发：第一句话还在，回答接在那次提问后面。
    final sent = model.requests.last;
    expect(sent.where((m) => m.role == ChatRole.user).first.content, startsWith('做一个计数器'));
    expect(sent.last.role, ChatRole.tool);
    expect(sent.last.content, contains('记一次'));
    // 第二轮也记下了：再读一次是三段话。
    final again = await jobs().open(first.projectName);
    expect(again.items.whereType<BuildSaid>().map((s) => s.text), ['做一个计数器', '记一次']);
    expect(again.asked, isNull);
  });

  test('第一次回复前就出错：重开后说「继续」，用户原来的要求还在', () async {
    BuildJobs jobs(ChatModel model) => BuildJobs(registry, (project, appId, thread) async {
          final b = await AppBuilder.open(thread: thread, assets: rootBundle, project: project, registry: registry, model: model, appId: appId);
          addTearDown(b.dispose);
          return b;
        });
    final first = await jobs(_Refusing()).create(hint: '计数');
    await first.send('做一个计数器');
    expect(first.error, isNotNull);

    final model = _Script([('好的', const [])]);
    final job = await jobs(model).open(first.projectName);
    expect(first.halted, isTrue, reason: '给一颗「继续」');
    await job.send('继续');
    expect(job.halted, isFalse);
    final said = [for (final m in model.requests.single) if (m.role == ChatRole.user) m.content];
    expect(said.first, startsWith('做一个计数器'));
    expect(said.last, endsWith('继续'));
  });

  test('一轮做到一半被打断：做完的回合已经存下；制作中的能删掉', () async {
    final hang = Completer<void>();
    final model = _Hang(_Script([
      ('', [
        ('write', {'path': 'App.tsx', 'content': _app}),
        ('write', {'path': 'app.json', 'content': _json}),
      ]),
    ]), hang.future);
    BuildJobs jobs() => BuildJobs(registry, (project, appId, thread) async {
          final b = await AppBuilder.open(thread: thread, assets: rootBundle, project: project, registry: registry, model: model, appId: appId);
          addTearDown(b.dispose);
          return b;
        });

    final first = await jobs().create(hint: '计数');
    final round = first.send('做一个计数器');
    // 第二回合一直不回来：等第一回合的两步做完、存下。
    while (model.calls < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // 「App 被关掉」：另一份制作表从磁盘读回来。
    final job = await jobs().open(first.projectName);
    expect((job.items.first as BuildSaid).text, '做一个计数器');
    expect(job.items.whereType<BuildStep>().map((s) => s.tool), ['write', 'write']);
    expect((await UserApps.drafts()).map((d) => d.project), [first.projectName]);

    first.stop();
    hang.complete();
    await round;
    first.dispose();

    await UserApps.removeDraft(first.projectName);
    expect(await UserApps.drafts(), isEmpty);
    expect(Directory('${tmp.path}/miniapps/projects/${first.projectName}').existsSync(), isFalse);
  });

  test('新应用的编号与内置的、别的应用重了就换一个', () async {
    UserApps.installed = const [
      MiniAppManifest(id: 'parcels', name: '取快递', icon: Icons.inventory_2_outlined, scopes: {}, project: 'p-other'),
    ];
    addTearDown(() => UserApps.installed = const []);
    expect(UserApps.freeId('parcels'), 'parcels-2');
    expect(UserApps.freeId('dorm'), 'dorm');
  });
}

class _Caller implements CapabilityCaller {
  _Caller(this.id);
  @override
  final String id;
  @override
  String get name => id;
  @override
  Set<String> get scopes => const {'store'};
  @override
  Future<bool> confirm(Capability capability, String summary) async => false;
}
