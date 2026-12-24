/// 设置 › Remi › 联网，和按它配好的搜索与读网页。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show Listenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/campus/session.dart' show CampusResponse;
import '../net/page_render.dart';
import '../web/access.dart';
import '../web/deepseek_web.dart';
import '../web/engine.dart';
import '../web/engines.dart';
import '../web/open_results.dart';
import '../web/open_web.dart';
import '../web/papers.dart';
import '../web/search.dart';
import 'assistant_config.dart';
import 'dependencies.dart';
import 'settings.dart' show SettingKeys;

abstract final class WebKeys {
  static const on = 'web.on';
  static const way = 'web.way';

  /// 关掉的搜索引擎与论文来源。记关掉的：以后新加的一家默认开着。
  static const off = 'web.off';

  static const all = {on, way, off};

  /// 安全存储里的键。模型就是 DeepSeek 时用模型的 Key，不看 [deepseekKey]。
  static const deepseekKey = 'web.deepseekKey';
  static const openAlexKey = 'web.openAlexKey';
}

/// 从哪里搜。
enum WebWay { engines, deepseek }

/// 能选的搜索引擎。
const searchEngines = <WebEngine>[BingEngine(), BaiduEngine(), SogouEngine(), GoogleEngine(), So360Engine()];

/// 论文来源的编号与名称。
const paperSources = {'xueshu': '百度学术', 'openalex': 'OpenAlex', 'arxiv': 'arXiv'};

class WebSettings {
  const WebSettings({this.on = true, this.way = WebWay.engines, this.off = const {}});

  final bool on;
  final WebWay way;
  final Set<String> off;

  WebSettings copyWith({bool? on, WebWay? way, Set<String>? off}) =>
      WebSettings(on: on ?? this.on, way: way ?? this.way, off: off ?? this.off);
}

class WebSettingsNotifier extends Notifier<WebSettings> {
  @override
  WebSettings build() {
    final prefs = ref.watch(preferencesProvider);
    return WebSettings(
      on: prefs.getBool(WebKeys.on) ?? true,
      way: WebWay.values.asNameMap()[prefs.getString(WebKeys.way)] ?? WebWay.engines,
      off: {...?prefs.getStringList(WebKeys.off)},
    );
  }

  Future<void> setOn(bool on) async {
    await ref.read(preferencesProvider).setBool(WebKeys.on, on);
    state = state.copyWith(on: on);
  }

  Future<void> setWay(WebWay way) async {
    await ref.read(preferencesProvider).setString(WebKeys.way, way.name);
    state = state.copyWith(way: way);
  }

  /// 开关一家搜索引擎或论文来源。
  Future<void> toggle(String id, bool on) async {
    final off = on ? ({...state.off}..remove(id)) : {...state.off, id};
    await ref.read(preferencesProvider).setStringList(WebKeys.off, [...off]);
    state = state.copyWith(off: off);
  }
}

final webSettingsProvider =
    NotifierProvider<WebSettingsNotifier, WebSettings>(WebSettingsNotifier.new, name: 'webSettings');

/// 安全存储里的一个 Key，没填为空。
class WebKeyNotifier extends AsyncNotifier<String?> {
  WebKeyNotifier(this.key);

  final String key;

  @override
  Future<String?> build() async {
    final value = await ref.watch(secretStoreProvider).read(key);
    return value == null || value.isEmpty ? null : value;
  }

  Future<void> save(String value) async {
    final text = value.trim();
    await ref.read(secretStoreProvider).write(key, text);
    state = AsyncData(text.isEmpty ? null : text);
  }
}

final webKeyProvider =
    AsyncNotifierProvider.family<WebKeyNotifier, String?, String>(WebKeyNotifier.new, name: 'webKey');

/// 模型用的就是 DeepSeek 官方接口：联网直接用它的 Key。
bool sharesDeepSeekKey(AssistantConfig config) =>
    config.provider.id == LlmProvider.deepseek.id && config.llm.apiKey.isNotEmpty;

