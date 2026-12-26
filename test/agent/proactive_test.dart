/// 每日简报与变化提醒：什么时候写、带什么资料、放到哪里、通知几点发；没变化不问模型。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/prompt.dart' show commonToolMakers, deferredTools;
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/builtin/ally/ally_plugin.dart';
import 'package:rucgo/plugins/builtin/ally/briefing_status.dart';
import 'package:rucgo/plugins/builtin/ally/campus_news.dart' show mayInterest;
import 'package:rucgo/plugins/builtin/ally/proactive.dart';
import 'package:rucgo/plugins/builtin/ally/snapshot.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/activities.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/chat_log.dart' show MessageReacted;
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/due.dart';
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/intake/intake.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/mail/mail_client.dart';
import 'package:rucgo/state/agenda_book.dart' show MemoryAgendaStore, agendaStoreProvider;
import 'package:rucgo/state/handin.dart' show MemoryHandinStore, handinStoreProvider;
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/mail_tasks.dart';
import 'package:rucgo/state/mailbox.dart';
import 'package:rucgo/state/news.dart';
import 'package:rucgo/plugins/builtin/ally/past_chats.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/plugins/builtin/ally/settings.dart';
import 'package:rucgo/state/tasks.dart' show PrefsTaskBudget, taskStoreProvider;
import 'package:rucgo/systems/activities/activities_repository.dart';
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/news/news.dart';
import 'package:rucgo/systems/news/news_repository.dart';
import 'package:rucgo/systems/news/site_catalog.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/schedule.dart';

import '../support/reminders.dart';
import '../mail/fake_mail.dart' show rucMail, teacher;
import '../support/ally_chats.dart';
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

/// 学院公告那一页由测试给，别的栏目连不上。
class _News implements NewsRepository {
  List<NewsItem> items = [];

  @override
  Future<NewsPage> sitePage(SiteChannel channel, Uri url, int page) async => channel.id == 'info.xygg'
      ? NewsPage(items: items, hasMore: false)
      : throw StateError('HTTP 420');

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

NewsItem _item(String title, DateTime date) => NewsItem(
  source: 'site:info.xygg',
  title: title,
  url: Uri.parse('https://info.ruc.edu.cn/${title.hashCode}.htm'),
  date: date,
);

final _catalog = SiteCatalog.fromJson(jsonDecode(File('assets/news/sites.json').readAsStringSync()) as Map<String, dynamic>);

final _activityRow = (((jsonDecode(File('test/fixtures/xwzx_search.json').readAsStringSync()) as Map)['data'] as Map)['data'] as List).first as Map<String, dynamic>;

/// 编号 3 的名额对这个用户已经满了。
class _Activities implements ActivitiesRepository {
  @override
  Future<RegistrationState> registration(int id) async => RegistrationState(
    label: id == 3 ? '名额已满' : '我要报名',
    note: '',
    action: id == 3 ? RegistrationAction.none : RegistrationAction.register,
    registrationId: null,
  );

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MailTask _letter(int n, String title, {String? due, bool done = false}) => MailTask(
  id: 't$n',
  number: n,
  done: done,
  mentions: [
    (
      mail: MailSummary(account: rucMail.id, folder: 'INBOX', uid: n, subject: '信$n', from: teacher, date: DateTime(2026, 12, 14, 9)),
      found: IntakeFound(kind: 'todo', title: title, values: IntakeValues({'due': ?due})),
    ),
  ],
);

class _Mailboxes extends MailAccountsNotifier {
  @override
  Future<List<MailAccount>> build() async => const [rucMail];
}

ActivitySummary _activity(int id, DateTime begin, {bool seats = true, (int, int)? type, bool points = true}) => ActivitySummary.fromJson({
  ..._activityRow,
  'aid': id,
  'aname': '活动$id',
  'begintime': begin.toIso8601String().replaceFirst('T', ' ').substring(0, 19),
  'endtime': begin.add(const Duration(hours: 2)).toIso8601String().replaceFirst('T', ' ').substring(0, 19),
  'registname': '进行中',
  'needregist': 1,
  'register_status': seats ? 1 : 0,
  if (type case (final small, final sub)) ...{'typelevel2': small, 'typelevel3': sub},
  'applyscore': points ? 1 : 0,
});

final _zh = lookupL10n(const Locale('zh'));
final _plugin = Provider((ref) => AllyPlugin(ref));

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
  late MemoryStore memory;
  late DateTime now;
  late List<ScheduleDay> days;
  var offline = false;
  late _News news;
  late List<ActivitySummary> activities;

