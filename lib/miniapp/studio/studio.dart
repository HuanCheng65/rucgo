/// 写应用的制作环境：共用外壳（[Workspace]，profile studio）外加 rucgo check / run / test。
///
/// shell.js 管文件、命令和手机上的编译；要另起运行时的事（试画、跑代码）交回这边做：每次起
/// 一个迷你应用引擎（[MiniAppHost]），能力走 [StudioSandbox]。
library;

import 'dart:async';
import 'dart:convert';

import '../../capabilities/general/schema.dart' show schemaSample;
import '../../plugins/hook_trial.dart' show hookSpots;
import '../../plugins/points.dart';
import '../../plugins/replaceable.dart';
import '../../plugins/ui.dart' show ItemPlace, ItemPoint, SlotPoint, WrapPoint, miniNodeFromJson, originalChanges, originalLooks;
import '../../workspace/workspace.dart';
import '../apps.dart' show remiCardsOf, skillsOf;
import '../browser/web_devtool.dart';
import '../builder/app_look.dart' show changeNames;
import '../engine.dart';
import '../tree.dart' show MiniNode;
import 'devtool.dart';
import '../../plugins/action_services.dart' show miniAppActionNames;
import '../../plugins/agent_services.dart' show miniAppHookServices, miniAppListServices;
import 'outline.dart';
import 'sandbox.dart';
import 'types.dart';

class MiniStudio {
  MiniStudio._(this._runtime, this._sandbox, this._types, this._sdk, this._uiProps);

  final String _runtime;
  final StudioSandbox _sandbox;
  final TypeChecker? _types;
  final Map<String, String> _sdk;
  final String? _uiProps;
  late final Workspace workspace;

  /// 预览的调试命令（rucgo open、ui、tap …）。制作页那边接上；没接时这些命令说用不了。
  /// 接上后 rucgo check 通过也会用新代码重开预览。
  MiniDevtool? devtool;

  /// 用户同意整页换掉的（`page.…`）：核对过的、装着的那一版已经换掉的。
  final replaced = <String>{};

  /// 浏览器命令（rucgo web …）。制作页那边接上；没接时说用不了。接上后试跑的 fetch 用
  /// 浏览器里录下的回应回答。
  WebDevtool? get web => _browser;
  WebDevtool? _browser;

  set web(WebDevtool? w) {
    _browser = w;
    _sandbox.replay = w?.replay;
  }

  /// [shell] 是 assets/miniapp/shell.js，[runtime] 是 assets/miniapp/runtime.js。
  /// [app] 挂在 /app（手机上是草稿文件夹，测试里可以是内存）；[sdk] 挂在 /sdk、[docs] 挂在 /docs，
  /// 都只读；[mounts] 是另外的挂载（`/apps/<id>` 等）。[apps] 是已安装应用的对外接口（清单里的
  /// exports），给 `import … from 'app:<id>'` 用。给了 [types] 时 rucgo check 带上类型检查，
  /// 关环境时一起关。[uiProps] 是 assets/miniapp/ui-props.json，给了时试画查组件参数。
  static Future<MiniStudio> start({
    required String shell,
    required String runtime,
    required StudioSandbox sandbox,
    required Mount app,
    required Map<String, String> sdk,
    Map<String, String> docs = const {},
    List<Mount> mounts = const [],
    Map<String, Object?> apps = const {},
    TypeChecker? types,
    String? uiProps,
  }) async {
    assert(app.at == '/app');
    final s = MiniStudio._(runtime, sandbox, types, sdk, uiProps);
    s.workspace = await Workspace.start(
      shell: shell,
      profile: 'studio',
      mounts: [
        app,
        MemoryMount('/sdk', sdk, readOnly: true),
        MemoryMount('/docs', docs, readOnly: true),
        ...mounts,
      ],
      apps: apps,
      onHost: s._host,
      debugName: 'miniapp-studio',
    );
    return s;
  }

  /// 环境坏了（超时、崩溃）的原因；坏了之后的命令都直接报错。
  String? get broken => workspace.broken;

  /// 跑一条 bash 命令。
  Future<ShellResult> exec(String command) => workspace.exec(command);

