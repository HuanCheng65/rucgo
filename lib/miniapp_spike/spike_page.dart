/// 迷你应用技术验证页：在「设置 › 关于 › 调试」里进。
///
/// 上面是 JS 写的小应用，照常可以点、可以输入；下面一条是控制栏和每次操作的耗时。
/// 「自动测量」把三个应用在两种跑法下各跑一遍脚本化的操作和滚动，结果可以复制。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../design/components.dart';
import '../design/tokens.dart';
import 'renderer.dart';
import 'runtime.dart';

const _apps = {'counter': '计数', 'parcels': '取快递', 'search': '搜课'};

class _Sample {
  _Sample(this.roundTripUs, this.jsUs, this.decodeUs, this.toFrameUs, this.nodes, this.patch);

  /// 这次交回来的节点数（第一轮是整棵树）。
  final int patch;

  final int roundTripUs;
  final int jsUs;
  final int decodeUs;

  /// 从事件发出到这一帧画完（界面线程那一侧），含等下一个垂直同步。
  final int toFrameUs;
  final int nodes;
}

class MiniAppSpikePage extends StatefulWidget {
  const MiniAppSpikePage({super.key});

  @override
  State<MiniAppSpikePage> createState() => _MiniAppSpikePageState();
}

class _MiniAppSpikePageState extends State<MiniAppSpikePage> {
  String? _sdk;
  String? _appsJs;
  String? _sdk2;
  String? _apps2Js;

