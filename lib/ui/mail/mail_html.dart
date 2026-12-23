import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../design/page.dart';
import '../../mail/mail_text.dart';
import '../browser/browser.dart';

/// 单独一封信怎么开：不运行脚本，不读本机文件，不带也不收第三方 Cookie。
///
/// 不能用 `incognito`：安卓上它会清掉整个应用的网页 Cookie，学校网站的登录也一起没了。
@visibleForTesting
InAppWebViewSettings mailWebSettings() => InAppWebViewSettings(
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
      supportZoom: true,
      builtInZoomControls: true,
      displayZoomControls: false,
      horizontalScrollBarEnabled: false,
    );

/// 信里的链接在应用里打开；页面自己要跳走的一律不许。
Future<NavigationActionPolicy> _openLink(BuildContext context, NavigationAction action) async {
  final url = action.request.url?.uriValue;
  if (url != null && (action.hasGesture ?? true) && context.mounted && (url.scheme == 'http' || url.scheme == 'https')) {
    unawaited(openInApp(context, url, url.host));
  }
  return NavigationActionPolicy.CANCEL;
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
              initialSettings: mailWebSettings(),
              gestureRecognizers: {Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new)},
              shouldOverrideUrlLoading: (_, action) => _openLink(context, action),
            ),
          ),
        ),
      );
}
