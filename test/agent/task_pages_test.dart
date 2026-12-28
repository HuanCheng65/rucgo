import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/cards.dart' show TaskCard;
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/mcp/mcp.dart';
import 'package:rucgo/agent/tasks/task.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_runner.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/tasks/task_wakes.dart' show mailClosedOnWake;
import 'package:rucgo/agent/tools/ask_user.dart';
import 'package:rucgo/auth/topology.dart' show undergraduateSystem;
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart' show SessionExpired;
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/mail/mail_account.dart';
import 'package:rucgo/state/mail.dart';
import 'package:rucgo/state/mcp.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/tasks.dart';
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/ui/assistant/action_cards.dart' show TaskCardView, TaskEditScope, classTriggerText, taskRows;
import 'package:rucgo/ui/assistant/chat/chat_reply.dart' show AskOptions;
import 'package:rucgo/ui/assistant/spawned_page.dart';
import 'package:rucgo/ui/assistant/result_page.dart';
import 'package:rucgo/ui/assistant/tasks_page.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

import '../mail/fake_mail.dart';
import '../support/reminders.dart';
import '../voice/fake_voice.dart';
import 'fake_data.dart';
import 'scripted_model.dart';

/// 旧版写下的记录这一版读不懂。
class _LegacyLogStore extends MemoryTaskStore {
  @override
  Future<List<TaskLogEntry>> log(String id) => throw const FormatException('不认识的任务记录');
}

/// 12月2日（周三）16:42。
final _now = DateTime(2026, 12, 2, 16, 42);

class _Fixed extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
        provider: LlmProvider.deepseek,
        llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
      );

  @override
  Future<void> save(AssistantConfig config) async => state = AsyncData(config);
}

class _Mailbox extends MailAccountsNotifier {
  @override
  Future<List<MailAccount>> build() async => const [rucMail];
}

final _nav = TodayNav(openCard: () {}, openTimetable: () {});

final _said = UserWords(text: '以后每周五晚上立德的研讨室能约的时候帮我约一个，最好是310', at: DateTime(2026, 12, 2, 10));

AgentTask _task({String id = '1764664920000', String name = '立德研讨室', int pending = 0}) => AgentTask(
      id: id,
      name: name,
      created: DateTime(2026, 12, 2, 10, 2),
      wakes: const [
        AtWake(at: Duration(hours: 8), weekdays: [2, 3, 4, 5]),
        AtWake(at: Duration(hours: 20), weekdays: [2, 3, 4, 5]),
      ],
      instruction: [_said],
      acts: TaskActs.reversible,
      untilSemesterEnd: true,
      until: DateTime(2027, 1, 8, 23, 59),
      pending: pending,
    );

FakeData _data() => FakeData(level: () async => StudyLevel.undergraduate);

List<Override> _overrides({
  required TaskStore store,
  required DateTime Function() clock,
  ScriptedModel? model,
  AuthSettings auth = const AuthSettings(mode: AuthMode.reversible),
  FakeData? data,
  bool settled = false,
}) {
  final prefs = MemoryPrefs();
  if (settled) unawaited(prefs.setBool(TaskKeys.settled, true));
  return [
    preferencesProvider.overrideWithValue(prefs),
    reminderSchedulerProvider.overrideWithValue(
        ReminderScheduler(port: FakeNotifications(), settings: ReminderSettings(prefs), locale: () => null)),
    taskStoreProvider.overrideWithValue(store),
    assistantClockProvider.overrideWithValue(clock),
    chatStoreProvider.overrideWithValue(MemoryChatStore()),
    authLogProvider.overrideWithValue(MemoryAuthLog()),
    hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
    authSettingsProvider.overrideWith(() => FixedAuthSettings(auth)),
    checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
    assistantConfigProvider.overrideWith(_Fixed.new),
    voiceConfigProvider.overrideWith(() => FixedVoiceConfig(sameAsChat)),
    voiceRecorderProvider.overrideWithValue(FakeRecorder()),
    assistantDataProvider.overrideWithValue((_) => data ?? _data()),
    siteDirectoryProvider.overrideWith((ref) async => testDirectory),
    // 日程还没取到：不为课表去取数。
    scheduleOutlookProvider.overrideWith((ref) => Completer<ScheduleOutlook>().future),
    if (model != null) chatModelFactoryProvider.overrideWithValue((_) => model),
    modelListProvider.overrideWithValue((_) async => throw const LlmError('offline')),
  ];
}

