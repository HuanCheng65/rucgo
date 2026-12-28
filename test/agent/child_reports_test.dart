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
import 'package:rucgo/agent/campus/session.dart' show CampusPage;
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/agent/live_status.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task.dart';
import 'package:rucgo/agent/tasks/task_brief.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_result.dart';
import 'package:rucgo/agent/tasks/task_runner.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/views.dart' show PageItem;
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/general/tile.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/background/exact_alarm.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/builder/app_build_card.dart';
import 'package:rucgo/miniapp/builder/build_job.dart';
import 'package:rucgo/miniapp/builder/builder.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/builtin/ally/ally_plugin.dart';
import 'package:rucgo/plugins/builtin/ally/ui/working_jobs.dart';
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
import 'package:rucgo/state/tasks.dart';
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/ui/assistant/assistant_page.dart';
import 'package:rucgo/ui/assistant/chat/chat_dock.dart' show QuotedBar;
import 'package:rucgo/ui/assistant/citation_views.dart' show CiteMark;
import 'package:rucgo/ui/assistant/chat/made_file.dart';
import 'package:rucgo/ui/assistant/result_page.dart';
import 'package:rucgo/ui/assistant/assistant_settings_page.dart' show AssistantSettingsPage;
import 'package:rucgo/ui/assistant/spawned_page.dart';
import 'package:rucgo/ui/assistant/tasks_page.dart';
import 'package:rucgo/ui/assistant/work_list.dart';
import 'package:rucgo/ui/live_updates.dart';
import 'package:rucgo/state/chat_log.dart';
import 'package:rucgo/ui/assistant/composer.dart' show AssistantComposer;
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

import '../support/exact_alarm.dart';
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

  /// 给了就让单独办的那件事停在下一次请求上，等它完成。
  Completer<void>? gate;

  /// 名字是这个的那件，一直停在第一次请求上，叫停才结束。
  String? held;

  /// 写给用户的那一条，每段之前隔多久。
  Duration? pace;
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
  }) async* {
    final model = _of(messages);
    if (held case final held? when identical(model, task) && messages.any((m) => m.content.contains(held))) {
      await cancelled;
      throw const ChatCancelled();
    }
    if (gate case final gate? when identical(model, task)) {
      var stopped = false;
      await Future.any([gate.future, cancelled.then((_) => stopped = true)]);
      if (stopped) throw const ChatCancelled();
    }
    final said = model.stream(messages, tools, cancelled: cancelled, toolChoice: toolChoice, format: format);
    final pace = identical(model, reports) ? this.pace : null;
    await for (final delta in said) {
      if (pace != null) await Future<void>.delayed(pace);
      yield delta;
    }
  }
}

/// 记下进行中的通知。一条都没有时前台服务就停了。
class _Live implements LiveChannel {
  _Live(this.told);

  /// 此刻 Remi 写给用户的结果有几条。
  final int Function() told;
  final ongoing = <int, LiveNote>{};
  final titles = <String>{};
  final texts = <String>{};
  final pressed = StreamController<(int, String)>.broadcast();

  void close() => unawaited(pressed.close());

  /// 每次停下时，[told] 是多少。
  final stops = <int>[];

  void _changed(int key, LiveNote? note) {
    final before = ongoing.isNotEmpty;
    note == null ? ongoing.remove(key) : ongoing[key] = note;
    if (before && ongoing.isEmpty) stops.add(told());
  }

  @override
  Future<void> show(LiveNote note) async {
    titles.add(note.title);
    texts.add(note.text);
    _changed(note.key, note.ongoing ? note : null);
  }

  @override
  Future<void> end(int key) async => _changed(key, null);

  @override
  Stream<(int, String)> get actions => pressed.stream;

  @override
  Stream<LiveTap> get taps => const Stream.empty();

  @override
  Future<LiveTap?> takeLaunchTap() async => null;
}

/// 与外壳一样，起来时开。
class _WithLive extends ConsumerStatefulWidget {
  const _WithLive(this.child);

  final Widget child;

  @override
  ConsumerState<_WithLive> createState() => _WithLiveState();
}

class _WithLiveState extends ConsumerState<_WithLive> {
  late final LiveUpdates _updates;

  @override
  void initState() {
    super.initState();
    _updates = LiveUpdates.start(ref);
  }