  /// 编译项目，返回 `{ok, code}` 或 `{ok: false, problems}`。安装应用时用 code。给了 [files]
  /// 时编这一份（相对 /app），不读草稿文件夹。
  Future<Map<String, Object?>> compile({String entry = 'App.tsx', Map<String, String>? files}) =>
      workspace.compile(entry: entry, files: files);

  Future<Map<String, Object?>> _host(Map<String, Object?> call) async => switch (call['op']) {
        'check' => await _check(
            call['code']! as String, (call['files'] as Map<String, Object?>? ?? const {}).cast<String, String>()),
        'run' => await _run(call['code']! as String),
        'open' => await _dev(() => devtool!.reopen(call['code']! as String, settings: call['settings'] == true)),
        'dev' => await _dev(
            () => devtool!.run(call['name']! as String, (call['args'] as List<Object?>? ?? const []).cast<String>())),
        'web' => await _web(call['name']! as String, (call['args'] as List<Object?>? ?? const []).cast<String>()),
        final op => {'ok': false, 'text': '宿主不认识 $op'},
      };

  Future<Map<String, Object?>> _dev(Future<DevReply> Function() run) async {
    if (devtool == null) return {'ok': false, 'text': '这里没有预览，调试命令用不了；看首页用 rucgo check'};
    final r = await run();
    // 预览跑的不是最新草稿时，报错里的行号对不上草稿，不换算。
    return {'ok': r.ok, 'text': r.text, 'draft': devtool!.preview.draft};
  }

  Future<Map<String, Object?>> _web(String name, List<String> args) async {
    final web = this.web;
    if (web == null) return {'ok': false, 'text': '这里没有浏览器，rucgo web 用不了'};
    final r = await web.run(name, args);
    return {'ok': r.ok, 'text': r.text};
  }

  /// 类型检查与试画首页同时跑：起一份引擎挂载、等能力调用都回来，交回类型错误、声明、
  /// 问题、日志与界面大纲。
  Future<Map<String, Object?>> _check(String code, Map<String, String> files) async {
    _sandbox.blocked.clear();
    // 试画首页时的 GET 真的发，能访问哪些主机照这一版 app.json 里声明的。
    final scopes = appScopes(files['app.json']);
    _sandbox.declared = () => scopes;
    final typing = _types?.check(files, _sdk).then<Object>((x) => x, onError: (Object e) => '$e');
    final logs = <(String, String)>[];
    final host = await MiniAppHost.start(
      runtime: _runtime,
      // 参数表先挂好，runtime 的 h() 见到它才查组件参数。不换行，报错的行号不变。
      bundle: _uiProps == null ? code : 'globalThis.__uiProps = $_uiProps;$code',
      capabilities: _sandbox.call,
      onLog: (level, text) => logs.add((level, text)),
    );
    try {
      await host.whenIdle(timeout: const Duration(seconds: 15));
      final problems = <String>[
        for (final (level, text) in logs)
          if (level == 'error') '运行出错：${cleanMiniStack(text)}' else if (level == 'props') '参数 $text',
      ];
      if (host.error case final String e when !logs.any((l) => l.$1 == 'error' && l.$2.startsWith(e))) {
        problems.add('运行出错：${cleanMiniStack(e)}');
      }
      final root = host.root;
      if (root != null) problems.addAll(miniTreeProblems(root));
      final info = await host.inspect().timeout(const Duration(seconds: 3), onTimeout: () => const {});
      final wrapped = await _tryWraps(host, info, problems);
      final settings = await _trySettings(host, info, problems);
      final hooked = await _tryHooks(host, info, problems);
      switch (await typing) {
        case final List<TypeProblem> types:
          problems.insertAll(0, [for (final t in types.take(30)) '类型错误 $t']);
          if (types.length > 30) problems.insert(30, '……还有 ${types.length - 30} 个类型错误');
        case final String error:
          problems.insert(0, error);
      }
      final b = StringBuffer(problems.isEmpty ? '检查通过。\n' : '有 ${problems.length} 个问题：\n');
      for (final p in problems) {
        b.writeln('- $p');
      }
      _declared(b, info);
      final printed = logs.where((l) => l.$1 != 'error' && l.$1 != 'props').toList();
      if (printed.isNotEmpty) {
        b.writeln('\nconsole：');
        for (final (level, text) in printed) {
          b.writeln(level == 'log' ? text : '[$level] $text');
        }
      }
      _blocked(b);
      b.writeln(root == null ? '\n没有画出界面。' : '\n首页界面大纲：\n${miniOutline(root)}');
      if (wrapped.isNotEmpty) b.writeln('\n$wrapped'.trimRight());
      if (settings.isNotEmpty) b.writeln('\n$settings'.trimRight());
      if (hooked.isNotEmpty) b.writeln('\n$hooked'.trimRight());
      if (problems.isEmpty && devtool != null) {
        await devtool!.open(code);
        b.writeln('\n预览已换成这一版，从首页开始；rucgo ui 看能点的编号。');
      }
      return {'ok': problems.isEmpty, 'text': b.toString().trimRight()};
    } finally {
      host.dispose();
    }
  }

