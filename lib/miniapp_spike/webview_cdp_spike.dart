/// 网页调试连接试验：在「设置 › 关于 › 调试」里进。
///
/// 写应用时要让模型在 App 自己的 WebView 里看学校网页，走 WebView 自带的 DevTools。前几轮
/// 真机试出：WebView 不在屏幕上就不出帧，靠出帧的脚本（动画、懒加载图片）停着；App 切到后台
/// 一样会停。这一轮把 WebView 放到 App 自己建的一块看不见的屏幕（私有虚拟屏幕）上，见
/// android/.../WebSpike.kt：
/// - 小窗显示那块屏幕的实时画面，点它展开面板；
/// - 面板里是原生视图，WebView 挪进来，可以滚、可以打字，收起时挪回去；
/// - App 切到后台再回来，这里给出后台期间每秒的帧数、定时器间隔、图片载入，以及后台第 15 秒
///   截的三种图。可以开着前台服务再试一次。
/// 结果可以复制。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/live_status.dart';
import '../miniapp/browser/cdp.dart';
import '../reminders/reminder_plan.dart';
import '../ui/live_updates.dart';

const _url = 'https://www.ruc.edu.cn/';
const _channel = MethodChannel('rucgo/web_spike');
const _liveKey = 990001;

/// 每秒记一条：[时间, 这一秒的帧数, 离上一条多少毫秒, 可见性首字母, 已载入图片, 图片总数]。
const _probeScript = '''(() => {
  if (window.__probe) return 'again';
  const log = [];
  let frames = 0;
  (function tick() { frames++; requestAnimationFrame(tick); })();
  let last = Date.now();
  setInterval(() => {
    const now = Date.now();
    const imgs = [...document.images];
    log.push([now, frames, now - last, document.visibilityState[0],
      imgs.filter(i => i.complete && i.naturalWidth > 0).length, imgs.length]);
    frames = 0;
    last = now;
    if (log.length > 900) log.shift();
  }, 1000);
  window.__probe = log;
  return 'ok';
})()''';

class WebviewCdpSpikePage extends StatefulWidget {
  const WebviewCdpSpikePage({super.key});

  @override
  State<WebviewCdpSpikePage> createState() => _WebviewCdpSpikePageState();
}

class _Line {
  _Line(this.text, {this.ok, this.image});

  final String text;
  final bool? ok;
  final Uint8List? image;
}

class _WebviewCdpSpikePageState extends State<WebviewCdpSpikePage> {
  final _lines = <_Line>[];
  final _panelOpen = ValueNotifier(false);
  late final AppLifecycleListener _life;
  OverlayEntry? _mini;
  int? _texture;
  Size? _page;
  CdpSession? _session;
  Completer<void>? _loaded;
  var _busy = false;
  // 开着前台服务时记下拿到它的容器，撤页面时用来关。
  ProviderContainer? _foreground;

  // 切到后台那一刻。
  int? _hiddenAt;
  int? _framesAtHide;
  Timer? _bgShots;

