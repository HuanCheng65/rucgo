/// 每日简报与变化提醒：什么时候写、带什么资料、放到哪里、通知几点发；没变化不问模型。
library;

import 'package:flutter/material.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/prompt.dart' show commonTools, deferredTools;
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/builtin/one_chat/one_chat_plugin.dart';
import 'package:rucgo/plugins/builtin/one_chat/proactive.dart';
import 'package:rucgo/plugins/builtin/one_chat/snapshot.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/past_chats.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/proactive.dart';
import 'package:rucgo/state/tasks.dart' show PrefsTaskBudget;
import 'package:rucgo/state/triggers.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/schedule.dart';

import '../support/reminders.dart';
import 'fake_data.dart';
import 'scripted_model.dart';

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
    provider: LlmProvider.deepseek,
    llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
  );
}

/// 交接单的请求单独答，不占剧本里的一轮。
class _Model implements ChatModel {
  _Model(this.script);

  final ScriptedModel script;

  @override
  Stream<ChatDelta> stream(
    List<ChatMessage> messages,
    List<ToolSpec> tools, {
    required Future<void> cancelled,
    Object? toolChoice,
    ResponseFormat? format,
  }) => messages.last.content.contains('只写一份交接单')
      ? Stream.fromIterable(const [TextDelta('- 2026-12-23 没办完：周五讨论还没定地点'), done])
      : script.stream(messages, tools, cancelled: cancelled, toolChoice: toolChoice, format: format);
}

final _zh = lookupL10n(const Locale('zh'));
final _plugin = Provider((ref) => OneChatPlugin(ref));

ScheduleEvent _class(DateTime day, int hour, String room) => ScheduleEvent(
  title: '网络与通信01',
  location: room,
  note: '',
  category: '课表',
  categoryId: ScheduleEvent.courseCategory,
  from: day.add(Duration(hours: hour)),
  to: day.add(Duration(hours: hour + 1, minutes: 30)),
);

