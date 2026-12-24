import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart' show newsData;
import '../systems/news/feed.dart';
import '../systems/news/news.dart';
import '../systems/news/news_repository.dart';
import '../systems/news/site_catalog.dart';
import 'dependencies.dart';
import 'plugged.dart';
import 'plugins.dart' show serviceRevisionProvider;

/// 资讯订阅的状态：订阅了哪些来源、读过哪些、信息流取到了哪里。

/// 存在本机设置里的键。登记在 [SettingKeys.all]。
const newsSubscriptionsKey = 'news.subscriptions';
const newsReadKey = 'news.read';
const newsLastVisitKey = 'news.lastVisit';
const newsKeys = {newsSubscriptionsKey, newsReadKey, newsLastVisitKey};

/// 记已读最多记多少条。按最近读的保留；信息流只显示近期的，更早的记着也用不上。
const _readLimit = 2000;

final siteCatalogProvider = FutureProvider<SiteCatalog>((ref) async {
  final raw = await rootBundle.loadString('assets/news/sites.json');
  return SiteCatalog.fromJson(jsonDecode(raw) as Map<String, dynamic>);
}, name: 'siteCatalog');

/// 门户里的全部公众号。订阅页列出来挑。
final wechatAccountsProvider = FutureProvider<List<NewsSource>>((ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(newsRepositoryProvider).wechatAccounts();
}, name: 'wechatAccounts');

/// 门户里的全部新闻栏目。
final portalColumnsProvider = FutureProvider<List<NewsSource>>((ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(newsRepositoryProvider).portalColumns();
}, name: 'portalColumns');

/// 订阅的来源，按订阅的先后。
///
/// **全都存在本机。**门户其实替公众号与新闻栏目各存了一份订阅，但官网栏目没有
/// 地方存；三类分两处存，等于让同一个「订阅」按钮在不同来源上有不同的后果（有的
/// 换台手机还在、有的不在）。统一放本机，一个规则。
///
/// 存的是来源的全部描述（名字、头像），不只是键：信息流与筛选要显示名字，而公众
/// 号与新闻栏目的名字只有门户知道，不能为了显示名字每次先问一遍门户。
final newsSubscriptionsProvider =
    NotifierProvider<NewsSubscriptions, List<NewsSource>>(NewsSubscriptions.new,
        name: 'newsSubscriptions');

class NewsSubscriptions extends Notifier<List<NewsSource>> {
  @override
  List<NewsSource> build() {
    final saved = ref.watch(preferencesProvider).getStringList(newsSubscriptionsKey);
    return [for (final s in saved ?? const <String>[]) _decode(s)];
  }

  bool contains(NewsSource source) => state.any((s) => s.key == source.key);

  Future<void> toggle(NewsSource source) async {
    final next = contains(source)
        ? [for (final s in state) if (s.key != source.key) s]
        : [...state, source];
    await _save(next);
  }

  /// 把 [sources] 一起订上或一起退掉，别的不动。
  Future<void> setAll(Iterable<NewsSource> sources, {required bool on}) {
    final keys = {for (final s in sources) s.key};
    return _save([
      for (final s in state)
        if (on || !keys.contains(s.key)) s,
      if (on)
        for (final s in sources)
          if (!contains(s)) s,
    ]);
  }

  Future<void> _save(List<NewsSource> next) async {
    await ref
        .read(preferencesProvider)
        .setStringList(newsSubscriptionsKey, [for (final s in next) _encode(s)]);
    state = next;
  }

  static String _encode(NewsSource s) => jsonEncode({
        'kind': s.kind.name,
        'id': s.id,
        'unit': s.unit,
        'name': s.name,
        if (s.avatar != null) 'avatar': '${s.avatar}',
      });

  static NewsSource _decode(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;
    return NewsSource(
      kind: NewsSourceKind.values.byName(json['kind'] as String),
      id: json['id'] as String,
      unit: json['unit'] as String,
      name: json['name'] as String,
      avatar: json['avatar'] == null ? null : Uri.parse(json['avatar'] as String),
    );
  }
}

/// 读过的条目（[NewsItem.key]），最近读的在后。
final newsReadProvider =
    NotifierProvider<NewsRead, Set<String>>(NewsRead.new, name: 'newsRead');

class NewsRead extends Notifier<Set<String>> {
  @override
  Set<String> build() =>
      {...?ref.watch(preferencesProvider).getStringList(newsReadKey)};

  Future<void> mark(NewsItem item) async {
    if (state.contains(item.key)) return;
    final next = [...state, item.key];
    final kept = next.length > _readLimit ? next.sublist(next.length - _readLimit) : next;
    await ref.read(preferencesProvider).setStringList(newsReadKey, kept);
    state = kept.toSet();
  }
}

/// 上一次打开资讯订阅是哪一天。这一天及以后发的、还没读过的，标成新的。
///
/// 应用每次启动后第一次打开时读出上次的、记下这次的；同一次启动里再打开不变，
/// 否则在列表与原文之间来回一趟，新标记就全没了。第一次用时为 null，什么都不标
/// ——没有「上次」，就说不上哪些是新的。
final newsSinceProvider = Provider<DateTime?>((ref) {
  final prefs = ref.read(preferencesProvider);
  final before = DateTime.tryParse(prefs.getString(newsLastVisitKey) ?? '');
  prefs.setString(newsLastVisitKey, DateTime.now().toIso8601String());
  return before == null ? null : DateTime(before.year, before.month, before.day);
}, name: 'newsSince');

