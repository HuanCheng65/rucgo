/// 网页调试连接试验：在「设置 › 关于 › 调试」里进。
///
/// 写应用时要让模型在 App 自己的 WebView 里看学校网页，走 WebView 自带的 DevTools。这页在
/// 真机上把要用到的几件事各试一遍，结果可以复制：
/// 1. 打开 WebView 调试后，本进程的 DevTools 套接字连得上，列得出页面；
/// 2. 没显示出来的 WebView（headless）也能跑脚本、抓网络响应、截图；
/// 3. 同一个 WebView 挪到界面上显示，再收起来，连接还在、截图照常；
/// 4. 关掉调试后套接字没了。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../miniapp/browser/cdp.dart';

const _url = 'https://www.ruc.edu.cn/';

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
  final _keepAlive = InAppWebViewKeepAlive();
  HeadlessInAppWebView? _headless;
  CdpSession? _session;
  var _busy = false;

  void _log(String text, {bool? ok, Uint8List? image}) {
    if (!mounted) return;
    setState(() => _lines.add(_Line(text, ok: ok, image: image)));
  }

  /// 跑一步：记下用时，出错只记下来、不中断后面的。
  Future<T?> _step<T>(String name, Future<T> Function() run, {String Function(T value)? describe}) async {
    final watch = Stopwatch()..start();
    try {
      final value = await run().timeout(const Duration(seconds: 15));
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

  /// 第 1、2 项：开调试、开一个不显示的 WebView、连上它，跑脚本、抓响应、截图。
  Future<void> _start() => _guard(() async {
        _log('—— 不显示的 WebView ——');
        await _step('打开 WebView 调试', () => InAppWebViewController.setWebContentsDebuggingEnabled(true));
        final loaded = Completer<void>();
        final headless = HeadlessInAppWebView(
          initialUrlRequest: URLRequest(url: WebUri(_url)),
          initialSize: const Size(412, 915),
          onLoadStop: (_, _) {
            if (!loaded.isCompleted) loaded.complete();
          },
        );
        _headless = headless;
        await _step('开 WebView 并载入 $_url', () async {
          await headless.run();
          await loaded.future;
        });
        final cdp = Cdp.self();
        final targets = await _step('列出页面', cdp.targets, describe: (t) => '${t.length} 个：${t.join('；')}');
        if (targets == null || targets.isEmpty) return;
        final target = targets.firstWhere((t) => t.url.startsWith(_url), orElse: () => targets.first);
        final session = await _step('连上 ${target.id}', () => cdp.attach(target));
        if (session == null) return;
        _session = session;
        await _probe('不显示时');
        await _network(session);
      });

  /// 跑一段脚本、截一张图。
  Future<void> _probe(String when) async {
    final session = _session;
    if (session == null) {
      _log('$when：还没连上，先点「开始」', ok: false);
      return;
    }
    await _step('$when 跑脚本', () => session.send('Runtime.evaluate', {
          'expression': 'JSON.stringify({title: document.title, w: innerWidth, h: innerHeight, '
              'visible: document.visibilityState, links: document.links.length})',
          'returnByValue': true,
        }), describe: (r) => '${(r['result'] as Map)['value']}');
    final shot = await _step('$when 截图', () => session.send('Page.captureScreenshot', {'format': 'jpeg', 'quality': 60}),
        describe: (r) => '${(r['data'] as String).length * 3 ~/ 4 ~/ 1024} KB');
    if (shot != null) _log('$when 的截图', image: base64.decode(shot['data'] as String));
  }

  /// 打开网络记录，重新载入，看抓不抓得到页面本身的响应正文。
  Future<void> _network(CdpSession session) async {
    final responses = <String, String>{};
    String? document;
    final sub = session.events.listen((e) {
      if (e.method != 'Network.responseReceived') return;
      final id = e.params['requestId'] as String;
      responses[id] = (e.params['response'] as Map)['url'] as String;
      if (e.params['type'] == 'Document') document ??= id;
    });
    await _step('打开网络记录', () async {
      await session.send('Network.enable');
      await session.send('Page.enable');
    });
    await _step('重新载入并等载完', () async {
      final loaded = session.events.firstWhere((e) => e.method == 'Page.loadEventFired');
      await session.send('Page.reload');
      await loaded;
    });
    await sub.cancel();
    _log('收到 ${responses.length} 个响应', ok: responses.isNotEmpty);
    final doc = document;
    if (doc == null) {
      _log('没认出页面本身那个响应', ok: false);
      return;
    }
    await _step('取页面响应正文', () => session.send('Network.getResponseBody', {'requestId': doc}),
        describe: (r) => '${(r['body'] as String).length} 字，开头：${(r['body'] as String).trim().split('\n').first}');
  }

  /// 第 3 项：把同一个 WebView 显示出来，在上面试，再收起来试。
  Future<void> _show() => _guard(() async {
        final headless = _headless;
        if (headless == null) {
          _log('先点「开始」', ok: false);
          return;
        }
        _log('—— 显示出来 ——');
        final sheet = showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (_) => SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.85,
            child: InAppWebView(headlessWebView: headless, keepAlive: _keepAlive),
          ),
        );
        await Future<void>.delayed(const Duration(seconds: 2));
        await _probe('显示时');
        _log('现在可以在网页上点一点、滚一滚，然后下滑收起');
        await sheet;
        await Future<void>.delayed(const Duration(seconds: 1));
        _log('—— 收起以后 ——');
        await _probe('收起后');
      });

  /// 再显示一次（收起后同一个 WebView 还在不在）。
  Future<void> _showAgain() => _guard(() async {
        _log('—— 再显示一次 ——');
        final sheet = showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (_) => SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.85,
            child: InAppWebView(keepAlive: _keepAlive),
          ),
        );
        await Future<void>.delayed(const Duration(seconds: 2));
        await _probe('再显示时');
        await sheet;
      });

  /// 第 4 项：关掉调试，套接字应该没了。
  Future<void> _stop() => _guard(() async {
        _log('—— 关掉调试 ——');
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
    unawaited(_headless?.dispose());
    unawaited(InAppWebViewController.disposeKeepAlive(_keepAlive));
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
                FilledButton(onPressed: _busy ? null : _show, child: const Text('2 显示网页')),
                FilledButton(onPressed: _busy ? null : _showAgain, child: const Text('3 再显示一次')),
                FilledButton(onPressed: _busy ? null : _stop, child: const Text('4 关掉调试')),
                OutlinedButton(onPressed: _copy, child: const Text('复制结果')),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(8),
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