  /// 设置页（`settings()`）画一遍。首页就是设置页的，大纲里已经有了。
  Future<String> _trySettings(MiniAppHost host, Map<String, Object?> info, List<String> problems) async {
    final d = info['declared'] as Map<String, Object?>? ?? const {};
    if (d['settings'] != true || d['home'] == false || host.error != null) return '';
    host.show(settingsSurface);
    await host.whenIdle(timeout: const Duration(seconds: 15));
    if (host.error case final String e) {
      problems.add('设置页画时出错：${cleanMiniStack(e)}');
      return '';
    }
    final root = host.rootOf(settingsSurface);
    if (root == null) {
      problems.add('设置页没有画出界面');
      return '';
    }
    problems.addAll([for (final p in miniTreeProblems(root)) '设置页：$p']);
    host.hide(settingsSurface);
    return '设置页：\n${miniOutline(root)}';
  }

  /// after / before / provide 各跑一次，出错算问题。交回各处的结果。
  Future<String> _tryHooks(MiniAppHost host, Map<String, Object?> info, List<String> problems) async {
    final spots = hookSpots(info['declared'] as Map<String, Object?>? ?? const {});
    if (spots.isEmpty || problems.isNotEmpty) return '';
    final trial = _sandbox.trial(host)..real = devtool?.hookInput;
    final b = StringBuffer();
    await _sandbox.keepingStore(() async {
      for (final h in spots) {
        final r = await trial.run(h);
        final name = '${h.kind} ${h.name}';
        if (r.error case final e?) {
          problems.add('$name 试跑出错：${cleanMiniStack(e)}');
        } else {
          b.writeln('$name 试跑：\n${r.text}');
        }
      }
      await host.whenIdle(timeout: const Duration(seconds: 3));
    });
    if (b.isNotEmpty) {
      b.writeln('（这里应用还没有存过数据。要看有数据时的结果：先在预览里添加，再 rucgo hook <服务名>。）');
    }
    return b.toString();
  }

