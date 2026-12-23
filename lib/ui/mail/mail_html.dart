import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_text.dart';
import '../browser/browser.dart';
import '../browser/tall_web.dart';
import 'mail_task_cards.dart' show MailPill;

/// 有版式的邮件怎么画。测试里没有网页内核，换成别的。
final mailHtmlViewProvider = Provider<Widget Function(String html, String subject)>(
  (ref) => (html, subject) => MailHtml(html: html, subject: subject),
  name: 'mailHtmlView',
);

/// 邮件里的网页怎么开：不运行脚本，不读本机文件，不带也不收第三方 Cookie。
///
/// 不能用 `incognito`：安卓上它会清掉整个应用的网页 Cookie，学校网站的登录也一起没了。
@visibleForTesting
InAppWebViewSettings mailWebSettings({required bool zoom}) => InAppWebViewSettings(
      // 用纹理合成，与内置浏览器一样：混合合成下滚动很卡，浮在上面的玻璃也取不到背后的内容，
      // 盖着网页的那一截是一块灰的。
      useHybridComposition: false,
      javaScriptEnabled: false,
      thirdPartyCookiesEnabled: false,
      useShouldOverrideUrlLoading: true,
      allowFileAccess: false,
      allowContentAccess: false,
      useWideViewPort: true,
      loadWithOverviewMode: true,
      supportZoom: zoom,
      builtInZoomControls: zoom,
      displayZoomControls: false,
      verticalScrollBarEnabled: zoom,
      horizontalScrollBarEnabled: false,
      disableVerticalScroll: !zoom,
    );

/// 信里的链接在应用里打开；页面自己要跳走的一律不许。
Future<NavigationActionPolicy> _openLink(BuildContext context, NavigationAction action) async {
  final url = action.request.url?.uriValue;
  if (url != null && (action.hasGesture ?? true) && context.mounted && (url.scheme == 'http' || url.scheme == 'https')) {
    unawaited(openInApp(context, url, url.host));
  }
  return NavigationActionPolicy.CANCEL;
}

/// 按原样显示一封有版式的邮件，内容多高它就多高，跟着外面一起滚。
///
/// 底色一直是白的：信里的颜色都是按白底配的。太宽的会缩小，下面给「全屏查看」。
class MailHtml extends StatefulWidget {
  const MailHtml({super.key, required this.html, required this.subject});

  final String html;
  final String subject;

  @override
  State<MailHtml> createState() => _MailHtmlState();
}

class _MailHtmlState extends State<MailHtml> with AutomaticKeepAliveClientMixin {
  late final String _page = cleanHtml(widget.html);
  double? _height;
  double _scale = 1;
  Timer? _timer;
  InAppWebViewController? _controller;
  int _loads = 0;

  /// 滚出屏幕再滚回来不重新加载。
  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// 图片一张张出来，高度会连着变好几次。攒到停下来再改：每改一次，整块画面都要重新分配。
  void _measureSoon(InAppWebViewController controller) {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 120), () => unawaited(_measure(controller)));
  }

  Future<void> _measure(InAppWebViewController controller) async {
    final content = await controller.getContentHeight();
    final scale = await controller.getZoomScale() ?? 1;
    if (!mounted || content == null || content <= 0) return;
    // 内容高度按网页自己的尺寸算，比屏幕宽的信缩小了显示，要乘上缩放。
    final height = (content * scale).ceilToDouble();
    if (_height != null && (height - _height!).abs() < 2 && scale == _scale) return;
    setState(() {
      _height = height;
      _scale = scale;
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final height = _height;
    final shown = height ?? 240;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRSuperellipse(
          borderRadius: BorderRadius.circular(Radii.inner),
          child: ColoredBox(
            color: Colors.white,
            child: SizedBox(
              height: shown,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  TallWeb(
                    height: shown,
                    loads: _loads,
                    onScroll: (y) => scrollWebTo(context, _controller, y),
                    child: InAppWebView(
                      initialData: InAppWebViewInitialData(data: _page),
                      initialSettings: mailWebSettings(zoom: false),
                      onWebViewCreated: (controller) => _controller = controller,
                      shouldOverrideUrlLoading: (_, action) => _openLink(this.context, action),
                      onLoadStop: (controller, _) {
                        if (mounted) setState(() => _loads++);
                        _measureSoon(controller);
                      },
                      onContentSizeChanged: (controller, _, _) => _measureSoon(controller),
                      onProgressChanged: (controller, _) => _measureSoon(controller),
                      onZoomScaleChanged: (controller, _, _) => _measureSoon(controller),
                    ),
                  ),
                  IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: height == null ? 1 : 0,
                      duration: Motion.of(context, Motion.enter),
                      child: ColoredBox(
                        color: Colors.white,
                        child: height == null ? const Center(child: RucDelayedSpinner(size: 22)) : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (height != null && _scale < 0.9)
          Padding(
            padding: const EdgeInsets.only(top: Gap.m),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: MailPill(
                label: L10n.of(context).mailFullView,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => MailHtmlPage(page: _page, subject: widget.subject)),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 整屏看一封有版式的邮件：网页自己滚动，可以捏合放大。
class MailHtmlPage extends StatelessWidget {
  const MailHtmlPage({super.key, required this.page, required this.subject});

  /// 已经收拾过的，见 [cleanHtml]。
  final String page;
  final String subject;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: RucFixedPage(
          title: subject,
          body: ColoredBox(
            color: Colors.white,
            child: InAppWebView(
              initialData: InAppWebViewInitialData(data: page),
              initialSettings: mailWebSettings(zoom: true),
              gestureRecognizers: {Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new)},
              shouldOverrideUrlLoading: (_, action) => _openLink(context, action),
            ),
          ),
        ),
      );
}
