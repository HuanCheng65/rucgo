import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../mail/mail_text.dart';
import '../browser/browser.dart';

/// 有版式的邮件怎么画。测试里没有网页内核，换成别的。
final mailHtmlViewProvider = Provider<Widget Function(String html)>((ref) => (html) => MailHtml(html: html), name: 'mailHtmlView');

/// 按原样显示一封有版式的邮件，内容多高它就多高，跟着外面一起滚。
///
/// 不运行脚本；链接在应用里打开。底色一直是白的：信里的颜色都是按白底配的。
class MailHtml extends StatefulWidget {
  const MailHtml({super.key, required this.html});

  final String html;

  @override
  State<MailHtml> createState() => _MailHtmlState();
}

class _MailHtmlState extends State<MailHtml> with AutomaticKeepAliveClientMixin {
  late final String _page = cleanHtml(widget.html);
  double? _height;

  /// 滚出屏幕再滚回来不重新加载。
  @override
  bool get wantKeepAlive => true;

  Future<void> _measure(InAppWebViewController controller) async {
    final h = await controller.getContentHeight();
    if (!mounted || h == null || h <= 0 || h.toDouble() == _height) return;
    setState(() => _height = h.toDouble());
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final height = _height;
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(Radii.inner),
      child: ColoredBox(
        color: Colors.white,
        child: SizedBox(
          height: height ?? 240,
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedOpacity(
                opacity: height == null ? 0 : 1,
                duration: Motion.of(context, Motion.enter),
                child: InAppWebView(
                  initialData: InAppWebViewInitialData(data: _page),
                  initialSettings: InAppWebViewSettings(
                    javaScriptEnabled: false,
                    useShouldOverrideUrlLoading: true,
                    allowFileAccess: false,
                    allowContentAccess: false,
                    useWideViewPort: true,
                    loadWithOverviewMode: true,
                    supportZoom: true,
                    builtInZoomControls: true,
                    displayZoomControls: false,
                    verticalScrollBarEnabled: false,
                    horizontalScrollBarEnabled: false,
                    disableVerticalScroll: true,
                    cacheEnabled: true,
                    incognito: true,
                  ),
                  shouldOverrideUrlLoading: (controller, action) async {
                    final url = action.request.url?.uriValue;
                    if (url == null || !(action.hasGesture ?? true)) return NavigationActionPolicy.CANCEL;
                    if (mounted && (url.scheme == 'http' || url.scheme == 'https')) {
                      unawaited(openInApp(this.context, url, url.host));
                    }
                    return NavigationActionPolicy.CANCEL;
                  },
                  onLoadStop: (controller, _) => _measure(controller),
                  // 图片一张张出来，页面会越来越长。
                  onProgressChanged: (controller, _) => unawaited(_measure(controller)),
                  onContentSizeChanged: (controller, _, _) => unawaited(_measure(controller)),
                ),
              ),
              if (height == null) const ColoredBox(color: Colors.white, child: Center(child: RucDelayedSpinner(size: 22))),
            ],
          ),
        ),
      ),
    );
  }
}
