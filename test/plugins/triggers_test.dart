/// 插件登记的到点要做的事：什么时候跑、错过了怎么补、做不成再试几次；单独问 Remi 只给查询的工具。
library;

import 'package:flutter/material.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart' show MemoryChatStore;
import 'package:rucgo/agent/tasks/task_store.dart' show MemoryTaskStore;
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/auth/topology.dart' show portalSystem;
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart' show SessionExpired;
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/triggers.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/due.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/tasks.dart';
import 'package:rucgo/state/triggers.dart';
import 'package:rucgo/systems/portal/identity.dart';

import '../agent/fake_data.dart';
import '../agent/scripted_model.dart';
import '../support/reminders.dart';

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
    provider: LlmProvider.deepseek,
    llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
  );
}

class _Plugin extends Plugin {
  _Plugin(this.time, this.run);

  final TriggerTime time;
  final Future<void> Function(TriggerFire fire) run;
  @override
  String get id => 'test.triggers';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope scope) =>
      scope.contribute(agentTriggers, (_) => [AgentTrigger(id: 'test.briefing', time: time, run: run)]);
}

final _zh = lookupL10n(const Locale('zh'));

void main() {
  late ProviderContainer container;
  late ScriptedModel model;
  late DateTime now;
  late List<DateTime> wakes;
  late Future<bool> Function() reload;

  Future<void> make([List<List<ChatDelta>> replies = const []]) async {
    model = ScriptedModel(replies);
    now = DateTime(2026, 12, 2, 7);
    wakes = [];
    reload = () async => false;
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => model),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
        assistantClockProvider.overrideWithValue(() => now),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        preferencesProvider.overrideWithValue(MemoryPrefs()),
        chatStoreProvider.overrideWithValue(MemoryChatStore()),
        dueReloadProvider.overrideWithValue(() => reload()),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        reminderSchedulerProvider.overrideWithValue(
          ReminderScheduler(port: FakeNotifications(), settings: ReminderSettings(MemoryPrefs()), locale: () => const Locale('zh'), clock: () => now),
        ),
      ],
    );
    addTearDown(container.dispose);
  }

  Future<DueRun> pass() async {
    final run = await runDue(container);
    if ((await nextDue(container)).at case final at?) wakes.add(at);
    return run;
  }
  Kernel kernel() => container.read(pluginKernelProvider);

  test('每天一次：装上那天从现在算起，到点跑一次，错过几天只补最近的一次', () async {
    await make();
    final fired = <TriggerFire>[];
    now = DateTime(2026, 12, 2, 9);
    await kernel().install(_Plugin(const DailyAt(7, 30), (f) async => fired.add(f)));
    await pass();
    expect(fired, isEmpty, reason: '装上以前的那次不补');
    expect(wakes.last, DateTime(2026, 12, 3, 7, 30));

    now = DateTime(2026, 12, 3, 7, 41);
    await pass();
    await pass();
    expect(fired.single.due, DateTime(2026, 12, 3, 7, 30));
    expect(fired.single.late, const Duration(minutes: 11));

    now = DateTime(2026, 12, 7, 6, 10);
    await pass();
    expect(fired, hasLength(2));
    expect(fired.last.due, DateTime(2026, 12, 6, 7, 30));
    expect(wakes.last, DateTime(2026, 12, 7, 7, 30));
  });

  test('后台的那遍刚做完这一次：重读以后不再做，报给调用方重读对话', () async {
    await make();
    final fired = <TriggerFire>[];
    await kernel().install(_Plugin(const DailyAt(7, 30), (f) async => fired.add(f)));
    await pass();
    now = DateTime(2026, 12, 3, 7, 31);
    reload = () async {
      await container.read(preferencesProvider).setString(triggersKey, '{"test.briefing":{"at":"2026-12-03T07:30:00.000"}}');
      return true;
    };
    final run = await pass();
    expect(fired, isEmpty);
    expect((run.end, run.reloaded), (DueEnd.idle, true));
  });

  test('隔一阵一次：遇上后台醒着可以早四分之一，专门叫醒晚四分之一', () async {
    await make();
    final fired = <DateTime>[];
    await kernel().install(_Plugin(const EveryInterval(Duration(hours: 2)), (f) async => fired.add(f.now)));
    await pass();
    expect(wakes.last, DateTime(2026, 12, 2, 9, 30));
    now = DateTime(2026, 12, 2, 8, 29);
    await pass();
    expect(fired, isEmpty);
    now = DateTime(2026, 12, 2, 8, 30);
    await pass();
    expect(fired, [now]);
    expect(wakes.last, DateTime(2026, 12, 2, 11));
  });

  test('隔一阵一次：从上次做完算起，不攒着', () async {
    await make();
    final fired = <DateTime>[];
    await kernel().install(_Plugin(const EveryInterval(Duration(hours: 2)), (f) async => fired.add(f.now)));
    await pass();
    now = DateTime(2026, 12, 2, 8, 20);
    await pass();
    expect(fired, isEmpty);
    now = DateTime(2026, 12, 2, 15);
    await pass();
    await pass();
    expect(fired, [DateTime(2026, 12, 2, 15)]);
    expect(wakes.last, DateTime(2026, 12, 2, 17, 30));
  });

  test('没做成的再试，三次为止；登录过期不算试过；停用以后不跑，再打开从头算', () async {
    await make();
    Object? error = StateError('连不上');
    var runs = 0;
    final plugin = _Plugin(const DailyAt(7, 30), (f) async {
      runs++;
      if (error case final e?) throw e;
    });
    await kernel().install(plugin);
    await pass();
    now = DateTime(2026, 12, 2, 8);
    final ends = <DueEnd>[];
    for (var i = 0; i < 40; i++) {
      final run = await pass();
      if (run.end != DueEnd.idle) ends.add(run.end);
      now = now.add(const Duration(minutes: 1));
    }
    expect(runs, 3);
    expect(ends, [DueEnd.failed, DueEnd.failed, DueEnd.gaveUp]);

    now = DateTime(2026, 12, 3, 8);
    error = SessionExpired(portalSystem, Uri.parse('https://my.ruc.edu.cn/'), Uri.parse('https://cas.ruc.edu.cn/'));
    for (var i = 0; i < 4; i++) {
      expect((await pass()).end, DueEnd.signInNeeded);
      now = now.add(const Duration(hours: 2));
    }
    error = null;
    await pass();
    await pass();
    expect(runs, 3 + 4 + 1);

    now = DateTime(2026, 12, 4, 7);
    await kernel().uninstall(plugin.id);
    await pass();
    now = DateTime(2026, 12, 4, 8);
    await pass();
    await kernel().install(plugin);
    await pass();
    expect(runs, 8);
  });

  test('模型服务余额不足、Key 无效：不接着重试，打开 App 再试', () async {
    await make();
    var runs = 0;
    Object? error = const LlmError('Insufficient Balance', status: 402);
    await kernel().install(_Plugin(const DailyAt(7, 30), (f) async {
      runs++;
      if (error case final e?) throw e;
    }));
    await pass();
    now = DateTime(2026, 12, 2, 8);
    expect((await pass()).end, DueEnd.waiting);
    now = DateTime(2026, 12, 2, 12);
    expect((await pass()).end, DueEnd.idle);
    error = null;
    expect((await runDue(container, awake: true, again: now)).end, DueEnd.done);
    expect(runs, 2);
  });

  test('单独问 Remi：自己的提示与工具，查完交回最后那段话；算进每日上限，用完了这一次不再试', () async {
    await make([
      [const TextDelta('先看一下今天。'), calls([('c1', 'day_overview', {})])],
      [const TextDelta('今天上午有两节课。'), done],
    ]);
    final answers = <String>[];
    await kernel().install(_Plugin(const DailyAt(7, 30), (f) async {
      final answer = await f.ask(const BackgroundAsk(system: '写今天的简报。', opening: '日程没有变化。', tools: ['day_overview'], maxRounds: 3));
      expect(answer.said, isEmpty);
      answers.add(answer.text);
    }));
    await pass();
    now = DateTime(2026, 12, 2, 7, 30);
    await pass();
    expect(answers, ['今天上午有两节课。']);
    expect(model.toolNames.first, ['day_overview']);
    expect(model.requests.first.first.role, ChatRole.system);
    expect(model.requests.first.first.content, '写今天的简报。');
    final budget = PrefsTaskBudget(container.read(preferencesProvider));
    expect(budget.usedOn(now), 1);

    now = DateTime(2026, 12, 3, 8);
    for (var i = 0; i < defaultTaskBudget; i++) {
      await budget.spend(now);
    }
    await pass();
    await pass();
    expect(answers, hasLength(1));
    expect(model.requests, hasLength(2), reason: '没再调模型');
  });

  test('会改数据、能提交、要问用户的工具不给，写错名字当场说', () async {
    await make();
    for (final name in ['space_book', 'agenda_change', 'hall_fill', 'hall_submit', 'task_create', 'ask_user', 'card_loss', 'nope']) {
      await expectLater(
        askInBackground(container, BackgroundAsk(system: '', opening: '', tools: [name]), _zh),
        throwsArgumentError,
        reason: name,
      );
    }
    expect(model.requests, isEmpty);
  });
}