/// 公众号合成的那一路的键。
const wechatLane = 'wechat';

/// 信息流此刻的样子。
class NewsFeedState {
  const NewsFeedState({
    required this.lanes,
    required this.failures,
    required this.loading,
  });

  static const empty = NewsFeedState(lanes: {}, failures: {}, loading: {});

  final Map<String, FeedLane> lanes;

  /// 取不到的路，以及取不到的原因。
  final Map<String, Object> failures;

  /// 正在取的路。
  final Set<String> loading;

  FeedView get view => mergeFeed(lanes, failed: failures.keys.toSet());

  NewsFeedState copyWith({
    Map<String, FeedLane>? lanes,
    Map<String, Object>? failures,
    Set<String>? loading,
  }) =>
      NewsFeedState(
        lanes: lanes ?? this.lanes,
        failures: failures ?? this.failures,
        loading: loading ?? this.loading,
      );
}

final newsFeedProvider =
    NotifierProvider<NewsFeed, NewsFeedState>(NewsFeed.new, name: 'newsFeed');

/// 合并信息流。
///
/// 每一个官网栏目、每一个新闻栏目各是一路；订阅的公众号合成一路（[wechatLane]）。
/// 各路分别翻页，合并规则见 [mergeFeed]。订阅一变、或重新登录过，整条信息流从头
/// 取：已经取到的部分按旧的订阅算的，没法增量修补。
class NewsFeed extends Notifier<NewsFeedState> {
  /// 每次从头取加一。还在路上的请求回来时对不上就丢掉，免得旧订阅的结果混进来。
  int _generation = 0;

  late NewsRepository _repo;
  late SiteCatalog _catalog;
  late List<NewsSource> _wechat;
  late Map<String, NewsSource> _columns;

  @override
  NewsFeedState build() {
    ref.watch(signInEpochProvider);
    ref.watch(serviceRevisionProvider(newsData));
    final subscriptions = ref.watch(newsSubscriptionsProvider);
    final catalog = ref.watch(siteCatalogProvider).value;
    _generation++;
    if (catalog == null) return NewsFeedState.empty;

    _repo = ref.watch(newsRepositoryProvider);
    _catalog = catalog;
    _wechat = [for (final s in subscriptions) if (s.kind == NewsSourceKind.wechat) s];
    _columns = {
      for (final s in subscriptions) if (s.kind == NewsSourceKind.column) s.key: s,
    };
    final lanes = {
      for (final s in subscriptions)
        // 目录里已经删掉的官网栏目，订阅记录还留着，不当一路。
        if (s.kind == NewsSourceKind.site && catalog.channel(s.id) != null)
          s.key: const FeedLane.empty(),
      for (final key in _columns.keys) key: const FeedLane.empty(),
      if (_wechat.isNotEmpty) wechatLane: const FeedLane.empty(),
    };
    Future.microtask(loadMore);
    return NewsFeedState(lanes: lanes, failures: const {}, loading: const {});
  }

  /// 往下多取：压着水位线的那几路各取一页。
  void loadMore() {
    for (final lane in state.view.next) {
      if (!state.loading.contains(lane)) _fetch(lane);
    }
  }

  /// 重试失败的那几路。
  void retry() {
    final failed = state.failures.keys.toList();
    state = state.copyWith(failures: const {});
    for (final lane in failed) {
      if (!state.loading.contains(lane)) _fetch(lane);
    }
  }

  /// 从头取。下拉刷新用。
  Future<void> refresh() async {
    ref.invalidateSelf();
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> _fetch(String lane) async {
    final generation = _generation;
    final current = state.lanes[lane];
    if (current == null || !current.hasMore) return;
    state = state.copyWith(loading: {...state.loading, lane});
    try {
      final page = await _page(lane, current);
      if (generation != _generation) return;
      state = state.copyWith(
        lanes: {...state.lanes, lane: current.append(page)},
        failures: {...state.failures}..remove(lane),
      );
    } catch (error) {
      if (generation != _generation) return;
      state = state.copyWith(failures: {...state.failures, lane: error});
    } finally {
      if (generation == _generation) {
        state = state.copyWith(loading: {...state.loading}..remove(lane));
      }
    }
  }

  Future<NewsPage> _page(String lane, FeedLane current) {
    final page = current.pages + 1;
    return ref.pluggedOnce(newsData, (source: lane, page: page), _fetchPage(lane, current, page));
  }

  Future<NewsPage> _fetchPage(String lane, FeedLane current, int page) {
    if (lane == wechatLane) return _repo.wechatPage(_wechat, page);
    final column = _columns[lane];
    if (column != null) return _repo.columnPage(column, page);
    final channel = _catalog.channel(lane.substring('${NewsSourceKind.site.name}:'.length))!;
    return _repo.sitePage(channel, current.next ?? channel.first, page);
  }
}