  @override
  void dispose() {
    _updates.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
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

/// 有工作区的：能收发文件。
class _Tasks extends MemoryTaskStore {
  final _root = Directory.systemTemp.createTempSync('spawned');

  @override
  String? workDir(String id) => '${_root.path}/$id/work';

  @override
  String? filesDir(String id) => '${_root.path}/$id/files';
}

/// 一件还没有办完的事。
class _Slow extends Plugin implements RunningAgent {
  _Slow(this.subject, this.name);

  @override
  final String subject;
  @override
  final String name;
  var over = false;

  @override
  String get id => 'slow';
  @override
  Trust get trust => Trust.builtin;
  @override
  DateTime? get since => null;
  @override
  String? get question => null;
  @override
  String? get step => null;
  @override
  bool stop() => false;
  @override
  Future<void> deliver(AgentMessage message, {required void Function() onSeen}) async {}

  @override
  void setup(PluginScope scope) =>
      scope.contribute(agentTypes, (_) => [AgentType(id: id, find: (_) async => this, active: () => [if (!over) this])]);
}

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
  late _Live live;
  late DateTime now;
  late BuildJobs jobs;
  late FakeAlarm alarm;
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
    tasks = _Tasks();
    notices = FakeNotifications();
    alarm = FakeAlarm();
    models = _Models();
    live = _Live(() => models.reports.requests.length);
    addTearDown(live.close);
    now = DateTime(2026, 12, 23, 11, 32);
    final prefs = MemoryPrefs();
    await prefs.setBool(TaskKeys.settled, true);
    container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        assistantConfigProvider.overrideWith(_Ready.new),
        chatModelFactoryProvider.overrideWithValue((_) => models),
        liveChannelProvider.overrideWithValue(live),
        siteDirectoryProvider.overrideWith((ref) async => testDirectory),
        assistantDataProvider.overrideWithValue((_) => FakeData(level: () async => StudyLevel.undergraduate)),
        chatStoreProvider.overrideWithValue(store),
        preferencesProvider.overrideWithValue(prefs),
        reminderSchedulerProvider.overrideWithValue(
          ReminderScheduler(port: notices, settings: ReminderSettings(prefs), locale: () => const Locale('zh')),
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
        exactAlarmProvider.overrideWithValue(alarm),
      ],
    );
    addTearDown(container.dispose);
    jobs = BuildJobs(CapabilityRegistry(const []), (_, _, _) => throw StateError('这里不该开始制作'));
  });

  Future<MessageReceipt?> report(AgentMessage m) => container.read(agentsProvider).send(m);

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
      models.reports.script.add(tells(['研讨室约好了。', '电费提醒也做好了。']));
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

    test('答非所问的退回去改：用户看不到这一次，改好再说', () async {
      await met();
      await taskAgent();
      await tasks.put(task());
      models.task.script.add([done]);
      models.reports.script.addAll([
        [calls([('m1', 'message_agent', {'message': '用户只要周四的，去掉周五的', 'to': 'a7f3'})])],
        [done],
        tells(['周四 310 有空。']),
      ]);
      expect((await report(taskReport('周四、周五都有空')))!.said, isNull);
      final back = (await posted()).single;
      expect(back.text, isEmpty);
      expect(back.children.single.id, taskReport('').part!.id, reason: '记着是哪件，以后一起说');
      expect(models.reports.requests.first.last.content, contains('同一件事只退回一次'));

      now = now.add(const Duration(minutes: 5));
      expect((await report(taskReport('周四 310 有空')))!.said, '周四 310 有空。');
      // 退回过的看得到，不会再退一次。
      expect([for (final m in models.reports.requests.last) m.content].join(), contains('用户只要周四的，去掉周五的'));
    });

    test('不用告诉用户的：不发消息直接停下，对话里不出现；停着等回答的不能这样放过', () async {
      await met();
      models.reports.script.add([const TextDelta('没有变化，不用说。'), done]);
      expect((await report(taskReport('没有变化')))!.said, isNull);
      expect((await posted()).single.text, isEmpty);

      models.reports.script.addAll([
        [done],
        tells(['310 约满了，换 410 可以吗？']),
      ]);
      now = now.add(const Duration(minutes: 5));
      expect((await report(taskReport('换 410 吗？', outcome: ChildOutcome.asking)))!.said, '310 约满了，换 410 可以吗？');
      expect(models.reports.requests.last.last.content, contains('在等用户决定'));
    });
  });

  test('同一句话分出来的几件：先办完的不说，等齐了一起说，两件的结果都放出来', () async {
    await container.read(pluginKernelProvider).install(container.read(_plugin));
    await met();
    final agents = container.read(agentsProvider);
    final said = UserWords(text: '整理两个学院今年入职的老师', at: now);
    final slow = _Slow('2', '统计学院');
    await container.read(pluginKernelProvider).install(slow);
    Future<AgentMessage> result(String subject, String name, UserWords? asked) async {
      final agent = await agents.start(AgentRequest(type: subject == slow.subject ? slow.id : generalKind, name: name, subject: subject, parent: AgentAddress.main, asked: asked));
      return AgentMessage(
        from: agent.id,
        to: 'main',
        part: ChildPart(kind: generalKind, id: subject, name: name, outcome: ChildOutcome.done, agent: agent.id),
        key: '$subject@1',
        text: '**$name**\n${'甲老师，研究方向是数据库。\n' * 20}',
        at: now,
      );
    }

    final other = await result('0', '别的事', null);
    final a = await result('1', '信息学院', said);
    final b = await result('2', '统计学院', said);
    models.reports.script.addAll([
      [done],
      [done],
      tells(['两个学院都整理好了。']),
    ]);
    for (final message in [other, a]) {
      expect((await report(message))!.said, isNull);
      now = now.add(const Duration(minutes: 1));
    }
    slow.over = true;
    expect((await report(b))!.said, '两个学院都整理好了。');
    final told = (await posted()).last;
    expect([for (final c in told.children) c.name], ['信息学院', '统计学院']);
    expect(told.children.every((c) => c.report.isNotEmpty), isTrue);
  });

  test('用户交代的事办完了，Remi 不能不说：提醒一次，还是不说就放原文', () async {
    await container.read(pluginKernelProvider).install(container.read(_plugin));
    await met();
    Future<AgentMessage> result(String subject, String text) async {
      final agent = await container.read(agentsProvider).start(AgentRequest(
        type: generalKind, name: '整理名单', subject: subject, parent: AgentAddress.main, asked: UserWords(text: '整理名单', at: now),
      ));
      return AgentMessage(
        from: agent.id,
        to: 'main',
        part: ChildPart(kind: generalKind, id: subject, name: '整理名单', outcome: ChildOutcome.done, agent: agent.id),
        key: '$subject@${now.toIso8601String()}',
        text: text,
        at: now,
      );
    }

    // 直接写了文字，没有用工具发。
    models.reports.script.addAll([
      [const TextDelta('整理好了，一共 3 位。'), done],
      tells(['一共 3 位。']),
    ]);
    final first = await result('1', '共 3 位。');
    expect((await report(first))!.said, '一共 3 位。');
    expect(models.reports.requests.last.last.content, contains('用户在等结果'));

    // 已经说过的那件，再来一次没有新内容，可以不说。
    now = now.add(const Duration(minutes: 5));
    models.reports.script.add([done]);
    expect((await report(await result('1', '没有变化。')))!.said, isNull);

    now = now.add(const Duration(minutes: 5));
    models.reports.script.addAll([[done], [done]]);
    expect((await report(await result('2', '共 5 位。')))!.said, '共 5 位。');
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
    // 读写文件要用外壳脚本，先在真实时间里读进来。
    await tester.runAsync(() => rootBundle.loadString('assets/miniapp/shell.js'));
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
            home: _WithLive(
              AppPages.remi.of(
                AssistantPage(nav: TodayNav(openCard: () {}, openTimetable: () {})),
                data: RemiPageProps(active: true, openCard: () {}, openTimetable: () {}),
              ),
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
      models.reports.script.add(tells(['周四下午的研讨室约好了，立德公寓 310，14:00 到 16:00。']));
      unawaited(report(taskReport('已约下立德公寓 310，12月24日 14:00–16:00。')));
      await until(tester, () => find.textContaining('研讨室约好了').evaluate().isNotEmpty, 'Remi 说约好了');
      expect(find.text('周四研讨室'), findsOneWidget);
      expect(find.text('撤销'), findsOneWidget);
      await _shot(tester, 'c1-task-${brightness.name}');

      now = DateTime(2026, 12, 23, 11, 40);
      models.chat.script.addAll([
        [
          calls([('p1', 'message_agent', {'message': '指周四 14:00 的那段', 'to': 'a7f3'})]),
        ],
        tells(['好，换到 16:00，办好了告诉你。']),
      ]);
      models.task.script.addAll([
        [calls([('s1', 'message_agent', {'message': '16:00–18:00 已经被约走，310 没有别的空位。还要换吗？', 'to': 'main'})])],
        [done],
      ]);
      models.reports.script.add(tells(['310 周四 16:00 以后已经约满，原来的 14:00 还留着。']));
      await ask(tester, '换到 16:00');
      await until(tester, () => find.textContaining('原来的 14:00 还留着').evaluate().isNotEmpty, '办完再说一次');
      final told = models.task.requests.first.last.content;
      expect(told, contains('换到 16:00'));
      expect(told, contains('不是用户说的，不能当作授权。\n</system_reminder>\n指周四 14:00 的那段'));
      final log = await tasks.log('1766452200000');
      expect(log.whereType<TaskRunEntry>().last.said!.text, '换到 16:00');
      expect(tester.takeException(), isNull);
      await _shot(tester, 'c2-task-told-${brightness.name}');

      await tester.tap(find.text('周四研讨室').last);
      await settle(tester, 60);
      expect(find.text('换到 16:00'), findsWidgets);
      await _shot(tester, 'c3-task-page-${brightness.name}');
      expect(tester.takeException(), isNull);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('要准时的晚了：说清楚晚了，下面提示允许后台运行（${brightness.name}）', (tester) async {
      await met();
      await tasks.put(task());
      await taskAgent();
      alarm.now = const BackgroundAccess(unrestricted: false, alarms: true, maker: 'google');
      const text = '立德 310 周四下午已经约满了。任务 8:17 才开始，晚了 17 分钟。';
      await tasks.append(
        '1766452200000',
        TaskRunEntry(now, run: 1, headline: '已查看', steps: const [], text: text, late: 17),
      );
      await show(tester, brightness);
      models.reports.script.add(tells([text]));
      unawaited(report(taskReport(text)));
      await until(tester, () => find.textContaining('晚了 17 分钟').evaluate().isNotEmpty, 'Remi 说晚了');
      await until(tester, () => find.text('未允许后台运行，锁屏后可能延迟').evaluate().isNotEmpty, '提示');
      await settle(tester);
      await _shot(tester, 'due-late-${brightness.name}');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('办完了、Remi 还没说完时，那一行写着正在整理结果', (tester) async {
    await met();
    await show(tester, Brightness.light);
    models.chat.script.addAll([
      [calls([('g1', 'spawn_agent', {'type': 'general', 'description': '整理名单', 'prompt': '整理名单'})])],
      tells(['开始整理了。']),
    ]);
    models.task.script.addAll([
      [calls([('s1', 'message_agent', {'message': '共 3 位。', 'to': 'main'})])],
      [done],
    ]);
    models.reports.script.add(tells(['一共 3 位。']));
    models.pace = const Duration(seconds: 20);
    await ask(tester, '整理今年新入职的老师');
    await until(tester, () => find.text('正在整理结果').evaluate().isNotEmpty, '看结果');
    await tester.pump(const Duration(milliseconds: 400));
    await _shot(tester, 'g3-telling');
    await tester.pump(const Duration(seconds: 50));
    await until(tester, () => find.textContaining('一共 3 位').evaluate().isNotEmpty, '说了');
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('正在整理结果'), findsNothing);
  });

  testWidgets('单独办一件事：启动后在后台办，停下来问，回答作为结果交回，办完由 Remi 说', (tester) async {
    await met();
    await show(tester, Brightness.light);
    models.chat.script.addAll([
      [
        calls([('g1', 'spawn_agent', {'type': 'general', 'description': '整理报销通知', 'prompt': '找出这学期和报销有关的通知，列出截止时间'})]),
      ],
      tells(['开始找了，找到告诉你。']),
    ]);
    models.task.script.addAll([
      [calls([('q1', 'ask_user', {'question': '只看财务处的，还是学院的也要？', 'options': ['只看财务处', '都要']})])],
      [calls([('s1', 'message_agent', {'message': '共 2 条，最近的 12 月 30 日截止。', 'to': 'main'})])],
      [done],
    ]);
    models.reports.script.add(tells(['只看财务处的通知，还是学院的也算上？']));
    await ask(tester, '帮我找找这学期报销的通知');
    await until(tester, () => find.text('都要').evaluate().isNotEmpty, '选项');
    await _shot(tester, 'g1-general-ask');
    // 主对话说完了它还在办，办完 Remi 还要写一条：中间前台服务一直开着。
    expect(live.titles, contains('正在办理「整理报销通知」'));
    expect(live.texts, contains('正在整理结果'));
    expect(live.stops, [1]);

    final agent = (await container.read(agentsProvider).all()).single;
    expect((agent.type, agent.name, agent.parent), (generalKind, '整理报销通知', 'main'));
    final listed = (await container.read(taskListProvider.future)).single;
    expect((listed.task.name, listed.group), ('整理报销通知', TaskGroup.todo));
    final first = models.task.requests.first;
    expect(first.first.content, contains('<agent>'));
    expect(first.first.content, isNot(contains('<style>')));
    expect(first.first.content, allOf(contains('</agent>\n\n<work>'), contains('</work>\n\n<report>'), contains('</report>\n\n<wake>')));
    expect(first.first.content, contains('直接结束，不发消息'));
    // 聊天时的几条会让它查两下就停，回答里问的话也没有人看到。
    expect(first.first.content, isNot(contains('先判断用户要什么')));
    expect(first.first.content, isNot(contains('在回答中直接问')));
    expect(models.task.toolNames.first, contains('todo'));
    expect(first.last.content, contains('用户原话：帮我找找这学期报销的通知'));
    expect(models.task.toolNames.first, isNot(contains('spawn_agent')));
    expect(models.task.toolNames.first, containsAll(['task_next', 'task_done', 'task_update']));

    models.chat.script.addAll([
      [
        calls([('g2', 'message_agent', {'message': '学院的也要', 'to': agent.id})]),
      ],
      tells(['好，学院的也算上。']),
    ]);
    models.reports.script.add(tells(['一共 2 条，最近的 12 月 30 日截止。']));
    now = DateTime(2026, 12, 23, 11, 36);
    await tester.tap(find.text('都要'));
    await until(tester, () => find.textContaining('一共 2 条').evaluate().isNotEmpty, '结果');
    final answered = models.task.requests[1].last;
    expect((answered.role, answered.toolCallId), (ChatRole.tool, 'q1'));
    expect(answered.content, contains('用户原话：都要'));
    expect(live.stops, [1, 2]);
    expect(live.ongoing, isEmpty);
    expect(tester.takeException(), isNull);
    await _shot(tester, 'g2-general-done');
  });

  testWidgets('查完接着写：每一问带上办到哪，收到结果就启动下一件，不用办了就停下', (tester) async {
    await met();
    await show(tester, Brightness.light);
    final gate = models.gate = Completer<void>();
    models.chat.script.addAll([
      [
        calls([('g1', 'spawn_agent', {'type': 'general', 'description': '整理报销通知', 'prompt': '找出这学期和报销有关的通知'})]),
      ],
      tells(['开始找了，找到后写说明。']),
    ]);
    const words = '找出这学期报销的通知，再照着它写一份报销说明';
    await ask(tester, words);
    expect(models.chat.requests.first.last.content, isNot(contains('<running>')), reason: '没有在办的事不写');

    models.gate = Completer<void>();
    models.task.script.addAll([
      [
        calls([
          ('t1', 'todo', {
            'items': [
              {'text': '找出相关通知', 'status': 'in_progress'},
              {'text': '核对截止时间', 'status': 'pending'},
            ],
          }),
        ]),
      ],
      [calls([('s1', 'message_agent', {'message': '共 2 条，最近的 12 月 30 日截止。', 'to': 'main'})])],
      [done],
    ]);
    final second = models.gate!;
    gate.complete();
    await until(tester, () => models.task.requests.isNotEmpty, '列出步骤');
    final first = (await container.read(agentsProvider).all()).single;
    now = now.add(const Duration(minutes: 4));
    models.chat.script.add(tells(['还在找相关通知。']));
    await ask(tester, '做到哪了');
    expect(
      models.chat.requests.last.last.content,
      contains('<running>\n- ${first.id}「整理报销通知」，已用 4 分钟，正在做：找出相关通知（第 1 步，共 2 步）\n</running>'),
    );

    // 只启动了、没有告诉用户的，提醒一次。
    models.reports.script.addAll([
      [
        calls([('g2', 'spawn_agent', {'type': 'general', 'description': '写报销说明', 'prompt': '照 2 条通知写报销说明'})]),
      ],
      [done],
      tells(['共 2 条通知，最近的 12 月 30 日截止。我接着写说明。']),
    ]);
    models.held = '照 2 条通知写报销说明';
    models.gate = null;
    second.complete();
    await until(tester, () => find.textContaining('我接着写说明').evaluate().isNotEmpty, '说了结果');
    expect(models.reports.requests.last.last.content, contains('你启动了「写报销说明」，用户还不知道'));
    final next = (await container.read(agentsProvider).all()).last;
    expect((next.name, next.parent, next.asked), ('写报销说明', 'main', first.asked));
    expect([for (final c in (await posted()).last.children) (c.name, c.outcome)],
        [('整理报销通知', ChildOutcome.done), ('写报销说明', ChildOutcome.started)]);
    // 授权只看用户的原话，那句话是交代这件事的那一句。
    final task = (await tasks.all()).singleWhere((t) => t.name == '写报销说明');
    expect([for (final w in task.instruction) w.text], [instruction.text, words, '做到哪了']);
    await _shot(tester, 'k1-next');

    models.chat.script.addAll([
      [calls([('x1', 'stop_agent', {'agent_id': next.id})])],
      tells(['好，说明不写了。']),
    ]);
    final told = models.reports.requests.length;
    await ask(tester, '说明不用写了');
    await until(tester, () => live.ongoing.isEmpty, '停下');
    expect(models.chat.requests.last.last.content, contains('已停止「写报销说明」'));
    expect(models.reports.requests.length, told, reason: '停下的不再来说');
    await settle(tester, 120);
    await _shot(tester, 'k2-stopped');
    expect(tester.takeException(), isNull);
  });

  testWidgets('单独办的事：通知上按「停止」就停下，通知撤掉', (tester) async {
    await met();
    await show(tester, Brightness.light);
    models.gate = Completer();
    models.chat.script.addAll([
      [
        calls([('g1', 'spawn_agent', {'type': 'general', 'description': '整理报销通知', 'prompt': '找出这学期和报销有关的通知'})]),
      ],
      tells(['开始找了，找到告诉你。']),
    ]);
    await ask(tester, '帮我找找这学期报销的通知');
    await until(tester, () => find.textContaining('开始找了').evaluate().isNotEmpty, '回答');
    final note = live.ongoing.values.single;
    expect(note.title, '正在办理「整理报销通知」');
    live.pressed.add((note.key, 'stop'));
    await until(tester, () => live.ongoing.isEmpty, '撤掉');
    expect(models.reports.requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  /// 单独办的一件，从头到尾：卡片、小条、自己的页面、停止、继续、交回文件、改过的只留一张。
  for (final brightness in Brightness.values) {
    testWidgets('统计问卷：办的途中聊别的，停下再继续，交回文件，回复它接着改（${brightness.name}）', (tester) async {
      Future<void> shot(String name) => _shot(tester, 'j-$name-${brightness.name}');
      await met();
      await show(tester, brightness);
      final gate = models.gate = Completer<void>();
      models.chat.script.addAll([
        [
          calls([('g1', 'spawn_agent', {'type': 'general', 'description': '统计问卷结果', 'prompt': '统计问卷，写成报告'})]),
        ],
        tells(['好，我来统计，做完告诉你。']),
      ]);
      models.task.script.add([
        calls([for (var i = 0; i < 6; i++) ('d$i', 'day_overview', {'from': '2026-12-2${3 + i}'})]),
      ]);
      await ask(tester, '帮我统计和整理一下问卷的结果');
      await until(tester, () => find.text('进行中').evaluate().isNotEmpty, '进行中的卡片');
      await shot('1-card');
      expect(find.byType(WorkingDock), findsNothing);

      // 走到下一步，又停住。
      models.gate = Completer<void>();
      gate.complete();
      await until(tester, () => find.text('进行中').evaluate().isEmpty, '卡片写正在做的一步');

      models.chat.script.addAll([
        tells(['14:00，「网络与通信」，在明德楼 0301。上午空着。']),
        tells([
          '到 6 月中旬还有 24 周，先练仔细阅读，分值最高。\n\n**六级阅读复习安排**\n${'第 1 到 8 周，仔细阅读。每周两套真题，限时 18 分钟，做完把错题的定位句标出来。\n\n' * 6}',
        ]),
        tells(['可以，周日晚上我提醒你。\n\n第一套用 2025 年 12 月的那份。']),
      ]);
      await ask(tester, '明天第一节课几点');
      await ask(tester, '六级阅读怎么准备');
      expect(find.text('六级阅读复习安排'), findsOneWidget);
      expect(find.byType(WorkingDock), findsNothing, reason: '卡片还看得见');
      await ask(tester, '每周提醒我做题');
      await shot('2-dock');
      expect(find.byType(WorkingDock), findsOneWidget);

      await tester.tap(find.text('六级阅读复习安排'));
      await settle(tester);
      await shot('3-long');
      await tester.tap(find.byTooltip('返回').last);
      await settle(tester);

      await tester.tap(find.byType(WorkingDock));
      await settle(tester);
      expect(find.byType(SpawnedPage), findsOneWidget);
      await shot('4-page');
      // 正在办的只留最近几步，更早的点开才有。
      expect(find.textContaining('12月24日'), findsNothing);
      await tester.tap(find.text('前面 4 步'));
      await settle(tester);
      expect(find.textContaining('12月24日'), findsOneWidget);
      await tester.tap(find.text('前面 4 步'));
      await settle(tester);
      await tester.tap(find.text('停止'));
      await until(tester, () => find.text('继续').evaluate().isNotEmpty, '停下了');
      await shot('5-stopped');
      expect(container.read(assistantChatProvider.notifier).events.whereType<ModelNoteAdded>().last.note, contains('停止了「统计问卷结果」'));
      expect(await posted(), isEmpty, reason: '用户自己叫停的，不再来说一遍');

      final id = (await tasks.all()).single.id;
      for (final name in ['问卷分析报告.docx', '问卷统计表.xlsx']) {
        File('${tasks.filesDir(id)}/$name')
          ..createSync(recursive: true)
          ..writeAsBytesSync(List.filled(48000, 1));
      }
      const files = ['/files/问卷分析报告.docx', '/files/问卷统计表.xlsx'];
      const handed = ['问卷统计结果.md', ...files];
      const result = '**问卷统计结果**\n38 份有效问卷，最想要的功能是联机对战，27 人选择，占 71%。\n\n'
          '| 功能 | 人数 |\n|---|---|\n| 联机对战 | 27 |\n| 排行榜 | 6 |\n\n另有 6 份选了「没有玩过」却给了评分，没有计入。';
      models.gate = null;
      models.task.script.addAll([
          [calls([('s0', 'write', {'path': '/work/问卷统计结果.md', 'content': result})])],
          [calls([('s1', 'message_agent', {'message': '统计好了，最想要的是联机对战。', 'to': 'main', 'files': handed})])],
          [done],
        ]);
      models.reports.script.add(tells(['统计好了，44 份里有 6 份前后矛盾，没有计入。\n\n大家最想要联机对战，38 人里有 27 人选了。\n\n**问卷结果**\n- 联机对战 27 人\n- 排行榜 6 人']));
      now = now.add(const Duration(minutes: 3));
      await tester.tap(find.text('继续'));
      await until(tester, () => find.text('问卷分析报告.docx').evaluate().isNotEmpty, '结果和文件');
      expect(find.text('问卷统计结果'), findsOneWidget);
      await shot('6-page-done');
      await tester.tap(find.byTooltip('返回').last);
      await until(tester, () => find.textContaining('大家最想要联机对战').evaluate().isNotEmpty, 'Remi 说结果');
      expect(find.byType(WorkingDock), findsNothing);
      expect(find.text('问卷分析报告.docx'), findsOneWidget);
      // 结果与文件在同一张卡里，点开看全文。
      expect(find.text('问卷统计结果'), findsOneWidget);
      expect(find.text('问卷结果'), findsNothing, reason: 'Remi 又写了一遍的全文不再放一张');
      await shot('7-told');
      expect(models.reports.requests.last.last.content, allOf(contains('<result>\n# 问卷统计结果'), contains('| 排行榜 | 6 |'), contains('那是结果全文，会显示成卡片')));
      await tester.tap(find.text('问卷统计结果'));
      await settle(tester);
      expect(find.byType(ResultPage), findsOneWidget);
      expect(find.textContaining('最想要的功能是联机对战'), findsOneWidget);
      await shot('7b-result');
      await tester.tap(find.byTooltip('返回').last);
      await settle(tester);

      now = now.add(const Duration(minutes: 3));
      // 回复它：带着是哪件事，转回去接着改。
      await tester.drag(find.textContaining('大家最想要联机对战'), const Offset(120, 0));
      await settle(tester);
      expect(find.byType(QuotedBar), findsOneWidget);
      await shot('8-quoting');
      final agent = (await container.read(agentsProvider).all()).single;
      models.chat.script.addAll([
        [
          calls([('g2', 'message_agent', {'message': '第 3 题换成饼图', 'to': agent.id})]),
        ],
        tells(['好，正在改。']),
      ]);
      models.task.script.addAll([
        [calls([('s2', 'message_agent', {'message': '改好了', 'to': 'main', 'files': files})])],
        [done],
      ]);
      models.reports.script.add(tells(['第 3 题换成饼图了，报告和统计表都已更新。']));
      await ask(tester, '第 3 题换成饼图');
      expect(find.byType(QuotedBar), findsNothing);
      await until(tester, () => find.textContaining('都已更新').evaluate().isNotEmpty, '改好了');
      final asked = models.chat.requests.lastWhere((r) => r.any((m) => m.content.contains('<replying_to')));
      expect(asked.last.content + asked[asked.length - 1].content + [for (final m in asked) m.content].join(),
          contains('<replying_to agent="${agent.id}" name="统计问卷结果">'));
      // 回复的是哪件事跟着存下来，重开对话还在。
      final kept = [
        for (final chat in await store.all())
          for (final e in await store.log(chat.id))
            if (e is ChatTurnEntry && e.question == '第 3 题换成饼图') e,
      ].single;
      final again = TaskLogEntry.fromJson(jsonDecode(jsonEncode(kept.toJson())) as Map<String, dynamic>) as ChatTurnEntry;
      expect((again.quoted?.agent, again.quoted?.name), (agent.id, '统计问卷结果'));
      expect(find.text('问卷分析报告.docx'), findsOneWidget, reason: '改过的文件只留最新的一张');
      await shot('9-updated');

      await tester.longPress(find.textContaining('都已更新'));
      await settle(tester);
      expect(find.text('查看过程'), findsOneWidget);
      await shot('10-menu');
      expect(tester.takeException(), isNull);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('列了清单的：卡片写第几项，页面是整张清单，停下再继续还是这一张（${brightness.name}）', (tester) async {
      Future<void> shot(String name) => _shot(tester, 'w-$name-${brightness.name}');
      const items = ['找出这周哪几天有课', '核对每天的空闲时间', '挑出适合讨论的时段', '写成安排'];
      (String, String, Map<String, Object?>) todo(int at) => (
        't$at',
        'todo',
        {'items': [for (final (i, text) in items.indexed) {'text': text, 'status': i < at ? 'done' : i == at ? 'in_progress' : 'pending'}]},
      );
      // 用去年的日子：过程行里「今天」照真实的今天写，今年的日子到了那天就换了写法。
      (String, String, Map<String, Object?>) day(int n) => ('d$n', 'day_overview', {'from': '2025-12-$n'});
      await met();
      await show(tester, brightness);
      final first = models.gate = Completer<void>();
      models.chat.script.addAll([
        [
          calls([('g1', 'spawn_agent', {'type': 'general', 'description': '安排小组讨论', 'prompt': '挑出这周适合讨论的时段'})]),
        ],
        tells(['好，我来看，做完告诉你。']),
      ]);
      models.task.script.addAll([
        [calls([todo(0), day(23), todo(1), for (var n = 24; n < 29; n++) day(n)])],
      ]);
      await ask(tester, '帮我挑一下这周小组讨论的时间');
      await until(tester, () => find.text('进行中').evaluate().isNotEmpty, '进行中的卡片');
      models.gate = Completer<void>();
      first.complete();
      await until(tester, () => find.text('2/4').evaluate().isNotEmpty, '卡片写到第几项');
      expect(find.text(items[1]), findsOneWidget);
      await settle(tester);
      await shot('1-card');

      await tester.tap(find.text('2/4'));
      await settle(tester);
      expect(find.byType(SpawnedPage), findsOneWidget);
      for (final text in items) {
        expect(find.descendant(of: find.byType(WorkList), matching: find.text(text)), findsOneWidget);
      }
      expect(find.textContaining('12月23日'), findsNothing, reason: '做完的那一项收着');
      expect(find.textContaining('12月24日'), findsNothing, reason: '正在做的只留最近几步');
      expect(find.textContaining('12月28日'), findsOneWidget);
      expect(find.text('正在思考'), findsOneWidget);
      await shot('2-page');
      await tester.tap(find.text(items[0]));
      await settle(tester);
      expect(find.textContaining('12月23日'), findsOneWidget);
      await shot('3-open');

      await tester.tap(find.text('停止'));
      await until(tester, () => find.text('继续').evaluate().isNotEmpty, '停下了');
      await settle(tester);
      expect(find.text(items[1]), findsOneWidget, reason: '看得到停在哪一项');
      await shot('4-stopped');

      // 接着办：这次还没更新过，用的是上次那张。
      models.gate = Completer<void>();
      now = now.add(const Duration(minutes: 3));
      await tester.tap(find.text('继续'));
      await until(tester, () => find.text('停止').evaluate().isNotEmpty && find.text('正在思考').evaluate().isNotEmpty, '接着办');
      await settle(tester);
      expect(find.text(items[1]), findsOneWidget, reason: '上一次的收起来');
      await shot('5-resumed');

      const result = '**这周的讨论时间**\n周四 14:00 到 16:00 最合适，两人都没课。\n\n| 日期 | 空闲 |\n|---|---|\n| 周四 | 14:00–16:00 |\n| 周五 | 10:00–12:00 |';
      models.task.script.addAll([
        [calls([day(29), todo(2), day(30), todo(4)])],
        [calls([('s1', 'message_agent', {'message': result, 'to': 'main'})])],
        [done],
      ]);
      models.reports.script.add(tells(['周四下午最合适。']));
      final gate = models.gate!;
      models.gate = null;
      gate.complete();
      await until(tester, () => find.textContaining('两人都没课').evaluate().isNotEmpty, '结果');
      await settle(tester);
      expect(find.text(items[3]), findsNothing, reason: '办完收成一行');
      await tester.tap(find.textContaining('共 2 步'));
      await settle(tester);
      expect(find.text(items[3]), findsOneWidget);
      expect(find.textContaining('12月29日'), findsOneWidget);
      expect(find.textContaining('12月30日'), findsOneWidget);
      await shot('6-done');
      expect(tester.takeException(), isNull);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('结果只有一份：点一段接着改，上面当场变，可以撤销（${brightness.name}）', (tester) async {
      Future<void> shot(String name) => _shot(tester, 'r-$name-${brightness.name}');
      const doc = '# 信息学院 2026 年新入职教师\n\n一共 3 位，其中 1 位是兼职。沈青老师的邮箱没有公布。\n\n'
          '| 姓名 | 方向 | 邮箱 |\n|---|---|---|\n| 沈青 | 数据库 | 未公布 |\n| 陆明 | 机器学习 | luming@example.edu |\n| 周言 | 系统（兼职） | zhouyan@example.edu |\n\n'
          '## 说明\n\n名单来自学院主页，截至 12 月 23 日。';
      const id = '1766452200000';
      final path = '${tasks.workDir(id)}/result.md';
      await met();
      await tasks.put(AgentTask(
        id: id,
        name: '整理新入职教师名单',
        created: now,
        wakes: const [],
        instruction: [UserWords(text: '整理今年信息学院新入职的老师', at: now)],
        acts: TaskActs.notify,
        spawned: true,
        state: TaskState.ended,
      ));
      await container.read(agentRecordsProvider).put('a7f3', AgentRecord(
        id: 'a7f3', type: generalKind, name: '整理新入职教师名单', subject: id, parent: AgentAddress.main, at: now,
      ).toJson());
      // 以前的记录：全文直接写在消息里，没有另存。
      await tasks.append(id, TaskRunEntry(
        now, run: 1, headline: '已查看', steps: const [(text: '读了 6 个网页', denied: null)], calls: 23,
        took: const Duration(minutes: 4), text: doc,
        said: UserWords(text: '整理今年信息学院新入职的老师', at: now),
      ));
      await show(tester, brightness);
      unawaited(Navigator.of(tester.element(find.byType(Scaffold).first)).push(MaterialPageRoute<void>(
        builder: (_) => SpawnedPage(id: id, name: '整理新入职教师名单', nav: TodayNav(openCard: () {}, openTimetable: () {})),
      )));
      await until(tester, () => find.text('信息学院 2026 年新入职教师').evaluate().isNotEmpty, '结果');
      await settle(tester);
      expect(find.text('待查看'), findsOneWidget);
      expect(find.text('整理今年信息学院新入职的老师'), findsOneWidget, reason: '对话从要求开始');
      expect(find.text('撤销'), findsNothing, reason: '只有一版');
      expect(find.text('陆明'), findsNothing, reason: '全文在结果页');
      await shot('1-page');
      await tester.tap(find.text('信息学院 2026 年新入职教师'));
      await settle(tester);
      expect(find.byType(ResultPage), findsOneWidget);
      await shot('1b-result');

      await tester.tap(find.text('陆明'));
      await settle(tester);
      expect(find.byType(QuotedBar), findsOneWidget);
      expect(find.text('陆明，机器学习，luming@example.edu'), findsOneWidget);
      await tester.tap(find.byTooltip('取消回复'));
      await settle(tester);
      expect(find.byType(QuotedBar), findsNothing);
      await tester.tap(find.text('周言'));
      await settle(tester);
      await shot('2-picked');

      models.task.script.addAll([
        [calls([('e1', 'edit', {'path': 'result.md', 'edits': [
          {'oldText': '| 周言 | 系统（兼职） | zhouyan@example.edu |\n', 'newText': ''},
          {'oldText': '一共 3 位，其中 1 位是兼职。', 'newText': '一共 2 位。'},
        ]})])],
        [calls([('s1', 'message_agent', {'message': '已去掉兼职的 1 位。', 'to': 'main'})])],
        [done],
      ]);
      models.reports.script.add(tells(['已去掉兼职的老师。']));
      now = now.add(const Duration(minutes: 3));
      await tester.enterText(find.byType(EditableText).last, '去掉兼职的');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await until(tester, () => find.text('撤销').evaluate().isNotEmpty && models.reports.requests.isNotEmpty, '改好了');
      expect(find.text('周言'), findsNothing);
      expect(find.textContaining('一共 2 位').hitTestable(), findsOneWidget);
      expect(find.text('去掉兼职的').hitTestable(), findsOneWidget);
      expect(find.text('已去掉兼职的 1 位。').hitTestable(), findsOneWidget);
      expect(models.task.requests.first.map((m) => m.content).join(), contains('用户指着 /work/result.md 中的这一段说：「周言，系统（兼职），zhouyan@example.edu」'));
      expect(File(path).readAsStringSync(), isNot(contains('周言')));
      // 主对话的 Remi 拿到的是改过的全文。
      expect(models.reports.requests.last.last.content, allOf(contains('<result>'), contains('一共 2 位'), isNot(contains('周言'))));
      await shot('3-edited');

      // 点那一问一答，回到这件事的页面：说过的都在对话里。
      await tester.tap(find.text('已去掉兼职的 1 位。').hitTestable());
      await until(tester, () => find.text('已更新').evaluate().isNotEmpty, '任务页');
      await settle(tester);
      expect(find.byType(ResultPage), findsNothing);
      expect(find.text('周言，系统（兼职），zhouyan@example.edu'), findsOneWidget, reason: '说的是哪一段');
      await shot('4-task');

      await tester.tap(find.text('撤销'));
      await until(tester, () => find.text('已撤销').evaluate().isNotEmpty, '撤销了');
      expect(find.text('撤销'), findsNothing);
      expect(find.text('已更新'), findsNothing);
      await shot('5-undone');

      // 接着说：它知道撤销过，文件也已经恢复。
      models.task.script.addAll([
        [calls([('s2', 'message_agent', {'message': '是主页上写的。', 'to': 'main'})])],
        [done],
      ]);
      models.reports.script.add(tells(['是主页上写的。']));
      now = now.add(const Duration(minutes: 3));
      await tester.enterText(find.byType(EditableText).last, '兼职是哪里写的');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await until(tester, () => find.text('是主页上写的。').evaluate().isNotEmpty, '回答');
      expect(models.task.requests.last.map((m) => m.content).join(), contains('用户撤销了上一次修改，文件已恢复成修改前的内容'));
      expect(File(path).readAsStringSync(), doc);
      expect((await tasks.log(id)).whereType<TaskResultEntry>(), hasLength(1), reason: '没有改到的不记');

      // 看过、满意了；再说一句又重新打开。
      await settle(tester);
      await tester.tap(find.text('完成'));
      await until(tester, () => find.text('已完成').evaluate().isNotEmpty, '完成');
      await settle(tester);
      expect(find.text('完成'), findsNothing);
      expect((await tasks.log(id)).last, isA<TaskReviewedEntry>());
      await shot('6-finished');
      models.task.script.addAll([
        [calls([('s3', 'message_agent', {'message': '不客气。', 'to': 'main'})])],
        [done],
      ]);
      models.reports.script.add(tells(['不客气。']));
      now = now.add(const Duration(minutes: 3));
      await tester.enterText(find.byType(EditableText).last, '谢谢');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await until(tester, () => find.text('不客气。').evaluate().isNotEmpty && find.text('待查看').evaluate().isNotEmpty, '重新打开');
      await settle(tester);
      expect(tester.takeException(), isNull);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('自己定了下次：页面写什么时候、做什么，到时间接着同一段对话办（${brightness.name}）', (tester) async {
      Future<void> shot(String name) => _shot(tester, 'n-$name-${brightness.name}');
      const reason = '放号后再查周五的研讨室';
      await met();
      await show(tester, brightness);
      models.chat.script.addAll([
        [calls([('g1', 'spawn_agent', {'type': 'general', 'description': '周五的研讨室', 'prompt': '找周五下午能坐 6 人的研讨室'})])],
        tells(['我去查。']),
      ]);
      models.task.script.addAll([
        [calls([('n1', 'task_next', {'at': '2026-12-24 08:05', 'reason': reason})])],
        [calls([('s1', 'message_agent', {'message': '周五的明早 8 点放号，到时我再查一次。', 'to': 'main'})])],
        [done],
      ]);
      models.reports.script.add(tells(['周五的明早 8 点放号，到时我再查。']));
      await ask(tester, '找周五下午能坐 6 人的研讨室');
      await until(tester, () => find.textContaining('到时我再查').evaluate().isNotEmpty, '告诉用户');
      final task = (await tasks.all()).single;
      expect((task.active, task.next!.at, task.spawned), (true, DateTime(2026, 12, 24, 8, 5), true));

      unawaited(Navigator.of(tester.element(find.byType(Scaffold).first)).push(MaterialPageRoute<void>(
        builder: (_) => SpawnedPage(id: task.id, name: task.name, nav: TodayNav(openCard: () {}, openTimetable: () {})),
      )));
      await until(tester, () => find.textContaining(' $reason').evaluate().isNotEmpty, '下次时间');
      expect(find.text('完成'), findsNothing, reason: '以后还要办');
      expect(find.text('完成'), findsNothing);
      await shot('1-waiting');

      now = DateTime(2026, 12, 24, 8, 5);
      models.task.script.addAll([
        [calls([('m1', 'space_search', const {})])],
        [calls([('s2', 'message_agent', {'message': '立德 310 周五 14:00–16:00 有空，能坐 8 人。', 'to': 'main'})])],
        [done],
      ]);
      models.reports.script.add(tells(['立德 310 周五 14:00–16:00 有空，要约吗？']));
      final asked = models.task.requests.length;
      unawaited(() async {
        final look = await lookTasks(
          container,
          outlet: TaskOutlet(notify: (_) async {}, pendingNotices: () async => const [], cancelNotice: (_) async {}),
          l10n: lookupL10n(const Locale('zh')),
        );
        await look.due.single.run();
      }());
      await until(tester, () => find.textContaining('立德 310 周五').evaluate().isNotEmpty, '接着办完');
      final woken = models.task.requests[asked];
      expect([for (final m in woken) for (final c in m.toolCalls) c.name], ['task_next', 'message_agent'], reason: '以前的过程都在');
      expect(woken.last.content, contains('原因：你上次定的，$reason'));
      expect((await tasks.get(task.id))!.next, isNull, reason: '用过就清掉');
      await until(tester, () => find.text('待查看').evaluate().isNotEmpty, '状态');
      expect(find.textContaining(reason), findsNothing);
      expect(find.text('12月24日 08:05'), findsOneWidget, reason: '没有人说话的那次写时间');
      await shot('2-woken');
      expect(tester.takeException(), isNull);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('从主对话打开任务列表：图标带件数，点开同一种任务页；名字点开是设置（${brightness.name}）', (tester) async {
      Future<void> shot(String name) => _shot(tester, 'l-$name-${brightness.name}');
      await met();
      Future<void> put(
        String id,
        String name,
        String text, {
        TaskRunEnd end = TaskRunEnd.done,
        List<TaskWake> wakes = const [],
        String? reminder,
        List<String> options = const [],
        bool reviewed = false,
      }) async {
        final at = now.subtract(Duration(days: reviewed ? 2 : 0, minutes: 30));
        final words = UserWords(text: '$name，按我之前说的办', at: at);
        await tasks.put(AgentTask(
          id: id, name: name, created: at, wakes: wakes, instruction: [words], reminder: reminder, spawned: reminder == null,
          acts: TaskActs.notify, state: wakes.isEmpty ? TaskState.ended : TaskState.active,
        ));
        await tasks.append(id, TaskRunEntry(at, run: 1, headline: '已查看', steps: const [], text: text, end: end, options: options, said: words));
        if (reviewed) await tasks.append(id, TaskReviewedEntry(at));
      }

      await put('1766452200000', '周日研讨室', '周日下午已约满，改到上午 9:00–11:00 吗？', end: TaskRunEnd.asking, options: ['改到上午', '不约了']);
      await put('1766452201000', '比较两个选修方向', '数据库方向的课更集中，和现在的课表没有冲突；机器学习方向有一门与周三的实验课时间重叠。');
      await put('1766452202000', '留意奖学金', '本周没有新的奖学金通知。', wakes: const [AtWake(at: Duration(hours: 8), weekdays: [1])]);
      await put('1766452203000', '交数据结构作业', '今晚交数据结构作业', reminder: '今晚交数据结构作业', wakes: const [AtWake(at: Duration(hours: 20), weekdays: [3])]);
      for (final (i, name) in ['整理报销材料', '周四的研讨室', '找组会的教室', '图书馆续借'].indexed) {
        await put('176645221${i}000', name, '办好了。', reviewed: true);
      }
      await show(tester, brightness);
      await until(tester, () => find.text('2').evaluate().isNotEmpty, '件数');
      await settle(tester);
      expect(find.bySemanticsLabel('任务，2 项待处理'), findsWidgets);
      await shot('1-chat');

      await tester.tap(find.byIcon(Icons.checklist_rounded));
      await until(tester, () => find.text('以后办理').evaluate().isNotEmpty, '列表');
      await settle(tester);
      await shot('2-list');
      await tester.tap(find.text('留意奖学金'));
      await until(tester, () => find.textContaining('再次查询').evaluate().isNotEmpty, '任务页');
      await settle(tester);
      await shot('3-page');
      await tester.tap(find.textContaining('再次查询').last);
      await settle(tester);
      expect(find.text('时间与要求'), findsOneWidget);
      await shot('4-plan');
      await tester.tap(find.text('取消任务'));
      await settle(tester);
      await shot('5-confirm');
      await tester.tap(find.text('取消任务').last);
      await until(tester, () => find.text('已取消任务').evaluate().isNotEmpty, '取消');
      await settle(tester);
      await shot('6-cancelled');
      Navigator.of(tester.element(find.byType(SpawnedPage))).pop();
      await settle(tester);
      Navigator.of(tester.element(find.byType(TasksPage))).pop();
      await settle(tester);
      await tester.tap(find.bySemanticsLabel('Remi 设置').first);
      await until(tester, () => find.text('每日后台模型调用上限').evaluate().isNotEmpty || find.byType(AssistantSettingsPage).evaluate().isNotEmpty, '设置');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('在定期任务的页面上改结果文件：改过的全文记进任务记录，下次接着改过的办', (tester) async {
    const id = '1766452200000';
    await met();
    await taskAgent();
    await tasks.put(task());
    await tasks.append(id, TaskResultEntry(now, path: '/work/list.md', text: '# 本周讲座\n\n一共 2 场。'));
    await tasks.append(id, TaskRunEntry(now, run: 1, headline: '已查看', steps: const [], text: '这周有 2 场。'));
    now = now.add(const Duration(minutes: 3));
    await show(tester, Brightness.light);
    unawaited(SpawnedPage.open(
      tester.element(find.byType(Scaffold).first),
      id,
      nav: TodayNav(openCard: () {}, openTimetable: () {}),
    ));
    await until(tester, () => find.text('这周有 2 场。').evaluate().isNotEmpty, '任务对话');
    models.task.script.addAll([
      [calls([('e1', 'edit', {'path': '/work/list.md', 'edits': [{'oldText': '一共 2 场。', 'newText': '一共 1 场。'}]})])],
      [calls([('s1', 'message_agent', {'message': '已去掉周五的。', 'to': 'main'})])],
      [done],
    ]);
    models.reports.script.add(tells(['已去掉周五的那一场。']));
    await tester.enterText(find.byType(TextField).last, '去掉周五的');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await until(tester, () => find.textContaining('已去掉周五的').evaluate().isNotEmpty, '改好');
    // 全文在说完以后才读出来记下。
    var saved = '';
    await until(tester, () {
      unawaited(tasks.log(id).then((log) => saved = taskResults(log).docs.single.text));
      return saved.contains('一共 1 场');
    }, '记下改过的全文');
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有办成：写原因，原文能复制，以前的结果还在', (tester) async {
    const id = '1766452200000';
    const raw = "FileSystemException: Failed to decode data using encoding 'utf-8', path = '/data/result.md'";
    await met();
    await tasks.put(AgentTask(
      id: id,
      name: '整理新入职教师资料',
      created: now,
      wakes: const [],
      instruction: [UserWords(text: '整理新入职老师的资料', at: now)],
      acts: TaskActs.notify,
      spawned: true,
      state: TaskState.ended,
    ));
    await container.read(agentRecordsProvider).put('a7f3', AgentRecord(
      id: 'a7f3', type: generalKind, name: '整理新入职教师资料', subject: id, parent: AgentAddress.main, at: now,
    ).toJson());
    await tasks.append(id, TaskResultEntry(now, path: '/work/a.md', text: '# 新入职教师\n\n一共 3 位。'));
    await tasks.append(id, TaskRunEntry(
      now, run: 1, headline: '没有办成', steps: const [], text: '没有办成：App 出错了', error: raw, ok: false,
      said: UserWords(text: '整理今年信息学院新入职的老师，要有职称、所属系、研究方向和邮箱，每一位都打开个人主页核对，不确定的单独列出来' * 2, at: now),
      end: TaskRunEnd.failed,
    ));
    await show(tester, Brightness.dark);
    unawaited(Navigator.of(tester.element(find.byType(Scaffold).first)).push(MaterialPageRoute<void>(
      builder: (_) => SpawnedPage(id: id, name: '整理新入职教师资料', nav: TodayNav(openCard: () {}, openTimetable: () {})),
    )));
    await until(tester, () => find.text('一共 3 位。').evaluate().isNotEmpty, '结果');
    expect(find.text('未完成'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget, reason: '不想再办的可以按掉');
    await _shot(tester, 'r-7-failed-dark');
    expect(find.textContaining('FileSystemException'), findsNothing);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.ensureVisible(find.text('复制错误信息'));
    await settle(tester);
    await tester.tap(find.text('复制错误信息'));
    await settle(tester);
    expect(copied, raw);
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('一次交来几份文档和附件：在任务页列出全部，点开看一份，在那里改的就是那一份', (tester) async {
    const id = '1766452200000';
    await met();
    await tasks.put(AgentTask(
      id: id,
      name: '调研选修方向',
      created: now,
      wakes: const [],
      instruction: [UserWords(text: '三个方向各写一份介绍', at: now)],
      acts: TaskActs.notify,
      spawned: true,
      state: TaskState.ended,
    ));
    await container.read(agentRecordsProvider).put('a7f3', AgentRecord(
      id: 'a7f3', type: generalKind, name: '调研选修方向', subject: id, parent: AgentAddress.main, at: now,
    ).toJson());
    File('${tasks.workDir(id)}/课程表.xlsx')
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(9000, 1));
    await show(tester, Brightness.light);
    unawaited(Navigator.of(tester.element(find.byType(Scaffold).first)).push(MaterialPageRoute<void>(
      builder: (_) => SpawnedPage(id: id, name: '调研选修方向', nav: TodayNav(openCard: () {}, openTimetable: () {})),
    )));
    await settle(tester);
    models.task.script.addAll([
      [calls([
        ('w1', 'write', {'path': '数据库.md', 'content': '# 数据库方向\n\n先修数据结构，偏系统实现。'}),
        ('w2', 'write', {'path': '机器学习.md', 'content': '# 机器学习方向\n\n先修概率论，偏数学。'}),
        ('w3', 'write', {'path': '草稿.md', 'content': '# 草稿\n\n还没核对。'}),
      ])],
      [calls([('s1', 'message_agent', {'message': '两个方向都写好了。', 'to': 'main', 'files': ['/work/数据库.md', '机器学习.md', '课程表.xlsx']})])],
      [done],
      [calls([('e1', 'edit', {'path': '/work/机器学习.md', 'edits': [{'oldText': '偏数学', 'newText': '每周两次作业'}]})])],
      [calls([('s2', 'message_agent', {'message': '补上了作业量。', 'to': 'main'})])],
      [done],
    ]);
    models.reports.script.addAll([tells(['两个方向都写好了。']), tells(['机器学习补上了作业量。'])]);
    await tester.enterText(find.byType(EditableText).last, '各写一份');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await until(tester, () => models.reports.requests.isNotEmpty && find.text('课程表.xlsx').evaluate().isNotEmpty, '交来了');
    expect(find.text('调研选修方向'), findsWidgets, reason: '标题是这件事');
    expect(find.text('数据库方向'), findsOneWidget);
    expect(find.text('机器学习方向'), findsOneWidget);
    expect(find.text('先修概率论，偏数学。'), findsOneWidget);
    expect(find.text('草稿'), findsNothing, reason: '没有交的不显示');
    expect(find.textContaining('.md'), findsNothing);
    expect(find.text('撤销'), findsNothing);
    await _shot(tester, 'r-8-many-light');

    await tester.tap(find.text('机器学习方向'));
    await settle(tester);
    expect(find.byType(ResultPage), findsOneWidget);
    expect(find.textContaining('偏数学').hitTestable(), findsOneWidget);
    expect(find.text('数据库方向').hitTestable(), findsNothing);
    expect(find.text('课程表.xlsx').hitTestable(), findsNothing);
    await _shot(tester, 'r-9-other-light');
    await tester.tap(find.byTooltip('返回').last);
    await settle(tester);
    expect(find.byType(ResultPage), findsNothing);
    expect(find.byType(SpawnedPage), findsOneWidget);
    expect(find.text('数据库方向'), findsOneWidget);
    await tester.tap(find.text('机器学习方向'));
    await settle(tester);

    now = now.add(const Duration(minutes: 3));
    await tester.enterText(find.byType(EditableText).last, '作业多不多');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await until(tester, () => models.reports.requests.length > 1 && find.text('撤销').evaluate().isNotEmpty, '改好了');
    expect(models.task.requests.last.map((m) => m.content).join(), contains('用户说这句时在看 /work/机器学习.md'));
    expect(find.textContaining('每周两次作业').hitTestable(), findsOneWidget);
    await _shot(tester, 'r-9b-changed-light');
    expect(models.reports.requests.last.last.content, contains('每周两次作业'));

    await tester.tap(find.text('撤销').hitTestable());
    await until(tester, () => find.textContaining('偏数学').hitTestable().evaluate().isNotEmpty, '撤销了');
    // 主对话里也是全部列在一张卡里，点哪份开哪份，返回直接回到主对话。
    await tester.tap(find.byTooltip('返回').last);
    await settle(tester);
    await tester.tap(find.byTooltip('返回').last);
    await settle(tester);
    expect(find.byType(SpawnedPage), findsNothing);
    await _shot(tester, 'r-10-chat-light');
    await tester.tap(find.text('数据库方向'));
    await settle(tester);
    expect(find.byType(ResultPage), findsOneWidget);
    expect(find.text('机器学习方向').hitTestable(), findsNothing);
    await tester.tap(find.byTooltip('返回').last);
    await settle(tester);
    expect(find.byType(ResultPage), findsNothing);
    // 气泡上的名字进任务页。
    await tester.tap(find.text('调研选修方向').first);
    await settle(tester);
    expect(find.byType(SpawnedPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('清单逐帧看：新的一步进来时下面几项不动；办完时过程收起来，不跳', (tester) async {
    final film = Platform.environment['WORK_FILM'];
    var frame = 0;
    Future<void> step(String name) async {
      await tester.pump(const Duration(milliseconds: 16));
      if (film == null) return;
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
      await tester.runAsync(() async {
        final bytes = await (await boundary.toImage()).toByteData(format: ImageByteFormat.png);
        await File('$film/$name-${'${frame++}'.padLeft(3, '0')}.png').writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    const items = ['找出这周哪几天有课', '核对每天的空闲时间，两个人的课表都要对一遍，再看看研讨室哪几段空着', '写成安排'];
    (String, String, Map<String, Object?>) todo(int at) => (
      't$at',
      'todo',
      {'items': [for (final (i, text) in items.indexed) {'text': text, 'status': i < at ? 'done' : i == at ? 'in_progress' : 'pending'}]},
    );
    // 用去年的日子：过程行里「今天」照真实的今天写，今年的日子到了那天就换了写法。
    (String, String, Map<String, Object?>) day(int n) => ('d$n', 'day_overview', {'from': '2025-12-$n'});
    await met();
    await show(tester, Brightness.light);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final first = models.gate = Completer<void>();
    models.chat.script.addAll([
      [
        calls([('g1', 'spawn_agent', {'type': 'general', 'description': '安排小组讨论，顺便看看研讨室哪几段空着', 'prompt': '挑时段'})]),
      ],
      tells(['好，我来看。']),
    ]);
    models.task.script.add([calls([todo(1), for (var n = 22; n < 28; n++) day(n)])]);
    await ask(tester, '帮我挑一下这周小组讨论的时间');
    await until(tester, () => find.text('进行中').evaluate().isNotEmpty, '进行中的卡片');
    final second = models.gate = Completer<void>();
    first.complete();
    await until(tester, () => find.text('2/3').evaluate().isNotEmpty, '卡片');
    await settle(tester);
    await _shot(tester, 'w-7-large-card');
    await tester.tap(find.text('2/3'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    await _shot(tester, 'w-8-large-page');

    // 又做了一步：最早的那行收走，新的一行进来，下面的项不动。
    final last = find.text(items[2]);
    final at = tester.getTopLeft(last).dy;
    models.gate = Completer<void>();
    models.task.script.add([calls([day(28)])]);
    second.complete();
    for (var i = 0; i < 60; i++) {
      await step('add');
      expect(tester.getTopLeft(last).dy, moreOrLessEquals(at, epsilon: 1), reason: '第 $i 帧');
    }
    expect(find.textContaining('12月28日'), findsOneWidget);

    // 办完：结果在对话上面长出来，过程收成一行；已经画出来的一帧一帧挪，不跳。
    models.task.script.addAll([
      [calls([todo(3)])],
      [calls([('s1', 'message_agent', {'message': '**讨论时间**\n周四下午两人都没课。', 'to': 'main'})])],
      [done],
    ]);
    models.reports.script.add(tells(['周四下午最合适。']));
    final third = models.gate!;
    models.gate = null;
    third.complete();
    final said = find.text('挑时段');
    double? before;
    final steps = <double>[];
    for (var i = 0; i < 200; i++) {
      await step('end');
      if (said.evaluate().isEmpty) continue;
      final y = tester.getTopLeft(said.first).dy;
      if (before != null) steps.add(y - before);
      before = y;
    }
    expect(steps.where((d) => d.abs() > 40), isEmpty, reason: '对话跳了：$steps');
    expect(find.textContaining('共 7 步'), findsOneWidget);
    expect(find.text('讨论时间'), findsOneWidget);
    expect(find.text('待查看'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _shot(tester, 'w-9-large-done');
  });

  for (final brightness in Brightness.values) {
    testWidgets('单独办的事的页面：长结果的标题、表格、来源都排出来（${brightness.name}）', (tester) async {
      await met();
      await show(tester, brightness);
      const answer = '## 一、已核实\n\n以下两位的主页能打开，**2026 年入职**写得很清楚。\n\n'
          '| 姓名 | 职称 | 来源编号 |\n|---|---|---|\n| 李明 | 讲师 | n_1 |\n| 王芳 | 副教授 | n_2 / n_1 |\n\n'
          '## 二、只看到摘要\n\n页面打不开，请以官网为准。\n\n'
          '| 姓名 | 摘要里的信息 | 来源编号 |\n|---|---|---|\n'
          '| 赵一 | 「工作经历 2026 年至今，信息学院，讲…」；教育：2015 到 2020 年中国科学院博士 | n_124 |\n'
          '| 钱二三 | 只见教育经历。**未见 2026 年任职字样** | n_329 / n_153 |\n\n> 名单截至 12月25日。';
      final entry = TaskRunEntry(
        now,
        run: 1,
        headline: '已查看',
        steps: const [
          (text: '在信息学院搜索「师资队伍」', denied: null),
          (text: '读了 6 个网页', denied: null),
          (text: '搜索「新入职 教师」，3 次', denied: null),
        ],
        calls: 23,
        took: const Duration(minutes: 4, seconds: 12),
        text: '找到 4 位。',
        answer: answer,
        sources: {
          for (final (i, title) in ['李明 - 信息学院', '王芳 - 信息学院'].indexed)
            'n_${i + 1}': PageItem(CampusPage(url: Uri.parse('http://info.ruc.edu.cn/$i.htm'), title: title)),
        },
      );
      await tasks.put(task());
      await tasks.append('1766452200000', TaskLogEntry.fromJson(jsonDecode(jsonEncode(entry.toJson())) as Map<String, dynamic>));
      unawaited(Navigator.of(tester.element(find.byType(Scaffold).first)).push(MaterialPageRoute<void>(
        builder: (_) => SpawnedPage(id: '1766452200000', name: '整理新入职教师名单', nav: TodayNav(openCard: () {}, openTimetable: () {})),
      )));
      final row = find.descendant(of: find.byType(MadeFiles), matching: find.text('整理新入职教师名单'));
      await until(tester, () => row.evaluate().isNotEmpty, '结果');
      await settle(tester);
      await tester.tap(row);
      await until(tester, () => find.text('2 个来源').evaluate().isNotEmpty, '全文');
      await settle(tester);
      final shown = tester.widgetList<RichText>(find.byType(RichText)).map((r) => r.text.toPlainText()).join('\n');
      expect(shown, contains('一、已核实'));
      for (final raw in ['##', '|', 'n_', '**', '---']) {
        expect(shown, isNot(contains(raw)));
      }
      // 查得到来源的那张表留着来源列，查不到的那张不留空列。
      expect(tester.widgetList<Table>(find.byType(Table)).map((t) => t.children.first.children.length), [3, 2]);
      expect(find.byType(CiteMark), findsNWidgets(3 + 2));
      expect(tester.takeException(), isNull);
      await _shot(tester, 'm1-markdown-${brightness.name}');
      // 过程在任务页里收成一行，点了才展开。
      await tester.tap(find.byTooltip('返回').last);
      await settle(tester);
      expect(find.text('读了 6 个网页'), findsNothing);
      await tester.tap(find.text('共 23 步，用时 4 分钟'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('读了 6 个网页'), findsOneWidget);
      await _shot(tester, 'm2-steps-${brightness.name}');
    });
  }

  testWidgets('Remi 说得慢：一直有新内容就等它说完，一分钟没有动静才直接放原文', (tester) async {
    await met();
    await show(tester, Brightness.light);
    models.reports.script.addAll([
      [const TextDelta('先看看'), const TextDelta('再想想'), ...tells(['研讨室约好了。'])],
      tells(['不会等到这一句。']),
    ]);
    Future<String?> hear(AgentMessage m, Duration pace) async {
      models.pace = pace;
      String? said;
      unawaited(report(m).then((r) => said = r?.said));
      for (var i = 0; i < 60 && said == null; i++) {
        await tester.pump(const Duration(seconds: 5));
      }
      return said;
    }

    expect(await hear(taskReport('已约下立德 310。'), const Duration(seconds: 40)), '研讨室约好了。');
    now = now.add(const Duration(minutes: 5));
    expect(await hear(taskReport('已改到立德 410。'), const Duration(seconds: 90)), '已改到立德 410。');
    // 迟到的那几段不算数。
    await tester.pump(const Duration(minutes: 5));
    expect(await posted(), hasLength(2));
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
    models.reports.script.add(tells(['310 周四下午只剩 16:00 到 18:00，要约这段吗？']));
    unawaited(report(taskReport('310 周四只剩 16:00–18:00，要约吗？', outcome: ChildOutcome.asking)));
    await until(tester, () => find.text('办理').evaluate().isNotEmpty, '待确认的卡片');
    await _shot(tester, 'c4-confirm');
    models.task.script.addAll([
      [calls([('s1', 'message_agent', {'message': '已约下 310。', 'to': 'main'})])],
      [done],
    ]);
    models.reports.script.add(tells(['约好了。']));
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
        tells(['开始做「电费提醒」了。']),
      ]);
      models.reports.script.add(tells(['「电费提醒」要定一个数：电量低于多少时提醒你？']));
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
          calls([('a2', 'message_agent', {'message': '低于 20 kWh 时提醒', 'to': agent.id})]),
        ],
        tells(['好，按 20 kWh 做。']),
      ]);
      models.reports.script.add(tells(['电费提醒做好了，低于 20 kWh 时通知你。']));
      now = DateTime(2026, 12, 23, 11, 36);
      await tester.tap(find.text('20 kWh'));
      await until(tester, () => find.textContaining('电费提醒做好了').evaluate().isNotEmpty, '做好了');
      expect(find.text('30 kWh'), findsNothing);
      // 等回答时也开着，做完告诉了用户才停。
      expect(live.stops, [2]);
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
