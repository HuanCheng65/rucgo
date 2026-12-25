/// 提示与工具名单的接法，单独一个文件：拿旧版对比时只换这一个，题目、数据和判分都不动。
library;

import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:rucgo/agent/agent_run.dart' show AgentConversation;
import 'package:rucgo/agent/agents.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/opening.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/tasks/task.dart' show UserWords;
import 'package:rucgo/agent/terms.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/build_app.dart';
import 'package:rucgo/agent/tools/spawn_agent.dart';
import 'package:rucgo/capabilities/general/files.dart' show MemoryFileArea;
import 'package:rucgo/plugins/agent_services.dart';
import 'package:rucgo/plugins/builtin/ally/optional.dart';
import 'package:rucgo/plugins/builtin/memory_plugin.dart' show memoryTools;
import 'package:rucgo/state/assistant.dart' show siteDirectoryProvider;
import 'package:rucgo/state/chat_history.dart' show chatStoreProvider;
import 'package:rucgo/state/dependencies.dart' show preferencesProvider;
import 'package:rucgo/state/plugins.dart' show pluginKernelProvider;
import 'package:rucgo/systems/graduate/timetable.dart' show Term;
import 'package:rucgo/systems/portal/identity.dart';

import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/campus/session.dart';
import 'package:rucgo/agent/workspace.dart';
import 'package:rucgo/agent/hall_filling.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/hall_history.dart';

import '../assistant_tools.dart';
import '../fake_data.dart';
import 'world.dart';
import '../../support/reminders.dart' show MemoryPrefs;

typedef EvalPrompt = ({String system, List<AgentTool> tools, List<AgentTool> deferred});

const evalFeatures = {'booking': '空间预约', 'evaluation': '评教', 'finance': '缴费与发放'};

/// 启用 Remi Ally 时的提示与工具（EVAL_ALLY=1）：做应用走 spawn_agent。
final evalAlly = Platform.environment['EVAL_ALLY'] == '1';

Future<EvalPrompt> evalPrompt(MemoryStore? memory) async => evalAlly
    ? _allyPrompt(memory)
    : (
        system: systemPrompt(memory: true, features: evalFeatures),
        tools: assistantTools(memory: true, store: memory, directory: testDirectory),
        deferred: deferredTools,
      );

/// 从装着 Remi Ally 的内核里取，与 App 里发出去的一样；只把记忆换成这道题的。
Future<EvalPrompt> _allyPrompt(MemoryStore? memory) async {
  final container = ProviderContainer(overrides: [
    preferencesProvider.overrideWithValue(MemoryPrefs()),
    chatStoreProvider.overrideWithValue(MemoryChatStore()),
    siteDirectoryProvider.overrideWith((ref) async => testDirectory),
  ]);
  final kernel = container.read(pluginKernelProvider);
  await kernel.install(allyOptional.create(container.read(_refProvider)));
  await Future<void>.delayed(const Duration(milliseconds: 50));
  final conversation = AgentConversation.open(kernel, ProfilesPlugin.chat);
  final prompt = await sessionPrompt(
    conversation.kernel,
    PromptInput(directory: testDirectory, now: DateTime(2026, 11, 30, 9), features: evalFeatures),
  );
  final own = {
    for (final t in memoryTools(memory ?? MemoryStore(MemoryFileArea()), (_) async => const [])) t.name: t,
  };
  return (
    system: prompt.parts.systemText,
    tools: [for (final t in prompt.tools) own[t.name] ?? t],
    deferred: prompt.deferred,
  );
}

final _refProvider = Provider<Ref>((ref) => ref);

/// 启动 Agent、制作与发消息都只记下来，不真的做。
class EvalAgents implements AppBuildStarter, AgentSpawner, AgentOutbox {
  EvalAgents(this.world);

  final World world;

  ToolContext context({
    required FakeData data,
    required RefTable refs,
    required DateTime now,
    required AuthStore auth,
    required ChatWorkspace workspace,
    required HallFillings fillings,
    required TaskStore tasks,
    required CampusSession campus,
    required HallHistory history,
    required List<String> said,
    required List<UserWords> words,
  }) => ToolContext(
        data: data, refs: refs, now: now, auth: auth, workspace: workspace, fillings: fillings, tasks: tasks,
        campus: campus, history: history, said: said, words: words, builds: this, spawner: this, outbox: this,
      );

  var _count = 0;

  @override
  Future<AgentRecord> spawn({required String type, required String description, required String prompt, List<UserWords> words = const [], UserWords? asked, List<File> files = const []}) async {
    world.done.add('启动 $type $description $prompt');
    final id = 'a${++_count}';
    return AgentRecord(id: id, type: type, name: description, subject: id, parent: AgentAddress.main, at: DateTime(2026, 11, 30, 9));
  }

  @override
  Future<String> stop(String id) async {
    world.done.add('停止 $id');
    return '已停止。';
  }

  @override
  Future<AgentRecord?> find(String id) async => null;

  @override
  Future<String> send(String to, String message, {UserWords? words, List<HandedFile> files = const []}) async {
    world.done.add('转达 $to $message');
    return '已发给 $to。';
  }

  @override
  Future<String> start({required String request, required String name, List<UserWords> words = const []}) async {
    world.done.add('启动 build $name $request');
    return 'p1';
  }

  @override
  Future<({String project, String name})> edit({required String app, required String request, List<UserWords> words = const []}) async {
    world.done.add('启动 build /apps/$app $request');
    return (project: 'p1', name: app);
  }
}

const _term = CurrentTerm(term: Term(code: '20261', name: '2026-2027学年 第一学期'), code: '2026-2027-1', week: 13);

/// 一段对话里各条用户消息的写法，照 `state/assistant.dart`：资料头一条写全，之后只写变化。
class EvalMessages {
  final _told = ToldOpening();

  ({List<OpeningBlock> opening, List<String> updates}) _next(List<MemoryEntry> memories) => _told.next([
        contextBlock(level: StudyLevel.graduate, organization: '信息学院', term: _term, places: const {'宿舍': '品园3楼'}),
        memoryBlock(memories),
      ]);

  String user(String text, {required DateTime now, required List<MemoryEntry> memories}) {
    final (:opening, :updates) = _next(memories);
    return userMessage(now: now, week: 13, opening: opening, updates: updates, text: text);
  }

  /// 用户回答了 ask_user。
  String answer(String text, {required DateTime now, required List<MemoryEntry> memories}) {
    final (:opening, :updates) = _next(memories);
    assert(opening.isEmpty);
    return encodeToolResult({
      'answer': text,
      'now': nowText(now, week: 13),
      if (updates.isNotEmpty) 'updates': updates,
    });
  }
}
