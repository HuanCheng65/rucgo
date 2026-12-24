import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../debug/proxy_log.dart';
import '../webvpn_pass.dart';
import 'browser_actions.dart';
import 'tabs.dart';
import 'web_error.dart';

/// 一个标签页的网页。
///
/// 带着标签页的保活凭据：离开界面树时原生页面留着，下次接上，不重新加载。
class TabView extends ConsumerStatefulWidget {
  const TabView({super.key, required this.tab, required this.browser});

  final BrowserTab tab;
  final BrowserTabs browser;

  @override
  ConsumerState<TabView> createState() => _TabViewState();
}

class _TabViewState extends ConsumerState<TabView> {
  final _webVpn = WebVpnPass();

  BrowserTab get _tab => widget.tab;

  late final _find = FindInteractionController(
    onFindResultReceived: (controller, active, total, done) =>
        _tab.findResult.value = (active, total),
  );

  @override
  void initState() {
    super.initState();
    _tab.find = _find;
  }

  @override
  void dispose() {
    if (identical(_tab.find, _find)) _tab.find = null;
    if (Platform.isAndroid) {
      // 标签页离开界面树（收起成浮窗或切到别的标签）时暂停原生 WebView 渲染与 JS 定时器，
      // 再次接上保活页面时在 onWebViewCreated 里恢复，降低后台功耗。
      unawaited(_tab.controller?.pause().catchError((Object _) {}));
    }
    _find.dispose();
    super.dispose();
  }

  /// 正在加载的主页面的主机名。证书出错的回调不说是不是主页面，拿它来比。
  String? _loadingHost;

  Future<void> _syncHistory(InAppWebViewController controller) async {
    final history = await controller.getCopyBackForwardList();
    if (!mounted || _tab.disposed) return;
    final forward = await controller.canGoForward();
    if (!mounted || _tab.disposed) return;
    final index = history?.currentIndex;
    if (index == null) return;
    _tab.update(historyIndex: index, canGoForward: forward);
  }

