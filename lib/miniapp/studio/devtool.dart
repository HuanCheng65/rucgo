/// 建应用时预览里跑着的那个应用（[MiniPreview]），和写应用的模型操作它的命令（[MiniDevtool]：
/// rucgo open / ui / tap / set / back / logs / store / call / hook / page / shot）。
///
/// 预览只有一份：用户在制作页的预览里看到的，就是模型点的那一个。应用跟着这次制作，不跟着
/// 页面：离开制作页后模型接着做也能点；没人看、模型也没在做时关掉，下次用到再从首页开。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderContainer;

import '../../plugins/hook_trial.dart' show HookCase, hookSpots;
import '../../plugins/kernel.dart' show Kernel;
import '../../plugins/miniapp_plugin.dart' show MiniAppHookCalls;
import '../browser/web_devtool.dart' show WebAction, WebGate;
import '../engine.dart';
import '../pages.dart' show overlayNodes, stackedPages;
import '../tree.dart';
import 'outline.dart';
import 'page_trial.dart';
import 'sandbox.dart';
import 'snapshot.dart';

class MiniPreview extends ChangeNotifier {
  MiniPreview({required this.sandbox, required this.runtime, this.uiProps});

  /// 能力走它：读的真调，写的拦下；存储是这次制作的一份。
  final StudioSandbox sandbox;

  /// assets/miniapp/runtime.js。
  final Future<String> Function() runtime;

  /// assets/miniapp/ui-props.json：给了时运行时查组件参数，写错的记成 props 日志。
  final Future<String?> Function()? uiProps;

  String? _bundle;
  bool _draft = true;

  /// 预览的代码；还没有时为空。
  String? get bundle => _bundle;

  /// 跑的是最新的草稿（不是在看交付过的某一版）。
  bool get draft => _draft;

  MiniAppHost? _host;
  Future<MiniAppHost?>? _starting;

  /// 正在跑的应用；没起或关了为空。
  MiniAppHost? get host => _host;

  /// 换一次代码（或关了重开）加一，预览界面按它重新挂。
  int serial = 0;

  /// 这次打开以来的日志（level, text），最多留 [maxLogs] 条。
  final logs = <(String, String)>[];
  static const maxLogs = 500;

  /// 这次打开以来一共来过多少条日志（含丢掉的）。
  int logTotal = 0;

  /// 应用最近一次交的公开数据（view 的值）。
  Map<String, Object?> views = const {};

  int _viewers = 0;
  bool _held = false;

  /// 换一份代码：关掉旧的，从首页重新开始，存储留着。
  Future<MiniAppHost?> load(String bundle, {bool draft = true}) {
    put(bundle, draft: draft);
    return ensure();
  }

  /// 只换代码不起：有人看或要调试时（[ensure]）再起。
  void put(String bundle, {bool draft = true}) {
    _bundle = bundle;
    _draft = draft;
    _stop();
    serial++;
    notifyListeners();
  }

  /// 起好的应用；关着就用现在的代码起一个。没有代码时为空。
  Future<MiniAppHost?> ensure() {
    if (_host case final host?) return Future.value(host);
    return _starting ??= _start();
  }

  Future<MiniAppHost?> _start() async {
    final bundle = _bundle;
    if (bundle == null) {
      _starting = null;
      return null;
    }
    final serial = this.serial;
    logs.clear();
    logTotal = 0;
    views = const {};
    final props = await uiProps?.call();
    final host = await MiniAppHost.start(
      runtime: await runtime(),
      // 不换行，报错的行号不变。
      bundle: props == null ? bundle : 'globalThis.__uiProps = $props;$bundle',
      capabilities: _call,
      onLog: _log,
    );
    if (serial != this.serial || _disposed) {
      // 起的时候又换了代码：这一个作废。
      host.dispose();
      return _disposed ? null : ensure();
    }
    _starting = null;
    _host = host;
    notifyListeners();
    return host;
  }

  Future<Object?> _call(String name, Object? args) {
    if (name.split('@').first == 'app.publish' && args is Map && args['views'] is Map) {
      views = (args['views'] as Map).cast<String, Object?>();
    }
    return sandbox.call(name, args);
  }