Future<void> _show(WidgetTester tester, Widget page, {required TaskStore store, ScriptedModel? model, AuthSettings? auth, bool settled = false}) async {
  tester.view.physicalSize = const Size(390 * 3, 1400 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: _overrides(store: store, clock: () => _now, model: model, auth: auth ?? const AuthSettings(mode: AuthMode.reversible), settled: settled),
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: page,
    ),
  ));
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// 等到 [done]：办的途中有真的读文件，假时钟推不动。
Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 100));
  }
  await _settle(tester);
}

/// 后台跑一遍：通知记下来。
Future<List<TaskNotice>> _runInBackground(ProviderContainer c) async {
  final notices = <TaskNotice>[];
  final look = await lookTasks(
    c,
    outlet: TaskOutlet(
      notify: (n) async => notices.add(n),
      pendingNotices: () async => const [],
      cancelNotice: (_) async {},
    ),
    l10n: lookupL10n(const Locale('zh')),
  );
  for (final work in look.due) {
    await work.run();
  }
  return notices;
}

/// 一个查询工具，一个没声明只读的。
class _Weather implements McpSession {
  @override
  Future<List<McpToolInfo>> tools() async => const [
        McpToolInfo(name: 'forecast', description: '查天气预报', schema: {'type': 'object'}, readOnly: true),
        McpToolInfo(name: 'subscribe', description: '订阅天气', schema: {'type': 'object'}),
      ];

  @override
  Future<McpResult> call(String tool, Map<String, Object?> arguments) async => const McpResult([McpText('雨')]);

  @override
  Future<void> close() async {}
}

