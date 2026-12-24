// LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/plugins/miniapp_plugin_test.dart
//
// 迷你应用改 App：界面线程那份只画 wrap、跟上后台那份存的数据；wrap 里的按钮交给后台那份
// 跑；after 在后台那份跑、结果交回内核。用示例应用「早八」（miniapps/examples/early）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart' show AgendaTodo;
import 'package:rucgo/agent/campus/directory.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/miniapp/engine.dart';
import 'package:rucgo/plugins/agenda_services.dart' show agendaTodoList;
import 'package:rucgo/plugins/agent_services.dart';
import 'package:rucgo/plugins/js_plugin.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/miniapp_plugin.dart';
import 'package:rucgo/plugins/points.dart' show miniAppWrapPoints;
import 'package:rucgo/state/plugins.dart' show miniAppHookCodecs;

import '../miniapp/example_apps.dart';

class _Turn extends Plugin {
  @override
  String get id => 'test.turn';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope.provide(agentPromptTurn, (_) => const [PromptSection('time', '现在是周一。')]);
}

/// 在树里找第一个 [type] 节点。
Map<String, dynamic>? _find(Object? tree, String type) {
  if (tree is! Map) return null;
  if (tree['t'] == type) return tree.cast<String, dynamic>();
  for (final c in (tree['c'] as List?) ?? const []) {
    if (_find(c, type) case final found?) return found;
  }
  return null;
}