  void _log(String level, String text) {
    logs.add((level, text));
    logTotal++;
    if (logs.length > maxLogs) logs.removeRange(0, logs.length - maxLogs);
  }

  /// 第 [from] 条（按 [logTotal] 计）以后的日志。
  List<(String, String)> logsSince(int from) => logs.sublist(max(0, logs.length - (logTotal - from)));

  /// 第 [from] 条以后拦下的操作（不含交公开数据，那个每步都可能有）。
  List<String> blockedSince(int from) =>
      [for (final b in sandbox.blocked.skip(from)) if (!b.startsWith('app.publish')) b];

  /// 制作页的预览开着。
  void attach() => _viewers++;

  /// 制作页的预览关了。
  void detach() {
    _viewers--;
    _idle();
  }

  /// 模型在做（要能随时调试），做完放开。
  set held(bool value) {
    _held = value;
    _idle();
  }

  void _idle() {
    if (_viewers <= 0 && !_held) _stop();
  }

  void _stop() {
    _starting = null;
    _host?.dispose();
    _host = null;
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _stop();
    super.dispose();
  }
}

/// 一条调试命令的结果：给模型看的文字。
typedef DevReply = ({bool ok, String text});

/// 写应用的模型操作预览的命令。每条命令都作用在 [preview] 上，用户在预览里看得到。
class MiniDevtool {
  MiniDevtool(this.preview, {required this.open, this.shoot = snapshotMiniPage, this.gate});

  final MiniPreview preview;

  /// 模型在预览里点、设值、调接口时，应用要发 GET 以外的请求，先拿这一步去核对（制作那边
  /// 接上自动模式），放行了才真的发。为空时这类请求不联网（测试）。
  WebGate? gate;

  /// 试跑 after / provide 时用的真实数据，按服务名取；取不到是 null。
  Future<HookCase?> Function(String service)? hookInput;

  /// 在后台试画 App 页面用的那份状态（rucgo page）。为空时说用不了。
  ProviderContainer Function(Kernel kernel)? pages;

  /// 用刚编译好的草稿重开预览（制作那边顺带换上源码、回到最新草稿）。
  final Future<void> Function(String code) open;

  /// 截一页的图（JPEG）。测试里换掉。
  final Future<Uint8List> Function(MiniNode page, {required bool stacked}) shoot;

  /// 截好还没交出去的图：bash 的结果拿走附给模型。
  final _shots = <Uint8List>[];

  List<Uint8List> takeShots() {
    final out = [..._shots];
    _shots.clear();
    return out;
  }

  /// 操作后最多等应用忙完多久（能力调用、计时器）。
  static const settle = Duration(seconds: 10);

  /// rucgo open：用 [code]（最新的草稿）重开。
  /// [settings]：接着打开它的设置页（App 里从管理页和「⋯」进）。
  Future<DevReply> reopen(String code, {bool settings = false}) async {
    await open(code);
    final host = await preview.ensure();
    if (host == null) return (ok: false, text: '预览没有起来');
    final blocked = preview.sandbox.blocked.length;
    await host.whenIdle(timeout: settle);
    if (settings) {
      final info = await host.inspect().timeout(const Duration(seconds: 3), onTimeout: () => const {});
      if ((info['declared'] as Map<String, Object?>?)?['settings'] != true) {
        return (ok: false, text: '应用没有设置页：顶层写 settings(组件) 才有');
      }
      host.show('app', 'settings');
      await host.whenIdle(timeout: settle);
    }
    return _report(host, '已用最新代码重新打开预览，${settings ? '打开了设置页' : '从首页开始'}，存储保留。', logs: 0, blocked: blocked);
  }

  /// 其余的子命令。
  Future<DevReply> run(String op, List<String> args) async {
    final host = await preview.ensure();
    if (host == null) return (ok: false, text: '还没有预览：先 rucgo open（或 rucgo check）');
    try {
      return switch (op) {
        'ui' => await _ui(host),
        'tap' => await _tap(host, args),
        'set' => await _set(host, args),
        'back' => await _back(host),
        'logs' => _logs(args),
        'store' => _store(args),
        'call' => await _callExport(host, args),
        'hook' => await _hook(host, args),
        'page' => await _page(host, args),
        'shot' => await _shot(host),
        _ => (ok: false, text: 'rucgo: 没有 $op 子命令'),
      };
    } on _Usage catch (e) {
      return (ok: false, text: e.message);
    }
  }

