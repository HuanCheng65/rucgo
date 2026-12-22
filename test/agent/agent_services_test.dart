/// 对话循环拆成的服务（`agent_run.dart`）：不改循环代码，光靠插件换掉压缩、加一种先列计划的
/// Agent、多一道授权、拦下工具，读写对话记录。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_loop.dart';
import 'package:rucgo/agent/agent_run.dart';
import 'package:rucgo/agent/agent_session.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/agent_services.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/state/agent_log.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/chat_log.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/systems/portal/identity.dart';

import '../support/reminders.dart';
import 'agent_loop_test.dart' show EchoTool, WriteEcho, box;
import 'code_mode_test.dart' show Mark;
import 'fake_data.dart';
import 'scripted_model.dart';
import 'test_plugin.dart';

final _never = Completer<void>().future;

Future<List<AgentEvent>> _ask(
  AgentConversation conversation,
  ScriptedModel model,
  ToolHost tools, {
  List<ChatMessage> history = const [ChatMessage.user('问')],
  Future<int> Function()? window,
}) => AgentSession()
    .run(
      conversation: conversation,
      model: model,
      system: const ChatMessage.system('s'),
      tools: tools,
      history: history,
      cancelled: _never,
      window: window,
    )
    .toList();

void main() {
  test('换掉压缩：只留最近几条，不问模型要摘要', () async {
    final app = builtinAgentKernel();
    final moments = <HistoryMoment>[];
    await app.install(
      TestPlugin(
        'window',
        trust: Trust.builtin,
        (s) => s.provide(agentHistory, (r) {
          moments.add(r.moment);
          return r.history.length > 4 ? r.history.sublist(r.history.length - 2) : null;
        }),
      ),
    );
    final model = ScriptedModel([
      [const TextDelta('好。'), done],
    ]);
    final events = await _ask(
      AgentConversation.open(app, ProfilesPlugin.chat),
      model,
      box([]),
      history: [
        for (var i = 0; i < 3; i++) ...[ChatMessage.user('问$i'), ChatMessage.assistant('答$i')],
        const ChatMessage.user('新的'),
      ],
    );
    expect(moments, [HistoryMoment.question]);
    expect(events.first, isA<AgentCompacted>());
    expect(model.requests.single.map((m) => m.content), ['s', '问2', '答2', '新的']);
    expect(app.active, contains('builtin.compaction'), reason: '自带的还在，停用这个插件就回到它');
    await app.uninstall('window');
    model.script.add([const TextDelta('好。'), done]);
    await _ask(AgentConversation.open(app, ProfilesPlugin.chat), model, box([]), history: model.requests.single.sublist(1));
    expect(moments, hasLength(1));
  });

  test('加一种先列计划再动手的 Agent：列完计划才许调工具，别的对话不受影响', () async {
    final app = builtinAgentKernel();
    await app.install(
      TestPlugin(
        'planner',
        (s) => s.contribute(
          agentProfiles,
          (_) => [
            AgentProfile(
              id: 'planner',
              plugins: () => [
                TestPlugin('planner.steps', (s) {
                  s
                    ..interceptStream(agentModel, (r, next) {
                      final planned = r.run.state('planned', () => [false]);
                      return next(planned.first ? r : r.copyWith(toolChoice: 'none'));
                    })
                    ..intercept(agentNext, (check, next) {
                      final planned = check.run.state('planned', () => [false]);
                      if (check is! Answered || planned.first) return next(check);
                      planned.first = true;
                      return const KeepGoing('（应用提示）照计划做。');
                    });
                }),
              ],
            ),
          ],
        ),
      ),
    );
    final tool = EchoTool('echo');
    final model = ScriptedModel([
      [const TextDelta('计划：先查 a。'), done],
      [calls([('c1', 'echo', {'x': 'a'})])],
      [const TextDelta('查到了。'), done],
      [const TextDelta('你好。'), done],
    ]);
    final events = await _ask(AgentConversation.open(app, 'planner'), model, box([tool]));
    expect(model.toolChoices, ['none', null, null]);
    expect(model.requests[1].map((m) => m.content), ['s', '问', '计划：先查 a。', '（应用提示）照计划做。']);
    expect(tool.log, ['start a', 'end a']);
    expect(events.last, isA<AgentFinished>());

    await _ask(AgentConversation.open(app, ProfilesPlugin.chat), model, box([tool]));
    expect(model.requests, hasLength(4), reason: '普通对话说完就停');
  });

  test('拦下一次工具：原因告诉模型，工具没有执行；同一轮里后面的照常', () async {
    final app = builtinAgentKernel();
    await app.install(
      TestPlugin(
        'guard',
        (s) => s.before(agentToolRun, (i) async {
          // 这一层慢也不影响先后。
          if (i.call.id == 'c1') await Future<void>.delayed(const Duration(milliseconds: 20));
          if (i.call.id == 'c2') throw const Blocked('晚上不办');
          return i;
        }),
      ),
    );
    final order = <String>[];
    final tools = [_Logged('write', order), _Logged('check', order)];
    final model = ScriptedModel([
      [calls([('c1', 'write', {'x': '1'}), ('c2', 'write', {'x': '2'}), ('c3', 'check', {})])],
      [const TextDelta('好。'), done],
    ]);
    await _ask(AgentConversation.open(app, ProfilesPlugin.chat), model, box(tools));
    expect(order, ['write', 'check']);
    final results = model.requests.last.where((m) => m.role == ChatRole.tool).toList();
    expect(jsonDecode(results[1].content), {'error': '没有执行：晚上不办'});
  });

  test('多一道授权：插件说不行就不办，原因告诉模型；说可以的仍照用户选的办理方式', () async {
    final app = builtinAgentKernel();
    var night = true;
    await app.install(
      TestPlugin(
        'night',
        (s) => s.before(agentAuthorize, (r) => night ? throw const Blocked('晚上十一点以后都要自己办') : r),
      ),
    );
    final marked = <String>[];
    final conversation = AgentConversation.open(app, ProfilesPlugin.chat);
    final tools = ToolBox(
      [Mark(marked)],
      context: contextWith(FakeData()),
      authorization: testAuthSession(MemoryAuthStore(const AuthSettings(mode: AuthMode.reversible))),
      kernel: conversation.kernel,
    );
    final model = ScriptedModel([
      for (var i = 0; i < 2; i++) ...[
        [calls([('c$i', 'mark', {'n': i})])],
        [const TextDelta('好。'), done],
      ],
    ]);
    await _ask(conversation, model, tools);
    expect(marked, isEmpty);
    expect(model.requests[1].last.content, contains('晚上十一点以后都要自己办'));
    night = false;
    await _ask(conversation, model, tools);
    expect(marked, ['1']);
  });

  group('对话记录', () {
    late ProviderContainer c;
    late ScriptedModel model;
    late MemoryChatStore store;

    setUp(() {
      model = ScriptedModel([
        for (var i = 0; i < 4; i++) [TextDelta('答$i'), done],
      ]);
      store = MemoryChatStore();
      c = ProviderContainer(
        retry: (_, _) => null,
        overrides: [
          assistantConfigProvider.overrideWith(_Ready.new),
          chatModelFactoryProvider.overrideWithValue((_) => model),
          siteDirectoryProvider.overrideWith((ref) async => testDirectory),
          assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
          assistantMemoryProvider.overrideWithValue(InMemoryMemoryStore()),
          chatStoreProvider.overrideWithValue(store),
          preferencesProvider.overrideWithValue(MemoryPrefs()),
          authLogProvider.overrideWithValue(MemoryAuthLog()),
          hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
          taskStoreProvider.overrideWithValue(MemoryTaskStore()),
          authSettingsProvider.overrideWith(FixedAuthSettings.new),
          checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        ],
      );
      addTearDown(c.dispose);
    });

    AssistantChat chat() => c.read(assistantChatProvider.notifier);

    Future<void> say(String text) async {
      chat().send(text, features: const {}, mainCampus: '中关村', l10n: lookupL10n(const Locale('zh')));
      await Future<void>.delayed(Duration.zero);
      while (c.read(assistantChatProvider).busy) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    test('插件读视图、记自己的事、给模型留话；重开以后还在', () async {
      final heard = <ChatEvent>[];
      final counter = TestPlugin('counter', (s) {
        s
          ..contribute(agentViews, (_) => const [NamedView('answered', _Answered()), NamedView('broken', _Broken())])
          ..on(agentLogAdded, heard.add);
      });
      final app = c.read(pluginKernelProvider);
      await app.install(counter);
      late AgentLog log;
      await app.install(
        TestPlugin(
          'reader',
          (s) => s.interceptStream(agentDriver, (run, next) {
            log = run.kernel.get(agentLog, null);
            return next(run);
          }),
        ),
      );
      await say('一');
      expect(log.read('answered'), 1);
      expect(heard.whereType<TurnEnded>(), hasLength(1));
      expect(log.read('prompt'), isA<PromptSet>());
      expect(() => log.read('broken'), throwsStateError);
      log
        ..record(counter, 'count', {'n': 1})
        ..note('用户装了计数插件');
      await say('二');
      expect(model.requests.last.last.content, contains('用户装了计数插件'));
      expect(log.read('answered'), 2);

      final id = chat().conversation!;
      expect((await store.log(id)).whereType<PluginEntry>().single.data, {'n': 1});
      chat().reset();
      await chat().openChat(id, l10n: lookupL10n(const Locale('zh')), mainCampus: '中关村');
      await say('三');
      expect(log.events.whereType<PluginRecorded>().single.kind, 'count');
    });

    test('中途装插件：已经开始的对话系统提示不变，下一段对话才生效；提示只记一次', () async {
      final app = c.read(pluginKernelProvider);
      await say('一');
      await app.install(
        TestPlugin(
          'style',
          (s) => s.after(agentPromptSession, (p, _) => p.insertAfter('role', const PromptSection('style', '说话简短。'))),
        ),
      );
      await say('二');
      expect(model.requests[1].first.content, model.requests[0].first.content);
      expect(model.toolNames[1], model.toolNames[0]);
      chat().reset();
      await say('三');
      expect(model.requests[2].first.content, contains('说话简短。'));
    });
  });
}

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
    provider: LlmProvider.deepseek,
    llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
  );
}

class _Logged extends WriteEcho {
  _Logged(this._name, this._order);

  final String _name;
  final List<String> _order;

  @override
  String get name => _name;

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) {
    _order.add(name);
    return super.run(args, context);
  }
}

class _Answered implements ChatView<int> {
  const _Answered();

  @override
  int get initial => 0;

  @override
  int fold(int state, ChatEvent event) => event is TurnEnded ? state + 1 : state;
}

class _Broken implements ChatView<int> {
  const _Broken();

  @override
  int get initial => 0;

  @override
  int fold(int state, ChatEvent event) => throw StateError('x');
}