  final thursday = DateTime(2026, 12, 24);
  List<ScheduleDay> week({String room = '明德楼 0301', int hour = 8}) => [
    for (var i = 0; i < 7; i++)
      ScheduleDay(day: DateTime(2026, 12, 23 + i), events: [if (i == 1) _class(thursday, hour, room)]),
  ];

  Future<void> make(List<String> answers, {bool save = true, List<MailTask>? mail}) async {
    model = ScriptedModel([
      // 「无」是没用工具发消息、直接停下。
      for (final a in answers)
        if (a == '无') [TextDelta(a), done] else tells(a.split('\n\n')),
    ]);
    store = AllyChatStore();
    port = FakeNotifications();
    prefs = MemoryPrefs({ChatHistoryKeys.save: save, MailboxKeys.prefs: const MailPrefs(todo: true).encode()});
    final letters = MemoryMailStore();
    await letters.write('tasks', {'seen': const <String, int>{}, 'tasks': [for (final t in mail ?? const <MailTask>[]) t.toJson()]});
    now = DateTime(2026, 12, 23, 20);
    days = week();
    offline = false;
    news = _News();
    activities = [];
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => _Model(model)),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
        chatStoreProvider.overrideWithValue(store),
        taskStoreProvider.overrideWithValue(MemoryTaskStore()),
        preferencesProvider.overrideWithValue(prefs),
        dueReloadProvider.overrideWithValue(() async => false),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        assistantClockProvider.overrideWithValue(() => now),
        reminderSchedulerProvider.overrideWithValue(
          ReminderScheduler(port: port, settings: ReminderSettings(prefs), locale: () => const Locale('zh'), clock: () => now),
        ),
        accountProvider.overrideWith((ref) async => const Account(identities: [], currentCode: '1')),
        scheduleOutlookProvider.overrideWith((ref) async => offline ? throw StateError('连不上') : ScheduleOutlook(allDay: const [], remaining: const [], days: days)),
        examsProvider.overrideWith((ref) async => throw StateError('后台登录不了教务')),
        hallApplicationsProvider.overrideWith((ref) async => const []),
        siteCatalogProvider.overrideWith((ref) async => _catalog),
        newsRepositoryProvider.overrideWithValue(news),
        activitiesRepositoryProvider.overrideWithValue(_Activities()),
        upcomingActivitiesProvider.overrideWith((ref) async => activities),
        joinedActivitiesProvider.overrideWith((ref) async => const []),
        activityTypeNamesProvider.overrideWith((ref) async => const {}),
        mailAccountsProvider.overrideWith(() => mail == null ? throw StateError('没有接邮箱') : _Mailboxes()),
        mailStoreProvider.overrideWithValue(letters),
        agendaStoreProvider.overrideWithValue(MemoryAgendaStore()),
        handinStoreProvider.overrideWithValue(MemoryHandinStore()),
      ],
    );
    addTearDown(container.dispose);
    container.listen(pastChatsProvider, (_, _) {});
    await container.read(pluginKernelProvider).install(container.read(_plugin));
    await container.read(pluginKernelProvider).ready();
    memory = container.read(memoryPluginProvider).store;
  }

  Future<void> pass() async {
    while ((await runDue(container)).end != DueEnd.idle) {}
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  int asked() => PrefsTaskBudget(prefs).usedOn(now);
  Future<List<PostedEntry>> posted() async => [
    for (final c in await store.all()) ...(await store.log(c.id)).whereType<PostedEntry>(),
  ];

  test('用到的工具都在，都只查询', () async {
    final known = {...commonToolMakers.keys, for (final t in deferredTools) t.name};
    expect(known, containsAll(['day_overview', 'weather', 'card_overview', 'hall_status', 'route_plan']));
  });

  test('简报：6 点 10 分写好放进对话，第一节课前 1 小时通知；带上记忆、交接单和最近说过的话', () async {
    await make(['今天只有上午一节课，**下午空着**。']);
    await memory.save(text: '不喜欢早起', now: now);
    await store.append('old', ChatTurnEntry(DateTime(2026, 12, 23, 14),
        question: '周五讨论找个地方', answer: '好', steps: const [], cards: const [], status: ChatTurnStatus.done));
    await pass();
    expect(asked(), 0);

    now = DateTime(2026, 12, 24, 6, 5);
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

  test('简报没用工具发、直接写了：照样放进对话，算一条', () async {
    await make([]);
    model.script.add([const TextDelta('今天只有上午一节课。\n\n下午空着。'), done]);
    await pass();
    now = DateTime(2026, 12, 24, 7, 6);
    await pass();
    expect([for (final m in (await posted()).single.messages) m.text], ['今天只有上午一节课。\n\n下午空着。']);
  });

  test('点过 👎 的简报写进资料，取消了的、别的表情不写', () async {
    await make(['今天没有课。\n\n周五有一场讲座。\n\n下周考试。', '今天也没有课。']);
    await pass();
    now = DateTime(2026, 12, 24, 7, 6);
    await pass();
    final chat = (await store.all()).single.id;
    final at = (await posted()).single.at;
    Future<void> react(int index, String about, String? emoji) =>
        store.append(chat, ReactedEntry(now, of: at, index: index, about: about, emoji: emoji, source: briefingSource));
    await react(0, '今天没有课。', MessageReacted.dislike);
    await react(0, '今天没有课。', null);
    await react(1, '周五有一场讲座。', MessageReacted.dislike);
    await react(2, '下周考试。', '👍');
    now = DateTime(2026, 12, 25, 7, 6);
    await pass();
    expect(model.requests.last[1].content, contains('<disliked>\n- 周五有一场讲座。\n</disliked>'));
  });

  test('早上没写成，下午打开时补上，算今天的；第二天照常', () async {
    await make(['今天没有课。', '周五也没有课。']);
    await pass();
    now = DateTime(2026, 12, 24, 13, 46);
    await pass();
    await pass();
    expect([for (final m in await posted()) (m.key, m.text)], [('2026-12-24', '今天没有课。')]);
    now = DateTime(2026, 12, 25, 6, 10);
    await pass();
    expect([for (final m in await posted()) m.key], unorderedEquals(['2026-12-24', '2026-12-25']));
  });

  test('早上一直取不到日程，试过好几次：下午打开时照样补上', () async {
    await make(['今天没有课。']);
    await pass();
    offline = true;
    for (now = DateTime(2026, 12, 24, 6, 10); now.hour < 9; now = now.add(const Duration(minutes: 5))) {
      await pass();
    }
    expect(await posted(), isEmpty);
    expect(container.read(briefingStatusProvider)?.error, isStateError);
    expect(container.read(briefingStatusProvider)?.until, DateTime(2026, 12, 24, 18));
    offline = false;
    container.invalidate(scheduleOutlookProvider);
    now = DateTime(2026, 12, 24, 13, 46);
    while ((await runDue(container, awake: true, again: now)).end != DueEnd.idle) {}
    expect((await posted()).single.text, '今天没有课。');
    expect(container.read(briefingStatusProvider), isNull);
  });

  test('过了 18 点不补；关了保存对话记录、关了开关都不写', () async {
    await make(['不该写']);
    await pass();
    now = DateTime(2026, 12, 24, 18);
    await pass();
    expect(asked(), 0);

    await make(['不该写'], save: false);
    await pass();
    now = DateTime(2026, 12, 24, 7, 30);
    await pass();
    expect(asked(), 0);

    await make(['不该写']);
    await container.read(proactiveProvider.notifier).save(const ProactiveChoices(level: ProactiveLevel.less));
    await pass();
    now = DateTime(2026, 12, 24, 7, 30);
    await pass();
    expect(asked(), 0);
  });

  test('变化提醒：没变不问；换了教室才问，值得说才放进对话并通知；说过一次不再说', () async {
    await make(['周四上午的课改到 明德楼 0402。', '无']);
    await container.read(proactiveProvider.notifier).save(const ProactiveChoices(level: ProactiveLevel.less));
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
    await container.read(proactiveProvider.notifier).save(const ProactiveChoices(level: ProactiveLevel.less));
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

  test('学校通知：新发的写进简报，连不上的不耽误；说过的不再给；感兴趣才带活动', () async {
    await make(['创新杯开始报名。', '今天没有课。']);
    news.items = [_item('创新杯竞赛通知', DateTime(2026, 12, 23)), _item('去年的通知', DateTime(2025, 12, 1))];
    activities = [_activity(1, DateTime(2026, 12, 25, 14)), _activity(2, DateTime(2026, 12, 25, 14), seats: false), _activity(3, DateTime(2026, 12, 25, 14))];
    final subscriptions = container.read(newsSubscriptionsProvider.notifier);
    await subscriptions.setAll([for (final id in ['info.xygg', 'youth.ggl']) _catalog.channel(id)!.source], on: true);
    await container.read(proactiveProvider.notifier).save(const ProactiveChoices(interests: {ProactiveInterest.policy}));
    await pass();
    now = DateTime(2026, 12, 24, 7, 5);
    await pass();
    final opening = model.requests.last[1].content;
    expect(opening, contains('- 2026-12-23 信息学院：创新杯竞赛通知 https://info.ruc.edu.cn/'));
    expect(opening, isNot(contains('去年的通知')));
    expect(opening, contains('活动1'));
    expect(opening, isNot(contains('活动2')));
    expect(opening, isNot(contains('活动3')));
    expect(opening, contains('感兴趣的内容：形势与政策'));

    now = DateTime(2026, 12, 25, 7, 5);
    await pass();
    expect(model.requests, hasLength(2));
    expect(model.requests.last[1].content, isNot(contains('<notices>')));
    expect(model.requests.last[1].content, isNot(contains('<activities>')));
  });

  test('活动只给选了的那几类：只选奖学金时一个也不给', () {
    bool may(int level2, Set<ProactiveInterest> interests, {int level3 = 0, bool points = false}) => mayInterest(
      _activity(1, thursday, type: (level2, level3), points: points),
      interests,
    );
    const policy = ActivityType.currentAffairs, lecture = ActivityType.currentAffairsLecture;
    expect(may(policy, const {}), isFalse);
    expect(may(policy, const {ProactiveInterest.scholarship}, level3: lecture, points: true), isFalse);
    expect(may(27, const {ProactiveInterest.scholarship}, points: true), isFalse);
    expect(may(policy, const {ProactiveInterest.contest, ProactiveInterest.culture}, points: true), isFalse);
    expect(may(policy, const {ProactiveInterest.policy}), isTrue);
    expect(may(policy, const {ProactiveInterest.lecture}, level3: lecture), isTrue);
    expect(may(policy, const {ProactiveInterest.lecture}, level3: ActivityType.currentAffairsSeminar), isFalse);
    expect(may(policy, const {ProactiveInterest.credits}, points: true), isTrue);
    expect(may(27, const {ProactiveInterest.credits}), isFalse);
    expect(may(27, const {ProactiveInterest.culture}), isTrue);
  });

  test('邮件里的事：还没到时间的带上截止，刚过的注明已经过了，过了三天的、办了的不带', () async {
    await make(['今天没有课。'], mail: [
      _letter(1, '交工件说明', due: '2026-12-18'),
      _letter(2, '回执', due: '2026-12-26 18:00'),
      _letter(3, '报销单', due: '2026-12-27', done: true),
      _letter(4, '选题意向'),
      _letter(5, '读书报告', due: '2026-12-23 23:59'),
    ]);
    await pass();
    now = DateTime(2026, 12, 24, 7, 5);
    await pass();
    final opening = model.requests.single[1].content;
    expect(opening, contains('来信「信2」：回执，2026-12-26 18:00 截止'));
    expect(opening, contains('来信「信4」：选题意向'));
    expect(opening, contains('来信「信5」：读书报告，2026-12-23 23:59 截止，已经过了'));
    expect(opening, isNot(contains('交工件说明')));
    expect(opening, isNot(contains('报销单')));
  });

  test('白天来了新通知才问一次；觉得不必打断的，第二天早上的简报还会再看', () async {
    await make(['无', '创新杯开始报名。']);
    await container.read(newsSubscriptionsProvider.notifier).setAll([_catalog.channel('info.xygg')!.source], on: true);
    news.items = [_item('早就有的', DateTime(2026, 12, 23))];
    now = DateTime(2026, 12, 23, 8);
    await pass();
    now = DateTime(2026, 12, 23, 10);
    await pass();
    now = DateTime(2026, 12, 23, 12);
    await pass();
    expect(asked(), 0, reason: '头一回看到的不算新');

    news.items = [_item('新来的', DateTime(2026, 12, 23)), ...news.items];
    now = DateTime(2026, 12, 23, 14);
    await pass();
    now = DateTime(2026, 12, 23, 16);
    await pass();
    expect(asked(), 1);
    expect(model.requests.single[1].content, allOf(contains('新来的'), isNot(contains('早就有的'))));
    expect(port.shown, isEmpty);

    now = DateTime(2026, 12, 24, 7, 5);
    await pass();
    expect(model.requests.last[1].content, allOf(contains('新来的'), contains('早就有的')));
  });

  test('免打扰时段：跨零点、不跨零点、没有；通知推到结束的时候', () {
    bool quiet(int from, int until, int hour) =>
        ProactiveChoices(quietFrom: from, quietUntil: until).quietAt(DateTime(2026, 12, 23, hour));
    expect([for (final h in [21, 22, 3, 6, 7]) quiet(22, 7, h)], [false, true, true, true, false]);
    expect([for (final h in [12, 13, 14]) quiet(13, 14, h)], [false, true, false]);
    expect(quiet(0, 0, 0), isFalse);
    const late = ProactiveChoices(quietFrom: 23, quietUntil: 9);
    expect(late.outOfQuiet(DateTime(2026, 12, 24, 7)), DateTime(2026, 12, 24, 9));
    expect(late.outOfQuiet(DateTime(2026, 12, 24, 23, 30)), DateTime(2026, 12, 25, 9));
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