  Future<DevReply> _ui(MiniAppHost host) async {
    await host.whenIdle(timeout: const Duration(seconds: 3));
    return _report(host, null, logs: preview.logTotal, blocked: preview.sandbox.blocked.length);
  }

  /// 做一个操作，等应用忙完，交回这一步的日志、拦下的操作与新的界面。[step] 是给核对看的
  /// 这一步：这一步里应用要发 GET 以外的请求时才去核对，一步只核对一次。
  Future<DevReply> _act(MiniAppHost host, String what, void Function() action, {WebAction? step}) async {
    final logs = preview.logTotal;
    final blocked = preview.sandbox.blocked.length;
    final gate = this.gate;
    Future<String?>? verdict;
    if (gate != null && step != null) preview.sandbox.acting = () => verdict ??= gate.allow(step);
    try {
      action();
      await host.whenIdle(timeout: settle);
    } finally {
      preview.sandbox.acting = null;
    }
    if (verdict != null && await verdict == null) gate!.done(step!);
    return _report(host, what, logs: logs, blocked: blocked);
  }

  /// 给核对看的预览里的一步：做什么、在哪一页。
  WebAction _step(MiniAppHost host, {required String verb, required String title, required String act}) {
    final path = switch (host.root) {
      final root? => currentPage(root).path.map((t) => '「$t」').join(' › '),
      null => '',
    };
    return WebAction(
      intent: '在正在制作的应用的预览里$act${path.isEmpty ? '' : '，页面：$path'}',
      verb: verb,
      title: title,
      details: ['正在制作的应用的预览', if (path.isNotEmpty) '页面：$path'],
      web: false,
    );
  }

  /// 节点上写的字：按钮、行的标题、输入框的名字。
  static String _shown(MiniNode n, [String? path]) {
    if (path != null && path.contains('.')) {
      // 顶栏按钮、左滑、菜单里的一项：用那一项自己的字。
      Object? at = n.props;
      for (final part in path.split('.')) {
        at = switch (at) {
          final Map<Object?, Object?> m => m[part],
          final List<Object?> l => switch (int.tryParse(part)) {
              final int i when i >= 0 && i < l.length => l[i],
              _ => null,
            },
          _ => null,
        };
        if (at case {'label': final String label}) return '「$label」';
      }
    }
    for (final k in const ['label', 'title', 'text', 'message', 'placeholder']) {
      if (n.str(k) case final v? when v.trim().isNotEmpty) return '「$v」';
    }
    final text = n.children.where((c) => c.type == 'Text').map((c) => c.str('text') ?? '').join();
    return text.isEmpty ? n.type : '「$text」';
  }

  Future<DevReply> _tap(MiniAppHost host, List<String> args) async {
    if (args.isEmpty) throw const _Usage('用法：rucgo tap <编号> [处理函数]，编号见 rucgo ui 里的 #数字');
    final node = _node(host, args[0]);
    final (handler, label) = _handler(node, args.length > 1 ? args[1] : null);
    final shown = _shown(node, label);
    return _act(host, '点了 #${node.id} 的 $label。', () => host.event(handler, null, _surfaceOf(host, node)),
        step: _step(host, verb: '点击', title: '点击$shown', act: '点 ${node.type}$shown'));
  }

  Future<DevReply> _set(MiniAppHost host, List<String> args) async {
    if (args.length < 2) throw const _Usage('用法：rucgo set <编号> <值>，如 rucgo set 7 "明天交" 或 rucgo set 9 true');
    final node = _node(host, args[0]);
    // 搜索框只在提交时才告诉应用：没有 onChange 就当作输入后提交。
    final handler = node.handler('onChange') ??
        node.handler('onSubmit') ??
        (throw _Usage('#${node.id}（${node.type}）没有 onChange，不能设值'));
    final value = inputValue(node, args.sublist(1).join(' '));
    final shown = _shown(node);
    return _act(host, '把 #${node.id} 设成了 ${jsonEncode(value)}。', () => host.event(handler, value, _surfaceOf(host, node)),
        step: _step(host,
            verb: '设置', title: '把$shown设成 ${jsonEncode(value)}', act: '把 ${node.type}$shown 设成 ${jsonEncode(value)}'));
  }

