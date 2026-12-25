import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier;

import '../agent/campus/session.dart' show CampusSession;
import 'engine.dart';

/// 在不可见的浏览器里打开结果页，见到 [until] 就算画好，交回最后停在的地址和整页 HTML。
typedef OpenResults = Future<({Uri url, String html})> Function(Uri address, {String? until});

/// 从哪里搜：手机上的几家搜索引擎，或一个搜索接口。
abstract interface class WebSearch {
  /// 搜了没有结果交回空的一份；搜不了抛 [WebSearchUnavailable]。
  Future<WebResults> search(WebQuery query);
}

/// 一次搜索的结果。
class WebResults {
  const WebResults(this.hits, {this.failed = const {}});

  final List<WebHit> hits;

  /// 没用上的几家（按名称）和原因。
  final Map<String, EngineFailure> failed;
}

enum EngineFailure {
  verify('要求验证'),
  unreachable('打不开'),

  /// 刚出过问题，这次没有查。
  resting('暂时停用');

  const EngineFailure(this.label);

  final String label;
}

/// 一家要求验证、现在停用着的搜索引擎或论文来源。
class BlockedSite {
  const BlockedSite({required this.name, required this.page, required this.recheck});

  final String name;

  /// 验证时打开的网页。
  final Uri page;

  /// 用户验证以后再查一次，能用了就恢复。
  final Future<bool> Function() recheck;
}

/// 搜不了。与搜了没有结果分开，不能说成「没有」。
class WebSearchUnavailable implements Exception {
  const WebSearchUnavailable(this.reason, {this.blocked});

  final String reason;

  /// 其中要求验证的一家的名称。用户完成验证后可以再搜。
  final String? blocked;

  @override
  String toString() => '无法搜索：$reason';
}

/// 同时查几家搜索引擎，把结果合成一份。
///
/// 做法参考 SearXNG：各家分别适配，按名次与分量合并，出问题的停用一段时间。
class WebSearcher implements WebSearch {
  WebSearcher({required this.engines, required this.open, this.now = DateTime.now});

  final List<WebEngine> engines;
  final OpenResults open;
  final DateTime Function() now;

  /// 一家最多等多久。
  static const patience = Duration(seconds: 12);

  /// 已有一家给出结果后，再等其他几家多久：有的网络连不上 Google，不能每次都等到超时。
  static const grace = Duration(seconds: 3);

  /// 要求验证后停用多久；打不开后停用多久。
  static const verifyRest = Duration(hours: 1);
  static const unreachableRest = Duration(minutes: 10);

  /// 合起来不到这么多条时，再查备用的。
  static const enough = 5;
  static const limit = 10;

  final _restUntil = <String, DateTime>{};

  /// 要求验证、现在停用着的几家，和当时要打开的结果页。
  final blocked = ValueNotifier<Map<WebEngine, Uri>>(const {});

  /// 用户在 [engine] 的网页上完成验证以后再打开一次，能用了就恢复。
  Future<bool> recheck(WebEngine engine) async {
    final address = blocked.value[engine];
    if (address == null) return true;
    try {
      final opened = await open(address, until: engine.result).timeout(patience);
      if (engine.parse(opened.url, opened.html, now()).verify) return false;
    } on Object {
      return false;
    }
    _restUntil.remove(engine.id);
    blocked.value = {...blocked.value}..remove(engine);
    return true;
  }

  @override
  Future<WebResults> search(WebQuery query) async {
    final pages = <WebEngine, EnginePage>{};
    final failed = <String, EngineFailure>{};
    await _ask([for (final e in engines) if (!e.spare) e], query, pages, failed);
    var hits = mergeHits(query, pages);
    if (hits.length < enough) {
      await _ask([for (final e in engines) if (e.spare) e], query, pages, failed);
      hits = mergeHits(query, pages);
    }
    if (pages.isEmpty) {
      throw WebSearchUnavailable(
        [for (final MapEntry(:key, :value) in failed.entries) '$key${value.label}'].join('，'),
        blocked: engines.where(blocked.value.containsKey).firstOrNull?.name,
      );
    }
    return WebResults(hits.take(limit).toList(), failed: failed);
  }

