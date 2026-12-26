/// 插件登记的到点要做的事（[agentTriggers]），和给它们用的单独一段 Remi 会话。
///
/// 到点了由 `state/due.dart` 统一叫起，这里是它的一个来源（[lookTriggers]）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/agent_loop.dart';
import '../agent/campus/directory.dart';
import '../agent/chat.dart';
import '../agent/authorization.dart' show Consequence;
import '../agent/citations.dart';
import '../agent/model_usage.dart';
import '../agent/speech.dart';
import '../agent/sse.dart' show LlmError;
import '../agent/tool.dart';
import '../agent/tools/ask_user.dart';
import '../agent/tools/tell_user.dart';
import '../agent/workspace.dart';
import '../l10n/l10n.dart';
import '../net/http_client.dart' show SessionExpired;
import '../plugins/agent_services.dart';
import '../plugins/triggers.dart';
import 'agent_thread.dart';
import 'assistant.dart';
import 'chat_log.dart';
import 'dependencies.dart';
import 'due.dart';
import 'hall_history.dart';
import 'places.dart';
import 'plugins.dart';
import 'tasks.dart' show PrefsTaskBudget;

/// 每件事做到哪一次：编号 → 时刻。
const triggersKey = 'triggers.handled';

/// 插件登记的事里到点了的，与以后的各次。
///
/// 头一回见到的只记下从现在算起，不补以前的；停用过再打开也一样。
Future<DueLook> lookTriggers(ProviderContainer c, {required L10n Function() l10n}) async {
  final prefs = c.read(preferencesProvider);
  final clock = c.read(assistantClockProvider);
  final triggers = c.read(pluginKernelProvider).get(agentTriggers, null);
  final before = _handled(prefs);
  final handled = {for (final t in triggers) t.id: before[t.id] ?? clock()};
  if (!setEquals(handled.keys.toSet(), before.keys.toSet())) await _save(prefs, handled);

  final now = clock();
  final due = <DueWork>[];
  final later = <DueWake>[];
  for (final t in triggers) {
    final at = t.time.due(handled[t.id]!, now);
    final until = switch (t.lasts) { final lasts? => at?.add(lasts), null => null };
    if (at == null || (until != null && !until.isAfter(now))) {
      later.add((at: t.time.next(t.time is DailyAt ? now : handled[t.id]!), exact: false, key: t.id, name: t.id));
      continue;
    }
    // 每天几点的记那一次的时刻，隔一阵的从做完这一次算起。
    Future<void> done() => _save(prefs, {..._handled(prefs), t.id: t.time is DailyAt ? at : now});
    due.add(DueWork(
      key: t.id,
      name: t.id,
      due: at,
      until: until,
      run: () async {
        try {
          await t.run(TriggerFire(due: at, now: now, ask: (ask) => askInBackground(c, ask, l10n(), from: t.id)));
        } on BackgroundBudgetSpent {
          // 今天的次数用完了，这一次不再试。
        } on LlmError catch (error) {
          if (error.refused) throw WaitsForUser(error);
          rethrow;
        }
        await done();
      },
      giveUp: (_) => done(),
    ));
  }
  return (due: due, later: later);
}

Map<String, DateTime> _handled(SharedPreferencesWithCache prefs) => switch (prefs.getString(triggersKey)) {
  null => const {},
  final saved => {
    for (final MapEntry(:key, :value) in (jsonDecode(saved) as Map<String, dynamic>).entries)
      key: DateTime.parse((value as Map)['at'] as String),
  },
};

Future<void> _save(SharedPreferencesWithCache prefs, Map<String, DateTime> handled) => handled.isEmpty
    ? prefs.remove(triggersKey)
    : prefs.setString(
        triggersKey,
        jsonEncode({
          for (final MapEntry(:key, :value) in handled.entries) key: {'at': value.toIso8601String()},
        }),
      );