  /// 拿预览里存下的数据试跑改 App 服务的那几处。
  Future<DevReply> _hook(MiniAppHost host, List<String> args) async {
    await host.whenIdle(timeout: settle);
    final info = await host.inspect().timeout(const Duration(seconds: 3), onTimeout: () => const {});
    final all = hookSpots(info['declared'] as Map<String, Object?>? ?? const {});
    if (all.isEmpty) throw const _Usage('应用里没有 after、before、provide');
    final spots = args.isEmpty ? all : [for (final h in all) if (h.name == args[0]) h];
    if (spots.isEmpty) throw _Usage('应用没有改 ${args[0]}，改了的有：${{for (final h in all) h.name}.join('、')}');
    (Object?,)? given;
    if (args.length > 1) {
      try {
        given = (jsonDecode(args.sublist(1).join(' ')),);
      } on FormatException catch (e) {
        throw _Usage('第二个参数要是 JSON：${e.message}');
      }
    }
    final logs = preview.logTotal;
    final blocked = preview.sandbox.blocked.length;
    final trial = preview.sandbox.trial(host)..real = hookInput;
    final b = StringBuffer();
    var ok = true;
    for (final h in spots) {
      final r = await trial.run(h, given: given);
      if (r.error != null) ok = false;
      b.writeln('${h.kind} ${h.name}${r.error == null ? '' : ' 出错'}：\n${cleanMiniStack(r.error ?? r.text)}\n');
    }
    await host.whenIdle(timeout: settle);
    for (final (level, text) in preview.logsSince(logs).take(30)) {
      b.writeln(_logLine(level, text));
    }
    for (final x in preview.blockedSince(blocked)) {
      b.writeln('拦下 $x');
    }
    return (ok: ok, text: b.toString().trim());
  }

  /// 在后台画出真的 App 页面，看应用加的东西出现了几处；`--tap` 点应用加的一个，`--shot` 附上图。
  Future<DevReply> _page(MiniAppHost host, List<String> args) async {
    const usage = '用法：rucgo page [包装点] [--tap <编号> [值]] [--shot]';
    if (pages == null) return (ok: false, text: '这里画不了 App 页面');
    final rest = [...args];
    final shot = rest.remove('--shot');
    int? press;
    String? value;
    if (rest.indexOf('--tap') case final at when at >= 0) {
      press = int.tryParse(rest.elementAtOrNull(at + 1) ?? '') ?? (throw const _Usage(usage));
      if (rest.length > at + 2) value = rest.sublist(at + 2).join(' ');
      rest.removeRange(at, rest.length);
    }
    if (rest.length > 1) throw const _Usage(usage);
    final wraps = await _pageWraps(host);
    if (wraps.isEmpty) throw const _Usage('应用没有往 App 页面里加东西。整页换掉的看 rucgo check 的大纲');
    if (rest.firstOrNull case final String name when !wraps.contains(name)) {
      throw _Usage('应用没有改 $name，能这样看的有：${wraps.join('、')}');
    }
    if (press != null && rest.isEmpty && wraps.length > 1) throw _Usage('点之前说清是哪一处：${wraps.join('、')}');
    if (!PageTrial.ready) return (ok: false, text: 'App 现在不在前台，画不了页面，过一会儿再试');
    var ok = true;
    final out = <String>[];
    for (final point in rest.isEmpty ? wraps : rest) {
      final r = await _look(host, point, press: press, value: value, shot: shot);
      if (!r.ok) ok = false;
      out.add(r.text);
    }
    return (ok: ok, text: out.join('\n\n'));
  }

  /// 应用改的、能在页面上看的那几处。
  Future<List<String>> _pageWraps(MiniAppHost host) async {
    final info = await host.inspect().timeout(const Duration(seconds: 3), onTimeout: () => const {});
    final declared = info['declared'] as Map<String, Object?>? ?? const {};
    return [...{...?(declared['wraps'] as List<Object?>?)?.whereType<String>()}.where(PageTrial.supports)];
  }

  /// 这次制作里在页面上看见过的（出现过至少一处）。
  final _appeared = <String>{};