void main() {
  final runtime = File('assets/miniapp/runtime.js').readAsStringSync();
  final bundle = File('test/fixtures/miniapps/early.js').readAsStringSync();
  final manifest =
      jsonDecode(File('test/fixtures/miniapps/early.manifest.json').readAsStringSync()) as Map<String, Object?>;

  const lesson = {'name': '机器学习', 'room': '公教一楼1201', 'teachers': '王老师', 'weekday': 1, 'fromPeriod': 1, 'toPeriod': 2};
  final afternoon = {...lesson, 'name': '数据库', 'fromPeriod': 5, 'toPeriod': 6};

  late Kernel kernel;
  late JsHost jsHost;
  late MiniAppHost background;
  late Map<String, Object?> store;
  late List<String> sent;

  setUp(allowExamples);
  setUp(() async {
    kernel = Kernel();
    jsHost = JsHost();
    store = {};
    sent = [];
    // 后台那份：存储放内存里，存了就照真的那样发 CallerStores.changes。
    background = await MiniAppHost.start(
      runtime: runtime,
      bundle: bundle,
      mount: false,
      capabilities: (name, args) async {
        final a = (args as Map?)?.cast<String, Object?>() ?? const {};
        switch (name) {
          case 'store.get@1':
            return store[a['key']];
          case 'store.set@1':
            store = {...store, a['key']! as String: a['value']};
            CallerStores.changes.add((earlyApp.caller, store));
            return null;
          case 'plugin.return@1':
            MiniAppHookCalls.answer(earlyApp.caller, a['call']! as int, a['ok'] == true, a['value']);
            return null;
        }
        return null;
      },
    );
    await background.whenIdle();
    await kernel.install(_Turn());
    await kernel.install(
      MiniAppPlugin(
        app: earlyApp,
        manifest: manifest,
        code: () async => (runtime, bundle),
        snapshot: () async => store,
        host: jsHost,
        points: miniAppWrapPoints,
        codecs: miniAppHookCodecs,
        send: (action) async {
          sent.add(action);
          background.action(action);
        },
      ),
    );
  });

  tearDown(() async {
    await kernel.uninstall(earlyApp.caller);
    background.dispose();
    jsHost.dispose();
  });

  JsWrapper wrapper(String point) => kernel.wrappers(point).single.$2 as JsWrapper;

  test('界面线程那份同步画出 wrap，早八才加标签', () {
    final row = wrapper('agenda.lesson@1');
    expect(_find(row.render(lesson), 'Badge')?['p'], containsPair('text', '早八'));
    expect(_find(row.render(afternoon), 'Original'), isNotNull);
    expect(_find(row.render(afternoon), 'Badge'), isNull);
  });

  testWidgets('wrap 里的按钮交给后台那份跑，存了以后界面这份跟着变', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final context = tester.element(find.byType(SizedBox));
    await tester.runAsync(() async {
    final row = wrapper('agenda.lesson@1');
    expect(_find(row.render(lesson), 'Badge'), isNotNull);
    final detail = wrapper('agenda.lesson.detail@1');
    final toggle = _find(detail.render(lesson), 'Toggle')!;
    final handler = (toggle['p'] as Map)['onChange'] as Map;
    var touched = 0;
    void changed() => touched++;
    kernel.addChangeListener(changed);

    detail.event(context, lesson, handler[r'$h'] as int, false);
    expect(sent.single, startsWith('wrap:agenda.lesson.detail@1\n'));
    await background.whenIdle();
    await pumpEventQueue();

    expect(store['quiet'], {
      'names': ['机器学习'],
    });
    expect(touched, greaterThan(0), reason: '包过的组件要重画');
    // 记住的旧结果作废：同样的数据，这次画回原样。
    expect(_find(row.render(lesson), 'Badge'), isNull);
    kernel.removeChangeListener(changed);
    });
  });

  test('after 在后台那份跑，读得到存的数据', () async {
    final input = PromptInput(directory: SiteDirectory(const []), now: DateTime(2026, 12, 14, 7));
    final before = await kernel.call(agentPromptTurn, input);
    expect(before.map((s) => s.id), ['time'], reason: '没有不提醒的课时原样交回');

    store = {
      'quiet': {
        'names': ['机器学习'],
      },
    };
    // 后台那份已经读过存储；重读要重开，这里直接让它重新起。
    background.dispose();
    background = await MiniAppHost.start(
      runtime: runtime,
      bundle: bundle,
      mount: false,
      capabilities: (name, args) async {
        final a = (args as Map?)?.cast<String, Object?>() ?? const {};
        if (name == 'store.get@1') return store[a['key']];
        if (name == 'plugin.return@1') {
          MiniAppHookCalls.answer(earlyApp.caller, a['call']! as int, a['ok'] == true, a['value']);
        }
        return null;
      },
    );
    final sw = Stopwatch()..start();
    final after = await kernel.call(agentPromptTurn, input);
    expect(after.map((s) => s.id), ['time', 'early']);
    expect(after.last.text, contains('机器学习'));
    // ignore: avoid_print
    print('after 一次（后台那份已起）：${sw.elapsedMilliseconds} ms');
  });

  test('应用顶层用到 URL、TextDecoder、DOMParser 时，界面线程那份照样载得进来', () async {
    const top = '''
const base = new URL('/x', 'https://a.ruc.edu.cn').href;
const word = new TextDecoder('gbk').decode(new Uint8Array([0xd4, 0xe7]));
const page = new DOMParser().parseFromString('<b id="n">8</b>', 'text/html').querySelector('#n').textContent;
globalThis.__top = [base, word, page].join(' ');
''';
    await kernel.uninstall(earlyApp.caller);
    final plugin = MiniAppPlugin(
      app: earlyApp,
      manifest: manifest,
      code: () async => (runtime, '$top$bundle'),
      snapshot: () async => store,
      host: jsHost,
      points: miniAppWrapPoints,
      codecs: miniAppHookCodecs,
      send: (_) async {},
    );
    await kernel.install(plugin);
    expect(plugin.surface!.slow, isFalse);
    expect(plugin.surface!.run("if (__top !== 'https://a.ruc.edu.cn/x 早 8') throw new Error(__top)"), isTrue);
    expect(_find(wrapper('agenda.lesson@1').render(lesson), 'Badge'), isNotNull);
    // ignore: avoid_print
    print('界面线程那份载入：${plugin.surface!.startupMicros! ~/ 1000} ms');
  });

  test('界面线程那份一时超时作废：过一会儿重新起，这期间存的数据也跟上', () async {
    await kernel.uninstall(earlyApp.caller);
    final plugin = MiniAppPlugin(
      app: earlyApp,
      manifest: manifest,
      code: () async => (runtime, bundle),
      snapshot: () async => store,
      host: jsHost,
      points: miniAppWrapPoints,
      codecs: miniAppHookCodecs,
      send: (_) async {},
    );
    await kernel.install(plugin);
    final surface = plugin.surface!;
    expect(surface.run('while (true) {}'), isFalse);
    expect(surface.slow, isTrue);
    expect(wrapper('agenda.lesson@1').render(lesson), isNull, reason: '画原样');
    CallerStores.changes.add((
      earlyApp.caller,
      {
        'quiet': {
          'names': ['数据库'],
        },
      },
    ));
    final generation = kernel.generation;
    for (var i = 0; i < 100 && surface.slow; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(surface.slow, isFalse);
    expect(kernel.generation, greaterThan(generation), reason: '包过的组件要重画');
    expect(_find(wrapper('agenda.lesson@1').render(lesson), 'Badge'), isNotNull);
    expect(_find(wrapper('agenda.lesson@1').render({...lesson, 'name': '数据库'}), 'Badge'), isNull);
    await kernel.uninstall(earlyApp.caller);
  });

  test('别的应用交回的结果不算数', () async {
    var id = 0;
    final c = MiniAppHookCalls.call('app:early', (i) => id = i, timeout: const Duration(milliseconds: 200));
    MiniAppHookCalls.answer('app:other', id, true, 'x');
    await expectLater(c, throwsA(isA<TimeoutException>()));
  });

  group('正在算时应用的数据变了', () {
    late int runs;
    late Kernel own;

    /// 每跑一遍叫一次 [during]，再交回第几遍。
    Future<void> install(void Function(int run) during) async {
      runs = 0;
      own = Kernel();
      await own.install(MiniAppPlugin(
        app: earlyApp,
        manifest: const {
          'hooks': [
            {'kind': 'provide', 'name': 'agenda.todos@1'},
          ],
        },
        code: () async => (runtime, bundle),
        snapshot: () async => const {},
        host: jsHost,
        points: miniAppWrapPoints,
        codecs: miniAppHookCodecs,
        send: (action) async {
          final call = (jsonDecode(action.substring(action.indexOf('\n') + 1)) as Map)['call'] as int;
          final run = ++runs;
          await pumpEventQueue();
          during(run);
          await pumpEventQueue();
          MiniAppHookCalls.answer(earlyApp.caller, call, true, [
            {'id': '1', 'title': '第 $run 遍'},
          ]);
        },
      ));
      addTearDown(() => own.uninstall(earlyApp.caller));
      // 和页面一样：一变就重读。
      own.addChangeListener(() => scheduleMicrotask(() => own.get(agendaTodoList, const <AgendaTodo>[])));
      own.get(agendaTodoList, const <AgendaTodo>[]);
      for (var i = 0; i < 20; i++) {
        await pumpEventQueue();
      }
    }

    void save(Object? value) => CallerStores.changes.add((earlyApp.caller, {'x': value}));
    String title() => own.get(agendaTodoList, const <AgendaTodo>[]).single.title;

    test('用户这时改的：算完补算一遍', () async {
      await install((run) => run == 1 ? save('用户改的') : null);
      expect((runs, title()), (2, '第 2 遍'));
    });

    test('处理函数自己存的：补一遍就停', () async {
      await install((_) => save('缓存'));
      expect((runs, title()), (2, '第 2 遍'));
      save('用户改的');
      for (var i = 0; i < 20; i++) {
        await pumpEventQueue();
      }
      expect(runs, lessThanOrEqualTo(4));
    });

    test('处理函数每次存的都不一样：补几遍就停', () async {
      await install(save);
      expect(runs, 4);
    });
  });
}
