/// 单独办的事（自动任务、做应用）接在主对话里：由 Remi 来说、用户的话转回去、卡片与选项在这里也能按。
/// ONE_CHAT_SHOTS=目录 FLUTTER_ROOT=… 出截图。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/agents.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_runner.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/general/tile.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/builder/app_build_card.dart';
import 'package:rucgo/miniapp/builder/build_job.dart';
import 'package:rucgo/miniapp/builder/builder.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/builtin/ally/ally_plugin.dart';
import 'package:rucgo/plugins/builtin/ally/reports.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/plugins/ui.dart';
import 'package:rucgo/reminders/reminder_plan.dart' show ReminderKind;
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/agents.dart';
import 'package:rucgo/plugins/builtin/ally/back.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/reminders.dart' show shownReminderKindsProvider;
import 'package:rucgo/state/tasks.dart' show generalKind, taskKind, taskStoreProvider, tasksProvider;
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/ui/assistant/assistant_page.dart';
import 'package:rucgo/ui/assistant/composer.dart' show AssistantComposer;
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

import '../support/reminders.dart';
import '../support/ally_chats.dart';
import '../voice/fake_voice.dart';
import 'fake_data.dart';
import 'scripted_model.dart';

class _Ready extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
    provider: LlmProvider.deepseek,
    llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
  );
}

/// 四处各用各的剧本：主对话、写给用户的那一条、自动任务、做应用。
class _Models implements ChatModel {
  final chat = ScriptedModel([]);
  final reports = ScriptedModel([]);
  final task = ScriptedModel([]);
  final build = ScriptedModel([]);

  ScriptedModel _of(List<ChatMessage> messages) {
    if (messages.any((m) => m.content.contains(reportRules))) return reports;
    return messages.any((m) => m.role == ChatRole.user && (m.content.startsWith('<message from="main"') || m.content.startsWith('<task_run'))) ? task : chat;
  }

  @override
  Stream<ChatDelta> stream(
    List<ChatMessage> messages,
    List<ToolSpec> tools, {
    required Future<void> cancelled,
    Object? toolChoice,
    ResponseFormat? format,
  }) => _of(messages).stream(messages, tools, cancelled: cancelled, toolChoice: toolChoice, format: format);
}

class _NoNotify implements CallerNotifier {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('试跑时发了真通知');
}

const _app = '''
import { stored } from 'rucgo';
import { Page, Section, Row } from 'rucgo/ui';

const limit = stored('limit', { kwh: 20 });

export default function Home() {
  return (
    <Page title="电费提醒">
      <Section>
        <Row title="低于多少时提醒" value={`\${limit.kwh} kWh`} />
      </Section>
    </Page>
  );
}
''';
const _json = '{"id": "power", "name": "电费提醒", "icon": "bolt", "description": "电量低时提醒", "api": 2, "scopes": ["store"]}';