  /// 交付前每一处都到页面上看一眼，交回一处都没出现的。要等某种情况才出现的（如缺勤过才标），看见过一次就行。
  Future<List<String>> unseen() async {
    if (pages == null || !PageTrial.ready) return const [];
    final host = await preview.ensure();
    if (host == null) return const [];
    await host.whenIdle(timeout: settle);
    final out = <String>[];
    for (final point in await _pageWraps(host)) {
      if (_appeared.contains(point)) continue;
      final r = await _look(host, point);
      if (!r.ok) out.add(r.text);
    }
    return out;
  }

  Future<DevReply> _look(MiniAppHost host, String point, {int? press, String? value, bool shot = false}) async {
    await host.whenIdle(timeout: settle);
    final info = await host.inspect().timeout(const Duration(seconds: 3), onTimeout: () => const {});
    String? tapped;
    final hooks = preview.sandbox.trial(host);
    final logs = preview.logTotal;
    final PageTrial trial;
    try {
      trial = await PageTrial.open(
        point,
        container: pages!,
        appId: preview.sandbox.appId,
        declared: info['declared'] as Map<String, Object?>? ?? const {},
        code: (await preview.runtime(), preview.bundle!),
        stored: _stored(),
        send: (app, action) async {
          if (!action.startsWith('hook:')) {
            tapped = action;
            return;
          }
          final split = action.indexOf('\n');
          final body = jsonDecode(action.substring(split + 1)) as Map<String, Object?>;
          final call = body['call']! as int;
          try {
            final out = await hooks.call(int.parse(action.substring(5, split)), body['args'], body['result']);
            MiniAppHookCalls.answer(app.caller, call, true, out);
          } on Object catch (e) {
            MiniAppHookCalls.answer(app.caller, call, false, '$e');
          }
        },
      );
    } on Object catch (e) {
      return (ok: false, text: '$point：页面没画出来（${cleanMiniStack('$e')}）');
    }
    try {
      final b = StringBuffer();
      DevReply? done;
      if (press != null) {
        final buttons = trial.buttons(point);
        final button = buttons.elementAtOrNull(press - 1) ??
            (throw _Usage(buttons.isEmpty ? '$point 上没有应用加的、能点的' : '编号从 1 到 ${buttons.length}'));
        final shown = _shown(button.node);
        button.send(button.handler, value == null ? _toggled(button.node) : inputValue(button.node, value));
        if (tapped case final action?) {
          // 应用打开的页面、面板显示在这一处，之后用 rucgo ui、tap 接着点。
          host.show(_wrapSurface);
          done = await _act(host, '在 App 页面上点了 ${button.label}。', () => host.tap(action),
              step: _step(host, verb: '点击', title: '点击$shown', act: '点它加在 App 页面上的 ${button.node.type}$shown'));
          await trial.stored(_stored());
          b.writeln('${done.text}\n');
        }
      }
      final report = _spotReport(trial, point);
      b.write(report.text);
      if (trial.failures.isNotEmpty) {
        b.write('\n画的时候出错：${cleanMiniStack(trial.failures.toSet().join('\n'))}');
      }
      for (final (level, text) in press == null ? preview.logsSince(logs).take(30) : const <(String, String)>[]) {
        b.write('\n${_logLine(level, text)}');
      }
      if (shot) {
        _shots.add(await trial.shoot());
        b.write('\n截了这一页，图附在后面。');
      }
      return (ok: report.ok && trial.failures.isEmpty && (done?.ok ?? true), text: b.toString().trim());
    } finally {
      await trial.close();
    }
  }

  static const _wrapSurface = 'wrap';

  Map<String, Object?> _stored() => (jsonDecode(jsonEncode(preview.sandbox.stored)) as Map).cast<String, Object?>();

  /// 开关点一下就是换成另一边。
  static Object? _toggled(MiniNode n) => n.type == 'Toggle' ? !n.flag('value') : null;