  @override
  Widget build(BuildContext context) {
    final tab = _tab;
    return Listener(
      onPointerDown: (_) => tab.touched = true,
      child: InAppWebView(
        keepAlive: tab.keepAlive,
        findInteractionController: _find,
        // 新窗口只在第一次接上时用编号；被挤出保活名额、重新建页时就按地址加载。
        windowId: tab.pendingWindow,
        initialUrlRequest: tab.pendingWindow == null
            ? URLRequest(url: WebUri(tab.url.toString()))
            : null,
        initialSettings: InAppWebViewSettings(
          // 用纹理合成而不是混合合成：混合合成下原生页面不经过 Flutter 的画面，
          // 浮在它上面的液态玻璃取不到背后的内容，只剩一层平涂的颜色。
          useHybridComposition: false,
          // 安卓上这两个开关才让捏合缩放真正生效；缩放按钮不显示。
          supportZoom: true,
          builtInZoomControls: true,
          displayZoomControls: false,
          useWideViewPort: true,
          loadWithOverviewMode: true,
          useOnDownloadStart: true,
          useShouldOverrideUrlLoading: true,
          // 让 target=_blank 与 window.open 交给 onCreateWindow，开成新标签页。
          supportMultipleWindows: true,
          javaScriptCanOpenWindowsAutomatically: true,
        ),
        onWebViewCreated: (controller) async {
          final reattached = tab.alive;
          tab
            ..controller = controller
            ..alive = true
            ..pendingWindow = null;
          if (Platform.isAndroid) {
            unawaited(controller.resume().catchError((Object _) {}));
          }
          // 接上保活的页面时，它在界面外的这段时间里可能还在加载、跳转，回调没有
          // 送到这边；从页面本身把地址、标题、进度、历史补回来。
          if (reattached) {
            final url = await controller.getUrl();
            final title = await controller.getTitle();
            final loading = await controller.isLoading();
            if (!mounted || tab.disposed) return;
            tab.update(
              url: url == null ? null : Uri.parse(url.toString()),
              title: title,
              progress: loading ? 0.5 : 1,
            );
            await _syncHistory(controller);
          }
        },
        onLoadStart: (controller, url) {
          _loadingHost = url?.host;
          if (url != null) {
            tab.update(url: Uri.parse(url.toString()), progress: 0);
          }
          tab.error = null;
        },
        onProgressChanged: (controller, progress) =>
            tab.update(progress: progress / 100),
        onTitleChanged: (controller, title) => tab.update(title: title),
        onUpdateVisitedHistory: (controller, url, isReload) async {
          if (url != null) tab.update(url: Uri.parse(url.toString()));
          await _syncHistory(controller);
        },
        onLoadStop: (controller, url) async {
          if (!mounted || tab.disposed) return;
          tab.update(progress: 1);
          await _webVpn.onLoadStop(controller, url);
          if (!mounted || tab.disposed) return;
          await _syncHistory(controller);
          if (!mounted || tab.disposed) return;
          await controller.evaluateJavascript(source: _unlockZoom);
          if (url != null) await noteProxyPage(controller, Uri.parse('$url'));
        },
        onReceivedError: (controller, request, error) {
          if (request.isForMainFrame != true) return;
          tab
            ..update(progress: 1)
            ..error = WebError.fromDescription(error.description);
        },
        onReceivedServerTrustAuthRequest: (controller, challenge) async {
          // 证书不对一律不放行，与系统浏览器一样。安卓在这里拒绝以后不再报
          // onReceivedError，主页面就停在白屏上，所以自己记下错误。
          if (challenge.protectionSpace.host == _loadingHost) {
            tab
              ..update(progress: 1)
              ..error = WebError(
                WebErrorKind.insecure,
                'SSL_ERROR_${challenge.protectionSpace.sslError?.code?.toNativeValue()}',
              );
          }
          return ServerTrustAuthResponse(
            action: ServerTrustAuthResponseAction.CANCEL,
          );
        },
        shouldOverrideUrlLoading: (controller, action) async {
          final url = action.request.url;
          if (url == null || webSchemes.contains(url.scheme)) {
            return NavigationActionPolicy.ALLOW;
          }
          if (context.mounted) {
            await openExternal(context, Uri.parse(url.toString()));
          }
          return NavigationActionPolicy.CANCEL;
        },
        onCreateWindow: (controller, action) async {
          final url = action.request.url;
          widget.browser.openWindow(
            action.windowId,
            // 先开一个空白窗口、再往里写内容的脚本，给的地址是空的。
            Uri.parse(url?.toString() ?? 'about:blank'),
          );
          return true;
        },
        onCloseWindow: (controller) {
          if (!mounted) return;
          if (widget.browser.tabs.length == 1) {
            Navigator.of(context).pop();
          } else {
            widget.browser.close(tab);
          }
        },
        onDownloadStarting: (controller, request) async {
          final referer = await _downloadReferer(controller, request.url);
          if (!context.mounted) return null;
          await downloadFile(
            context,
            ref,
            Uri.parse(request.url.toString()),
            request.suggestedFilename,
            mimeType: request.mimeType,
            referer: referer,
          );
          return null;
        },
        onLongPressHitTestResult: (controller, hit) =>
            onLongPress(context, ref, controller, hit),
      ),
    );
  }
}

/// 点下载的那一页。下载在新窗口里打开时，那个窗口自己还没有页面，用它记着的来源页。
Future<Uri?> _downloadReferer(InAppWebViewController controller, WebUri download) async {
  final page = await controller.evaluateJavascript(source: 'location.href');
  if (page is String && page.startsWith('http') && page != '$download') return Uri.tryParse(page);
  final opener = await controller.evaluateJavascript(source: 'document.referrer');
  return opener is String && opener.isNotEmpty ? Uri.tryParse(opener) : null;
}

/// 留在 WebView 里自己处理的地址类型。其余的（支付宝、微信、电话）交给系统。
const webSchemes = {
  'http',
  'https',
  'about',
  'data',
  'blob',
  'javascript',
  'file',
};

/// 解开页面对缩放的锁定。
///
/// 研究生系统这类页面写死了 `user-scalable=no`，而它在 390px 视口下横向撑到
/// 1152px——既看不清又不让放大，这是它最难用的地方。
///
/// 只改缩放相关的两项，不动 `width`：把 `width` 改成 `device-width` 会让这些
/// 按固定宽度排版的页面挤成一团，比原样还糟。
const _unlockZoom = '''
const meta = document.querySelector('meta[name="viewport"]');
if (meta) {
  meta.setAttribute('content', (meta.getAttribute('content') || '')
      .replace(/user-scalable\\s*=\\s*(no|0)/gi, 'user-scalable=yes')
      .replace(/maximum-scale\\s*=\\s*[\\d.]+/gi, 'maximum-scale=5'));
}
''';