void main() {
  late ProviderContainer container;
  late ScriptedModel model;
  late MemoryChatStore store;
  late FakeNotifications port;
  late MemoryPrefs prefs;
  late InMemoryMemoryStore memory;
  late DateTime now;
  late List<ScheduleDay> days;

  final thursday = DateTime(2026, 12, 24);
  List<ScheduleDay> week({String room = '明德楼 0301', int hour = 8}) => [
    for (var i = 0; i < 7; i++)
      ScheduleDay(day: DateTime(2026, 12, 23 + i), events: [if (i == 1) _class(thursday, hour, room)]),
  ];

  Future<void> make(List<String> answers, {bool save = true}) async {
    model = ScriptedModel([
      for (final a in answers) [TextDelta(a), done],
    ]);
    store = MemoryChatStore();
    port = FakeNotifications();
    prefs = MemoryPrefs({ChatHistoryKeys.save: save});
    memory = InMemoryMemoryStore();
    now = DateTime(2026, 12, 23, 20);
    days = week();
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => _Model(model)),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
        assistantMemoryProvider.overrideWithValue(memory),
        chatStoreProvider.overrideWithValue(store),
        preferencesProvider.overrideWithValue(prefs),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        assistantClockProvider.overrideWithValue(() => now),
        reminderSchedulerProvider.overrideWithValue(
          ReminderScheduler(port: port, settings: ReminderSettings(prefs), locale: () => const Locale('zh'), clock: () => now),
        ),
        accountProvider.overrideWith((ref) async => const Account(identities: [], currentCode: '1')),
        scheduleOutlookProvider.overrideWith((ref) async => ScheduleOutlook(allDay: const [], remaining: const [], days: days)),
        examsProvider.overrideWith((ref) async => throw StateError('后台登录不了教务')),
        hallApplicationsProvider.overrideWith((ref) async => const []),
        mailAccountsProvider.overrideWith(() => throw StateError('没有接邮箱')),
      ],
    );
    addTearDown(container.dispose);
    container.listen(pastChatsProvider, (_, _) {});
    await container.read(pluginKernelProvider).install(container.read(_plugin));
  }

  Future<void> pass() async {
    await runTriggers(container, wakeAt: (_) async {}, l10n: () => _zh);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  int asked() => PrefsTaskBudget(prefs).usedOn(now);
  Future<List<PostedEntry>> posted() async => [
    for (final c in await store.all()) ...(await store.log(c.id)).whereType<PostedEntry>(),
  ];

  test('用到的工具都在，都只查询', () async {
    final known = {for (final t in [...commonTools(testDirectory), ...deferredTools()]) t.name};
    expect(known, containsAll(['day_overview', 'weather', 'card_overview', 'hall_status', 'route_plan']));
  });

  test('简报：7 点写好放进对话，第一节课前 1 小时通知；带上记忆、交接单和最近说过的话', () async {
    await make(['今天只有上午一节课，**下午空着**。']);
    await memory.save(text: '不喜欢早起', now: now);
    await store.append('old', ChatTurnEntry(DateTime(2026, 12, 23, 14),
        question: '周五讨论找个地方', answer: '好', steps: const [], cards: const [], status: ChatTurnStatus.done));
    await pass();
    expect(asked(), 0);

    now = DateTime(2026, 12, 24, 6, 50);
    days = week(hour: 10);
    await pass();
    now = DateTime(2026, 12, 24, 7, 6);
    await pass();
    await pass();
    final said = (await posted()).single;
    expect(said.source, briefingSource);
    expect(said.text, '今天只有上午一节课，**下午空着**。');
    final notice = port.pending.values.single;
    expect((notice.title, notice.body, notice.at), ('每日简报', '今天只有上午一节课，下午空着。', DateTime(2026, 12, 24, 9)));

    final request = model.requests.single;
    expect(request.first.content, briefingPrompt);
    for (final part in ['2026-12-24（周四）07:06', '不喜欢早起', '周五讨论找个地方', '没办完：周五讨论还没定地点']) {
      expect(request[1].content, contains(part));
    }
  });

  test('过了中午不补；关了保存对话记录、关了开关都不写', () async {
    await make(['不该写']);
    await pass();
    now = DateTime(2026, 12, 24, 12, 30);
    await pass();
    expect(asked(), 0);

    await make(['不该写'], save: false);
    await pass();
    now = DateTime(2026, 12, 24, 7, 30);
    await pass();
    expect(asked(), 0);

    await make(['不该写']);
    await container.read(proactiveProvider.notifier).setBriefing(false);
    await pass();
    now = DateTime(2026, 12, 24, 7, 30);
    await pass();
    expect(asked(), 0);
  });

  test('变化提醒：没变不问；换了教室才问，值得说才放进对话并通知；说过一次不再说', () async {
    await make(['周四上午的课改到 明德楼 0402。', '无']);
    await container.read(proactiveProvider.notifier).setBriefing(false);
    await pass();
    now = DateTime(2026, 12, 24, 8);
    await pass();
    now = DateTime(2026, 12, 24, 10);
    await pass();
    expect(asked(), 0);

    days = week(room: '明德楼 0402');
    container.invalidate(scheduleOutlookProvider);
    now = DateTime(2026, 12, 24, 12);
    await pass();
    expect(asked(), 1);
    expect(model.requests.single[1].content,
        contains('2026-12-24（周四）日程，原来有：08:00-09:30 网络与通信01 明德楼 0301，现在是：08:00-09:30 网络与通信01 明德楼 0402'));
    expect((await posted()).single.source, changesSource);
    expect(port.shown.single.body, '周四上午的课改到 明德楼 0402。');

    now = DateTime(2026, 12, 24, 14);
    await pass();
    expect(asked(), 1);

    days = week(room: '明德楼 0403');
    now = DateTime(2026, 12, 24, 16);
    await pass();
    expect(asked(), 2);
    expect(await posted(), hasLength(1), reason: '模型判断不用说');
  });

  test('夜里不打断，变化留给第二天', () async {
    await make(['改了教室。']);
    await container.read(proactiveProvider.notifier).setBriefing(false);
    now = DateTime(2026, 12, 23, 18);
    await pass();
    now = DateTime(2026, 12, 23, 20);
    await pass();
    days = week(room: '明德楼 0402');
    now = DateTime(2026, 12, 23, 22, 30);
    await pass();
    expect(asked(), 0);
    now = DateTime(2026, 12, 24, 8, 10);
    await pass();
    expect(asked(), 1);
    expect(await posted(), hasLength(1));
  });

  test('开着的页面：简报放进新的一段，原来那段接到上面', () async {
    await make(['今天没有课。']);
    await store.append('old', ChatTurnEntry(DateTime(2026, 12, 23, 19),
        question: '明天有课吗', answer: '有', steps: const [], cards: const [], status: ChatTurnStatus.done));
    await container.read(pastChatsProvider.notifier).start(l10n: _zh, mainCampus: '中关村');
    expect(container.read(assistantChatProvider.notifier).conversation, 'old');
    await pass();
    now = DateTime(2026, 12, 24, 7, 30);
    await pass();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(container.read(assistantChatProvider.notifier).conversation, isNot('old'));
    expect((container.read(assistantChatProvider).turns.single as ReplyTurn).text, '今天没有课。');
    expect([for (final c in container.read(pastChatsProvider).shown) c.id], ['old']);
  });

  test('比对：只看今天起、两边都有的日子；取不到的先不比；自己刚交的申请不算', () {
    Snapshot at(Map<String, List<String>> days, {Map<String, String>? applications}) =>
        Snapshot(account: '1', days: days, applications: applications);
    final old = at({'2026-12-23': ['a'], '2026-12-24': ['a', 'a'], '2026-12-25': ['b']}, applications: {'1': '办理中 请假：审批中'});
    List<String> diff(Snapshot next) => changesSince(old, next, today: thursday);
    expect(diff(at({'2026-12-24': ['a', 'a'], '2026-12-25': ['b'], '2026-12-30': ['c']})), isEmpty);
    expect(diff(at({'2026-12-23': [], '2026-12-24': ['a'], '2026-12-25': ['b']})), ['2026-12-24（周四）日程，原来有：a，现在没有了']);
    expect(diff(at(const {}, applications: {'1': '请假：已完成', '2': '办理中 盖章：审批中'})), ['申请有进展：请假：已完成']);
    expect(at(const {}).over(old).applications, old.applications);
    expect(Snapshot.fromJson(old.toJson().cast()).applications, old.applications);
  });

  test('通知的时刻与文字；认得出「无」', () {
    expect(briefingNoticeAt(thursday, week()), DateTime(2026, 12, 24, 7));
    expect(briefingNoticeAt(thursday, week(hour: 14)), DateTime(2026, 12, 24, 9));
    expect(noticeText('## 今天\n- **有考试**\n- 带证件'), '今天 有考试 带证件');
    expect([for (final t in ['无', '无。', '「无」', '无课']) nothingToSay(t)], [true, true, true, false]);
  });
}
