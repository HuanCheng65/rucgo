import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show ResponseType;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:html/parser.dart' as html;
import 'package:path_provider/path_provider.dart';

import '../auth/session_manager.dart';
import '../design/motion_kit.dart';
import '../design/page.dart';
import '../design/tokens.dart';
import '../net/http_client.dart' show refererFor;
import '../state/dependencies.dart';
import '../systems/library/library_proxy.dart';
import '../systems/public_downloads.dart';
import '../ui/browser/browser.dart';
import '../ui/browser/browser_actions.dart' show browserDownloadsProvider;
import '../ui/settings/settings_widgets.dart';
import '../ui/webvpn_pass.dart';
import 'proxy_log.dart';

/// 测试用，不进正式版：看手机上能不能用 App 的登录，经图书馆从万方、知网各下载一篇论文。
///
/// 每点一次只下载一篇，失败也不自动重试。
class PaperProbePage extends ConsumerStatefulWidget {
  const PaperProbePage({super.key});

  @override
  ConsumerState<PaperProbePage> createState() => _PaperProbePageState();
}

class _PaperProbePageState extends ConsumerState<PaperProbePage> {
  /// 《平台经济领域反垄断与企业协同创新》，电脑上试过能下载的那一篇。
  static const _articleId = 'sjyjjyj202602010';
  static const _articleTitle = '平台经济领域反垄断与企业协同创新';

  final _lines = <String>[];
  bool _running = false;
  PublicDownload? _saved;

  void _note(String line) {
    if (mounted) setState(() => _lines.add(maskProxy(line)));
  }

