import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../systems/library/library_proxy.dart';

/// 测试用，不进正式版：在内置浏览器里走过哪些数据库页面、下载为什么失败，给「论文下载测试」看。
///
/// 只记路径，不记查询串；会话经 [maskProxy] 去掉。
final proxyLog = ValueNotifier<List<String>>(const []);

void noteProxy(String line) => proxyLog.value = [...proxyLog.value, maskProxy(line)];

/// 记下这一页的标题和它看到的来源页。
Future<void> noteProxyPage(InAppWebViewController controller, Uri page) async {
  if (!isProxied(page)) return;
  final referrer = Uri.tryParse('${await controller.evaluateJavascript(source: 'document.referrer')}');
  final from = referrer == null || !referrer.hasScheme ? '无' : _short(referrer);
  noteProxy('页面：${await controller.getTitle()}，${_short(page)}，来源页：$from');
}

/// 只留原网站的编号和路径，看得出是哪个网站，又不带会话。
String _short(Uri url) {
  final site = RegExp('[0-9a-f]{16}(?=[sh])').firstMatch(url.host)?.group(0);
  return '${site ?? url.host}${url.path}';
}

/// 看内置浏览器给网站发了哪些请求头：在本机开一个网页，用它打开。
Future<String> browserHeaders() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  HeadlessInAppWebView? page;
  try {
    page = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(url: WebUri('http://127.0.0.1:${server.port}/')),
    );
    await page.run();
    final request = await server.first.timeout(const Duration(seconds: 10));
    final app = request.headers.value('x-requested-with');
    final agent = request.headers.value('user-agent');
    request.response.write('ok');
    await request.response.close();
    return const JsonEncoder().convert({'X-Requested-With': app, 'User-Agent': agent});
  } finally {
    await server.close(force: true);
    await page?.dispose();
  }
}