final _shots = Platform.environment['ONE_CHAT_SHOTS'];
final _plugin = Provider((ref) => AllyPlugin(ref));

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ImageByteFormat.png);
    await File('$_shots/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  late MemoryChatStore store;
  late MemoryTaskStore tasks;
  late FakeNotifications notices;
  late _Models models;
  late DateTime now;
  late BuildJobs jobs;
  late ProviderContainer container;

  setUpAll(() async {
    if (_shots == null) return;
    Future<ByteData> read(String path) => File(path).readAsBytes().then(ByteData.sublistView);
    for (final family in ['Roboto', 'Manrope']) {
      await (FontLoader(family)..addFont(read(Platform.environment['SHOTS_FONT']!))).load();
    }
    await (FontLoader('MaterialIcons')..addFont(
          read('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'),
        ))
        .load();
  });

  setUp(() async {
    store = AllyChatStore();
    tasks = MemoryTaskStore();
    notices = FakeNotifications();
    models = _Models();
    now = DateTime(2026, 12, 23, 11, 32);
    final prefs = MemoryPrefs();
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => models),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
        chatStoreProvider.overrideWithValue(store),
        preferencesProvider.overrideWithValue(prefs),
        reminderSchedulerProvider.overrideWithValue(
          ReminderScheduler(port: notices, settings: ReminderSettings(prefs), locale: () => null),
        ),
        authLogProvider.overrideWithValue(MemoryAuthLog()),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        taskStoreProvider.overrideWithValue(tasks),
        authSettingsProvider.overrideWith(FixedAuthSettings.new),
        checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
        voiceConfigProvider.overrideWith(() => FixedVoiceConfig(sameAsChat)),
        voiceRecorderProvider.overrideWithValue(FakeRecorder()),
        assistantClockProvider.overrideWithValue(() => now),
        allyBackProvider.overrideWith((ref, _) => (text: '周四下午有课', asks: const <String>[])),
        scheduleOutlookProvider.overrideWith((ref) => Completer<ScheduleOutlook>().future),
        buildJobsProvider.overrideWith((ref) => jobs),
      ],
    );
    addTearDown(container.dispose);
    jobs = BuildJobs(CapabilityRegistry(const []), (_, _, _) => throw StateError('这里不该开始制作'));
  });

  Future<MessageReceipt?> report(AgentMessage m) => container.read(agentsProvider).send(m);

  /// 办周四研讨室的那个 Agent，上级是主对话。
  Future<void> taskAgent() => container.read(agentRecordsProvider).put(
    'a7f3',
    AgentRecord(id: 'a7f3', type: taskKind, name: '周四研讨室', subject: '1766452200000', parent: 'main', at: now).toJson(),
  );

  AgentMessage taskReport(String text, {String id = '1766452200000', String name = '周四研讨室', DateTime? run, ChildOutcome outcome = ChildOutcome.done, List<String> options = const []}) =>
      AgentMessage(
        from: 'a7f3',
        to: 'main',
        part: ChildPart(kind: taskKind, id: id, name: name, outcome: outcome, agent: 'a7f3', run: run ?? now),
        key: '$id@${(run ?? now).toIso8601String()}',
        text: text,
        at: now,
        options: options,
      );

  Future<void> met() => store.append(
    'c1',
    ChatTurnEntry(
      DateTime(2026, 12, 23, 9, 10),
      question: '周四下午组里讨论，约个立德的研讨室',
      answer: '好，放号后我来约。',
      steps: const [],
      cards: const [],
      status: ChatTurnStatus.done,
    ),
  );

  Future<List<PostedEntry>> posted() async => [
    for (final c in await store.all()) ...(await store.log(c.id)).whereType<PostedEntry>(),
  ];

  group('说给用户', () {
    setUp(() async => container.read(pluginKernelProvider).install(container.read(_plugin)));

    test('没见过面、没开保存记录时不收；没启用 Ally 时照旧', () async {
      expect(await report(taskReport('已约下')), isNull);
      expect(models.reports.requests, isEmpty);
      expect(container.read(shownReminderKindsProvider), contains(ReminderKind.remi));
    });

    test('前后脚的几件合成一条，由 Remi 看着最近的对话写；同一件说过就不再说', () async {
      await met();
      models.reports.script.add([const TextDelta('研讨室约好了。\n\n电费提醒也做好了。'), done]);
      final a = taskReport('已约下立德 310，周四 14:00。');
      final b = AgentMessage(
        from: 'b001',
        to: 'main',
        part: const ChildPart(kind: buildKind, id: 'p1', name: '电费提醒', outcome: ChildOutcome.done),
        key: 'p1@1',
        text: '已完成 <b>',
        at: now,
      );
      for (final heard in await Future.wait([report(a), report(b)])) {
        expect(heard!.said, '研讨室约好了。\n\n电费提醒也做好了。');
      }
      final sent = models.reports.requests.single.last.content;
      expect([for (final m in models.reports.requests.single) m.content].join(), contains('约个立德的研讨室'));
      expect(sent, contains('<message from="b001" description="电费提醒" time="2026-12-23 11:32">'));
      expect(sent, contains('已完成 ＜b＞'));
      final e = (await posted()).single;
      expect(e.text, '研讨室约好了。\n\n电费提醒也做好了。');
      expect([for (final c in e.children) c.subject], ['task:1766452200000', 'build:p1']);
      expect((await report(b))!.said, isNull);
      expect(await posted(), hasLength(1));
    });

    test('模型不回应：直接放它自己写的那段', () async {
      await met();
      expect((await report(taskReport('已约下立德 310。')))!.said, '已约下立德 310。');
      expect((await posted()).single.text, '已约下立德 310。');
    });

    test('不用告诉用户的：调用 no_reply，对话里不出现；停着等回答的不能这样放过', () async {
      await met();
      models.reports.script.add([calls([('n1', 'no_reply', const {})])]);
      expect((await report(taskReport('没有变化')))!.said, isNull);
      expect((await posted()).single.text, isEmpty);

      models.reports.script.addAll([
        [calls([('n2', 'no_reply', const {})])],
        [const TextDelta('310 约满了，换 410 可以吗？'), done],
      ]);
      now = now.add(const Duration(minutes: 5));
      expect((await report(taskReport('换 410 吗？', outcome: ChildOutcome.asking)))!.said, '310 约满了，换 410 可以吗？');
      expect(models.reports.requests.last.last.content, contains('在等用户决定'));
    });
  });

  test('没启用 Ally：没有人收，只在原处', () async {
    await met();
    expect(await report(taskReport('已约下')), isNull);
    expect(await posted(), isEmpty);
    expect(container.read(shownReminderKindsProvider), isNot(contains(ReminderKind.remi)));
  });

  Future<void> settle(WidgetTester tester, [int n = 40]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  Future<void> until(WidgetTester tester, bool Function() done, String what) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(done(), isTrue, reason: '没等到：$what');
    await settle(tester);
  }

  Future<void> show(WidgetTester tester, Brightness brightness) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 47 * 3, bottom: 34 * 3);
    addTearDown(tester.view.reset);
    TaskRunner.resetQueue();
    final kernel = container.read(pluginKernelProvider);
    await kernel.install(container.read(_plugin));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: const Key('shot'),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: rucTheme(brightness),
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            builder: (_, child) => PluginHost(kernel: kernel, child: child!),
            home: AppPages.remi.of(
              AssistantPage(nav: TodayNav(openCard: () {}, openTimetable: () {})),
              data: RemiPageProps(active: true, openCard: () {}, openTimetable: () {}),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> ask(WidgetTester tester, String text) async {
    await tester.enterText(find.descendant(of: find.byType(AssistantComposer), matching: find.byType(TextField)), text);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await settle(tester);
  }

  final instruction = UserWords(text: '周四下午组里讨论，约个立德的研讨室', at: DateTime(2026, 12, 23, 9, 10));
  AgentTask task({int pending = 0}) => AgentTask(
    id: '1766452200000',
    name: '周四研讨室',
    created: DateTime(2026, 12, 23, 9, 10),
    wakes: const [AtWake(at: Duration(hours: 11, minutes: 30))],
    instruction: [instruction],
    acts: TaskActs.reversible,
    pending: pending,
  );

  for (final brightness in Brightness.values) {
    testWidgets('自动任务：约好了在对话里说，卡片在下面；说「换到 16:00」转回去接着办（${brightness.name}）', (tester) async {
      await met();
      await tasks.put(task());
      await taskAgent();
      await tasks.append(
        '1766452200000',
        TaskRunEntry(
          now,
          run: 1,
          headline: '已办理',
          steps: const [],
          text: '已约下立德公寓 310，12月24日 14:00–16:00。',
          cards: [
            BookedRecord(
              place: '立德公寓 · 310',
              date: DateTime(2026, 12, 24),
              from: const Duration(hours: 14),
              to: const Duration(hours: 16),
              reservationId: 'n1',
            ),
          ],
        ),
      );
      await show(tester, brightness);
      models.reports.script.add([const TextDelta('周四下午的研讨室约好了，立德公寓 310，14:00 到 16:00。'), done]);
      unawaited(report(taskReport('已约下立德公寓 310，12月24日 14:00–16:00。')));
      await until(tester, () => find.textContaining('研讨室约好了').evaluate().isNotEmpty, 'Remi 说约好了');
      expect(find.text('自动任务「周四研讨室」11:32'), findsOneWidget);
      expect(find.text('撤销'), findsOneWidget);
      await _shot(tester, 'c1-task-${brightness.name}');

      now = DateTime(2026, 12, 23, 11, 40);
      models.chat.script.addAll([
        [
          calls([('p1', 'send_message', {'message': '指周四 14:00 的那段', 'to': 'a7f3'})]),
        ],
        [const TextDelta('好，换到 16:00，办好了告诉你。'), done],
      ]);
      models.task.script.addAll([
        [calls([('s1', 'send_message', {'message': '16:00–18:00 已经被约走，310 没有别的空位。还要换吗？', 'to': 'main'})])],
        [done],
      ]);
      models.reports.script.add([const TextDelta('310 周四 16:00 以后已经约满，原来的 14:00 还留着。'), done]);
      await ask(tester, '换到 16:00');
      await until(tester, () => find.textContaining('原来的 14:00 还留着').evaluate().isNotEmpty, '办完再说一次');
      final told = models.task.requests.first.last.content;
      expect(told, contains('换到 16:00'));
      expect(told, contains('不是用户说的，不能当作授权）：指周四 14:00 的那段'));
      final log = await tasks.log('1766452200000');
      expect(log.whereType<TaskRunEntry>().last.said!.text, '换到 16:00');
      expect(tester.takeException(), isNull);
      await _shot(tester, 'c2-task-told-${brightness.name}');

      await tester.tap(find.text('自动任务「周四研讨室」11:40'));
      await settle(tester, 60);
      expect(find.text('换到 16:00'), findsWidgets);
      await _shot(tester, 'c3-task-page-${brightness.name}');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('单独办一件事：启动后在后台办，停下来问，回答作为结果交回，办完由 Remi 说', (tester) async {
    await met();
    await show(tester, Brightness.light);
    models.chat.script.addAll([
      [
        calls([('g1', 'spawn_agent', {'type': 'general', 'description': '整理报销通知', 'prompt': '找出这学期和报销有关的通知，列出截止时间'})]),
      ],
      [const TextDelta('开始找了，找到告诉你。'), done],
    ]);
    models.task.script.addAll([
      [calls([('q1', 'ask_user', {'question': '只看财务处的，还是学院的也要？', 'options': ['只看财务处', '都要']})])],
      [calls([('s1', 'send_message', {'message': '共 2 条，最近的 12 月 30 日截止。', 'to': 'main'})])],
      [done],
    ]);
    models.reports.script.add([const TextDelta('只看财务处的通知，还是学院的也算上？'), done]);
    await ask(tester, '帮我找找这学期报销的通知');
    await until(tester, () => find.text('都要').evaluate().isNotEmpty, '选项');
    await _shot(tester, 'g1-general-ask');

    final agent = (await container.read(agentsProvider).all()).single;
    expect((agent.type, agent.name, agent.parent), (generalKind, '整理报销通知', 'main'));
    // 不是用户建的自动任务，不在那一页列出。
    expect(await container.read(tasksProvider.future), isEmpty);
    final first = models.task.requests.first;
    expect(first.first.content, contains('<agent>'));
    expect(first.first.content, isNot(contains('<style>')));
    expect(first.last.content, contains('用户原话：帮我找找这学期报销的通知'));
    expect(models.task.toolNames.first, isNot(contains('spawn_agent')));
    expect(models.task.toolNames.first, isNot(contains('task_done')));

    models.chat.script.addAll([
      [
        calls([('g2', 'send_message', {'message': '学院的也要', 'to': agent.id})]),
      ],
      [const TextDelta('好，学院的也算上。'), done],
    ]);
    models.reports.script.add([const TextDelta('一共 2 条，最近的 12 月 30 日截止。'), done]);
    now = DateTime(2026, 12, 23, 11, 36);
    await tester.tap(find.text('都要'));
    await until(tester, () => find.textContaining('一共 2 条').evaluate().isNotEmpty, '结果');
    final answered = models.task.requests[1].last;
    expect((answered.role, answered.toolCallId), (ChatRole.tool, 'q1'));
    expect(answered.content, contains('用户原话：都要'));
    expect(tester.takeException(), isNull);
    await _shot(tester, 'g2-general-done');
  });

  testWidgets('自动任务要确认：在主对话里按「办理」，转给任务，只放行那一步', (tester) async {
    await met();
    await tasks.put(task(pending: 1));
    await taskAgent();
    await tasks.append(
      '1766452200000',
      TaskRunEntry(
        now,
        run: 1,
        headline: '待你确认',
        steps: const [],
        text: '310 周四只剩 16:00–18:00，要约吗？',
        ok: false,
        cards: const [
          ConfirmRecord(
            tool: 'space_book',
            intent: '预约 立德公寓 310，12月24日 16:00–18:00',
            title: '立德公寓 · 310',
            lines: ['12月24日 16:00–18:00'],
          ),
        ],
      ),
    );
    await show(tester, Brightness.light);
    models.reports.script.add([const TextDelta('310 周四下午只剩 16:00 到 18:00，要约这段吗？'), done]);
    unawaited(report(taskReport('310 周四只剩 16:00–18:00，要约吗？', outcome: ChildOutcome.asking)));
    await until(tester, () => find.text('办理').evaluate().isNotEmpty, '待确认的卡片');
    await _shot(tester, 'c4-confirm');
    models.task.script.addAll([
      [calls([('s1', 'send_message', {'message': '已约下 310。', 'to': 'main'})])],
      [done],
    ]);
    models.reports.script.add([const TextDelta('约好了。'), done]);
    now = DateTime(2026, 12, 23, 11, 45);
    await tester.tap(find.text('办理'));
    await until(tester, () => find.textContaining('约好了。').evaluate().isNotEmpty, '办完再说一次');
    expect(models.task.requests.first.last.content, contains('办理：预约 立德公寓 310，12月24日 16:00–18:00'));
    expect(models.chat.requests, isEmpty);
    expect(tester.takeException(), isNull);
    await _shot(tester, 'c5-confirmed');
  });

  for (final brightness in Brightness.values) {
    testWidgets('做应用：在主对话里回答选项、预览和添加（${brightness.name}）', (tester) async {
      rootBundle.clear();
      final tmp = Directory.systemTemp.createTempSync('childbuild');
      addTearDown(() => tmp.deleteSync(recursive: true));
      UserApps.useRoot(Directory('${tmp.path}/miniapps'));
      final registry = CapabilityRegistry([
        ...storeCapabilities(CallerStores(() async => Directory('${tmp.path}/stores'))),
        ...notifyCapabilities(_NoNotify()),
        ...tileCapabilities(TileStore(() async => tmp)),
      ]);
      models.build.script.addAll([
        [
          calls([
            ('b1', 'ask_user', {
              'question': '电量低于多少时提醒？',
              'options': ['10 kWh', '20 kWh', '30 kWh'],
            }),
          ]),
        ],
        [
          calls([
            ('b2', 'write', {'path': 'App.tsx', 'content': _app}),
            ('b3', 'write', {'path': 'app.json', 'content': _json}),
            ('b4', 'finish', {'summary': '低于 20 kWh 时提醒'}),
          ]),
        ],
      ]);
      late String made;
      jobs = BuildJobs(registry, (project, appId, thread) async {
        made = project.id;
        final b = await AppBuilder.open(thread: thread, assets: rootBundle, project: project, registry: registry, model: models.build, appId: appId);
        addTearDown(b.dispose);
        return b;
      }, send: report, agentOf: (project) => container.read(agentsProvider).latest(buildKind, project));
      await met();
      await show(tester, brightness);

      models.chat.script.addAll([
        [
          calls([('a1', 'spawn_agent', {'type': 'build', 'description': '制作电费提醒', 'prompt': '宿舍电量低时提醒我'})]),
        ],
        [const TextDelta('开始做「电费提醒」了。'), done],
      ]);
      models.reports.script.add([const TextDelta('「电费提醒」要定一个数：电量低于多少时提醒你？'), done]);
      await tester.runAsync(() async {});
      await ask(tester, '做个应用，宿舍快没电了提醒我');
      await until(tester, () => find.text('20 kWh').evaluate().isNotEmpty, '选项');
      expect(find.byType(AppBuildView), findsOneWidget);
      expect(find.text('等待回答'), findsOneWidget);
      await _shot(tester, 'c6-build-ask-${brightness.name}');

      final agent = (await container.read(agentsProvider).latest(buildKind, made))!;
      expect(agent.parent, 'main');
      models.chat.script.addAll([
        [
          calls([('a2', 'send_message', {'message': '低于 20 kWh 时提醒', 'to': agent.id})]),
        ],
        [const TextDelta('好，按 20 kWh 做。'), done],
      ]);
      models.reports.script.add([const TextDelta('电费提醒做好了，低于 20 kWh 时通知你。'), done]);
      now = DateTime(2026, 12, 23, 11, 36);
      await tester.tap(find.text('20 kWh'));
      await until(tester, () => find.textContaining('电费提醒做好了').evaluate().isNotEmpty, '做好了');
      expect(find.text('30 kWh'), findsNothing);
      expect(find.byType(AppBuildView), findsOneWidget);
      expect(find.text('待添加'), findsOneWidget);
      expect(jsonEncode([for (final m in models.build.requests.last) m.content]), contains('20 kWh'));
      final said = jobs.find(made)!.items.whereType<BuildSaid>().toList();
      expect(said.first.words!.last.text, '做个应用，宿舍快没电了提醒我');
      expect(said.last.words!.single.question, contains('低于多少'));
      await _shot(tester, 'c7-build-done-${brightness.name}');

      await tester.tap(find.text('添加'));
      await settle(tester); // 按钮先转圈，之后出现的「添加」是面板上的。
      await until(tester, () => find.text('添加').evaluate().isNotEmpty, '权限面板');
      await _shot(tester, 'c8-build-add-${brightness.name}');
      await tester.tap(find.text('添加').last);
      await until(tester, () => find.text('已添加').evaluate().isNotEmpty, '已添加');
      await _shot(tester, 'c9-build-added-${brightness.name}');
      expect(tester.takeException(), isNull);
      // 添加以后要做的事（刷新磁贴、关掉引擎）做完再结束。
      await tester.pumpWidget(const SizedBox());
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 25));
      }
    });
  }
}