void main() {
  // 上一个测试排着的在它的假时钟里，这里等不到。
  setUp(TaskRunner.resetQueue);

  test('任务卡的几行：时间、结束、要求、办理；只提醒的写提醒的话', () async {
    await initializeDateFormatting();
    final zh = lookupL10n(const Locale('zh'));
    final rows = taskRows(zh, _task());
    expect([for (final r in rows) r.label], ['时间', '结束', '要求', '办理']);
    expect(rows[0].value, '每周二、周三、周四、周五 08:00、20:00');
    expect(rows[1].note, '学期末');
    expect(rows[2].value, _said.text);
    expect(rows[3].value, '可办理能撤销的事');
    final reminder = AgentTask(
      id: '2',
      name: '课前提醒',
      created: _now,
      wakes: const [ClassWake(ClassTrigger(after: false, minutes: 10))],
      reminder: '带上实验报告',
    );
    final reminderRows = taskRows(zh, reminder);
    expect([for (final r in reminderRows) r.label], ['时间', '结束', '提醒内容']);
    expect(reminderRows[0].value, '每节课上课前 10 分钟');
    expect(reminderRows[1].value, '办完后由 Remi 结束');
    expect(classTriggerText(zh, const ClassTrigger(after: true, minutes: 5, course: '数据结构')), '「数据结构」下课后 5 分钟');
  });

  test('后台两次唤醒：接着同一段对话，系统提示与工具一字不变；问用户的问题当场收尾', () async {
    final store = MemoryTaskStore();
    await store.put(_task());
    final model = ScriptedModel([
      [const TextDelta('立德 310 周五晚上还约不了，开放后再看。'), done],
      [
        calls([
          ('a1', AskUserTool.toolName, {'question': '310 已满，约 312 还是 315？', 'options': ['312', '315']}),
        ]),
      ],
    ]);
    var clock = DateTime(2026, 12, 3, 8);
    final c = ProviderContainer(overrides: _overrides(store: store, clock: () => clock, model: model));
    addTearDown(c.dispose);

    final first = await _runInBackground(c);
    expect(first.single.body, '立德 310 周五晚上还约不了，开放后再看。');
    clock = DateTime(2026, 12, 3, 20);
    final second = await _runInBackground(c);
    expect(second.single.body, '310 已满，约 312 还是 315？');

    final [a, b] = model.requests;
    String json(List<ChatMessage> ms) => jsonEncode([for (final m in ms) m.toJson(withReasoning: true)]);
    expect(json(b.sublist(0, a.length)), json(a));
    expect(b, hasLength(a.length + 2));
    expect(b[a.length].content, '立德 310 周五晚上还约不了，开放后再看。');
    expect(a.first.content, contains('直接结束，不写回答'));
    expect(b.last.content, isNot(contains('没有听过')));
    expect(b.last.content, startsWith('<task_run time="2026-12-03（周四）20:00" run="2">'));
    expect(model.toolCounts[0], model.toolCounts[1]);

    final history = taskHistory(await store.log(_task().id));
    expect(history.last.role, ChatRole.tool);
    expect(history.last.toolCallId, 'a1');
    final runs = [for (final e in await store.log(_task().id)) if (e is TaskRunEntry) e];
    expect([for (final r in runs) r.headline], ['已查看', '已查看']);
    expect((await store.get(_task().id))!.runs, 2);
  });

  test('后台接了外部服务：第一条消息写明有哪些，Remi 查得到只读的工具', () async {
    final store = MemoryTaskStore();
    await store.put(_task());
    final model = ScriptedModel([
      [
        calls([
          ('f1', 'find_tools', {'query': 'weather_'}),
        ]),
      ],
      [const TextDelta('明天有雨。'), done],
    ]);
    const server = McpServer(id: 's1', name: '天气服务', url: 'https://mcp.example.com/mcp', prefix: 'weather');
    final secrets = MemorySecrets();
    await secrets.write(McpKeys.servers, jsonEncode([server.toJson()]));
    final c = ProviderContainer(overrides: [
      ..._overrides(store: store, clock: () => DateTime(2026, 12, 3, 8), model: model),
      secretStoreProvider.overrideWithValue(secrets),
      mcpConnectorProvider.overrideWithValue((_) async => _Weather()),
    ]);
    addTearDown(c.dispose);

    expect((await _runInBackground(c)).single.body, '明天有雨。');
    final [first, second] = model.requests;
    expect(first.last.content, allOf(startsWith('<task_run '), endsWith('</task_run>\n<context>\n已接入的外部服务：天气服务\n</context>')));
    expect(second.last.content, allOf(contains('weather_forecast'), isNot(contains('weather_subscribe'))));
  });

  test('接了邮箱：自己醒来时工具都在，用到才说明为什么不能读', () async {
    final store = MemoryTaskStore();
    await store.put(_task());
    final model = ScriptedModel([
      [calls([('m1', 'mail_search', {'query': '报名'})])],
      [const TextDelta('要读邮件，你回复后我再查。'), done],
    ]);
    final c = ProviderContainer(overrides: [
      ..._overrides(store: store, clock: () => DateTime(2026, 12, 3, 8), model: model),
      mailAccountsProvider.overrideWith(_Mailbox.new),
      mailDeskProvider.overrideWith((ref) => deskOf(FakeMailClient(), const [rucMail])),
    ]);
    addTearDown(c.dispose);
    await _runInBackground(c);
    expect(model.toolNames.first, contains('mail_search'));
    expect(model.requests[1].last.content, contains(mailClosedOnWake));
  });

  test('后台连接断了重发：断之前那半句不进通知', () async {
    final store = MemoryTaskStore();
    await store.put(_task());
    final model = ScriptedModel([
      [const TextDelta('没有空的研讨室。'), done],
    ])..cutAt[0] = const LlmError('cut', code: LlmError.streamCut);
    final c = ProviderContainer(
        retry: (_, _) => null, overrides: _overrides(store: store, clock: () => DateTime(2026, 12, 3, 8, 1), model: model));
    addTearDown(c.dispose);
    expect((await _runInBackground(c)).single.body, '没有空的研讨室。');
  });

  test('后台唤醒失败一次：记录里不留那条没有回复的消息，下次请求没有相连的两条用户消息', () async {
    final store = MemoryTaskStore();
    await store.put(_task());
    // 第一次出了不会自己好的错（断网会自动重发，这里用余额不足）。
    final model = ScriptedModel([
      [const TextDelta('立德 310 周五晚上还约不了。'), done],
    ])..cutAt[0] = const LlmError('Insufficient Balance', status: 402);
    var clock = DateTime(2026, 12, 3, 8);
    final c = ProviderContainer(overrides: _overrides(store: store, clock: () => clock, model: model));
    addTearDown(c.dispose);

    await expectLater(_runInBackground(c), throwsA(isA<LlmError>()));
    expect(taskHistory(await store.log(_task().id)), isEmpty);
    clock = DateTime(2026, 12, 3, 20);
    expect((await _runInBackground(c)).single.body, '立德 310 周五晚上还约不了。');
    expect([for (final m in model.requests.last) m.role], [ChatRole.system, ChatRole.user]);
    expect([for (final m in taskHistory(await store.log(_task().id))) m.role], [ChatRole.user, ChatRole.assistant]);
  });

  test('后台查数时登录态没了：这一遍抛给调用方提示重新登录，不写成结论、不算任务失败', () async {
    final store = MemoryTaskStore();
    await store.put(_task());
    final model = ScriptedModel([
      [calls([('g1', 'grades_search', {})])],
      [const TextDelta('登录已失效，请重新登录。'), done],
    ]);
    final expired = FakeData(level: () async => throw SessionExpired(undergraduateSystem, undergraduateSystem.probe, undergraduateSystem.probe));
    final c = ProviderContainer(overrides: _overrides(store: store, clock: () => DateTime(2026, 12, 3, 8), model: model, data: expired));
    addTearDown(c.dispose);

    await expectLater(_runInBackground(c), throwsA(isA<SessionExpired>()));
    expect(model.requests, hasLength(1));
    final task = (await store.get(_task().id))!;
    expect(task.failures, 0);
    expect(await store.log(_task().id), isEmpty);
  });

  List<TaskLogEntry> asked() => [
        TaskMessagesEntry(DateTime(2026, 12, 2, 12), [
          ChatMessage.user('帮我看看'),
          ChatMessage.assistant('', toolCalls: [
            ToolCall(id: 'a1', name: AskUserTool.toolName, arguments: jsonEncode({'question': '约 312 还是 315？'})),
          ]),
        ]),
      ];

  test('任务对话里的提问没人回答：下次唤醒接着办，那次调用补上没有回答', () async {
    final store = MemoryTaskStore();
    await store.put(_task());
    for (final e in asked()) {
      await store.append(_task().id, e);
    }
    final model = ScriptedModel([
      [const TextDelta('312 和 315 都满了。'), done],
    ]);
    final c = ProviderContainer(overrides: _overrides(store: store, clock: () => DateTime(2026, 12, 3, 8), model: model));
    addTearDown(c.dispose);

    await _runInBackground(c);
    final sent = model.requests.single;
    expect([for (final m in sent) m.role],
        [ChatRole.system, ChatRole.user, ChatRole.assistant, ChatRole.tool, ChatRole.user]);
    expect(sent[3].content, contains('用户没有回答'));
  });

  testWidgets('回答 Remi 的提问后出错：下一句话带上没有办成的那句', (tester) async {
    final store = MemoryTaskStore();
    await store.put(_task());
    for (final e in asked()) {
      await store.append(_task().id, e);
    }
    // 第一次出了不会自己好的错（断网会自动重发，这里用余额不足）。
    final model = ScriptedModel([
      [const TextDelta('已改约 315。'), done],
    ])..cutAt[0] = const LlmError('Insufficient Balance', status: 402);
    await _show(tester, SpawnedPage(nav: _nav, id: _task().id, name: _task().name), store: store, model: model);
    await tester.enterText(find.byType(TextField), '315');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await _until(tester, () => find.text('继续').evaluate().isNotEmpty);
    expect(find.text('继续'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '就约 315');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await _until(tester, () => find.text('已改约 315。').evaluate().isNotEmpty);
    final history = taskHistory((await tester.runAsync(() => store.log(_task().id)))!);
    expect([for (final m in history) m.role],
        [ChatRole.user, ChatRole.assistant, ChatRole.tool, ChatRole.user, ChatRole.assistant]);
    expect('用户原话：'.allMatches(history[3].content), hasLength(2));
    expect(history[3].content, stringContainsInOrder(['用户原话：315', '用户原话：就约 315']));
    expect(tester.takeException(), isNull);
  });

  testWidgets('自动任务交过结果文件的：那一次下面一行一份，点开在结果页看', (tester) async {
    final store = MemoryTaskStore();
    await store.put(_task());
    final at = DateTime(2026, 12, 3, 8);
    await store.append(_task().id, TaskResultEntry(at, path: '/work/list.md', text: '# 本周讲座\n\n一共 2 场。'));
    await store.append(_task().id, TaskRunEntry(at, run: 1, headline: '已查看', steps: const [], text: '这周有 2 场。'));
    await _show(tester, SpawnedPage(nav: _nav, id: _task().id, name: _task().name), store: store);
    expect(find.text('这周有 2 场。'), findsOneWidget);
    await tester.tap(find.text('本周讲座'));
    await _settle(tester);
    expect(find.byType(ResultPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('旧格式的任务：打开写明已停止，不读旧记录', (tester) async {
    final store = _LegacyLogStore();
    await store.put(AgentTask.invalid(id: '9', name: '旧任务', created: DateTime(2026, 11, 1), invalidNoticed: true));
    await _show(tester, SpawnedPage(nav: _nav, id: '9', name: '旧任务'), store: store);
    expect(find.text('旧任务'), findsWidgets);
    expect(find.textContaining('此任务已停止运行'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('任务对话：按「办理」等于说「办理：这一步」，重查出一字不差的那一步直接办，每次确认档也是', (tester) async {
    final store = MemoryTaskStore();
    final other = _task(id: '2', name: '旧的提醒任务');
    await store.put(_task(pending: 1));
    await store.put(other);
    await store.append(
      _task().id,
      TaskRunEntry(
        DateTime(2026, 12, 2, 12),
        run: 1,
        headline: '待你确认',
        steps: const [(text: '删除自动任务', denied: '每次确认')],
        text: '旧的提醒任务和这个重复了，删掉它要你确认。',
        cards: const [ConfirmRecord(tool: 'task_cancel', intent: '删除自动任务「旧的提醒任务」', title: '旧的提醒任务', lines: [])],
        ok: false,
      ),
    );
    final model = ScriptedModel([
      [calls([('c1', 'task_cancel', {})])],
      [calls([('c2', 'task_cancel', {'task': 'tk_2'})])],
      [const TextDelta('已删除「旧的提醒任务」。'), done],
    ]);
    await _show(tester, SpawnedPage(nav: _nav, id: _task().id, name: _task().name),
        store: store, model: model, auth: const AuthSettings(mode: AuthMode.ask));
    expect(find.text('旧的提醒任务和这个重复了，删掉它要你确认。'), findsOneWidget);
    // 任务卡上那一行也叫「办理」：按钮是后面那个。
    await tester.tap(find.text('办理').last);
    await _until(tester, () => find.text('已删除「旧的提醒任务」。').evaluate().isNotEmpty);

    expect(find.text('办理：删除自动任务「旧的提醒任务」'), findsOneWidget);
    expect(find.text('已交给 Remi 办理'), findsOneWidget);
    expect(find.text('已删除「旧的提醒任务」。'), findsOneWidget);
    expect((await tester.runAsync(() => store.get('2')))!.state, TaskState.cancelled);
    expect((await tester.runAsync(() => store.get(_task().id)))!.pending, 0);
    // 用户的话与助手的回复记进任务记录，下次后台唤醒接着发。
    final log = (await tester.runAsync(() => store.log(_task().id)))!;
    expect(log.whereType<TaskDoneEntry>().single.intent, '删除自动任务「旧的提醒任务」');
    expect(taskHistory(log).first.content, contains('办理：删除自动任务「旧的提醒任务」'));
    expect(tester.takeException(), isNull);
  });

  /// 办过一次的任务 [task]，最后那次是 [end]。
  Future<void> ran(TaskStore store, AgentTask task, TaskRunEnd end, String text, {List<String> options = const []}) async {
    await store.put(task);
    await store.append(
      task.id,
      TaskRunEntry(DateTime(2026, 12, 2, 9), run: 1, headline: '', steps: const [], text: text, end: end, options: options),
    );
  }

  AgentTask once(String id, String name, {TaskState state = TaskState.ended}) => AgentTask(
    id: id,
    name: name,
    created: DateTime(2026, 12, 2, 8),
    wakes: const [],
    instruction: [_said],
    state: state,
  );

  testWidgets('任务页：按待处理、以后办理、已完成分组；已完成先列三项', (tester) async {
    final store = MemoryTaskStore();
    await store.put(_task());
    await ran(store, once('2', '整理报销材料'), TaskRunEnd.done, '共需 4 份材料，发票要在 12 月 30 日前交。');
    await ran(store, once('3', '周日研讨室'), TaskRunEnd.asking, '周日下午已约满，改到上午吗？', options: ['改到上午']);
    await store.put(AgentTask.invalid(id: '9', name: '旧任务', created: DateTime(2026, 11, 1)));
    for (var i = 0; i < 3; i++) {
      await ran(store, once('1$i', '看过的 $i'), TaskRunEnd.done, '办好了。');
      await store.append('1$i', TaskReviewedEntry(DateTime(2026, 12, 2, 10)));
    }
    await _show(tester, const TasksPage(), store: store, settled: true);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(find.text('办理中'), findsNothing);
    expect(
      [for (final t in ['待处理', '周日研讨室', '以后办理', '立德研讨室', '已完成', '看过的 0']) top(t)],
      orderedEquals([for (final t in ['待处理', '周日研讨室', '以后办理', '立德研讨室', '已完成', '看过的 0']) top(t)]..sort()),
    );
    expect(top('整理报销材料'), lessThan(top('以后办理')));
    expect(find.text('待回答'), findsOneWidget);
    expect(find.text('待查看'), findsOneWidget);
    expect(find.textContaining('开始办理'), findsOneWidget);
    expect(find.text('旧任务'), findsNothing);
    await tester.tap(find.text('查看全部 4 项'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.text('查看全部 4 项'), findsOneWidget, reason: '这一行收起的途中还在');
    await _settle(tester);
    expect(find.text('查看全部 4 项'), findsNothing);
    expect(find.text('已停止，需重新创建'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('任务页：头一次打开时，有「完成」以前办完的都算已完成', (tester) async {
    final store = MemoryTaskStore();
    await ran(store, once('2', '整理报销材料'), TaskRunEnd.done, '共需 4 份材料。');
    await _show(tester, const TasksPage(), store: store);
    expect(find.text('待处理'), findsNothing);
    expect(find.text('整理报销材料'), findsOneWidget);
  });

  testWidgets('任务页：没有任务时写什么会在这里', (tester) async {
    await _show(tester, const TasksPage(), store: MemoryTaskStore());
    expect(find.text('暂无任务'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('任务卡上取消与「时间与要求」里一样先确认；暂不取消则照旧', (tester) async {
    final store = MemoryTaskStore();
    await store.put(_task());
    final handle = TaskHandle(task: _task(), store: store);
    await _show(
      tester,
      Scaffold(body: SingleChildScrollView(child: TaskEditScope(onEdit: (_) {}, child: TaskCardView(TaskCard(handle))))),
      store: store,
    );
    await tester.tap(find.text('取消任务'));
    await _settle(tester);
    expect(find.text('取消后不再办理。已有的结果和对话保留。'), findsOneWidget);
    await tester.tap(find.text('暂不取消'));
    await _settle(tester);
    expect(handle.deleted, isFalse);
    await tester.tap(find.text('取消任务'));
    await _settle(tester);
    await tester.tap(find.text('取消任务').last);
    await _settle(tester);
    expect(handle.deleted, isTrue);
  });

  testWidgets('写到一半离开任务对话，再进来还在；发出后不再留', (tester) async {
    final store = MemoryTaskStore();
    await ran(store, _task(), TaskRunEnd.done, '310 还约不了。');
    await _show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => SpawnedPage(nav: _nav, id: _task().id, name: _task().name)),
          ),
          child: const Text('打开'),
        ),
      ),
      store: store,
    );
    String typed() => tester.widget<EditableText>(find.byType(EditableText)).controller.text;
    await tester.tap(find.text('打开'));
    await _settle(tester);
    await tester.enterText(find.byType(EditableText), '改到周六');
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.byType(SpawnedPage), findsNothing);
    await tester.tap(find.text('打开'));
    await _settle(tester);
    expect(typed(), '改到周六');
    await tester.enterText(find.byType(EditableText), '');
    await tester.binding.handlePopRoute();
    await _settle(tester);
    await tester.tap(find.text('打开'));
    await _settle(tester);
    expect(typed(), isEmpty);
  });

  testWidgets('定期任务：点下次时间看时间与要求；取消以后写已取消，结果和对话还在', (tester) async {
    final store = MemoryTaskStore();
    await ran(store, _task(), TaskRunEnd.done, '310 还约不了。');
    await _show(tester, SpawnedPage(nav: _nav, id: _task().id, name: _task().name), store: store);
    expect(find.text('完成'), findsNothing);
    await tester.tap(find.textContaining('再次办理'));
    await _settle(tester);
    expect(find.text('时间与要求'), findsOneWidget);
    expect(find.text(_said.text), findsOneWidget);
    await tester.tap(find.text('修改'));
    await _settle(tester);
    expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);
    await tester.tap(find.textContaining('再次办理'));
    await _settle(tester);
    await tester.tap(find.text('取消任务'));
    await _settle(tester);
    expect(find.text('取消后不再办理。已有的结果和对话保留。'), findsOneWidget);
    await tester.tap(find.text('取消任务').last);
    await _settle(tester);
    expect(find.text('已取消'), findsOneWidget);
    expect(find.text('已取消任务'), findsOneWidget);
    expect(find.text('310 还约不了。'), findsOneWidget);
    final task = (await tester.runAsync(() => store.get(_task().id)))!;
    expect((task.state, task.cancelledAt), (TaskState.cancelled, _now));
    expect(tester.takeException(), isNull);
  });

  testWidgets('待回答的也能按「完成」，按了就不再等回答', (tester) async {
    final store = MemoryTaskStore();
    await ran(store, once('3', '周日研讨室'), TaskRunEnd.asking, '改到上午吗？', options: ['改到上午']);
    await _show(tester, SpawnedPage(nav: _nav, id: '3', name: '周日研讨室'), store: store);
    expect(find.text('待回答'), findsOneWidget);
    expect(find.text('改到上午'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await _settle(tester);
    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('改到上午'), findsNothing);
  });

  testWidgets('点了一个选项：那一排收起，途中再点不会发第二遍', (tester) async {
    final store = MemoryTaskStore();
    await ran(store, once('3', '周日研讨室'), TaskRunEnd.asking, '改到上午吗？', options: ['改到上午']);
    final model = ScriptedModel([
      [const TextDelta('好，改到上午。'), done],
      [const TextDelta('又办了一遍。'), done],
    ]);
    await _show(tester, SpawnedPage(nav: _nav, id: '3', name: '周日研讨室'), store: store, model: model);
    final option = tester.getCenter(find.text('改到上午'));
    await tester.tapAt(option);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(find.text('改到上午'), findsNWidgets(2), reason: '气泡出来了，选项还在收起');
    await tester.tapAt(tester.getCenter(find.byType(AskOptions)));
    await _until(tester, () => find.text('好，改到上午。').evaluate().isNotEmpty);
    expect(find.byType(AskOptions), findsNothing);
    expect(find.text('改到上午'), findsOneWidget);
    expect(model.requests, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('以前在任务对话里问的一问一答照样看得到', (tester) async {
    final store = MemoryTaskStore();
    await store.put(_task());
    await store.append(_task().id, TaskAskEntry(DateTime(2026, 12, 2, 12), question: '312 行吗', answer: '312 也约满了。'));
    await _show(tester, SpawnedPage(nav: _nav, id: _task().id, name: _task().name), store: store);
    expect(find.text('312 行吗'), findsOneWidget);
    expect(find.text('312 也约满了。'), findsOneWidget);
  });
}
