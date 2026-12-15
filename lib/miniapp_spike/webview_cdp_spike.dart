/// 网页调试连接试验：在「设置 › 关于 › 调试」里进。
///
/// 写应用时要让模型在 App 自己的 WebView 里看学校网页，走 WebView 自带的 DevTools。前两轮
/// 真机试出：WebView 不在屏幕上时不出帧，调试协议截图卡住，靠出帧的脚本（动画、懒加载图片）
/// 也停着，页面有一块是白的。这一轮试另一种放法：整个浏览期间只有一个 WebView 部件，挂在
/// App 最上层，一直有一部分在屏幕上：
/// - 小窗：按屏幕大小排版，整体缩小放在右下角，只看不点；
/// - 贴边：小窗挪到屏幕右边外面，只露一小条；
/// - 面板：放大到接近全屏，可以滚、可以点；
/// 每种状态下看帧率、图片载入数，两种截图。结果可以复制。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../miniapp/browser/cdp.dart';

const _url = 'https://www.ruc.edu.cn/';

enum _Mode { mini, edge, panel }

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
  final _mode = ValueNotifier(_Mode.mini);
  OverlayEntry? _entry;
  InAppWebViewController? _controller;
  CdpSession? _session;
  var _busy = false;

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

  /// 第 1 项：开调试，把 WebView 以小窗挂到最上层，连上它，各项试一遍，再试网络。
  Future<void> _start() => _guard(() async {
        if (_entry != null) {
          _log('已经开过了', ok: false);
          return;
        }
        _log('—— 小窗 ——');
        final overlay = Overlay.of(context, rootOverlay: true);
        await _step('打开 WebView 调试', () => InAppWebViewController.setWebContentsDebuggingEnabled(true));
        final loaded = Completer<void>();
        final entry = OverlayEntry(
          builder: (_) => _Floating(
            mode: _mode,
            onCreated: (c) => _controller = c,
            onLoaded: () {
              if (!loaded.isCompleted) loaded.complete();
            },
          ),
        );
        _entry = entry;
        overlay.insert(entry);
        await _step('载入 $_url', () => loaded.future);
        final cdp = Cdp.self();
        final targets = await _step('列出页面', cdp.targets, describe: (t) => '${t.length} 个');
        if (targets == null || targets.isEmpty) return;
        final target = targets.firstWhere((t) => t.type == 'page', orElse: () => targets.first);
        final session = await _step('连上 ${target.id}', () => cdp.attach(target));
        if (session == null) return;
        _session = session;
        await Future<void>.delayed(const Duration(seconds: 2));
        await _probe('小窗');
        await _network(session);
      });

  Future<void> _switch(_Mode mode, String name) => _guard(() async {
        if (_entry == null) {
          _log('先点「开始」', ok: false);
          return;
        }
        _log('—— $name ——');
        _mode.value = mode;
        if (mode == _Mode.panel) {
          _log('现在可以在网页上上下滚、点一点，再点面板上的「收起」');
          await Future<void>.delayed(const Duration(seconds: 2));
          await _probe(name);
          return;
        }
        await Future<void>.delayed(const Duration(seconds: 2));
        await _probe(name);
      });

  /// 看页面活着没有：一秒内的帧数、图片载入了几张；再截两种图。
  Future<void> _probe(String when) async {
    final session = _session;
    if (session == null) {
      _log('$when：还没连上', ok: false);
      return;
    }
    await _step('$when 页面状态', () => session.send('Runtime.evaluate', {
          'expression': '''new Promise(done => {
              let frames = 0;
              const start = performance.now();
              const tick = () => { frames++; if (performance.now() - start < 1000) requestAnimationFrame(tick); };
              requestAnimationFrame(tick);
              setTimeout(() => {
                const imgs = [...document.images];
                done(JSON.stringify({w: innerWidth, h: innerHeight, visible: document.visibilityState,
                  fps: frames, imgs: imgs.filter(i => i.complete && i.naturalWidth > 0).length + '/' + imgs.length}));
              }, 1200);
            })''',
          'awaitPromise': true,
          'returnByValue': true,
        }), describe: (r) => '${(r['result'] as Map)['value']}');
    final shot = await _step('$when 调试协议截图', () => session.send('Page.captureScreenshot', {'format': 'jpeg', 'quality': 60}),
        describe: (r) => '${(r['data'] as String).length * 3 ~/ 4 ~/ 1024} KB', timeout: const Duration(seconds: 5));
    if (shot != null) _log('$when 调试协议的截图', image: base64.decode(shot['data'] as String));
    final controller = _controller;
    if (controller == null) return;
    final own = await _step('$when WebView 自己截图', () async {
      final bytes = await controller.takeScreenshot(
          screenshotConfiguration: ScreenshotConfiguration(compressFormat: CompressFormat.JPEG, quality: 60));
      if (bytes == null) throw StateError('返回空');
      return bytes;
    }, describe: (b) => '${b.length ~/ 1024} KB', timeout: const Duration(seconds: 5));
    if (own != null) _log('$when WebView 自己的截图', image: own);
  }

  /// 网络记录：每个请求一结束就取正文（上一轮试过可行，这轮在小窗里再看一次）。
  Future<void> _network(CdpSession session) async {
    final types = <String, String>{};
    final bodies = <Future<bool>>[];
    final sub = session.events.listen((e) {
      final id = e.params['requestId'] as String?;
      if (id == null) return;
      if (e.method == 'Network.responseReceived') {
        types[id] = e.params['type'] as String? ?? '';
      } else if (e.method == 'Network.loadingFinished' &&
          const {'Document', 'XHR', 'Fetch', 'Script'}.contains(types[id])) {
        bodies.add(session.send('Network.getResponseBody', {'requestId': id}).then((_) => true, onError: (Object _) => false));
      }
    });
    await _step('打开网络记录', () async {
      await session.send('Network.enable', {'maxTotalBufferSize': 100 << 20, 'maxResourceBufferSize': 20 << 20});
      await session.send('Page.enable');
    });
    await _step('重新载入并等载完', () async {
      final loaded = session.events.firstWhere((e) => e.method == 'Page.loadEventFired');
      await session.send('Page.reload');
      await loaded;
    });
    await Future<void>.delayed(const Duration(seconds: 1));
    await sub.cancel();
    final results = await Future.wait(bodies);
    final got = results.where((ok) => ok).length;
    _log('收到 ${types.length} 个响应；正文取到 $got、没取到 ${results.length - got}', ok: got == results.length);
  }

  /// 第 5 项：撤下 WebView、关掉调试，套接字应该没了。
  Future<void> _stop() => _guard(() async {
        _log('—— 关掉 ——');
        _entry?.remove();
        _entry = null;
        _controller = null;
        await _step('关闭 WebView 调试', () => InAppWebViewController.setWebContentsDebuggingEnabled(false));
        await Future<void>.delayed(const Duration(milliseconds: 500));
        try {
          final targets = await Cdp.self().targets();
          _log('关掉后仍列得出 ${targets.length} 个页面', ok: false);
        } on Object catch (e) {
          _log('关掉后连不上了（应该这样）：$e', ok: true);
        }
        _log('原来那条连接：${_session?.closed == true ? '已断开' : '还连着'}');
      });

  Future<void> _copy() async {
    final text = [for (final l in _lines) if (l.image == null) '${l.ok == null ? '' : l.ok! ? '✓ ' : '✗ '}${l.text}']
        .join('\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已复制')));
  }

  @override
  void dispose() {
    unawaited(_session?.close());
    _entry?.remove();
    _mode.dispose();
    unawaited(InAppWebViewController.setWebContentsDebuggingEnabled(false));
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
                FilledButton(onPressed: _busy ? null : () => _switch(_Mode.edge, '贴边'), child: const Text('2 贴边')),
                FilledButton(onPressed: _busy ? null : () => _switch(_Mode.panel, '面板'), child: const Text('3 展开')),
                FilledButton(onPressed: _busy ? null : () => _switch(_Mode.mini, '收回小窗'), child: const Text('4 收回')),
                FilledButton(onPressed: _busy ? null : _stop, child: const Text('5 关掉')),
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

/// 挂在最上层的那一个 WebView：按屏幕宽、面板高排版，小窗与贴边时整体缩小，面板时原大。
/// 三种状态是同一个部件换位置和缩放，WebView 本身不卸下。
class _Floating extends StatelessWidget {
  const _Floating({required this.mode, required this.onCreated, required this.onLoaded});

  final ValueNotifier<_Mode> mode;
  final ValueChanged<InAppWebViewController> onCreated;
  final VoidCallback onLoaded;

  static const _miniScale = 0.32;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    const bar = 48.0;
    final pageHeight = screen.height * 0.88 - bar;
    final web = InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(_url)),
      // 面板里竖着滑要交给网页，不让外面的手势抢走。
      gestureRecognizers: {Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new)},
      onWebViewCreated: onCreated,
      onLoadStop: (_, _) => onLoaded(),
    );
    return ValueListenableBuilder(
      valueListenable: mode,
      builder: (context, mode, child) {
        final panel = mode == _Mode.panel;
        final scale = panel ? 1.0 : _miniScale;
        final width = screen.width * scale;
        final height = (pageHeight + bar) * scale;
        final left = switch (mode) {
          _Mode.panel => 0.0,
          _Mode.mini => screen.width - width - 12,
          _Mode.edge => screen.width - 16,
        };
        final top = panel ? screen.height - height : screen.height - height - padding.bottom - 24;
        return Positioned(
          left: left,
          top: top,
          width: width,
          height: height,
          child: Material(
            elevation: 8,
            clipBehavior: Clip.antiAlias,
            borderRadius: BorderRadius.circular(panel ? 16 : 10),
            child: FittedBox(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: screen.width,
                height: pageHeight + bar,
                child: Column(
                  children: [
                    SizedBox(
                      height: bar,
                      child: Row(
                        children: [
                          const SizedBox(width: 16),
                          const Expanded(child: Text('网页')),
                          if (panel)
                            TextButton(onPressed: () => this.mode.value = _Mode.mini, child: const Text('收起')),
                        ],
                      ),
                    ),
                    // 小窗与贴边只看不点。
                    Expanded(child: IgnorePointer(ignoring: !panel, child: child)),
                  ],
                ),
              ),
            ),
          ),
        );
      },
      child: web,
    );
  }
}