/// 手机上的搜索引擎。整个应用一份：哪家要求验证、停用到什么时候记在里面。
final webSearcherProvider = Provider<WebSearcher>((ref) {
  final off = ref.watch(webSettingsProvider.select((s) => s.off));
  return WebSearcher(
    engines: [for (final e in searchEngines) if (!off.contains(e.id)) e],
    open: openSearchResults,
  );
}, name: 'webSearcher');

/// arXiv 要求两次查询隔三秒，所以留着同一个。
final _arxivProvider = Provider<Arxiv>((ref) => Arxiv(), name: 'arxiv');

/// 论文来源。同样整个应用一份。
final paperSearcherProvider = FutureProvider<PaperSearcher>((ref) async {
  final off = ref.watch(webSettingsProvider.select((s) => s.off));
  final openAlexKey = await ref.watch(webKeyProvider(WebKeys.openAlexKey).future);
  final sources = <String, PaperSource>{
    'xueshu': const BaiduScholar(open: openSearchResults),
    'openalex': OpenAlex(apiKey: openAlexKey),
    'arxiv': ref.watch(_arxivProvider),
  };
  return PaperSearcher(sources: [
    for (final MapEntry(:key, :value) in sources.entries)
      if (!off.contains(key)) value,
  ]);
}, name: 'paperSearcher');

/// 要求验证的几家。用 DeepSeek 搜索时不看搜索引擎。
final blockedSitesProvider = Provider<List<BlockedSite>>((ref) {
  void follow(Listenable blocked) {
    void changed() => ref.invalidateSelf();
    blocked.addListener(changed);
    ref.onDispose(() => blocked.removeListener(changed));
  }

  final sites = <BlockedSite>[];
  if (ref.watch(webSettingsProvider.select((s) => s.way)) == WebWay.engines) {
    final engines = ref.watch(webSearcherProvider);
    follow(engines.blocked);
    for (final MapEntry(:key, :value) in engines.blocked.value.entries) {
      sites.add(BlockedSite(name: key.name, page: value, recheck: () => engines.recheck(key)));
    }
  }
  if (ref.watch(paperSearcherProvider).value case final PaperSearcher papers) {
    follow(papers.blocked);
    for (final MapEntry(:key, :value) in papers.blocked.value.entries) {
      sites.add(BlockedSite(name: key.name, page: value, recheck: () => papers.recheck(key)));
    }
  }
  return sites;
}, name: 'blockedSites');

/// 联网要用的几样，关闭联网时为空。
final webAccessProvider = FutureProvider<WebAccess?>((ref) async {
  final settings = ref.watch(webSettingsProvider);
  if (!settings.on) return null;
  final engines = ref.watch(webSearcherProvider);
  final deepseek = settings.way == WebWay.deepseek ? DeepSeekWeb(apiKey: await _deepSeekKey(ref)) : null;
  final prefs = ref.watch(preferencesProvider);
  final open = OpenWeb(userAgent: () async => prefs.getString(SettingKeys.userAgent));
  return WebAccess(
    search: deepseek ?? engines,
    papers: await ref.watch(paperSearcherProvider.future),
    open: open.fetch,
    render: _render,
    hosted: deepseek?.fetch,
  );
}, name: 'webAccess');

Future<String> _deepSeekKey(Ref ref) async {
  final config = await ref.watch(assistantConfigProvider.future);
  if (sharesDeepSeekKey(config)) return config.llm.apiKey;
  final own = await ref.watch(webKeyProvider(WebKeys.deepseekKey).future);
  return own ?? '';
}

Future<CampusResponse> _render(Uri url) async {
  final page = await renderPage(url, allow: (next) => OpenWeb.refusal(next) == null);
  return CampusResponse(
    url: page.url,
    status: 200,
    contentType: 'text/html; charset=utf-8',
    bytes: utf8.encode(page.html),
  );
}