/// 后台能用的工具：只查不改，也不停下来问用户。
bool _readOnly(AgentTool t) =>
    t is! WriteTool && !t.writes && t.consequence == Consequence.read && t.name != AskUserTool.toolName;

/// 单独起一段 Remi 会话，见 [TriggerFire.ask]。
/// [from] 是哪件事要问的，记用量用。
Future<BackgroundAnswer> askInBackground(ProviderContainer c, BackgroundAsk ask, L10n l10n, {String? from}) async {
  final directory = await c.read(siteDirectoryProvider.future);
  final clock = c.read(assistantClockProvider);
  final thread = AgentThread(now: clock)..open(c.read(pluginKernelProvider), ProfilesPlugin.background, maxRounds: ask.maxRounds);
  try {
    return await _ask(c, ask, l10n, directory, thread, from);
  } finally {
    thread.close();
  }
}

Future<BackgroundAnswer> _ask(
  ProviderContainer c,
  BackgroundAsk ask,
  L10n l10n,
  SiteDirectory directory,
  AgentThread thread,
  String? from,
) async {
  final kernel = thread.kernel!;
  // 从这种对话的名单里挑（被代替的、停用的不在里面）；外接的、用户应用的都不在。
  final list = ToolsInput(directory);
  final known = {for (final t in [...kernel.get(agentTools, list), ...kernel.get(agentDeferredTools, list)]) t.name: t};
  final tools = [
    for (final name in ask.tools)
      switch (known[name]) {
        null => throw ArgumentError('没有 $name 这个工具'),
        final t when !_readOnly(t) => throw ArgumentError('$name 不是只查询的工具，后台不能用'),
        final t => t,
      },
    if (ask.tells) const TellUserTool(),
  ];
  final settings = await c.read(assistantConfigProvider.future);
  final llm = settings.llm.forUse(ModelUseKind.trigger, from);
  if (!llm.complete) throw StateError('助手的模型服务没有设置完整');
  final clock = c.read(assistantClockProvider);
  final now = clock();
  final budget = PrefsTaskBudget(c.read(preferencesProvider));
  if (!await budget.available(now)) throw const BackgroundBudgetSpent();
  await budget.spend(now);

  final images = c.read(imageInputStoreProvider).support(llm);
  // web_fetch 下载的文件放在这里，说完就删。
  final workspace = ChatWorkspace(shell: loadShell);
  final box = ToolBox(
    tools,
    kernel: kernel,
    context: ToolContext(
      data: c.read(assistantDataProvider)(l10n.campusMain),
      refs: RefTable(),
      now: now,
      history: c.read(hallHistoryProvider),
      images: images,
      places: c.read(placeSourceProvider),
      amapClient: c.read(amapClientFactoryProvider),
      workspace: workspace,
    ),
  );
  final system = ChatMessage.system(ask.system);
  thread
    ..add(WokenUp(now))
    ..add(QuestionPosted(now, ChatMessage.user(ask.opening)));
  try {
    await for (final event in thread.run(
      model: c.read(chatModelFactoryProvider)(llm),
      system: system,
      tools: box,
      cancelled: Completer<void>().future,
      withReasoning: llm.echoesReasoning,
      images: images,
    )) {
      // 登录过期了：到此为止，不让它把「请重新登录」写成结果。
      if (event case StepFinished(:final run)) {
        if (run.error case final SessionExpired expired) throw expired;
      }
      thread.apply(event, retryable: box.retryable);
    }
  } finally {
    workspace.dispose();
  }
  if (ask.tells) {
    final reply = thread.turns.last as ReplyTurn;
    return (
      said: [for (final m in reply.said) SaidMessage(stripCites(m.text).trim(), options: m.options)],
      text: stripCites(reply.text).trim(),
    );
  }
  // 查到一半说的话不要，只要最后写的那段。
  final last = thread.history.lastWhere((m) => m.role == ChatRole.assistant);
  return (said: const <SaidMessage>[], text: stripCites(last.content).trim());
}