  /// 登录并进入万方，返回停下的地址。
  Future<Uri> _enter() async {
    final watch = Stopwatch()..start();
    final landed = await _walk(LibraryDatabase.wanfang.entry);
    _note('进入万方：${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} 秒');
    return landed;
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _running = true;
      _lines.clear();
      proxyLog.value = const [];
      _saved = null;
    });
    try {
      await action();
    } on Object catch (error) {
      _note('失败：$error');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _downloadDirectly() async {
    final landed = await _enter();
    final url = wanfangAddress(landed, WanfangSites.download, '/file/download/perio_$_articleId.aspx');
    if (url == null) throw StateError('认不出万方的地址 $landed');
    if (!mounted) return;
    final manager = ref.read(sessionManagerProvider);
    // 分两次取：同一次里重名的 Cookie 只留先取到的那个网站的。
    await manager.store.harvest([landed]);
    final cookies = await manager.store.harvest([url]);
    _note('下载网站的 Cookie：$cookies 个');

    final http = manager.http;
    final article = wanfangAddress(landed, WanfangSites.article, '/periodical/$_articleId')!;
    final (page, middle) = await http.trace(url, headers: {'Referer': ?refererFor(article, url)});
    final source = wanfangFile(page, '${middle.data}');
    if (source == null) return _note('中间页里没有文件地址：${_summary('${middle.data}')}');
    _note('中间页：已取到文件地址');

    final watch = Stopwatch()..start();
    final (_, response) = await http.trace(source,
        headers: {'Referer': ?refererFor(page, source)}, responseType: ResponseType.bytes);
    final bytes = response.data as List<int>;
    final pdf = String.fromCharCodes(bytes.take(5)) == '%PDF-';
    _note('文件：HTTP ${response.statusCode}，${response.headers.value('content-type')}，'
        '${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} 秒，${bytes.length ~/ 1024} KB，${pdf ? '是 PDF' : '不是 PDF'}');
    if (!pdf) return _note(_summary(utf8.decode(bytes, allowMalformed: true)));
    final file = File('${(await getTemporaryDirectory()).path}/paper-probe.pdf');
    try {
      await file.writeAsBytes(bytes);
      final saved = await PublicDownloads.save(file, name: '$_articleTitle.pdf', mime: 'application/pdf');
      _note(saved == null ? '没能保存到「下载」' : '已保存到「下载」');
      if (mounted) setState(() => _saved = saved);
    } finally {
      if (await file.exists()) await file.delete();
    }
  }

  /// 网页的标题和开头一段文字，看得出网站说了什么。
  static String _summary(String body) {
    final page = html.parse(body);
    page.querySelectorAll('script,style').forEach((e) => e.remove());
    final text = (page.body?.text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    return '${page.querySelector('title')?.text.trim() ?? ''}｜${text.length > 200 ? text.substring(0, 200) : text}';
  }

  Future<void> _openCnki() async {
    try {
      _note('浏览器请求头：${await browserHeaders()}');
    } on Object catch (error) {
      _note('没取到浏览器请求头：$error');
    }
    if (mounted) unawaited(openInApp(context, LibraryDatabase.cnki.entry, '知网'));
  }

  Future<void> _openArticle() async {
    final landed = await _enter();
    final url = wanfangAddress(landed, WanfangSites.article, '/periodical/$_articleId');
    if (url == null) throw StateError('认不出万方的地址 $landed');
    if (mounted) unawaited(openInApp(context, url, '万方'));
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: proxyLog,
    builder: (context, log, _) => _page(context, log),
  );

  Widget _page(BuildContext context, List<String> log) {
    final downloaded = ref.watch(browserDownloadsProvider);
    final report = [
      ..._lines,
      ...log,
      for (final f in downloaded) '浏览器下载：${f.name}',
    ].join('\n');
    return Scaffold(
      body: RucPage(
        title: '论文下载测试',
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          SettingsGroup(
            first: true,
            label: '万方',
            footer: '下载的是《$_articleTitle》。',
            children: [
              SettingsTile(
                title: _running ? '正在进行' : '直接下载',
                onTap: _running ? null : () => _run(_downloadDirectly),
              ),
              SettingsTile(
                title: '打开论文页',
                onTap: _running ? null : () => _run(_openArticle),
              ),
            ],
          ),
          SettingsGroup(
            label: '知网',
            footer: '需要验证时请自行完成，然后任选一篇论文，点「PDF 下载」。',
            children: [
              SettingsTile(
                title: '打开知网',
                onTap: _running
                    ? null
                    : () => _run(_openCnki),
              ),
            ],
          ),
          if (report.isNotEmpty)
            SettingsGroup(
              label: '结果',
              children: [
                SettingsTile(title: '记录', subtitle: report),
                if (_saved case final saved?)
                  SettingsTile(title: '打开 PDF', onTap: () => PublicDownloads.open(saved)),
                SettingsTile(
                  title: '复制记录',
                  onTap: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    await Clipboard.setData(ClipboardData(text: report));
                    messenger.showRucSnackBar('已复制');
                  },
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// 在不可见的 WebView 里打开数据库入口，等它走完登录、停在数据库网站上。
Future<Uri> _walk(Uri entry) async {
  final done = Completer<Uri>();
  final gateway = WebVpnPass();
  Uri? last;
  void fail(String reason) {
    if (!done.isCompleted) done.completeError(StateError(reason));
  }

  final headless = HeadlessInAppWebView(
    initialUrlRequest: URLRequest(url: WebUri('$entry')),
    onLoadStop: (controller, url) async {
      if (url == null) return;
      final page = last = Uri.parse('$url');
      if (isProxied(page)) {
        if (!done.isCompleted) done.complete(page);
      } else if (SessionManager.atLoginPage(page)) {
        fail('停在统一身份认证的登录页，请先在 App 里登录');
      } else {
        await gateway.onLoadStop(controller, url);
      }
    },
    onReceivedError: (controller, request, error) {
      if (request.isForMainFrame == true) fail('${request.url.host} 打不开：${error.description}');
    },
  );
  try {
    await headless.run().timeout(const Duration(seconds: 30));
    return await done.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () => throw StateError('30 秒没有进入数据库，停在 ${last?.host}${last?.path}'),
    );
  } finally {
    await headless.dispose().timeout(const Duration(seconds: 3), onTimeout: () {});
  }
}