  /// 改 App 的部分：包装点、服务名对不对；每个 wrap 拿样例数据画一遍，出错、画的时候改了数据都
  /// 算问题。交回画出来的样子（每个包装点第一份样例）。
  Future<String> _tryWraps(MiniAppHost host, Map<String, Object?> info, List<String> problems) async {
    final d = info['declared'] as Map<String, Object?>? ?? const {};
    for (final h in (d['hooks'] as List<Object?>? ?? const []).whereType<Map<String, Object?>>()) {
      final list = miniAppListServices.contains(h['name']);
      if (h['kind'] == 'provide' && !list) {
        problems.add('${h['name']} 不能用 provide，能用的有：${miniAppListServices.join('、')}');
      } else if (h['kind'] == 'before' && list) {
        problems.add('${h['name']} 只能用 provide 和 after');
      }
      if (!miniAppHookServices.contains(h['name']) && !miniAppActionNames.contains(h['name'])) {
        problems.add('没有服务 ${h['name']}，after / before / provide 能用的有：${[...miniAppHookServices, ...miniAppActionNames].join('、')}');
      }
    }
    for (final id in {...?(d['replaces'] as List<Object?>?)?.whereType<String>()}) {
      if (!replaceablePlugins.containsKey(id)) problems.add('没有能代替的 $id，有：${replaceablePlugins.keys.join('、')}');
    }
    for (final s in skillsOf({'skills': d['skills']})) {
      if (!RegExp(r'^[a-z][a-z0-9-]{0,39}$').hasMatch(s.name)) problems.add('skill 不能叫 ${s.name}：用小写字母、数字、连字符，最长 40 个字');
      if (s.description.trim().isEmpty || s.body.trim().isEmpty) problems.add('skill ${s.name} 要写 description 和 body');
      if (s.description.length > 200) problems.add('skill ${s.name} 的 description 太长：每次提问都会带上，写在 200 字以内');
      if (s.body.length > 12000) problems.add('skill ${s.name} 的 body 太长，最多 12000 字');
    }
    final cards = remiCardsOf(info);
    final points = [...?(d['wraps'] as List<Object?>?)?.whereType<String>()];
    if (points.isEmpty && cards.isEmpty) return '';
    for (final p in points) {
      if (!miniAppWrapPoints.contains(p)) problems.add('没有 $p 这一处，能用的有：${miniAppWrapPoints.join('、')}');
    }
    final tried = await host.tryWraps({...wrapSamples, ..._cardSamples(info, cards)}).timeout(const Duration(seconds: 3), onTimeout: () => const {});
    final b = StringBuffer();
    final open = {for (final p in openWrapPoints) p.name: p};
    for (final MapEntry(key: point, :value) in tried.entries) {
      final spot = open[point];
      final card = [for (final c in cards.entries) if (c.value == point) c.key].firstOrNull;
      final call = card == null ? 'wrap $point' : '$card 的 card';
      var replaced = false;
      for (final (i, r) in (value as List<Object?>).whereType<Map<String, Object?>>().indexed) {
        final props = jsonEncode(r['props']);
        if (r['error'] case final String e) {
          problems.add('$call 用样例数据 $props 画时出错：${cleanMiniStack(e)}');
          continue;
        }
        if (r['wrote'] == true) {
          problems.add('$call 画的时候改了数据：这里只读数据、算界面，改数据写在按钮的处理函数里');
        }
        final tree = r['tree'];
        if (tree is! Map) continue;
        final node = miniNodeFromJson(tree);
        for (final p in miniTreeProblems(node)) {
          // Original 是被包住的原组件，只在 wrap 里有。
          if (p.contains(_originalPart)) continue;
          final line = '$call：$p';
          if (!problems.contains(line)) problems.add(line);
        }
        for (final p in _spotProblems(spot, node, r['props'])) {
          final line = '$call：$p';
          if (!problems.contains(line)) problems.add(line);
        }
        if (card == null && spot is! SlotPoint && !_hasOriginal(node)) replaced = true;
        if (i == 0) b.writeln('$call（样例 $props）：\n${miniOutline(node)}');
      }
      if (replaced) {
        b.writeln('提醒：$call 交回的界面里没有 Original，原来的内容会整个换掉，只剩这里画的。只想加东西或改几个字的，要写成 <Original>…</Original>。');
      }
    }
    // 整页是活的界面：真的画出来，等它取完数。
    for (final p in {...points}.where((p) => isPagePoint(p) && miniAppWrapPoints.contains(p))) {
      if (host.error != null) break;
      host.show(p, wrapSamples[p]!.first);
      await host.whenIdle(timeout: const Duration(seconds: 15));
      if (host.error case final String e) {
        problems.add('wrap $p 画时出错：${cleanMiniStack(e)}');
        break;
      }
      final root = host.rootOf(p);
      if (root == null) {
        problems.add('wrap $p 没有画出界面');
        continue;
      }
      for (final x in miniTreeProblems(root)) {
        if (!x.contains(_originalPart)) problems.add('wrap $p：$x');
      }
      b.writeln('wrap $p：\n${miniOutline(root)}');
      host.hide(p);
      if (_hasOriginal(root)) continue;
      if (await _refusedPage(p) case final no?) problems.add(no);
    }
    return b.toString();
  }