  DevReply _spotReport(PageTrial trial, String point) {
    final spots = trial.spots(point);
    if (spots.isEmpty) {
      return (ok: true, text: '$point：页面上现在没有这一种内容（用户没有这类数据，或者没取到），没法看。');
    }
    final changed = [for (final s in spots) if (s.mark.changed(s.props)) s];
    if (changed.isEmpty) {
      return (
        ok: false,
        text: '$point：页面上画了 ${spots.length} 处，应用加的一处都没有出现。拿到的数据是 ${_brief(spots.first.props)}。'
            '要有数据才出现的，先在预览里把数据造出来（rucgo tap、set），再看一次。',
      );
    }
    _appeared.add(point);
    final b = StringBuffer('$point：页面上画了 ${spots.length} 处，应用加的出现在 ${changed.length} 处。');
    // 长得一样的只列一次。
    final seen = <String>{};
    for (final s in changed) {
      final outline = s.mark.layers.map((l) => miniOutline(l.tree)).join('\n');
      if (!seen.add(outline) || seen.length > 5) continue;
      b.write('\n${_brief(s.props)}\n${outline.split('\n').map((l) => '  $l').join('\n')}');
    }
    if (seen.length > 5) b.write('\n……还有 ${seen.length - 5} 种没列出');
    final buttons = trial.buttons(point);
    if (buttons.isNotEmpty) {
      b.write('\n能点的（rucgo page $point --tap 编号）：');
      for (final (i, x) in buttons.take(20).indexed) {
        b.write('\n${i + 1}. ${x.label}');
      }
    }
    return (ok: true, text: b.toString());
  }

  static String _brief(Object? props) {
    final s = jsonEncode(props);
    return s.length > 200 ? '${s.substring(0, 199)}…' : s;
  }

  Future<DevReply> _back(MiniAppHost host) async {
    final root = host.root;
    if (root == null) throw const _Usage('还没有画出界面');
    final stacked = stackedPages(root);
    if (stacked.isEmpty) throw const _Usage('已经在首页，没有可以退的页');
    if (root.type == 'Pages') {
      final handler = root.handler('onBack') ?? (throw const _Usage('页面栈没有 onBack，用户也退不回去'));
      return _act(host, '退回了上一页。', () => host.event(handler, stacked.length));
    }
    final page = stacked.last;
    final handler = page.handler('onBack') ??
        (throw _Usage('这一页（「${page.str('title') ?? ''}」）没有 onBack：用户点返回、用返回手势都退不回去'));
    return _act(host, '退回了上一页。', () => host.event(handler));
  }

  DevReply _logs(List<String> args) {
    final n = args.isEmpty ? 50 : int.tryParse(args[0]) ?? (throw const _Usage('用法：rucgo logs [条数]'));
    final all = preview.logs;
    if (all.isEmpty) return (ok: true, text: '（这次打开以来没有日志）');
    final shown = all.sublist(max(0, all.length - n));
    final b = StringBuffer();
    if (shown.length < preview.logTotal) b.writeln('（共 ${preview.logTotal} 条，下面是最后 ${shown.length} 条）');
    for (final (level, text) in shown) {
      b.writeln(_logLine(level, text));
    }
    return (ok: true, text: b.toString().trimRight());
  }

  DevReply _store(List<String> args) {
    final store = preview.sandbox.stored;
    if (args.isNotEmpty) {
      if (!store.containsKey(args[0])) return (ok: false, text: '存储里没有 ${args[0]}，有的键：${store.keys.join('、')}');
      return (ok: true, text: _pretty(store[args[0]]));
    }
    if (store.isEmpty) return (ok: true, text: '（存储是空的）');
    final b = StringBuffer();
    for (final MapEntry(:key, :value) in store.entries) {
      final v = jsonEncode(value);
      b.writeln('$key = ${v.length > 200 ? '${v.substring(0, 199)}…（rucgo store $key 看全部）' : v}');
    }
    return (ok: true, text: b.toString().trimRight());
  }

