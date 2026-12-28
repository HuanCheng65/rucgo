// 制作页：交付前后、源码、添加时的权限单、Remi 的应用卡、应用的「⋯」菜单与版本记录。
// MINIAPP_SHOTS=目录 时存截图。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/general/tile.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/miniapp/builder/app_build_card.dart';
import 'package:rucgo/miniapp/builder/build_job.dart';
import 'package:rucgo/miniapp/builder/build_screen.dart';
import 'package:rucgo/miniapp/builder/build_scroll.dart';
import 'package:rucgo/ui/live_updates.dart';
import 'package:rucgo/miniapp/builder/builder.dart';
import 'package:rucgo/miniapp/builder/user_app_menu.dart';
import 'package:rucgo/miniapp/permissions.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/state/assistant_config.dart';
import 'package:rucgo/state/capabilities.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];

Future<void> _fonts() async {
  Future<void> load(String family, String path) async {
    final f = File(path);
    if (!f.existsSync()) return;
    await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())))).load();
  }

  const cjk = '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc';
  await load('Roboto', cjk);
  await load('Manrope', 'assets/fonts/Manrope.ttf');
  await load('monospace', '/usr/share/fonts/truetype/jetbrains-mono/JetBrainsMono-Regular.ttf');
  final sdk = Platform.environment['FLUTTER_ROOT'];
  if (sdk != null) await load('MaterialIcons', '$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// 让引擎、编译、文件读写跑完，再推几帧。
Future<void> _settle(WidgetTester tester, [int rounds = 12]) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

BuildJob? _watched;

Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 600 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await tester.pump(const Duration(milliseconds: 16));
  }
  final j = _watched;
  expect(done(), isTrue,
      reason: j == null
          ? null
          : 'phase ${j.phase} error ${j.error} delivered ${j.delivered} preview ${j.previewBundle != null}\n'
              '${j.items.map((i) => switch (i) { BuildStep s => '${s.title} ${s.result?.ok} ${s.result?.text}', BuildSaid s => '> ${s.text}', _ => '$i' }).join('\n')}');
}

class _Script implements ChatModel {
  _Script(this.turns);

  final List<(String, List<(String, Map<String, Object?>)>)> turns;
  var _n = 0;

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
      {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) async* {
    final (text, calls) = turns[_n++];
    if (text.isNotEmpty) yield TextDelta(text);
    yield TurnEnd(
      toolCalls: [
        for (final (i, (name, args)) in calls.indexed)
          ToolCall(id: 'c${_n}_$i', name: name, arguments: jsonEncode(args)),
      ],
      finishReason: calls.isEmpty ? 'stop' : 'tool_calls',
    );
  }
}

class _NoNotify implements CallerNotifier {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('试跑时发了真通知');
}

