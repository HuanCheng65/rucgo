import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_run.dart';
import 'package:rucgo/agent/campus/directory.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/opening.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/tool.dart' show AgentTool;
import 'package:rucgo/plugins/agent_services.dart';
import 'package:rucgo/plugins/builtin/memory_plugin.dart';
import 'package:rucgo/plugins/conversation_services.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/state/tasks.dart';

import '../agent/assistant_tools.dart';

void main() {
  final directory = SiteDirectory(const []);
  final now = DateTime(2026, 12, 12, 9);
  const features = {'gym': '场馆预约'};

  final input = PromptInput(directory: directory, now: now, features: features);
  Future<({String systemText, List<AgentTool> tools, List<OpeningBlock> opening})> build(Kernel k) async {
    final conversation = AgentConversation.open(k, ProfilesPlugin.chat);
    final s = await sessionPrompt(conversation.kernel, input);
    conversation.close();
    return (
      systemText: s.parts.systemText,
      tools: s.tools,
      opening: await k.call(agentPromptOpening, input),
    );
  }

  test('装上记忆插件和停用它，提示与原来两份逐字节相同', () async {
    final k = builtinAgentKernel();
    final store = MemoryStore(k.dataOf('remi.memory').files);
    await store.save(text: '约研讨间常和 2023000001 一起', now: now);
    await k.install(ConversationsPlugin(MemoryChatStore.new));
    final plugin = MemoryPlugin();

    final off = await build(k);
    expect(off.systemText, systemPrompt(memory: false, features: features));
    expect(off.tools.map((t) => t.name), assistantTools(memory: false, directory: directory).map((t) => t.name));
    expect(off.opening, isEmpty);

    await k.install(plugin);
    final on = await build(k);
    expect(on.systemText, systemPrompt(memory: true, features: features));
    expect(on.tools.map((t) => t.name), assistantTools(memory: true, directory: directory).map((t) => t.name));
    // 摘要只放在对话开头，不是每一问都加。
    expect(on.opening.single.block, memoryBlock(await store.all()).block);
    expect(on.opening.single.text, contains('2023000001'));
    expect(await k.call(agentPromptTurn, input), isEmpty);

    // 关了「使用记忆」与没装一样。
    await plugin.setEnabled(false);
    expect((await build(k)).tools.map((t) => t.name), off.tools.map((t) => t.name));
    expect((await build(k)).systemText, off.systemText);
    await plugin.setEnabled(true);

    await k.uninstall(plugin.id);
    expect((await build(k)).systemText, systemPrompt(memory: false, features: features));
  });

  test('任务对话的工具名单与原来相同，提示里不写它没有的工具', () async {
    final task = await sessionPrompt(
      AgentConversation.open(builtinAgentKernel(), ProfilesPlugin.task).kernel,
      taskPromptInput(directory, now),
    );
    final all = systemPrompt(memory: false).split('\n');
    final text = task.system.content;
    expect([for (final l in all) if (!text.contains(l)) l].single, contains('build_app'));
    expect(
      task.tools.map((t) => t.name),
      assistantTools(memory: false, directory: directory, task: true).map((t) => t.name),
    );
    expect(task.deferred.map((t) => t.name), deferredTools.map((t) => t.name));
  });
}