  Future<DevReply> _callExport(MiniAppHost host, List<String> args) async {
    if (args.isEmpty) throw const _Usage('用法：rucgo call <接口名> [参数 JSON]');
    final name = args[0];
    final info = await host.inspect().timeout(const Duration(seconds: 3), onTimeout: () => const {});
    final exports = (info['exports'] as Map?)?.cast<String, Object?>() ?? const {};
    final spec = exports[name] as Map?;
    if (spec == null) {
      return (
        ok: false,
        text: exports.isEmpty ? '这个应用没有对外接口（view / action）' : '没有接口 $name，有：${exports.keys.join('、')}',
      );
    }
    if (spec['kind'] == 'view') {
      await host.whenIdle(timeout: const Duration(seconds: 3));
      if (!preview.views.containsKey(name)) return (ok: false, text: 'view $name 还没交过值（应用每跑完一步、值变了才交）');
      return (ok: true, text: 'view $name 现在的值：\n${_pretty(preview.views[name])}');
    }
    Object? input;
    if (args.length > 1) {
      final raw = args.sublist(1).join(' ');
      try {
        input = jsonDecode(raw);
      } on FormatException {
        throw _Usage('参数要是 JSON，如 rucgo call $name \'{"text":"买牛奶"}\'');
      }
    }
    final params = input == null ? '' : '，参数 ${jsonEncode(input)}';
    return _act(host, '调了 action $name$params。', () => host.action('export:$name\n${jsonEncode(input)}'),
        step: _step(host, verb: '调用', title: '调用接口 $name', act: '调应用的接口 $name（${spec['describe'] ?? ''}）$params'));
  }

  Future<DevReply> _shot(MiniAppHost host) async {
    await host.whenIdle(timeout: const Duration(seconds: 3));
    final root = host.root;
    if (host.error != null) return (ok: false, text: '应用出错了，界面是出错页：\n${cleanMiniStack(host.error!)}');
    if (root == null) return (ok: false, text: '还没有画出界面');
    final (:page, :path) = currentPage(root);
    final jpeg = await shoot(page, stacked: path.length > 1);
    _shots.add(jpeg);
    return (ok: true, text: '截了「${path.last}」这一页的第一屏，图附在后面。');
  }

  DevReply _report(MiniAppHost host, String? what, {required int logs, required int blocked}) {
    final b = StringBuffer();
    if (what != null) b.writeln(what);
    final error = host.error;
    final fresh = preview.logsSince(logs);
    if (fresh.isNotEmpty) {
      b.writeln('\n日志：');
      for (final (level, text) in fresh.take(30)) {
        b.writeln(_logLine(level, text));
      }
      if (fresh.length > 30) b.writeln('……还有 ${fresh.length - 30} 条，rucgo logs 看');
    }
    final stopped = preview.blockedSince(blocked);
    if (stopped.isNotEmpty) {
      b.writeln('\n拦下的操作（装好后才会真的执行）：');
      for (final x in stopped) {
        b.writeln('- $x');
      }
    }
    if (!preview.draft) b.writeln('\n（预览里现在是用户选的旧版本，不是最新草稿。）');
    final root = host.root;
    if (error != null) {
      if (!fresh.any((l) => l.$1 == 'error')) b.writeln('\n运行出错：${cleanMiniStack(error)}');
      b.writeln('\n应用出错了，预览里是出错页。');
    } else if (root == null || root.type == 'Empty') {
      b.writeln('\n界面还没出来（应用在读存储，或在等能力调用）。');
    } else {
      b.writeln('\n${miniPageOutline(root)}');
    }
    if (host.rootOf(_wrapSurface) case final over? when stackedPages(over).isNotEmpty || overlayNodes(over).isNotEmpty) {
      b.writeln('\n应用在 App 页面上打开了：\n${miniPageOutline(over)}');
    }
    return (ok: error == null, text: b.toString().trim());
  }

  MiniNode _node(MiniAppHost host, String raw) {
    final id = int.tryParse(raw.replaceFirst('#', '')) ?? (throw _Usage('编号要是数字（rucgo ui 里 # 后面的），不是 $raw'));
    final root = host.root ?? (throw const _Usage('还没有画出界面'));
    return root.find((n) => n.id == id) ??
        host.rootOf(_wrapSurface)?.find((n) => n.id == id) ?? (throw _Usage('界面上没有 #$id，先 rucgo ui 看现在的编号'));
  }

  static String _surfaceOf(MiniAppHost host, MiniNode node) =>
      identical(host.root?.find((n) => n.id == node.id), node) ? 'app' : _wrapSurface;

  static String _logLine(String level, String text) => switch (level) {
        'log' => text,
        'error' => '[error] ${cleanMiniStack(text)}',
        'props' => '[参数] $text',
        _ => '[$level] $text',
      };

  static String _pretty(Object? v) => const JsonEncoder.withIndent('  ').convert(v);
}

