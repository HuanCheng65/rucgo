/// 到点跑插件登记的事（[agentTriggers]），和给它们用的单独一段 Remi 会话。
///
/// 前台打开 App 时与后台每一遍各看一次（见 `background/refresh.dart`），另排一次叫醒，赶在最早的
/// 那件到点时。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' show log;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent/agent_loop.dart';
import '../agent/campus/directory.dart';
import '../agent/chat.dart';
import '../agent/authorization.dart' show Consequence;
import '../agent/citations.dart';
import '../agent/model_usage.dart';
import '../agent/speech.dart';
import '../agent/tool.dart';
import '../agent/tools/ask_user.dart';
import '../agent/workspace.dart';
import '../agent/tools/tell_user.dart';
import '../background/isolate_lock.dart';
import '../l10n/l10n.dart';
import '../net/http_client.dart' show SessionExpired;
import '../plugins/agent_services.dart';
import '../plugins/triggers.dart';
import 'agent_thread.dart';
import 'assistant.dart';
import 'chat_log.dart';
import 'conversations.dart';
import 'dependencies.dart';
import 'hall_history.dart';
import 'places.dart';
import 'plugins.dart';
import 'tasks.dart' show PrefsTaskBudget;

/// 每件事跑到哪一次：编号 → 上次做完的时刻、这一次试过几回。
const triggersKey = 'triggers.handled';

/// 后台那遍正写着简报时用户打开了 App，前台的这遍要等它写完，否则同一份会写两遍。
const _lock = 'rucgo.lock.triggers';

/// 一个接一个地跑：打开 App 时的那遍与后台的那遍可能挨在一起。
Future<void> _tail = Future.value();

/// 跑到哪一次在后台的 isolate 里改过时，把设置重新读一遍，返回改没改过。各 isolate 的设置是各自打开时
/// 读进内存的一份。没改过就不重读：重读会盖掉正在写的设置。
final triggersReloadProvider = Provider<Future<bool> Function()>(
  (ref) => () async {
    final prefs = ref.read(preferencesProvider);
    if (await SharedPreferencesAsync().getString(triggersKey) == prefs.getString(triggersKey)) return false;
    await prefs.reloadCache();
    return true;
  },
  name: 'triggersReload',
);

/// 看一遍有没有到点的，到了就跑。[wakeAt] 排下一次叫醒。
///
/// 头一回见到的只记下从现在算起，不补以前的；停用过再打开也一样。登录过期（[SessionExpired]）时停下
/// 往外抛，这一次不算试过。
Future<void> runTriggers(
  ProviderContainer c, {
  required Future<void> Function(DateTime at) wakeAt,
  required L10n Function() l10n,
}) {
  // 没有登记过这样的事：不用等，也不碰设置。
  bool idle() => c.read(pluginKernelProvider).get(agentTriggers, null).isEmpty &&
      c.read(preferencesProvider).getString(triggersKey) == null;
  final result = _tail.then((_) async => idle() ? null : withIsolateLock(_lock, () async {
    final waited = await c.read(triggersReloadProvider)();
    await _runTriggers(c, wakeAt, l10n);
    // 后台放进对话的那条，开着的页面还不知道。
    if (waited) await c.read(conversationsProvider).sync();
  }));
  _tail = result.then((_) {}, onError: (Object _) {});
  return result;
}

Future<void> _runTriggers(ProviderContainer c, Future<void> Function(DateTime at) wakeAt, L10n Function() l10n) async {
  final kernel = c.read(pluginKernelProvider);
  final prefs = c.read(preferencesProvider);
  final clock = c.read(assistantClockProvider);
  final triggers = kernel.get(agentTriggers, null);
  final stored = prefs.getString(triggersKey);
  if (triggers.isEmpty && stored == null) return;
  final before = stored == null ? const <String, dynamic>{} : jsonDecode(stored) as Map<String, dynamic>;
  final handled = {
    for (final t in triggers)
      t.id: switch (before[t.id]) {
        {'at': final String at, 'tries': final int tries} => (at: DateTime.parse(at), tries: tries),
        _ => (at: clock(), tries: 0),
      },
  };
  Future<void> save() => handled.isEmpty
      ? prefs.remove(triggersKey)
      : prefs.setString(
          triggersKey,
          jsonEncode({
            for (final MapEntry(:key, :value) in handled.entries)
              key: {'at': value.at.toIso8601String(), 'tries': value.tries},
          }),
        );
  await save();

  try {
    for (final t in triggers) {
      final now = clock();
      final state = handled[t.id]!;
      final due = t.time.due(state.at, now);
      if (due == null) continue;
      // 等前一件的时候插件停用了。
      if (!kernel.get(agentTriggers, null).any((x) => x.id == t.id)) continue;
      // 每天几点的记那一次的时刻，隔一阵的从做完这一次算起。
      final done = (at: t.time is DailyAt ? due : now, tries: 0);
      try {
        await t.run(TriggerFire(due: due, now: now, ask: (ask) => askInBackground(c, ask, l10n(), from: t.id)));
        handled[t.id] = done;
      } on SessionExpired {
        rethrow;
      } on BackgroundBudgetSpent {
        handled[t.id] = done;
      } on Object catch (error, stack) {
        log('${t.id} 没做成', name: 'triggers', error: error, stackTrace: stack);
        final tries = state.tries + 1;
        handled[t.id] = tries >= AgentTrigger.maxTries ? done : (at: state.at, tries: tries);
      }
      await save();
    }
  } finally {
    final now = clock();
    // 没做成的那次已经过点，等下一遍再试，不为它排叫醒。
    final next = [for (final t in triggers) t.time.next(t.time is DailyAt ? now : handled[t.id]!.at)]
        .where((at) => at.isAfter(now))
        .toList()
      ..sort();
    if (next.firstOrNull case final at?) await wakeAt(at);
  }
}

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