  @override
  void initState() {
    super.initState();
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'loaded':
          if (_loaded case final c? when !c.isCompleted) c.complete();
        case 'moved':
          _log('WebView 已挪到${call.arguments == 'panel' ? '面板' : '虚拟屏幕'}');
      }
    });
    _life = AppLifecycleListener(onHide: _hidden, onShow: _shown);
  }

  void _log(String text, {bool? ok, Uint8List? image}) {
    if (!mounted) return;
    setState(() => _lines.add(_Line(text, ok: ok, image: image)));
  }

  /// 跑一步：记下用时，出错只记下来、不中断后面的。
  Future<T?> _step<T>(String name, Future<T> Function() run,
      {String Function(T value)? describe, Duration timeout = const Duration(seconds: 15)}) async {
    final watch = Stopwatch()..start();
    try {
      final value = await run().timeout(timeout);
      _log('$name：${describe?.call(value) ?? '好'}（${watch.elapsedMilliseconds} ms）', ok: true);
      return value;
    } on Object catch (e) {
      _log('$name：失败 $e（${watch.elapsedMilliseconds} ms）', ok: false);
      return null;
    }
  }

  Future<void> _guard(Future<void> Function() run) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await run();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 在 WebView 里跑一段脚本。安卓把返回值编成 JSON 字符串交回来。
  Future<Object?> _eval(String js) async {
    final raw = await _channel.invokeMethod<String>('eval', js);
    return raw == null ? null : jsonDecode(raw);
  }

  Future<Map<String, Object?>> _state() async =>
      (await _channel.invokeMapMethod<String, Object?>('state')) ?? const {};

  /// 第 1 项：建虚拟屏幕、放 WebView、载入，挂上小窗，连上调试，前台先量一次。
  Future<void> _start() => _guard(() async {
        if (_texture != null) {
          _log('已经开过了', ok: false);
          return;
        }
        _log('—— 开始 ——');
        final overlay = Overlay.of(context, rootOverlay: true);
        final media = MediaQuery.of(context);
        final dpr = media.devicePixelRatio;
        // 虚拟屏幕和面板一样大，WebView 挪来挪去排版不变。
        final page = Size(media.size.width, media.size.height - media.padding.top - kToolbarHeight);
        _page = page;
        _loaded = Completer<void>();
        final started = await _step(
          '建虚拟屏幕并载入 $_url',
          () async => (await _channel.invokeMapMethod<String, Object?>('start', {
            'url': _url,
            'width': (page.width * dpr).round(),
            'height': (page.height * dpr).round(),
            'dpi': (dpr * 160).round(),
          }))!,
          describe: (r) => '屏幕状态 ${r['displayState']}（2 是亮着），'
              '${r['windowContext'] == true ? '用窗口上下文' : '系统低于安卓 11，直接加窗口'}',
        );
        if (started == null) return;
        _texture = (started['texture']! as num).toInt();
        final entry = OverlayEntry(builder: (_) => _Mini(texture: _texture!, page: page, hidden: _panelOpen, onTap: _openPanel));
        _mini = entry;
        overlay.insert(entry);
        await _channel.invokeMethod<void>('show', true);
        await _step('等网页载完', () => _loaded!.future, timeout: const Duration(seconds: 20));
        await _step('装上计帧脚本', () => _eval(_probeScript), describe: (r) => '$r');

        final cdp = Cdp.self();
        final targets = await _step('列出页面', cdp.targets, describe: (t) => '${t.length} 个');
        final target = targets?.where((t) => t.type == 'page' && t.url.contains('ruc.edu.cn')).firstOrNull;
        if (target == null) {
          _log('没找到这个网页的调试目标', ok: false);
        } else {
          _session = await _step('连上 ${target.id}', () => cdp.attach(target));
        }
        await Future<void>.delayed(const Duration(seconds: 3));
        await _recent('前台小窗');
        await _shots('前台小窗');
        _log('现在切到别的 App，待 30 秒再回来，这里会给出后台期间的结果。'
            '之后可以点「前台服务」开着再试一次，也可以点小窗或「展开」试面板。');
      });

  /// 最近几秒的计帧记录。
  Future<void> _recent(String when) async {
    await _step('$when 最近 3 秒', () async {
      final raw = await _eval('JSON.stringify((window.__probe || []).slice(-3))');
      final entries = (jsonDecode(raw! as String) as List).cast<List<dynamic>>();
      return entries.map((e) => '${e[1]}帧/${e[2]}ms/${e[3]}/图${e[4]}之${e[5]}').join('，');
    }, describe: (s) => s);
  }

  /// 三种截图：虚拟屏幕最近一帧、WebView 自己画、调试协议。
  Future<void> _shots(String when) async {
    final display = await _step('$when 虚拟屏幕截图', () async {
      final bytes = await _channel.invokeMethod<Uint8List>('displayShot');
      if (bytes == null) throw StateError('没有帧（画面正进小窗时这里取不到新的）');
      return bytes;
    }, describe: (b) => '${b.length ~/ 1024} KB', timeout: const Duration(seconds: 5));
    if (display != null) _log('$when 虚拟屏幕的截图', image: display);
    final draw = await _step('$when WebView 自己截图', () async {
      final bytes = await _channel.invokeMethod<Uint8List>('drawShot');
      if (bytes == null) throw StateError('返回空');
      return bytes;
    }, describe: (b) => '${b.length ~/ 1024} KB', timeout: const Duration(seconds: 5));
    if (draw != null) _log('$when WebView 自己的截图', image: draw);
    final session = _session;
    if (session == null) return;
    final shot = await _step('$when 调试协议截图', () => session.send('Page.captureScreenshot', {'format': 'jpeg', 'quality': 60}),
        describe: (r) => '${(r['data'] as String).length * 3 ~/ 4 ~/ 1024} KB', timeout: const Duration(seconds: 5));
    if (shot != null) _log('$when 调试协议的截图', image: base64.decode(shot['data'] as String));
  }

  void _hidden() {
    if (_texture == null || _panelOpen.value || _hiddenAt != null) return;
    _hiddenAt = DateTime.now().millisecondsSinceEpoch;
    unawaited(() async {
      await _channel.invokeMethod<void>('show', false);
      _framesAtHide = (await _state())['sinkFrames'] as int?;
    }());
    _bgShots = Timer(const Duration(seconds: 15), () async {
      _log('—— 后台第 15 秒 ——');
      final state = await _state();
      _log('虚拟屏幕状态 ${state['displayState']}，到现在共收到 ${state['sinkFrames']} 帧');
      await _shots('后台');
    });
  }

  Future<void> _shown() async {
    final from = _hiddenAt;
    if (from == null) return;
    _hiddenAt = null;
    _bgShots?.cancel();
    final to = DateTime.now().millisecondsSinceEpoch;
    final seconds = (to - from) / 1000;
    final state = await _state();
    if (!_panelOpen.value) await _channel.invokeMethod<void>('show', true);
    _log('—— 回到前台：后台 ${seconds.toStringAsFixed(0)} 秒${_foreground != null ? '（前台服务开着）' : '（没开前台服务）'} ——');
    final frames = (state['sinkFrames'] as int? ?? 0) - (_framesAtHide ?? 0);
    _log('虚拟屏幕后台期间收到 $frames 帧，平均每秒 ${(frames / seconds).toStringAsFixed(1)}', ok: frames > 0);
    try {
      final raw = await _eval('JSON.stringify((window.__probe || []).filter(e => e[0] > $from && e[0] <= $to))');
      final entries = (jsonDecode(raw! as String) as List).cast<List<dynamic>>();
      if (entries.isEmpty) {
        _log('后台期间计帧脚本一条都没记（定时器没跑）', ok: false);
        return;
      }
      final fps = [for (final e in entries) (e[1] as num).toInt()];
      final gaps = [for (final e in entries) (e[2] as num).toInt()];
      final visible = {for (final e in entries) e[3]}.join('/');
      final avg = fps.reduce((a, b) => a + b) / fps.length;
      final minFps = fps.reduce((a, b) => a < b ? a : b);
      final maxGap = gaps.reduce((a, b) => a > b ? a : b);
      _log('脚本记了 ${entries.length} 条（应有约 ${seconds.round()} 条）；每秒帧数平均 ${avg.toStringAsFixed(1)}、最少 $minFps；'
          '定时器最长隔 $maxGap ms；可见性 $visible；图片 ${entries.first[4]}→${entries.last[4]}（共 ${entries.last[5]}）',
          ok: minFps > 0 && maxGap < 3000);
    } on Object catch (e) {
      _log('读后台记录失败：$e', ok: false);
    }
  }

  /// 面板：推一个全屏页，里面是原生视图，WebView 挪进去。
  Future<void> _openPanel() async {
    final page = _page;
    if (page == null || _panelOpen.value || _busy) return;
    _log('—— 面板 ——');
    final navigator = Navigator.of(context);
    _panelOpen.value = true;
    await _channel.invokeMethod<void>('show', false);
    final measured = Future<void>.delayed(const Duration(seconds: 3), () => _recent('面板里'));
    _log('在网页上上下滚、点一点；找个搜索框打几个字，看键盘和输入正不正常，再点「收起」。');
    await navigator.push(MaterialPageRoute<void>(builder: (_) => _Panel(page: page)));
    await measured;
    _panelOpen.value = false;
    await _channel.invokeMethod<void>('show', true);
    await Future<void>.delayed(const Duration(seconds: 3));
    await _recent('挪回虚拟屏幕后');
    final state = await _state();
    _log('WebView 现在在 ${state['where']}', ok: state['where'] == 'virtual');
  }

  Future<void> _toggleForeground() async {
    final container = ProviderScope.containerOf(context, listen: false);
    final live = container.read(liveChannelProvider);
    if (_foreground != null) {
      await live.end(_liveKey);
      _foreground = null;
      _log('前台服务：关了');
    } else {
      await live.show(const LiveNote(
        key: _liveKey,
        title: '网页调试试验',
        text: '开着前台服务，App 在后台也不会被冻住',
        target: OpenTimetable(),
        indeterminate: true,
      ));
      _foreground = container;
      _log('前台服务：开了（通知栏应有一条「网页调试试验」）。现在切到后台再试一次。');
    }
    if (mounted) setState(() {});
  }

  /// 撤掉一切、关掉调试，套接字应该没了。
  Future<void> _stop() => _guard(() async {
        _log('—— 关掉 ——');
        _mini?.remove();
        _mini = null;
        _texture = null;
        await _session?.close();
        _session = null;
        await _step('撤下虚拟屏幕和 WebView', () => _channel.invokeMethod<void>('stop'));
        await Future<void>.delayed(const Duration(milliseconds: 500));
        try {
          final targets = await Cdp.self().targets();
          _log('关掉后仍列得出 ${targets.length} 个页面', ok: false);
        } on Object catch (e) {
          _log('关掉后连不上了（应该这样）：$e', ok: true);
        }
      });

  Future<void> _copy() async {
    final text = [for (final l in _lines) if (l.image == null) '${l.ok == null ? '' : l.ok! ? '✓ ' : '✗ '}${l.text}']
        .join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已复制')));
  }

  @override
  void dispose() {
    _life.dispose();
    _bgShots?.cancel();
    _channel.setMethodCallHandler(null);
    unawaited(_session?.close());
    _mini?.remove();
    _panelOpen.dispose();
    unawaited(_channel.invokeMethod<void>('stop'));
    if (_foreground case final container?) unawaited(container.read(liveChannelProvider).end(_liveKey));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('网页调试连接试验')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(onPressed: _busy ? null : _start, child: const Text('1 开始')),
                FilledButton(onPressed: _busy ? null : _openPanel, child: const Text('2 展开')),
                FilledButton(
                  onPressed: _toggleForeground,
                  child: Text(_foreground != null ? '3 关前台服务' : '3 开前台服务'),
                ),
                FilledButton(onPressed: _busy ? null : _stop, child: const Text('4 关掉')),
                OutlinedButton(onPressed: _copy, child: const Text('复制结果')),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 240),
              children: [
                for (final l in _lines)
                  if (l.image case final image?)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Align(alignment: Alignment.centerLeft, child: Image.memory(image, height: 220)),
                    )
                  else
                    Text(
                      '${l.ok == null ? '' : l.ok! ? '✓ ' : '✗ '}${l.text}',
                      style: TextStyle(color: l.ok == false ? Colors.red : null),
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 右下角的小窗：虚拟屏幕的实时画面（Flutter 纹理），点它展开面板。面板开着时藏起来。
class _Mini extends StatelessWidget {
  const _Mini({required this.texture, required this.page, required this.hidden, required this.onTap});

  final int texture;
  final Size page;
  final ValueListenable<bool> hidden;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final width = screen.width * 0.32;
    final height = width * page.height / page.width;
    return ValueListenableBuilder(
      valueListenable: hidden,
      builder: (context, hidden, child) => hidden ? const SizedBox.shrink() : child!,
      child: Stack(
        children: [
          Positioned(
            right: 12,
            bottom: padding.bottom + 24,
            width: width,
            height: height,
            child: GestureDetector(
              onTap: onTap,
              child: Material(
                elevation: 8,
                clipBehavior: Clip.antiAlias,
                borderRadius: BorderRadius.circular(10),
                child: Texture(textureId: texture),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 面板：和虚拟屏幕一样大的原生视图，建出来时 WebView 挪进来，退出时挪回去。
class _Panel extends StatelessWidget {
  const _Panel({required this.page});

  final Size page;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('网页'),
        actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('收起'))],
      ),
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(
          size: page,
          child: AndroidView(
            viewType: 'rucgo/web_spike_panel',
            // 竖着滑交给网页，不让外面的手势抢走。
            gestureRecognizers: {Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new)},
          ),
        ),
      ),
    );
  }
}