  /// 1：每次整棵树重算重传；2：组件只重算变了的，交回补丁。
  var _round = 2;
  MiniTree? _store;
  late final _renderer = MiniRenderer((h, v) {
    if (!_busy) _onEvent(h, v);
  }, onRange: _onEvent, controller: _scroll, bottomInset: 160);
  MiniRuntime? _runtime;
  var _app = 'counter';
  var _background = false;
  MiniNode? _tree;
  var _version = 0;
  String _hud = '';
  bool _busy = false;
  String? _progress;
  final _scroll = ScrollController();
  Future<void> _queue = Future.value();

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _sdk = await rootBundle.loadString('assets/miniapp_spike/sdk.js');
    _appsJs = await rootBundle.loadString('assets/miniapp_spike/apps.js');
    _sdk2 = await rootBundle.loadString('assets/miniapp_spike/sdk2.js');
    _apps2Js = await rootBundle.loadString('assets/miniapp_spike/apps2.js');
    await _load(_app, _background);
  }

  @override
  void dispose() {
    _runtime?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  static double _ms(num us) => us / 1000;
  static String _f(num us) => _ms(us).toStringAsFixed(1);

  Future<void> _nextFrame() {
    final done = Completer<void>();
    SchedulerBinding.instance.addPostFrameCallback((_) => done.complete());
    SchedulerBinding.instance.scheduleFrame();
    return done.future;
  }

  /// 把 JS 交回来的文本变成树。返回树、整棵树的节点数、这次交回的节点数。
  (MiniNode, int, int) _apply(String json) {
    final map = jsonDecode(json) as Map<String, Object?>;
    if (_round == 1) {
      final count = [0];
      final tree = MiniNode.parse(map['tree'], count);
      _version = map['v']! as int;
      return (tree, count[0], count[0]);
    }
    final store = _store ??= MiniTree();
    final patch = store.apply(map);
    return (store.root, store.size, patch);
  }

  /// 换应用或换跑法：重起引擎、挂上应用、画第一屏。返回一行说明。
  Future<String> _load(String app, bool background, [int? round]) async {
    _runtime?.dispose();
    _runtime = null;
    _round = round ?? _round;
    _store = null;
    final sw = Stopwatch()..start();
    final rt = await MiniRuntime.start(_round == 1 ? _sdk! : _sdk2!, _round == 1 ? _appsJs! : _apps2Js!,
        background: background);
    final r = await rt.mount(app);
    final d = Stopwatch()..start();
    final (tree, nodes, _) = _apply(r.json);
    final count = [nodes];
    final decodeUs = d.elapsedMicroseconds;
    final before = sw.elapsedMicroseconds;
    if (!mounted) {
      rt.dispose();
      return '';
    }
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _renderer.epoch++;
    setState(() {
      _runtime = rt;
      _app = app;
      _background = background;
      _tree = tree;
    });
    await _nextFrame();
    final total = sw.elapsedMicroseconds;
    if (_scroll.hasClients && _scroll.offset != 0) _scroll.jumpTo(0);
    final line = '启动引擎 ${_f(rt.startUs)}  首屏 JS ${_f(r.jsUs)} 解析 ${_f(decodeUs)} '
        '建界面 ${_f(total - before)}  合计 ${_f(total)} ms  节点 ${count[0]}';
    setState(() => _hud = line);
    return line;
  }

  /// 用户点了、输入了：排队发给 JS，一次只发一个，发的时候用最新的版本号。
  void _onEvent(int handler, Object? value) {
    _queue = _queue.then((_) => _fire(handler, value)).then((_) {}, onError: (Object e) {
      if (mounted) setState(() => _hud = '$e');
    });
  }

  Future<_Sample?> _fire(int handler, Object? value) async {
    final rt = _runtime;
    if (rt == null) return null;
    final sw = Stopwatch()..start();
    final r = await rt.dispatch(_version, handler, value);
    if (r.json.isEmpty || !mounted) return null;
    final d = Stopwatch()..start();
    final (tree, nodes, patch) = _apply(r.json);
    final decodeUs = d.elapsedMicroseconds;
    setState(() => _tree = tree);
    await _nextFrame();
    final s = _Sample(r.roundTripUs, r.jsUs, decodeUs, sw.elapsedMicroseconds, nodes, patch);
    if (mounted && !_busy) {
      setState(() => _hud = 'JS ${_f(s.jsUs)}  往返 ${_f(s.roundTripUs)}  解析 ${_f(s.decodeUs)}  '
          '到出帧 ${_f(s.toFrameUs)} ms  节点 ${s.patch}/${s.nodes}');
    }
    return s;
  }

  // ---- 自动测量 ----

  Future<void> _runAll() async {
    setState(() => _busy = true);
    final timings = <FrameTiming>[];
    void collect(List<FrameTiming> t) => timings.addAll(t);
    SchedulerBinding.instance.addTimingsCallback(collect);
    final out = StringBuffer();
    final hz = View.of(context).display.refreshRate;
    final budgetUs = 1e6 / hz;
    out.writeln('刷新率 ${hz.toStringAsFixed(0)} Hz，每帧 ${_f(budgetUs)} ms');
    try {
      for (final (round, bg) in [(2, false), (2, true), (1, false), (1, true)]) {
        out.writeln('\n【第$round轮  JS 在${bg ? '后台线程' : '界面线程'}】');
        for (final app in _apps.keys) {
          setState(() => _progress = '第$round轮  ${bg ? '后台' : '界面线程'}  ${_apps[app]}');
          out.writeln('\n${_apps[app]}');
          out.writeln('  ${await _load(app, bg, round)}');
          await Future<void>.delayed(const Duration(milliseconds: 300));
          timings.clear();
          final samples = await _script(app);
          await Future<void>.delayed(const Duration(milliseconds: 300));
          out.writeln('  操作 ${samples.length} 次（中位数 / P95 / 最大，ms）');
          out.writeln('    JS        ${_stats([for (final s in samples) s.jsUs])}');
          if (bg) out.writeln('    往返      ${_stats([for (final s in samples) s.roundTripUs])}');
          out.writeln('    解析      ${_stats([for (final s in samples) s.decodeUs])}');
          out.writeln('    到出帧    ${_stats([for (final s in samples) s.toFrameUs])}');
          out.writeln('    交回节点  ${_counts([for (final s in samples) s.patch])}');
          out.writeln('    ${_frames(timings, budgetUs)}');
          if (app != 'counter') {
            await _load(app, bg, round);
            await Future<void>.delayed(const Duration(milliseconds: 300));
            timings.clear();
            _renderer.blanks = 0;
            await _scrollTest();
            await Future<void>.delayed(const Duration(milliseconds: 300));
            out.writeln(round == 1 ? '  滚动（JS 不参与）' : '  滚动（JS 按需交行，空白占位 ${_renderer.blanks} 次）');
            out.writeln('    ${_frames(timings, budgetUs)}');
          }
        }
      }
    } catch (e, st) {
      out.writeln('\n出错：$e\n$st');
    } finally {
      SchedulerBinding.instance.removeTimingsCallback(collect);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _progress = null;
    });
    await _load(_app, _background);
    if (mounted) _showResult(out.toString());
  }

  String _stats(List<int> us) {
    if (us.isEmpty) return '-';
    final s = [...us]..sort();
    int p(double q) => s[math.min(s.length - 1, (q * s.length).floor())];
    return '${_f(p(.5))} / ${_f(p(.95))} / ${_f(s.last)}';
  }

  String _counts(List<int> n) {
    if (n.isEmpty) return '-';
    final s = [...n]..sort();
    return '${s[s.length ~/ 2]} / ${s.last}';
  }

  String _frames(List<FrameTiming> t, double budgetUs) {
    if (t.isEmpty) return '帧：没有记录';
    final build = [for (final f in t) f.buildDuration.inMicroseconds];
    final raster = [for (final f in t) f.rasterDuration.inMicroseconds];
    final over = t.where((f) =>
        f.buildDuration.inMicroseconds > budgetUs || f.rasterDuration.inMicroseconds > budgetUs).length;
    return '帧 ${t.length} 个，超时 $over 个\n'
        '    界面线程  ${_stats(build)}\n'
        '    栅格化    ${_stats(raster)}';
  }

  MiniNode _need(bool Function(MiniNode) test, String what) =>
      _tree!.find(test) ?? (throw StateError('找不到 $what'));

  Future<List<_Sample>> _script(String app) async {
    final samples = <_Sample>[];
    Future<void> tap(MiniNode n, [String k = 'onTap', Object? value]) async {
      final s = await _fire(n.handler(k)!, value);
      if (s != null) samples.add(s);
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }

    switch (app) {
      case 'counter':
        for (var i = 0; i < 50; i++) {
          await tap(_need((n) => n.type == 'Button' && n.str('label') == '加', '加'));
        }
        for (var i = 0; i < 10; i++) {
          await tap(_need((n) => n.type == 'Button' && (n.str('label') == '记录' || n.str('label') == '收起'), '记录'));
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      case 'parcels':
        for (var i = 0; i < 40; i++) {
          final list = _need((n) => (n.type == 'List' || n.type == 'VList'), '列表');
          await tap(list.children[(i * 7) % list.children.length]);
        }
        for (var i = 0; i < 12; i++) {
          final label = ['全部', '已取', '待取'][i % 3];
          await tap(_need((n) => n.type == 'Chip' && n.str('label') == label, label));
        }
      case 'search':
        for (final word in ['数据结构', '经济学原理', '王老师', '人工智能']) {
          for (var i = 1; i <= word.length; i++) {
            await tap(_need((n) => n.type == 'Search', '搜索框'), 'onChange', word.substring(0, i));
          }
          for (var i = word.length - 1; i >= 0; i--) {
            await tap(_need((n) => n.type == 'Search', '搜索框'), 'onChange', word.substring(0, i));
          }
        }
    }
    return samples;
  }

  Future<void> _scrollTest() async {
    if (!_scroll.hasClients) return;
    final end = math.min(_scroll.position.maxScrollExtent, 40000.0);
    await _scroll.animateTo(end, duration: const Duration(seconds: 3), curve: Curves.linear);
    await _scroll.animateTo(0, duration: const Duration(seconds: 3), curve: Curves.linear);
  }

  void _showResult(String text) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(Gap.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: SelectableText(text,
                      style: const TextStyle(fontSize: 12, height: 1.4, fontFeatures: [FontFeature.tabularFigures()])),
                ),
              ),
              const SizedBox(height: Gap.m),
              RucButton(
                label: '复制',
                primary: true,
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: text));
                  Navigator.of(context).pop();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final inset = MediaQuery.paddingOf(context).bottom;
    final tree = _tree;
    return Scaffold(
      body: Stack(
        children: [
          if (tree != null)
            _renderer.page(tree)
          else
            const Center(child: CircularProgressIndicator()),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              color: c.surface,
              padding: EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.m + inset),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: Gap.s,
                children: [
                  Wrap(spacing: Gap.s, runSpacing: Gap.s, children: [
                    for (final e in _apps.entries)
                      RucChip(
                        label: e.value,
                        selected: _app == e.key,
                        onPressed: _busy ? () {} : () => _load(e.key, _background),
                      ),
                    RucChip(
                      label: '第二轮',
                      selected: _round == 2,
                      onPressed: _busy ? () {} : () => _load(_app, _background, 3 - _round),
                    ),
                    RucChip(
                      label: '后台线程',
                      selected: _background,
                      onPressed: _busy ? () {} : () => _load(_app, !_background),
                    ),
                  ]),
                  Text(_progress ?? _hud, style: t.rowMeta, maxLines: 2),
                  RucButton(label: _busy ? '测量中' : '自动测量', busy: _busy, onPressed: _busy ? null : _runAll),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