/// [node] 上要调的处理函数和它的说法。[path] 不给时用 onPress，没有 onPress 而只有一个处理函数
/// 就用它；给了时是属性路径，如 onRefresh、actions.0（顶栏第一个按钮）、swipe.1。
(int, String) _handler(MiniNode node, String? path) {
  if (path == null) {
    if (node.handler('onPress') case final int h) return (h, 'onPress');
    final all = [for (final k in node.props.keys) if (node.handler(k) != null) k];
    if (all.length == 1) return (node.handler(all.single)!, all.single);
    final embedded = [
      for (final MapEntry(:key, :value) in node.props.entries)
        if (value is List || value is Map) key,
    ];
    throw _Usage(all.isEmpty && embedded.isEmpty
        ? '#${node.id}（${node.type}）上没有能点的'
        : '#${node.id} 上有多处能点，说清是哪个：rucgo tap ${node.id} <${[...all, for (final k in embedded) '$k.0'].join(' | ')}>');
  }
  Object? at = node.props;
  for (final part in path.split('.')) {
    at = switch (at) {
      final Map<Object?, Object?> m => m[part],
      final List<Object?> l => switch (int.tryParse(part)) {
          final int i when i >= 0 && i < l.length => l[i],
          _ => null,
        },
      _ => null,
    };
  }
  return switch (at) {
    {r'$h': final int h} => (h, path),
    {'onPress': {r'$h': final int h}} => (h, '$path.onPress'),
    _ => throw _Usage('#${node.id} 上 $path 不是处理函数'),
  };
}

/// rucgo set 的值换成组件 onChange 会交的样子：选项按值或文字认，数字、开关按类型转，
/// 其余的字段是文字。
@visibleForTesting
Object? inputValue(MiniNode node, String raw) {
  List<(Object?, String)> options(Object? list) => [
        for (final o in (list as List<Object?>?) ?? const [])
          switch (o) {
            {'value': final v, 'label': final String l} => (v, l),
            final Object o => (o, '$o'),
            null => (null, ''),
          },
      ];
  Object? pick(List<(Object?, String)> list, [String? want]) {
    want ??= raw;
    for (final (v, label) in list) {
      if ('$v' == want || label == want) return v;
    }
    throw _Usage('#${node.id} 的选项里没有 $want，可选：${list.map((o) => o.$2).join('、')}');
  }

  num number() => num.tryParse(raw) ?? (throw _Usage('#${node.id}（${node.type}）要一个数字，不是 $raw'));

  switch (node.type) {
    case 'Toggle':
      return switch (raw) {
        'true' || '开' => true,
        'false' || '关' => false,
        _ => throw _Usage('开关的值是 true 或 false'),
      };
    case 'Slider':
      return number();
    case 'Chips' || 'Choice' when node.flag('multiple'):
      final List<Object?> wanted;
      try {
        wanted = jsonDecode(raw) as List<Object?>;
      } on Object {
        throw _Usage('多选的值是选中那些项的 JSON 数组，如 rucgo set ${node.id} \'["a","b"]\'');
      }
      return [for (final v in wanted) pick(options(node.props['options']), '$v')];
    case 'Chips' || 'Segmented' || 'Choice':
      return pick(options(node.props['options']));
    case 'Tabs':
      return pick(options(node.props['items']));
    case 'Checklist':
      try {
        return jsonDecode(raw) as List<Object?>;
      } on Object {
        throw _Usage('清单的值是勾上的那些项的 JSON 数组，如 rucgo set ${node.id} \'["a","b"]\'');
      }
    case 'Field':
      return switch (node.str('type') ?? 'text') {
        'number' => raw.trim().isEmpty ? null : number(),
        'select' => pick(options(node.props['options'])),
        _ => raw,
      };
  }
  try {
    return jsonDecode(raw);
  } on FormatException {
    return raw;
  }
}

class _Usage implements Exception {
  const _Usage(this.message);

  final String message;
}

/// 错误栈里只留应用自己的帧（app.js），运行时与宿主的帧对写应用没用。
String cleanMiniStack(String text) => text
    .split('\n')
    .where((l) => !RegExp(r'^\s*at .*\((runtime\.js|<eval>)').hasMatch(l))
    .join('\n')
    .trimRight();