  Future<void> _ask(
    List<WebEngine> group,
    WebQuery query,
    Map<WebEngine, EnginePage> pages,
    Map<String, EngineFailure> failed,
  ) async {
    final asked = <Future<void>>[];
    final first = Completer<void>();
    var closed = false;
    for (final engine in group) {
      if (_restUntil[engine.id]?.isAfter(now()) ?? false) {
        failed[engine.name] = blocked.value.containsKey(engine) ? EngineFailure.verify : EngineFailure.resting;
        continue;
      }
      asked.add(() async {
        EnginePage? page;
        try {
          final opened = await open(engine.address(query, now()), until: engine.result).timeout(patience);
          page = engine.parse(opened.url, opened.html, now());
        } on Object {
          // 连不上、超时、网页打开失败都一样：这家这次用不上，其余几家照常。
        }
        final failure = page == null ? EngineFailure.unreachable : (page.verify ? EngineFailure.verify : null);
        if (failure != null) {
          _restUntil[engine.id] = now().add(page == null ? unreachableRest : verifyRest);
        }
        if (failure == EngineFailure.verify) {
          blocked.value = {...blocked.value, engine: engine.address(query, now())};
        } else if (failure == null && blocked.value.containsKey(engine)) {
          blocked.value = {...blocked.value}..remove(engine);
        }
        // 已经交出结果了，晚到的只用来记停用。
        if (closed) return;
        if (failure != null) {
          failed[engine.name] = failure;
          return;
        }
        pages[engine] = page!;
        if (page.hits.isNotEmpty && !first.isCompleted) first.complete();
      }());
    }
    if (asked.isEmpty) return;
    final all = Future.wait(asked);
    await Future.any([all, first.future.then((_) => Future.any([all, Future<void>.delayed(grace)]))]);
    closed = true;
    for (final engine in group) {
      if (!pages.containsKey(engine)) failed.putIfAbsent(engine.name, () => EngineFailure.unreachable);
    }
  }
}

/// 把各家的结果合成一份：同一网址算一条，名次越前、给出它的越多，排得越前；与关键词
/// 对不上的去掉（必应有时会给出一整页无关内容，也不报错）。
List<WebHit> mergeHits(WebQuery query, Map<WebEngine, EnginePage> pages) {
  final merged = <String, _Merged>{};
  for (final MapEntry(key: engine, value: page) in pages.entries) {
    final seen = <String>{};
    var place = 0;
    for (final hit in page.hits) {
      final key = pageKey(hit.url);
      if (!matches(query, hit) || !seen.add(key)) continue;
      place++;
      final same = merged[key] ?? merged.values.where((m) => _samePage(m.hit, hit)).firstOrNull;
      (same ?? (merged[key] = _Merged(hit, merged.length))).add(hit, engine.weight(query) / place);
    }
  }
  final sorted = merged.values.toList()
    ..sort((a, b) => a.score == b.score ? a.order.compareTo(b.order) : b.score.compareTo(a.score));
  return [for (final m in sorted) m.hit];
}

/// 网址是不是搜索引擎自己的跳转地址。
bool _redirects(WebHit hit) => hit.site != hit.url.host.toLowerCase();

/// 其中一条只有跳转地址、比不了网址时，看网站和标题。标题过长时各家会截断，所以开头相同就算。
bool _samePage(WebHit a, WebHit b) {
  if (_redirects(a) == _redirects(b)) return false;
  String site(WebHit h) => h.site.startsWith('www.') ? h.site.substring(4) : h.site;
  String title(WebHit h) => h.title.toLowerCase().replaceAll(RegExp(r'[^0-9a-z\u4e00-\u9fff]'), '');
  if (site(a) != site(b)) return false;
  final (x, y) = (title(a), title(b));
  return x.length >= 6 && y.length >= 6 && (x.startsWith(y) || y.startsWith(x));
}

class _Merged {
  _Merged(this.hit, this.order);

  WebHit hit;
  final int order;
  double _sum = 0;
  int _count = 0;

  double get score => _sum * _count;

  void add(WebHit other, double points) {
    _sum += points;
    _count++;
    hit = WebHit(
      url: _redirects(hit) ? other.url : hit.url,
      title: hit.title,
      site: hit.site,
      snippet: hit.snippet.length >= other.snippet.length ? hit.snippet : other.snippet,
      date: hit.date ?? other.date,
    );
  }
}

/// 判断两个地址是不是同一页：http 与 https、`www.`、末尾的斜杠不算差别。
String pageKey(Uri url) {
  final host = url.host.toLowerCase();
  final path = url.path.endsWith('/') ? url.path.substring(0, url.path.length - 1) : url.path;
  return CampusSession.key(
    url.replace(scheme: 'https', host: host.startsWith('www.') ? host.substring(4) : host, path: path),
  );
}

/// 标题、摘要或网站里有没有出现关键词：汉字按相邻两个字比，其他文字按词比。
bool matches(WebQuery query, WebHit hit) {
  final text = '${hit.title} ${hit.snippet} ${hit.site}'.toLowerCase();
  final terms = <String>[
    for (final m in RegExp(r'[\u4e00-\u9fff]+|[^\s\u4e00-\u9fff]+').allMatches(query.text.toLowerCase()))
      if (hasChinese(m[0]!) && m[0]!.length > 2)
        for (var i = 0; i + 2 <= m[0]!.length; i++) m[0]!.substring(i, i + 2)
      else
        m[0]!,
  ];
  // 年份单独命中不算：无关的网页也常带着今年的年份。
  final words = terms.where((t) => !RegExp(r'^\d+$').hasMatch(t)).toList();
  return (words.isEmpty ? terms : words).any(text.contains);
}