class _NoKey extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
        provider: LlmProvider.deepseek,
        llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: '', model: 'deepseek-flash'),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('对话停在最下面时跟着长高走；往上翻了不拽回去，翻回底下接着跟', (tester) async {
    final scroll = BuildScroll();
    addTearDown(scroll.dispose);
    late StateSetter set;
    late BuildContext context;
    var height = 1000.0;
    await tester.pumpWidget(MaterialApp(
      home: StatefulBuilder(builder: (c, s) {
        context = c;
        set = s;
        return BuildScrollArea(
          scroll: scroll,
          child: ListView(controller: scroll, children: [SizedBox(height: height), const SizedBox(height: 200)]),
        );
      }),
    ));
    Future<void> grow() async {
      set(() => height += 60);
      await tester.pump();
      unawaited(scroll.catchUp(context));
    }

    expect(scroll.position.extentAfter, 0);
    await grow();
    // 长高的那一帧就贴着底，不等下一帧再滚。
    expect(scroll.position.extentAfter, 0);

    await tester.drag(find.byType(ListView), const Offset(0, 200));
    await tester.pumpAndSettle();
    final at = scroll.offset;
    await grow();
    await tester.pumpAndSettle();
    expect(scroll.offset, at);

    await tester.fling(find.byType(ListView), const Offset(0, -400), 2000);
    await tester.pumpAndSettle();
    await grow();
    expect(scroll.position.extentAfter, 0);
  });

  testWidgets('没填模型服务时，新建先请用户去设置，不给输入框', (tester) async {
    await tester.runAsync(_fonts);
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final tmp = Directory.systemTemp.createTempSync('buildnokey');
    addTearDown(() => tmp.deleteSync(recursive: true));
    UserApps.useRoot(Directory('${tmp.path}/miniapps'));
    final jobs = BuildJobs(CapabilityRegistry([]), (_, _, _) => throw StateError('不该开始制作'));
    final job = await tester.runAsync(() => jobs.create());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        buildJobsProvider.overrideWithValue(jobs),
        assistantConfigProvider.overrideWith(_NoKey.new),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        builder: (context, navigator) => RepaintBoundary(key: const ValueKey('shot'), child: navigator),
        home: BuildScreen(job: job!),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('设置模型服务后即可使用。'), findsOneWidget);
    expect(find.text('设置模型服务'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await _shot(tester, 'build-no-key');
  });

  testWidgets('出错后给「继续」；写到一半的话离开再进来还在；恢复旧版本能撤销', (tester) async {
    await tester.runAsync(_fonts);
    rootBundle.clear();
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final tmp = Directory.systemTemp.createTempSync('buildagain');
    addTearDown(() => tmp.deleteSync(recursive: true));
    addTearDown(() => UserApps.installed = const []);
    UserApps.useRoot(Directory('${tmp.path}/miniapps'));
    final registry = CapabilityRegistry(storeCapabilities(CallerStores(() async => Directory('${tmp.path}/stores'))));
    String app(String word) => """
import { Page, Row } from 'rucgo/ui';
export default function Home() {
  return <Page title="计数器"><Row title="$word" /></Page>;
}
""";
    const json = '{"id": "counter", "name": "计数器", "icon": "add", "description": "记录次数", "api": 2, "scopes": []}';
    final model = _Script([
      ('', [
        ('write', {'path': 'App.tsx', 'content': app('一')}),
        ('write', {'path': 'app.json', 'content': json}),
        ('finish', {'summary': '计数器'}),
      ]),
      ('', [
        ('write', {'path': 'App.tsx', 'content': app('二')}),
        ('finish', {'summary': '改了字'}),
      ]),
    ]);
    var broken = true;
    final jobs = BuildJobs(registry, (project, appId, thread) async {
      if (broken) throw StateError('暂时打不开');
      final b = await AppBuilder.open(thread: thread, assets: rootBundle, project: project, registry: registry, model: model, appId: appId);
      addTearDown(b.dispose);
      return b;
    });
    final job = (await tester.runAsync(() => jobs.create(hint: '计数器')))!;
    _watched = job;
    Widget wrap(Widget child) => ProviderScope(
          overrides: [
            capabilityRegistryProvider.overrideWithValue(registry),
            buildJobsProvider.overrideWithValue(jobs),
          ],
          child: MaterialApp(
            key: UniqueKey(),
            theme: rucTheme(Brightness.light),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: const Locale('zh'),
            home: child,
          ),
        );

    await tester.pumpWidget(wrap(BuildScreen(job: job, request: '做一个计数器')));
    await _until(tester, () => job.error != null);
    await _settle(tester, 4);
    expect(find.text('继续'), findsOneWidget);
    await tester.enterText(find.byType(EditableText).last, '字再大一点');
    await tester.pumpWidget(wrap(const SizedBox()));
    await tester.pumpWidget(wrap(BuildScreen(job: job)));
    await _settle(tester, 4);
    expect(tester.widget<EditableText>(find.byType(EditableText).last).controller.text, '字再大一点');
    broken = false;
    await tester.tap(find.text('继续'));
    await _until(tester, () => job.delivered == 1 && !job.running);
    expect(job.error, isNull);

    // 制作是在测试的假时钟里开的，不能在 runAsync 里等它。
    Future<void> add(int version) async {
      unawaited(job.plan().then(job.install));
      await _until(tester, () => UserApps.installed.firstOrNull?.version == version);
    }

    await add(1);
    unawaited(job.send('改字'));
    await _until(tester, () => job.delivered == 2 && !job.running);
    await add(2);
    await tester.pumpWidget(wrap(UserAppVersionsPage(app: UserApps.installed.single)));
    final first = find.textContaining('第 1 版', findRichText: true);
    await _until(tester, () => first.evaluate().isNotEmpty);
    await _settle(tester, 4);
    // 没有会丢的东西：点了就换，不问。
    await tester.tap(first.first);
    await _until(tester, () => UserApps.installed.single.version == 1 && find.text('撤销').evaluate().isNotEmpty);
    await _settle(tester, 6);
    await tester.tap(find.text('撤销'));
    await _until(tester, () => find.text('已恢复到第 2 版').evaluate().isNotEmpty);
    expect(UserApps.installed.single.version, 2);
    await _settle(tester, 6);

    // 有没存成版本的改动：换走就没了，先确认。
    unawaited(job.project.write('App.tsx', app('三')));
    await _settle(tester, 4);
    await tester.tap(first.first);
    await _until(tester, () => find.text('上次交付以后修改的内容将丢失，无法恢复。').evaluate().isNotEmpty);
    await _settle(tester, 6);
    await tester.tap(find.text('取消'));
    await _settle(tester, 6);
    expect(UserApps.installed.single.version, 2);
    Map<String, String>? draft;
    unawaited(job.project.draft().then((d) => draft = d));
    await _until(tester, () => draft != null);
    expect(draft!['App.tsx'], contains('三'));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await _settle(tester, 2);
  });

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets('制作页（${brightness.name}）', (tester) async {
      await tester.runAsync(_fonts);
      // rootBundle 记着上一个测试里读过的字符串（那个测试的假时钟里的 Future），清掉免得等不回来。
      rootBundle.clear();
      tester.view.physicalSize = const Size(390 * 2, 844 * 2);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final tmp = Directory.systemTemp.createTempSync('buildscreen');
      addTearDown(() => tmp.deleteSync(recursive: true));
      UserApps.useRoot(Directory('${tmp.path}/miniapps'));
      final registry = CapabilityRegistry([
        ...storeCapabilities(CallerStores(() async => Directory('${tmp.path}/stores'))),
        ...notifyCapabilities(_NoNotify()),
        ...tileCapabilities(TileStore(() async => tmp)),
        Capability(
          name: 'card.dorm.get',
          version: 1,
          consequence: Consequence.read,
          scope: 'card:read',
          description: '宿舍电量',
          run: (caller, args) async => {'building': '立德公寓', 'room': '228', 'kwh': 46.2},
        ),
      ]);
      final app = File('miniapps/studio/example/App.tsx').readAsStringSync();
      final json = File('miniapps/studio/example/app.json').readAsStringSync();
      final model = _Script([
        ('', [
          ('todo', {
            'items': [
              {'text': '确认提醒的电量', 'status': 'in_progress'},
              {'text': '编写首页与提醒', 'status': 'pending'},
              {'text': '检查并交付', 'status': 'pending'},
            ],
          }),
          ('read', {'path': '/docs/capabilities.md'}),
        ]),
        ('', [
          ('ask_user', {
            'question': '电量低于多少时提醒',
            'options': ['10 kWh', '20 kWh', '30 kWh'],
          }),
        ]),
        ('', [
          ('todo', {
            'items': [
              {'text': '确认提醒的电量', 'status': 'done'},
              {'text': '编写首页与提醒', 'status': 'in_progress'},
              {'text': '检查并交付', 'status': 'pending'},
            ],
          }),
          ('write', {'path': 'App.tsx', 'content': app}),
          ('write', {'path': 'app.json', 'content': json}),
          ('bash', {'command': 'rucgo check'}),
        ]),
        ('', [
          ('todo', {
            'items': [
              {'text': '确认提醒的电量', 'status': 'done'},
              {'text': '编写首页与提醒', 'status': 'done'},
              {'text': '检查并交付', 'status': 'done'},
            ],
          }),
          ('finish', {'summary': '已完成，现在可以：\n\n- **每小时**检查一次宿舍电量\n- 低于 `20 kWh` 时发通知'}),
        ]),
      ]);
      final jobs = BuildJobs(registry, (project, appId, thread) async {
        final b = await AppBuilder.open(thread: thread, assets: rootBundle, project: project, registry: registry, model: model, appId: appId);
        addTearDown(b.dispose);
        return b;
      });
      final job = await tester.runAsync(() => jobs.create(hint: '电费提醒'));
      _watched = job;
      Widget wrap(Widget child) => ProviderScope(
            overrides: [
              capabilityRegistryProvider.overrideWithValue(registry),
              buildJobsProvider.overrideWithValue(jobs),
            ],
            child: MaterialApp(
              key: UniqueKey(),
              theme: rucTheme(brightness),
              builder: (context, navigator) => RepaintBoundary(key: const ValueKey('shot'), child: navigator),
              home: child,
            ),
          );

      await tester.pumpWidget(wrap(BuildScreen(job: job!, request: '每天看一下宿舍电量，低了提醒我')));
      await _until(tester, () => job.asked != null && !job.running);
      await _settle(tester, 4);
      // 带着要求进来：先看对话，问题在对话里。
      expect(find.text('电量低于多少时提醒'), findsOneWidget);
      await _shot(tester, 'build-${brightness.name}-ask');
      // 通知栏：等回答，三个选项直接做成按钮。
      final asking = buildWorkingNote(job, 10)!;
      expect(asking.chip, '待回答');
      expect(asking.actions.map((a) => a.label), ['10 kWh', '20 kWh', '30 kWh']);

      // 切到预览也能回答：问题浮在输入条上方。
      await tester.tap(find.text('预览'));
      await _settle(tester, 8);
      expect(find.text('等待回答'), findsOneWidget);
      expect(find.text('电量低于多少时提醒'), findsOneWidget);
      await _shot(tester, 'build-${brightness.name}-ask-preview');

      await tester.tap(find.text('20 kWh'));
      await _until(tester, () => job.phase == BuildPhase.ready && job.previewBundle != null);
      await _settle(tester);
      expect(find.text('添加'), findsOneWidget);
      expect(find.text('46.2 kWh'), findsOneWidget);
      expect(find.text('最新'), findsOneWidget);
      await _shot(tester, 'build-${brightness.name}-done');
      expect(buildWorkingNote(job, 10), isNull);
      expect(buildResultNote(job, 10)!.actions.map((a) => a.label), ['预览', '添加']);

      await tester.tap(find.text('对话'));
      await _settle(tester, 8);
      expect(find.text('检查通过'), findsOneWidget);
      expect(find.text('第 1 版'), findsOneWidget);
      // 回复按格式排，不露出标记。
      expect(find.textContaining('检查一次宿舍电量', findRichText: true), findsWidgets);
      expect(find.textContaining('**', findRichText: true), findsNothing);
      expect(find.textContaining('`', findRichText: true), findsNothing);
      await _shot(tester, 'build-${brightness.name}-done-chat');

      // 版本卡：点了到预览看那一版。
      await tester.tap(find.text('第 1 版'));
      await _until(tester, () => job.previewing == 1);
      await _settle(tester, 4);
      expect(find.text('46.2 kWh'), findsOneWidget);

      await tester.tap(find.byTooltip('看源码'));
      await _settle(tester, 4);
      await _shot(tester, 'build-${brightness.name}-code');
      await tester.tap(find.byTooltip('看预览'));
      await _settle(tester, 4);

      await tester.tap(find.text('添加'));
      await _until(tester, () => find.text('使用时询问').evaluate().isNotEmpty);
      await _settle(tester, 6);
      expect(find.text('余额与电量'), findsOneWidget);
      expect(find.text('每小时运行'), findsOneWidget);
      await _shot(tester, 'build-${brightness.name}-install');
      await tester.tap(find.widgetWithText(InkWell, '添加').last);
      await _until(tester, () => UserApps.installed.isNotEmpty && find.byType(MiniAppScreen).evaluate().isNotEmpty);
      await _settle(tester);
      final installed = UserApps.installed.single;
      // 添加后制作页退下，打开应用本身。
      expect(find.byType(MiniAppScreen), findsOneWidget);
      expect(find.text('已添加到「服务 › 我的」'), findsWidgets);
      await _until(tester, () => find.bySemanticsLabel('允许「电费提醒」读取余额与电量').evaluate().isNotEmpty);
      await _settle(tester);
      await _shot(tester, 'build-${brightness.name}-added');
      expect(find.text('显示宿舍剩余电量'), findsOneWidget);
      expect(find.text('宿舍电量'), findsOneWidget);
      // 会在后台读：允许以后紧接着问后台。
      await tester.tap(find.text('使用时允许'));
      await _until(tester, () => find.bySemanticsLabel('允许「电费提醒」在后台读取余额与电量').evaluate().isNotEmpty);
      await _settle(tester);
      await _shot(tester, 'build-${brightness.name}-background');
      await tester.tap(find.text('始终允许'));
      await _until(tester, () => find.text('46.2 kWh').evaluate().isNotEmpty);
      expect(AppPermissions.grant(installed.caller, 'card')?.level, PermissionLevel.always);
      expect(installed.every, const Duration(minutes: 60));

      // Remi 里的应用卡。
      await tester.pumpWidget(wrap(Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                AppBuildView(project: job.projectName, name: '电费提醒'),
                const SizedBox(height: 12),
                AppBuildView(project: 'p0', name: '绩点计算'),
              ],
            ),
          ),
        ),
      )));
      await _settle(tester, 4);
      expect(find.text('已添加'), findsOneWidget);
      await _shot(tester, 'build-${brightness.name}-card');

      // 应用本身：顶栏的「⋯」与版本记录。
      await tester.pumpWidget(wrap(MiniAppScreen(app: installed)));
      await _settle(tester);
      expect(find.byType(UserAppMenu), findsOneWidget);
      await _shot(tester, 'build-${brightness.name}-app');
      await tester.pumpWidget(wrap(UserAppVersionsPage(app: installed)));
      await _until(tester, () => find.textContaining('第 1 版', findRichText: true).evaluate().isNotEmpty);
      await _settle(tester, 4);
      expect(find.textContaining('当前', findRichText: true), findsOneWidget);
      await _shot(tester, 'build-${brightness.name}-versions');
      await tester.pumpWidget(const SizedBox());
      await _settle(tester, 2);
    });
  }
}
