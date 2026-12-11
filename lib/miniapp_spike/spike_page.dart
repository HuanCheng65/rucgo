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
  _Sample(this.roundTripUs, this.jsUs, this.decodeUs, this.toFrameUs, this.nodes);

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

  /// 换应用或换跑法：重起引擎、挂上应用、画第一屏。返回一行说明。
  Future<String> _load(String app, bool background) async {
    _runtime?.dispose();
    _runtime = null;
    final sw = Stopwatch()..start();
    final rt = await MiniRuntime.start(_sdk!, _appsJs!, background: background);
    final r = await rt.mount(app);
    final d = Stopwatch()..start();
    final count = [0];
    final map = jsonDecode(r.json) as Map<String, Object?>;
    final tree = MiniNode.parse(map['tree'], count);
    final decodeUs = d.elapsedMicroseconds;
    final before = sw.elapsedMicroseconds;
    if (!mounted) {
      rt.dispose();
      return '';
    }
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      _runtime = rt;
      _app = app;
      _background = background;
      _tree = tree;
      _version = map['v']! as int;
    });
    await _nextFrame();
    final total = sw.elapsedMicroseconds;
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
    final count = [0];
    final map = jsonDecode(r.json) as Map<String, Object?>;
    final tree = MiniNode.parse(map['tree'], count);
    final decodeUs = d.elapsedMicroseconds;
    setState(() {
      _tree = tree;
      _version = map['v']! as int;
    });
    await _nextFrame();
    final s = _Sample(r.roundTripUs, r.jsUs, decodeUs, sw.elapsedMicroseconds, count[0]);
    if (mounted && !_busy) {
      setState(() => _hud = 'JS ${_f(s.jsUs)}  往返 ${_f(s.roundTripUs)}  解析 ${_f(s.decodeUs)}  '
          '到出帧 ${_f(s.toFrameUs)} ms  节点 ${s.nodes}');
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
      for (final bg in [false, true]) {
        out.writeln(bg ? '\n【JS 在后台线程】' : '\n【JS 在界面线程】');
        for (final app in _apps.keys) {
          setState(() => _progress = '${bg ? '后台' : '界面线程'}  ${_apps[app]}');
          out.writeln('\n${_apps[app]}');
          out.writeln('  ${await _load(app, bg)}');
          await Future<void>.delayed(const Duration(milliseconds: 300));
          timings.clear();
          final samples = await _script(app);
          await Future<void>.delayed(const Duration(milliseconds: 300));
          out.writeln('  操作 ${samples.length} 次（中位数 / P95 / 最大，ms）');
          out.writeln('    JS        ${_stats([for (final s in samples) s.jsUs])}');
          if (bg) out.writeln('    往返      ${_stats([for (final s in samples) s.roundTripUs])}');
          out.writeln('    解析      ${_stats([for (final s in samples) s.decodeUs])}');
          out.writeln('    到出帧    ${_stats([for (final s in samples) s.toFrameUs])}');
          out.writeln('    ${_frames(timings, budgetUs)}');
          if (app != 'counter') {
            await _load(app, bg);
            await Future<void>.delayed(const Duration(milliseconds: 300));
            timings.clear();
            await _scrollTest();
            await Future<void>.delayed(const Duration(milliseconds: 300));
            out.writeln('  滚动（JS 不参与）');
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
          final list = _need((n) => n.type == 'List', '列表');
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
            MiniRenderer(_busy ? (_, _) {} : _onEvent, controller: _scroll, bottomInset: 160).page(tree)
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
