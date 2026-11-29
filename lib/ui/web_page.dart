import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';

import '../auth/topology.dart';
import '../design/page.dart';
import '../design/tokens.dart';
import '../state/dependencies.dart';
import '../systems/downloads.dart';
import '../l10n/l10n.dart';
import 'login_page.dart';
import 'webvpn_pass.dart';

/// 在应用内打开一个校内页面。
///
/// 一律不跳出到系统浏览器：登录态在本应用的 WebView 里，跳出去等于让用户重登
/// 一次。长尾页面本来就打算靠内嵌 WebView 承接，这是同一条路径。
Future<void> openInApp(BuildContext context, Uri url, String title) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => WebPage(url: url, title: title)),
  );
}

/// 唤起该子系统所属认证方的登录界面，返回用户是否完成了登录。
///
/// 页面里要用的是 `signIn`（见 async_view.dart）：它在登录完成后还让各处数据一
/// 起重取。这里只管登录本身。
Future<bool> presentLogin(
    BuildContext context, WidgetRef ref, RemoteSystem system) async {
  final done = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      builder: (_) => LoginPage(
        provider: system.provider,
        entry: system.loginEntry,
        // 用这个系统自己的探针确认：同一认证方下各系统的会话是分别签发的，
        // 拿别的系统去验，验过了也不代表这个系统能用。
        verifyWith: system,
        store: ref.read(sessionStoreProvider),
        manager: ref.read(sessionManagerProvider),
      ),
    ),
  );
  return done ?? false;
}

/// 内嵌网页。
///
/// 学校那一堆系统里，只有一小部分值得抓接口做成原生界面，其余长尾都要靠这一页
/// 承接。所以它不能只是一个裸的 WebView——那些页面本来就难用，再连后退、刷新、
/// 缩放都没有，就没法用了。
class WebPage extends ConsumerStatefulWidget {
  const WebPage({
    super.key,
    required this.url,
    required this.title,
  });

  final Uri url;

  /// 打开前就知道的标题，页面自己的标题到达之前先用它。
  final String title;

  @override
  ConsumerState<WebPage> createState() => _WebPageState();
}

class _WebPageState extends ConsumerState<WebPage> {
  InAppWebViewController? _controller;
  final _webVpn = WebVpnPass();
  String? _pageTitle;
  double _progress = 0;

  Future<void> _copyLink() async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final url = await _controller?.getUrl() ?? WebUri(widget.url.toString());
    await Clipboard.setData(ClipboardData(text: url.toString()));
    messenger.showSnackBar(SnackBar(content: Text(l10n.webLinkCopied)));
  }

  /// 页面里点下载时，用我们自己的客户端取回来再交给系统打开。
  ///
  /// WebView 自己不会下载，它只是把这件事报给宿主。交给我们的客户端还有一个好
  /// 处：Cookie 罐是同一个，需要登录态的附件也能取到。
  Future<void> _download(DownloadStartRequest request) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(SnackBar(content: Text(l10n.webDownloading)));
    try {
      final url = Uri.parse(request.url.toString());
      final file = await ref.read(downloadsProvider).fetch(url,
          name: Downloads.diskNameFor(url, request.suggestedFilename));
      final result = await OpenFilex.open(file.path);
      if (result.type != ResultType.done) {
        messenger.showSnackBar(SnackBar(
            content: Text(l10n.attachmentCannotOpen(
                request.suggestedFilename ?? file.path))));
      }
    } on Object catch (error) {
      messenger.showSnackBar(
          SnackBar(content: Text(l10n.attachmentFailed('$error'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;

    return PopScope(
      // 返回键先在页面内后退，退无可退才关掉这一页。校内系统层级都不浅，
      // 一按就整页关掉的话，点进两层就回不去了。
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final controller = _controller;
        if (controller != null && await controller.canGoBack()) {
          await controller.goBack();
          return;
        }
        if (!mounted) return;
        Navigator.of(this.context).pop();
      },
      child: Scaffold(
        body: RucFixedPage(
          title: _pageTitle ?? widget.title,
          actions: [
            PopupMenuButton<_WebAction>(
              icon: const Icon(Icons.more_vert, size: 22),
              onSelected: (action) => switch (action) {
                _WebAction.reload => _controller?.reload(),
                _WebAction.copyLink => _copyLink(),
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: _WebAction.reload,
                  child: Text(l10n.webReload, style: context.type.rowTitle),
                ),
                PopupMenuItem(
                  value: _WebAction.copyLink,
                  child: Text(l10n.webCopyLink, style: context.type.rowTitle),
                ),
              ],
            ),
          ],
          // 校内系统普遍慢，没有进度条时整片空白，看不出是在加载还是死了。
          pinned: SizedBox(
            height: 2,
            child: _progress >= 1
                ? null
                : LinearProgressIndicator(
                    value: _progress,
                    minHeight: 2,
                    backgroundColor: Colors.transparent,
                    color: c.brand,
                  ),
          ),
          body: InAppWebView(
            initialUrlRequest: URLRequest(url: WebUri(widget.url.toString())),
            initialSettings: InAppWebViewSettings(
              // 安卓上这两个开关才让捏合缩放真正生效；缩放按钮不显示。
              supportZoom: true,
              builtInZoomControls: true,
              displayZoomControls: false,
              useWideViewPort: true,
              loadWithOverviewMode: true,
              useOnDownloadStart: true,
            ),
            onWebViewCreated: (controller) => _controller = controller,
            onTitleChanged: (controller, title) {
              if (title != null && title.trim().isNotEmpty && mounted) {
                setState(() => _pageTitle = title.trim());
              }
            },
            onProgressChanged: (controller, progress) {
              if (mounted) setState(() => _progress = progress / 100);
            },
            onLoadStop: (controller, url) async {
              await _webVpn.onLoadStop(controller, url);
              await controller.evaluateJavascript(source: _unlockZoom);
            },
            onDownloadStarting: (controller, request) async {
              await _download(request);
              return null;
            },
          ),
        ),
      ),
    );
  }
}

enum _WebAction { reload, copyLink }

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