  /// 每张卡片照接口声明的形状造一份样例。
  static Map<String, List<Object?>> _cardSamples(Map<String, Object?> info, Map<String, String> cards) => {
    for (final MapEntry(:key, :value) in cards.entries)
      value: [
        if ((info['exports'] as Map<String, Object?>?)?[key] case final Map<String, Object?> e)
          schemaSample(e['kind'] == 'view' ? e['type'] : e['output']),
      ],
  };

  /// 改 App 的一处写得对不对：加的东西放在 Original 里有的位置、只放得下小东西；Original 上只能改开放的字段；详情
  /// 只能往里加。
  static Iterable<String> _spotProblems(WrapPoint<Object?>? spot, MiniNode root, Object? props) sync* {
    final detail = spot is SlotPoint && spot.detail;
    final item = spot is ItemPoint<Object?> ? spot : null;
    if (detail && root.type != 'Original') {
      yield _hasOriginal(root)
          ? '详情里要加的都写在 <Original>…</Original> 里面，不要放在外面'
          : '没有写 Original。详情只能往里加，原来的内容换不掉：把要加的写在 <Original>…</Original> 里面';
    }
    final places = item?.places ?? const <ItemPlace>[];
    final named = places.map((p) => 'Original.${p.label}').join('、');
    final edits = {...?item?.edits, ...originalLooks};
    final nodes = <(MiniNode, MiniNode?)>[(root, null)];
    while (nodes.isNotEmpty) {
      final (n, parent) = nodes.removeLast();
      nodes.addAll([for (final c in n.children) (c, n)]);
      if (ItemPlace.of(n.type) case final place?) {
        if (parent?.type != 'Original') {
          yield '${n.type} 要直接写在 <Original> 里面';
        } else if (item == null) {
          yield detail ? '详情里没有 ${n.type}，要加的直接写在 <Original> 里面' : '这里没有 ${n.type}，要加的放在 Original 外面';
        } else if (!places.contains(place)) {
          yield '这里没有 ${n.type}，有的是：$named';
        } else {
          for (final x in _parts(n).where((x) => !_smallParts.contains(x.type))) {
            yield '${n.type} 只放得下 Text、Badge、Icon 和装它们的 Stack，不能放 ${x.type}；要操作的加进详情（名字以 .detail@1 结尾）';
          }
        }
      } else if (parent?.type == 'Original' && !detail && n.type != 'Empty') {
        yield item == null ? 'Original 里面放不了东西，要加的放在 Original 外面' : '${n.type} 没有写放在哪：Original 里面的要放进 $named';
      }
      if (n.type != 'Original' || spot is SlotPoint) continue;
      for (final k in originalChanges(props, n.props).keys) {
        if (!edits.contains(k)) yield 'Original 上不能改 $k，能改的有：${edits.join('、')}';
      }
    }
  }

  /// [n] 里面的每一个节点，不算它自己。
  static Iterable<MiniNode> _parts(MiniNode n) sync* {
    for (final c in n.children) {
      yield c;
      yield* _parts(c);
    }
  }

  static final _originalPart = RegExp(r'组件 Original(\.\w+)?，');

  static const _smallParts = {'Pieces', 'Group', 'Empty', 'Text', 'Badge', 'Icon', 'Stack', 'Box', 'Spacer', 'Motion', 'Progress', 'Ring'};

  static bool _hasOriginal(MiniNode n) => n.type == 'Original' || n.children.any(_hasOriginal);

  /// 应用把 App 的一整页换成自己写的，原来的页面和上面的功能就都没有了：用户没有这个意思时不通过。
  /// 核对过的记着，这次制作里不再问。
  Future<String?> _refusedPage(String point) async {
    final gate = devtool?.gate;
    if (gate == null || replaced.contains(point)) return null;
    final name = changeNames[point] ?? point;
    final action = WebAction(
      intent: '在正在制作的应用里，把 RUCGo 的整个「$name」页换成应用自己写的页面。换掉以后，原来的「$name」页和上面的功能都看不到了',
      verb: '替换',
      title: '用这个应用替换整个「$name」页',
      details: ['添加后，原来的「$name」页不再显示'],
      web: false,
      instead: '只想加一点内容的，用 wrap 改页面里的一个组件（/sdk/points.ts 的 WrapPoints），写在它的 Original 里面：列表里的每一条，或详情（.detail@1）里加几行、几个按钮；'
          '没有合适的地方时，把功能放进应用自己的页面，finish 时向用户说明。用户确实可能想换掉整页的，先用 ask_user 问。',
    );
    final no = await gate.allow(action);
    if (no != null) return 'wrap $point 换掉了整个「$name」页。$no';
    gate.done(action);
    replaced.add(point);
    return null;
  }

