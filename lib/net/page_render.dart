import 'dart:async';
import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// 在不可见的 WebView 里打开一页，等页面上的脚本把内容画出来，交回画好以后的整页
/// HTML 与最后落在的地址。
///
/// 给内容由脚本生成的页面用（前端路由页、先出空壳再请求数据的列表页）：直接取回来
/// 的 HTML 里没有字，要像浏览器一样跑一遍脚本才有。WebView 与应用里的浏览器共用
/// Cookie，校外经 WebVPN 的网关凭据也在其中。
///
/// 页面加载完以后每半秒看一次正文的字数，有字且连着两次不变就算画完；脚本一直在
/// 改（轮播、计时）的页面最多再等 [settle]。先画出菜单、过一会儿才有内容的页面，给出内容的
/// 选择器 [until]：见到它就开始看，不等图片、统计脚本等加载完；加载完还没有就再等 [settle]。不加载图片。[userAgent] 不给时用 WebView 自己的。
Future<({Uri url, String html})> renderPage(
  Uri url, {
  Duration timeout = const Duration(seconds: 20),
  Duration settle = const Duration(seconds: 8),
  String? userAgent,
  bool Function(Uri url)? allow,
  String? until,
}) async {
  final loaded = Completer<void>();
  final headless = HeadlessInAppWebView(
    initialUrlRequest: URLRequest(url: WebUri(url.toString())),
    initialSettings: InAppWebViewSettings(
      javaScriptEnabled: true,
      blockNetworkImage: true,
      mediaPlaybackRequiresUserGesture: true,
      userAgent: userAgent,
      thirdPartyCookiesEnabled: allow == null,
      useShouldOverrideUrlLoading: allow != null,
    ),
    shouldOverrideUrlLoading: allow == null
        ? null
        : (_, action) async {
            final next = action.request.url?.uriValue;
            if (next == null || next.scheme == 'about' || allow(next)) return NavigationActionPolicy.ALLOW;
            if (action.isForMainFrame && !loaded.isCompleted) {
              loaded.completeError(StateError('$url 要跳去 ${next.host}，不打开'));
            }
            return NavigationActionPolicy.CANCEL;
          },
    onLoadStop: (_, _) {
      if (!loaded.isCompleted) loaded.complete();
    },
    onReceivedError: (_, request, error) {
      if (request.isForMainFrame == true && !loaded.isCompleted) {
        loaded.completeError(StateError('打不开 $url：${error.description}'));
      }
    },
  );
  // 页面自己的脚本卡住时，查它的正文会一直没有回音，所以整件事也有时限。
  Future<({Uri url, String html})> read() async {
    await headless.run();
    final controller = headless.webViewController ?? (throw StateError('WebView 没有起来'));
    await (until == null ? loaded.future : Future.any([loaded.future, _shown(controller, until, loaded)]))
        .timeout(timeout);
    final deadline = DateTime.now().add(settle);
    var last = -1;
    while (DateTime.now().isBefore(deadline)) {
      final n = await controller.evaluateJavascript(
        source: until == null
            ? 'document.body ? document.body.innerText.length : 0'
            : 'document.querySelector(${jsonEncode(until)}) ? document.body.innerText.length : 0',
      );
      final length = n is num ? n.toInt() : 0;
      if (length > 0 && length == last) break;
      last = length;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final html = await controller.evaluateJavascript(source: 'document.documentElement.outerHTML');
    final at = await controller.getUrl();
    return (url: at == null ? url : Uri.parse(at.toString()), html: html is String ? html : '');
  }

  try {
    return await read().timeout(timeout + settle + const Duration(seconds: 2));
  } finally {
    if (!loaded.isCompleted) loaded.complete();
    await headless.dispose();
  }
}

/// 等到页面里出现 [selector]，或 [loaded] 已有结果为止。
Future<void> _shown(InAppWebViewController controller, String selector, Completer<void> loaded) async {
  while (!loaded.isCompleted) {
    final found = await controller.evaluateJavascript(
      source: '!!document.querySelector(${jsonEncode(selector)})',
    );
    if (found == true) return;
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  await loaded.future;
}
