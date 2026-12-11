/// 校园检索在一次对话里的状态：读过的页面、允许读的网址、每个站点的并发。
library;

import 'dart:async';
import 'dart:collection';

import 'package:html/dom.dart';

/// 学校网站上的一个地址，连同它在对话里出现时的名字：搜索结果（`n_`）、页面里的链接
/// （`l_`）、附件（`f_`）。
class CampusPage {
  const CampusPage({
    required this.url,
    required this.title,
    this.site,
    this.date,
    this.attachment = false,
  });

  final Uri url;
  final String title;

  /// 搜索结果的站名，如「中国人民大学本科生院主页」。
  final String? site;
  final DateTime? date;
  final bool attachment;

  Map<String, Object?> toJson() => {
        'url': url.toString(),
        'title': title,
        'site': ?site,
        'date': ?date?.toIso8601String(),
        if (attachment) 'attachment': true,
      };

  factory CampusPage.fromJson(Map<String, dynamic> j) => CampusPage(
        url: Uri.parse(j['url'] as String),
        title: j['title'] as String,
        site: j['site'] as String?,
        date: switch (j['date']) {
          final String d => DateTime.parse(d),
          _ => null,
        },
        attachment: j['attachment'] as bool? ?? false,
      );
}

/// 页面里的一块：折起来的菜单（`mn_`）、长列表或正文候选（`b_`）。[path] 是这块元素在
/// 清理过的文档里的位置（从 body 起，各层子元素的序号），scope 按它找回这一块。
class CampusBlock {
  const CampusBlock({required this.url, required this.path, required this.label});

  final Uri url;
  final List<int> path;
  final String label;
}

/// 读过的页面里的一张图（`img_`）。[source] 是所在页面的标题，[page] 是所在页面的地址。
class CampusImage {
  const CampusImage({required this.url, required this.label, this.source, this.page});

  final Uri url;

  /// 说明文字或文件名，可能为空。
  final String label;
  final String? source;
  final Uri? page;

  Map<String, Object?> toJson() =>
      {'url': url.toString(), 'label': label, 'source': ?source, 'page': ?page?.toString()};

  factory CampusImage.fromJson(Map<String, dynamic> j) => CampusImage(
        url: Uri.parse(j['url'] as String),
        label: j['label'] as String,
        source: j['source'] as String?,
        page: switch (j['page']) {
          final String p => Uri.parse(p),
          _ => null,
        },
      );
}

/// 取回来的一份内容：最终地址、类型与原始字节。
class CampusResponse {
  const CampusResponse({required this.url, required this.status, required this.contentType, required this.bytes});

  /// 跟完跳转后的地址，页面里的相对链接按它解析。
  final Uri url;
  final int status;
  final String contentType;
  final List<int> bytes;
}

/// 解析过、清理过的网页，同一对话里按地址缓存。[meta] 与 [title] 在清理之前取出（清
/// 理会去掉 head 里的 meta）。
class CampusDocument {
  const CampusDocument({required this.url, required this.document, required this.meta, required this.title});

  final Uri url;
  final Document document;

  /// `<meta name=… content=…>`，如 Gpowersoft 文章页的 ArticleTitle、PubDate、ColumnName。
  final Map<String, String> meta;

  /// `<title>` 的文字。
  final String title;
}

/// 学校的一个网站从用户现在的网络连不上：域名解析失败、连接超时、拒绝连接。
///
/// http 的地址已经换 https 试过（[triedHttps]）。同一次对话里再读这个站点直接报这
/// 个错，不再每次等十几秒的连接超时。
class SiteUnreachable implements Exception {
  const SiteUnreachable({required this.host, required this.reason, this.triedHttps = false});

  final String host;

  /// 连不上的原因，一个短语，见 `connectFailure`。
  final String reason;
  final bool triedHttps;

  @override
  String toString() => '连不上 $host（$reason）';
}

/// 一次对话的校园检索状态，和短编号表一起随对话新建、随对话丢弃。
class CampusSession {
  /// 每个站点同时最多几个请求。
  static const perHost = 2;

  final _allowed = <String>{};
  final _cache = <String, Future<Object>>{};
  final _running = <String, int>{};
  final _waiting = <String, Queue<Completer<void>>>{};
  final _unreachable = <String, SiteUnreachable>{};

  /// 这次对话里已经连不上的站点，见 [SiteUnreachable]。
  SiteUnreachable? unreachable(Uri url) => _unreachable[url.host.toLowerCase()];

  void markUnreachable(SiteUnreachable error) => _unreachable[error.host.toLowerCase()] = error;

  final _httpsOnly = <String>{};

  /// 这次对话里 http 连不上、换成 https 才连上的站点：再读它的 http 地址直接走 https。
  bool httpsOnly(Uri url) => _httpsOnly.contains(url.host.toLowerCase());

  void markHttpsOnly(Uri url) => _httpsOnly.add(url.host.toLowerCase());

  /// 网址规范化：去掉片段，主机小写。只用来比对，不用来请求。
  static String key(Uri url) => url.removeFragment().replace(host: url.host.toLowerCase()).toString();

  /// 是不是学校的网站（ruc.edu.cn 及其子域名）。
  static bool isCampus(Uri url) =>
      (url.scheme == 'http' || url.scheme == 'https') &&
      (url.host.toLowerCase() == 'ruc.edu.cn' || url.host.toLowerCase().endsWith('.ruc.edu.cn'));

  /// 记下一个在对话里出现过的网址，以后可以读。
  void allow(Uri url) => _allowed.add(key(url));

  bool allowed(Uri url) => _allowed.contains(key(url));

  /// 用户消息里的网址都记下：用户发来的链接可以读。
  void allowFromText(String text) {
    for (final m in RegExp(r'https?://[^\s<>"，。；）)」]+').allMatches(text)) {
      final url = Uri.tryParse(m[0]!);
      if (url != null && url.host.isNotEmpty) allow(url);
    }
  }

  /// 同一个地址只取一次：翻段、换关键词都用缓存。失败的不缓存，下次再取。
  Future<T> cached<T extends Object>(String kind, Uri url, Future<T> Function() load) {
    final k = '$kind ${key(url)}';
    final existing = _cache[k];
    if (existing != null) return existing.then((v) => v as T);
    final future = load();
    _cache[k] = future;
    future.then<void>((_) {}, onError: (Object _, StackTrace _) {
      _cache.remove(k);
    });
    return future;
  }

  /// 按站点限流：同一主机同时不超过 [perHost] 个请求。
  Future<T> limit<T>(Uri url, Future<T> Function() task) async {
    final host = url.host.toLowerCase();
    if ((_running[host] ?? 0) >= perHost) {
      final turn = Completer<void>();
      (_waiting[host] ??= Queue()).add(turn);
      await turn.future;
    } else {
      _running[host] = (_running[host] ?? 0) + 1;
    }
    try {
      return await task();
    } finally {
      final queue = _waiting[host];
      if (queue != null && queue.isNotEmpty) {
        // 名额直接交给排在最前的那个，计数不变。
        queue.removeFirst().complete();
      } else {
        _running[host] = _running[host]! - 1;
      }
    }
  }
}