  /// 跑一个文件（脚本或测试）：不画界面，收 console。
  Future<Map<String, Object?>> _run(String code) async {
    _sandbox.blocked.clear();
    // 跑脚本不联网：不知道请求有没有副作用。
    _sandbox.offline = true;
    final logs = <(String, String)>[];
    final host = await MiniAppHost.start(
      runtime: _runtime,
      bundle: code,
      capabilities: _sandbox.call,
      onLog: (level, text) => logs.add((level, text)),
      mount: false,
    );
    try {
      await host.whenIdle(timeout: const Duration(seconds: 30));
      final b = StringBuffer();
      for (final (level, text) in logs) {
        b.writeln(level == 'log' ? text : '[$level] ${cleanMiniStack(text)}');
      }
      final error = host.error;
      if (error != null && !logs.any((l) => l.$2.startsWith(error))) b.writeln('运行出错：${cleanMiniStack(error)}');
      _blocked(b);
      final ok = error == null && !logs.any((l) => l.$1 == 'error');
      return {'ok': ok, 'text': b.isEmpty ? '（没有输出）' : b.toString().trimRight()};
    } finally {
      _sandbox.offline = false;
      host.dispose();
    }
  }

  void _blocked(StringBuffer b) {
    if (_sandbox.blocked.isEmpty) return;
    b.writeln('\n试跑时拦下的操作（装好后才会真的执行）：');
    for (final x in _sandbox.blocked) {
      b.writeln('- $x');
    }
  }

  static void _declared(StringBuffer b, Map<String, Object?> info) {
    final d = info['declared'] as Map<String, Object?>? ?? const {};
    final lines = <String>[];
    if (d['channels'] case final Map<String, Object?> ch when ch.isNotEmpty) {
      lines.add('通知渠道：${ch.entries.map((e) => '${e.key}（${(e.value as Map?)?['name'] ?? ''}）').join('、')}');
    }
    if (d['sms'] case final List<Object?> sms when sms.isNotEmpty) {
      lines.add('短信：含 ${sms.expand((x) => x is List ? x : [x]).toSet().map((x) => '「$x」').join('、')}');
    }
    if (d['tile'] == true) lines.add('有磁贴');
    if (d['settings'] == true) lines.add(d['home'] == false ? '首页就是设置页' : '有设置页');
    if (d['every'] case final num every) lines.add('每 $every 分钟跑一次');
    if (d['wraps'] case final List<Object?> w when w.isNotEmpty) lines.add('包住 App 的组件：${w.toSet().join('、')}');
    if (d['hooks'] case final List<Object?> h when h.isNotEmpty) {
      lines.add('改 App 的服务：${h.whereType<Map<String, Object?>>().map((x) => '${x['kind']} ${x['name']}').join('、')}');
    }
    if (d['replaces'] case final List<Object?> r when r.isNotEmpty) lines.add('代替 App 自带的：${r.toSet().join('、')}');
    if (skillsOf({'skills': d['skills']}) case final s when s.isNotEmpty) lines.add('给 Remi 的 skill：${s.map((x) => x.name).join('、')}');
    final ex = info['exports'] as Map<String, Object?>? ?? const {};
    if (ex.isNotEmpty) lines.add('对外接口：${ex.entries.map((e) => '${e.key}（${(e.value as Map?)?['kind']}）').join('、')}');
    if (lines.isEmpty) return;
    b.writeln('\n声明：');
    for (final l in lines) {
      b.writeln('- $l');
    }
  }

  /// 关掉制作环境（连同传进来的类型检查）。
  void dispose() {
    workspace.dispose();
    _types?.dispose();
  }
}
